-- Run only against an empty, disposable PostgreSQL database:
-- psql -v ON_ERROR_STOP=1 -f tests/game-kind.sql
begin;
create schema if not exists extensions;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role; end if;
end $$;
create table public.accounts (username text primary key, role text, coins integer);
create function public.hbu_login(text, text) returns text language plpgsql as $$
begin
  if $2 <> 'secret' then raise exception 'Wrong password'; end if;
  return $1;
end $$;
\ir ../supabase/social.sql
\ir ../supabase/app-creator.sql

insert into public.user_apps(owner, name, draft, live) values
  ('alice', 'the best game of all', '{"html":"new"}', '{"html":"original"}'),
  ('alice', 'my useful APP', '{}', '{}'),
  ('bob', 'their game name', '{}', '{}');
do $$
begin
  if public.hbu_app_set_kind('alice', 'secret', 1, true) <> 'The Best Game of All' then
    raise exception 'Existing game was not formatted';
  end if;
  if (select live from public.user_apps where id = 1) <> '{"html":"original"}'::jsonb then
    raise exception 'Classifying a game changed its published code';
  end if;
  if public.hbu_app_set_kind('alice', 'secret', 2, false) <> 'my useful APP' then
    raise exception 'Other app was changed';
  end if;
  begin
    perform public.hbu_app_set_kind('alice', 'secret', 3, true);
    raise exception 'Allowed editing another owner''s app';
  exception when others then if sqlerrm <> 'That app is not yours.' then raise; end if; end;
  begin
    perform public.hbu_app_set_kind('alice', 'wrong', 1, true);
    raise exception 'Allowed incorrect password';
  exception when others then if sqlerrm <> 'Wrong password' then raise; end if; end;
  perform public.hbu_app_publish_typed('alice', 'secret', 1, 'new big game of fun', null, true, 0, 'once', true);
  if (select name from public.user_apps where id = 1) <> 'New big Game of Fun' then
    raise exception 'Published game was not formatted';
  end if;
  begin
    perform public.hbu_app_publish_typed('alice', 'secret', 2, 'x', null, true, 0, 'once', true);
    raise exception 'Invalid name accepted';
  exception when others then if sqlerrm <> 'Give your app a name (2-24 characters).' then raise; end if; end;
  if (select is_game from public.user_apps where id = 2) is distinct from false then
    raise exception 'Failed publish changed type';
  end if;
end $$;
rollback;
