-- Archive global chat messages beyond the newest 100. Private messages are untouched.
-- Run in the Supabase SQL editor after deploying the updated Edge Function.
create table if not exists public.hbu_message_archives (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  message_count integer not null,
  messages jsonb not null
);

alter table public.hbu_message_archives enable row level security;
revoke all on public.hbu_message_archives from public, anon, authenticated;
grant select, delete on public.hbu_message_archives to service_role;

create table if not exists public.hbu_archive_settings (
  singleton boolean primary key default true check (singleton),
  auto_delete boolean not null default false,
  active_archive_id bigint
);
alter table public.hbu_archive_settings add column if not exists active_archive_id bigint;
insert into public.hbu_archive_settings (singleton) values (true) on conflict do nothing;
alter table public.hbu_archive_settings enable row level security;
revoke all on public.hbu_archive_settings from public, anon, authenticated;

create or replace function public.hbu_archive_auto_delete_get()
returns boolean language sql security definer set search_path = pg_catalog, public as $$
  select auto_delete from public.hbu_archive_settings where singleton = true
$$;

create or replace function public.hbu_archive_auto_delete_set(p_enabled boolean)
returns integer language plpgsql security definer set search_path = pg_catalog, public as $$
declare deleted integer := 0; active_id bigint;
begin
  if p_enabled is null then raise exception 'An enabled setting is required.'; end if;
  perform pg_advisory_xact_lock(794627104);
  update public.hbu_archive_settings set auto_delete = p_enabled where singleton = true;
  if p_enabled then
    select id into active_id from public.hbu_message_archives
     order by (id = (select active_archive_id from public.hbu_archive_settings where singleton = true)) desc nulls last, id desc
     limit 1;
    update public.hbu_archive_settings set active_archive_id = active_id where singleton = true;
    delete from public.hbu_message_archives
     where id <> active_id;
    get diagnostics deleted = row_count;
  end if;
  return deleted;
end;
$$;
revoke all on function public.hbu_archive_auto_delete_get(), public.hbu_archive_auto_delete_set(boolean) from public, anon, authenticated;
grant execute on function public.hbu_archive_auto_delete_get(), public.hbu_archive_auto_delete_set(boolean) to service_role;

create index if not exists hbu_messages_global_archive_idx
  on public.messages (created_at desc nulls last, id desc)
  where receiver = 'everyone';

create or replace function public.hbu_archive_old_messages()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  archived jsonb;
  archived_count integer;
  archive_id bigint;
begin
  if new.receiver <> 'everyone' then
    return new;
  end if;

  perform pg_advisory_xact_lock(794627104);

  with old_ids as (
    select id
      from public.messages
     where receiver = 'everyone'
     order by created_at desc nulls last, id desc
     offset 100
  ), removed as (
    delete from public.messages m
     using old_ids
     where m.id = old_ids.id
     returning m.*
  )
  select jsonb_agg(to_jsonb(removed) order by created_at, id), count(*)::integer
    into archived, archived_count
    from removed;

  if archived_count > 0 then
    select id into archive_id
      from public.hbu_message_archives
     where message_count + archived_count <= 100
     order by id desc
     limit 1
     for update;
    if archive_id is null then
      insert into public.hbu_message_archives (message_count, messages)
      values (archived_count, archived) returning id into archive_id;
    else
      update public.hbu_message_archives
         set messages = messages || archived,
             message_count = message_count + archived_count
       where id = archive_id;
    end if;
    update public.hbu_archive_settings set active_archive_id = archive_id where singleton = true;
  end if;
  if (select auto_delete from public.hbu_archive_settings where singleton = true) then
    delete from public.hbu_message_archives
     where id <> (select active_archive_id from public.hbu_archive_settings where singleton = true);
  end if;
  return new;
end;
$$;

revoke all on function public.hbu_archive_old_messages() from public, anon, authenticated;
drop trigger if exists hbu_archive_old_messages on public.messages;
create trigger hbu_archive_old_messages
  after insert on public.messages
  for each row execute function public.hbu_archive_old_messages();

notify pgrst, 'reload schema';
