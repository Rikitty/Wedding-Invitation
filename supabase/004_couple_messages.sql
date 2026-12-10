-- 004: let the couple manage guestbook messages (passcode required).
-- Run once in Supabase: SQL Editor > New query > paste > Run. Safe to run again.

create or replace function public.couple_messages(p_passcode text)
returns table (id bigint, name text, body text, created_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  return query select m.id, m.name, m.body, m.created_at
                 from messages m order by m.created_at desc;
end $$;

create or replace function public.couple_delete_message(p_passcode text, p_id bigint)
returns json language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_name text;
begin
  if not exists (select 1 from couple_access where passcode_hash = crypt(coalesce(p_passcode, ''), passcode_hash)) then
    perform pg_sleep(1);
    raise exception 'BAD_PASSCODE' using errcode = 'P0001';
  end if;
  delete from messages where id = p_id returning name into v_name;
  if v_name is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  return json_build_object('ok', true, 'name', v_name);
end $$;

revoke all on function public.couple_messages(text), public.couple_delete_message(text, bigint) from public;
grant execute on function public.couple_messages(text), public.couple_delete_message(text, bigint) to anon, authenticated;

notify pgrst, 'reload schema';
