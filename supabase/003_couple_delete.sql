-- 003: let the couple delete an RSVP from the guest list (passcode required).
-- Run once in Supabase: SQL Editor > New query > paste > Run. Safe to run again.

-- The couple's list now also returns each reply's id, so a single reply can be deleted.
drop function if exists public.couple_rsvps(text);
create or replace function public.couple_rsvps(p_passcode text)
returns table (id bigint, name text, attending boolean, guests int, companions text[], diet text, phone text,
               created_at timestamptz, updated_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  return query select r.id, r.name, r.attending, r.guests, r.companions, r.diet, r.phone, r.created_at, r.updated_at
                 from rsvps r order by r.updated_at desc;
end $$;

-- Delete one reply. Frees its seats immediately.
create or replace function public.couple_delete_rsvp(p_passcode text, p_id bigint)
returns json language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_name text;
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  delete from rsvps where id = p_id returning name into v_name;
  if v_name is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  return json_build_object('ok', true, 'name', v_name);
end $$;

revoke all on function public.couple_rsvps(text), public.couple_delete_rsvp(text, bigint) from public;
grant execute on function public.couple_rsvps(text), public.couple_delete_rsvp(text, bigint) to anon, authenticated;

notify pgrst, 'reload schema';
