-- Rachelle & Mitch wedding: RSVP and guestbook storage.
-- Tables are closed to the public API; the website only calls the functions below.
-- The couple's passcode is set separately (see README) and stored only as a bcrypt hash.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.rsvps (
  id          bigint generated always as identity primary key,
  token       uuid not null unique,
  name        text not null check (char_length(name) between 1 and 120),
  attending   boolean not null,
  guests      int not null default 0 check (guests between 0 and 4),
  companions  text[] not null default '{}',
  diet        text not null default '' check (char_length(diet) <= 300),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.messages (
  id          bigint generated always as identity primary key,
  token       uuid not null unique,
  name        text not null check (char_length(name) between 1 and 80),
  body        text not null check (char_length(body) between 1 and 800),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.couple_access (
  id             int primary key default 1 check (id = 1),
  passcode_hash  text not null
);

alter table public.rsvps         enable row level security;
alter table public.messages      enable row level security;
alter table public.couple_access enable row level security;
revoke all on public.rsvps, public.messages, public.couple_access from anon, authenticated;

-- Guest submits or updates their own RSVP (identified by a random token kept in their browser).
create or replace function public.submit_rsvp(
  p_token uuid, p_name text, p_attending boolean, p_guests int, p_companions text[], p_diet text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_guests int;
  v_comp   text[];
  v_taken  int;
  v_cap    constant int := 50;
begin
  if p_token is null then raise exception 'Missing reply id.' using errcode = 'P0001'; end if;
  p_name := btrim(coalesce(p_name, ''));
  if p_name = '' or char_length(p_name) > 120 then
    raise exception 'Please add your full name.' using errcode = 'P0001';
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

  insert into rsvps (token, name, attending, guests, companions, diet)
  values (p_token, p_name, p_attending, v_guests, v_comp, left(btrim(coalesce(p_diet, '')), 300))
  on conflict (token) do update
    set name = excluded.name, attending = excluded.attending, guests = excluded.guests,
        companions = excluded.companions, diet = excluded.diet, updated_at = now();
  return json_build_object('ok', true);
end $$;

-- Guest reads back only their own RSVP.
create or replace function public.get_my_rsvp(p_token uuid)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'attending', attending, 'guests', guests,
                           'companions', companions, 'diet', diet)
    from rsvps where token = p_token;
$$;

-- Guestbook: one message per browser, editable by re-posting.
create or replace function public.post_message(p_token uuid, p_name text, p_body text)
returns json language plpgsql security definer set search_path = public as $$
begin
  p_name := btrim(coalesce(p_name, '')); p_body := btrim(coalesce(p_body, ''));
  if p_token is null or p_name = '' or p_body = '' then
    raise exception 'Please add your name and a message.' using errcode = 'P0001';
  end if;
  insert into messages (token, name, body) values (p_token, left(p_name, 80), left(p_body, 800))
  on conflict (token) do update set name = excluded.name, body = excluded.body, updated_at = now();
  return json_build_object('ok', true);
end $$;

create or replace function public.list_messages()
returns table (name text, body text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select name, body, created_at from messages order by created_at desc limit 200;
$$;

create or replace function public.get_my_message(p_token uuid)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'body', body) from messages where token = p_token;
$$;

-- Couple only: full guest list, behind the passcode.
create or replace function public.couple_rsvps(p_passcode text)
returns table (name text, attending boolean, guests int, companions text[], diet text,
               created_at timestamptz, updated_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  return query select r.name, r.attending, r.guests, r.companions, r.diet, r.created_at, r.updated_at
                 from rsvps r order by r.updated_at desc;
end $$;

revoke all on function public.submit_rsvp(uuid, text, boolean, int, text[], text),
                       public.get_my_rsvp(uuid), public.post_message(uuid, text, text),
                       public.list_messages(), public.get_my_message(uuid),
                       public.couple_rsvps(text) from public;
grant execute on function public.submit_rsvp(uuid, text, boolean, int, text[], text),
                          public.get_my_rsvp(uuid), public.post_message(uuid, text, text),
                          public.list_messages(), public.get_my_message(uuid),
                          public.couple_rsvps(text) to anon, authenticated;
