-- 002: guest mobile number, confirmation text message, and a public seat counter.
-- Run this once in Supabase: Dashboard > SQL Editor > New query > paste > Run.
-- Safe to run again.
--
-- Text messages go out through Semaphore (https://semaphore.co), a Philippine SMS gateway.
-- Until its API key is saved in Vault (see the end of this file), RSVPs still work and
-- simply no text is sent.

create extension if not exists pg_net with schema extensions;

-- 1. Mobile number on each RSVP (stored as 639XXXXXXXXX).
alter table public.rsvps add column if not exists phone text not null default ''
  check (phone = '' or phone ~ '^639[0-9]{9}$');

-- 2. Log of texts sent, used to stop abuse (and to see what went out).
create table if not exists public.sms_log (
  id          bigint generated always as identity primary key,
  rsvp_token  uuid,
  phone       text not null,
  kind        text not null,
  request_id  bigint,
  created_at  timestamptz not null default now()
);
alter table public.sms_log enable row level security;
revoke all on public.sms_log from anon, authenticated;

-- 3. Sends one confirmation text. Internal only: guests cannot call it directly.
create or replace function public.send_rsvp_sms(p_token uuid, p_kind text)
returns text language plpgsql security definer set search_path = public as $$
declare
  r      rsvps%rowtype;
  v_key  text;
  v_first text;
  v_msg  text;
  v_req  bigint;
begin
  select * into r from rsvps where token = p_token;
  if not found or r.phone = '' then return 'no_phone'; end if;

  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'semaphore_api_key' limit 1;
  if v_key is null or v_key = '' then return 'off'; end if;

  -- Limits: one text per number every 10 minutes, 3 per reply per day, 300 in total per day.
  if exists (select 1 from sms_log where phone = r.phone and created_at > now() - interval '10 minutes')
     or (select count(*) from sms_log where rsvp_token = p_token and created_at > now() - interval '1 day') >= 3
     or (select count(*) from sms_log where created_at > now() - interval '1 day') >= 300 then
    return 'limited';
  end if;

  v_first := left(split_part(r.name, ' ', 1), 20);
  if r.attending then
    v_msg := format('Hi %s! Your RSVP for Rachelle & Mitch''s wedding is %s: %s %s. Fri, 12 Feb 2027, 1:30 PM at Quezon City Hall. See you there!',
                    v_first, case when p_kind = 'new' then 'confirmed' else 'updated' end,
                    r.guests, case when r.guests = 1 then 'seat' else 'seats' end);
  else
    v_msg := format('Hi %s, thank you for letting us know you can''t make it to our wedding. You''ll be missed! - Rachelle & Mitch', v_first);
  end if;

  select net.http_post(
           url     := 'https://api.semaphore.co/api/v4/messages',
           body    := jsonb_build_object('apikey', v_key, 'number', r.phone, 'message', v_msg),
           headers := '{"Content-Type": "application/json"}'::jsonb)
    into v_req;

  insert into sms_log (rsvp_token, phone, kind, request_id) values (p_token, r.phone, p_kind, v_req);
  return 'sent';
end $$;
revoke all on function public.send_rsvp_sms(uuid, text) from public, anon, authenticated;

-- 4. submit_rsvp now takes the mobile number and sends the text.
drop function if exists public.submit_rsvp(uuid, text, boolean, int, text[], text);
create or replace function public.submit_rsvp(
  p_token uuid, p_name text, p_attending boolean, p_guests int, p_companions text[], p_diet text, p_phone text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_guests int;
  v_comp   text[];
  v_taken  int;
  v_phone  text;
  v_new    boolean;
  v_sms    text;
  v_cap    constant int := 50;
begin
  if p_token is null then raise exception 'Missing reply id.' using errcode = 'P0001'; end if;
  p_name := btrim(coalesce(p_name, ''));
  if p_name = '' or char_length(p_name) > 120 then
    raise exception 'Please add your full name.' using errcode = 'P0001';
  end if;

  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  if v_phone ~ '^09[0-9]{9}$' then v_phone := '63' || substr(v_phone, 2);
  elsif v_phone ~ '^9[0-9]{9}$' then v_phone := '63' || v_phone;
  end if;
  if v_phone !~ '^639[0-9]{9}$' then
    raise exception 'Please add a valid mobile number, like 0917 123 4567.' using errcode = 'P0001';
  end if;

  v_guests := case when p_attending then greatest(1, least(coalesce(p_guests, 1), 4)) else 0 end;
  select coalesce(array_agg(btrim(c)), '{}') into v_comp
    from unnest(case when p_attending then coalesce(p_companions, '{}') else '{}' end) c
   where btrim(c) <> '';
  if p_attending and coalesce(array_length(v_comp, 1), 0) <> v_guests - 1 then
    raise exception 'Please add the full name of every guest in your party.' using errcode = 'P0001';
  end if;
  if exists (select 1 from unnest(v_comp) c where char_length(c) > 120) then
    raise exception 'A guest name is too long.' using errcode = 'P0001';
  end if;

  perform pg_advisory_xact_lock(20270212);
  select coalesce(sum(guests), 0) into v_taken from rsvps where attending and token <> p_token;
  if p_attending and v_taken + v_guests > v_cap then
    raise exception 'SEATS_FULL:%', greatest(0, v_cap - v_taken) using errcode = 'P0001';
  end if;

  insert into rsvps (token, name, attending, guests, companions, diet, phone)
  values (p_token, p_name, p_attending, v_guests, v_comp, left(btrim(coalesce(p_diet, '')), 300), v_phone)
  on conflict (token) do update
    set name = excluded.name, attending = excluded.attending, guests = excluded.guests,
        companions = excluded.companions, diet = excluded.diet, phone = excluded.phone, updated_at = now()
  returning (xmax = 0) into v_new;

  begin
    v_sms := send_rsvp_sms(p_token, case when v_new then 'new' else 'update' end);
  exception when others then
    v_sms := 'error';  -- a texting problem must never lose the RSVP
  end;

  return json_build_object('ok', true, 'sms', v_sms);
end $$;

-- 5. Guest reads back their own RSVP, now with the mobile number.
create or replace function public.get_my_rsvp(p_token uuid)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'attending', attending, 'guests', guests,
                           'companions', companions, 'diet', diet, 'phone', phone)
    from rsvps where token = p_token;
$$;

-- 6. Public seat counter: totals only, never names or numbers.
create or replace function public.seat_summary()
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
           'cap', 50,
           'guests', coalesce(sum(guests) filter (where attending), 0),
           'parties', count(*) filter (where attending),
           'left', greatest(0, 50 - coalesce(sum(guests) filter (where attending), 0)))
    from rsvps;
$$;

-- 7. Couple's list now includes the mobile number.
drop function if exists public.couple_rsvps(text);
create or replace function public.couple_rsvps(p_passcode text)
returns table (name text, attending boolean, guests int, companions text[], diet text, phone text,
               created_at timestamptz, updated_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  return query select r.name, r.attending, r.guests, r.companions, r.diet, r.phone, r.created_at, r.updated_at
                 from rsvps r order by r.updated_at desc;
end $$;

revoke all on function public.submit_rsvp(uuid, text, boolean, int, text[], text, text),
                       public.get_my_rsvp(uuid), public.seat_summary(), public.couple_rsvps(text) from public;
grant execute on function public.submit_rsvp(uuid, text, boolean, int, text[], text, text),
                          public.get_my_rsvp(uuid), public.seat_summary(), public.couple_rsvps(text) to anon, authenticated;

notify pgrst, 'reload schema';

-- 8. Turn on texting: after creating a Semaphore account and buying credits, copy your API key
--    from semaphore.co > Account > API, then run this ONE line on its own (with your key):
--
--      select vault.create_secret('PASTE-YOUR-SEMAPHORE-API-KEY', 'semaphore_api_key');
--
--    To change the key later:
--      select vault.update_secret((select id from vault.secrets where name = 'semaphore_api_key'), 'NEW-KEY');
--
--    Never put this key in index.html or commit it to GitHub.
