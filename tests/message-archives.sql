-- Run only against an empty, disposable PostgreSQL database:
-- psql -v ON_ERROR_STOP=1 -f tests/message-archives.sql
begin;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role; end if;
end $$;
create table public.messages (
  id bigint generated always as identity primary key,
  receiver text not null,
  created_at timestamptz not null default now(),
  message text
);
\ir ../supabase/message-archives.sql

do $$
declare active bigint; i integer;
begin
  if public.hbu_archive_auto_delete_get() then raise exception 'Auto-delete must start disabled'; end if;
  if has_function_privilege('anon', 'public.hbu_archive_auto_delete_set(boolean)', 'execute') then
    raise exception 'Anonymous users can change the setting';
  end if;
  for i in 1..305 loop
    insert into public.messages(receiver, message) values ('everyone', i::text);
  end loop;
  if (select count(*) from public.messages) <> 100 or
     (select count(*) from public.hbu_message_archives) <> 3 then
    raise exception 'Archiving with auto-delete disabled failed';
  end if;
  select active_archive_id into active from public.hbu_archive_settings;
  if public.hbu_archive_auto_delete_set(true) <> 2 then raise exception 'Old archives not removed'; end if;
  if not exists (select 1 from public.hbu_message_archives where id = active) then
    raise exception 'Active archive was deleted';
  end if;
  for i in 306..510 loop
    insert into public.messages(receiver, message) values ('everyone', i::text);
  end loop;
  if (select count(*) from public.messages) <> 100 or
     (select count(*) from public.hbu_message_archives) <> 1 then
    raise exception 'Automatic cleanup did not preserve the current chat and archive';
  end if;
  insert into public.messages(receiver, message) values ('private', 'private message');
  perform public.hbu_archive_auto_delete_set(false);
  for i in 511..720 loop
    insert into public.messages(receiver, message) values ('everyone', i::text);
  end loop;
  if not exists (select 1 from public.messages where receiver = 'private') or
     (select count(*) from public.hbu_message_archives) <= 1 then
    raise exception 'Private messages or the disabled setting were not preserved';
  end if;
end $$;
rollback;
