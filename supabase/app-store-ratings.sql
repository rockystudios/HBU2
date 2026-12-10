-- HBU App Store: optional descriptions, app detail lookup and one Good/Bad vote per account.
-- Safe to run again. App code remains private and is never returned by the store listing.

alter table public.user_apps
  add column if not exists description text not null default '';

alter table public.user_apps
  drop constraint if exists user_apps_description_length_check;

alter table public.user_apps
  add constraint user_apps_description_length_check
  check (char_length(description) <= 300);

create table if not exists public.app_ratings (
  username text not null,
  app_id bigint not null references public.user_apps(id) on delete cascade,
  is_good boolean not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (username, app_id)
);

alter table public.app_ratings enable row level security;
revoke all on public.app_ratings from public, anon, authenticated;

create or replace function public.hbu_app_get(p_username text, p_password text, p_id bigint, p_draft boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; a user_apps%rowtype; mine boolean;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from user_apps where id = p_id;
  if a.id is null then raise exception 'That app no longer exists.'; end if;
  mine := lower(a.owner) = lower(who);
  if p_draft then
    if not mine then raise exception 'That app is not yours.'; end if;
    return jsonb_build_object('id', a.id, 'name', a.name, 'icon', a.icon, 'owner', a.owner, 'version', a.version,
      'is_public', a.is_public, 'published', a.live is not null, 'price', a.price, 'price_per', a.price_per,
      'is_game', a.is_game, 'description', a.description, 'code', a.draft);
  end if;
  if a.live is null or not (a.is_public or mine or exists (select 1 from app_installs i where i.app_id = a.id and i.username = who)) then
    raise exception 'That app is not available.';
  end if;
  if not public.hbu_app_unlocked(who, a.id) then
    return jsonb_build_object('id', a.id, 'name', a.name, 'owner', a.owner, 'description', a.description,
      'locked', true, 'price', a.price, 'price_per', a.price_per);
  end if;
  return jsonb_build_object('id', a.id, 'name', a.name, 'icon', a.icon, 'owner', a.owner,
    'version', a.version, 'price', a.price, 'price_per', a.price_per, 'description', a.description, 'code', a.live);
end;
$$;

-- Publishes through the existing validation path, then stores the optional description.
create or replace function public.hbu_app_publish_with_description(
  p_username text,
  p_password text,
  p_id bigint,
  p_name text,
  p_icon text,
  p_public boolean,
  p_price integer,
  p_per text,
  p_is_game boolean,
  p_description text
)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare
  who text;
  version_number integer;
  clean_description text := btrim(coalesce(p_description, ''));
begin
  if char_length(clean_description) > 300 then
    raise exception 'App descriptions must be 300 characters or fewer.';
  end if;
  who := public.hbu_login(p_username, p_password);
  version_number := public.hbu_app_publish_typed(
    p_username, p_password, p_id, p_name, p_icon, p_public, p_price, p_per, p_is_game
  );
  update public.user_apps
     set description = clean_description
   where id = p_id and lower(owner) = lower(who);
  if not found then raise exception 'That app is not yours.'; end if;
  return version_number;
end;
$$;

-- Public name-only directory data plus detail-page metadata and aggregate Good/Bad counts.
create or replace function public.hbu_app_store_details(p_search text default null)
returns table (
  id bigint,
  name text,
  icon text,
  owner text,
  version integer,
  installs bigint,
  updated_at timestamptz,
  price integer,
  price_per text,
  is_game boolean,
  description text,
  good_votes bigint,
  bad_votes bigint
)
language sql security definer set search_path = public as $$
  select
    a.id,
    a.name,
    a.icon,
    a.owner,
    a.version,
    (select count(*) from public.app_installs i where i.app_id = a.id),
    a.updated_at,
    a.price,
    a.price_per,
    a.is_game,
    a.description,
    (select count(*) from public.app_ratings r where r.app_id = a.id and r.is_good),
    (select count(*) from public.app_ratings r where r.app_id = a.id and not r.is_good)
  from public.user_apps a
  where a.is_public and a.live is not null
    and (
      p_search is null or p_search = ''
      or lower(a.name) like '%' || lower(p_search) || '%'
      or lower(a.owner) like '%' || lower(p_search) || '%'
    )
  order by (select count(*) from public.app_installs i where i.app_id = a.id) desc, a.updated_at desc
  limit 60;
$$;

-- A user can replace their own vote, but cannot rate their own app.
create or replace function public.hbu_app_rating_state(p_username text, p_password text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text;
  app_owner text;
begin
  who := public.hbu_login(p_username, p_password);
  select a.owner into app_owner
    from public.user_apps a
   where a.id = p_id and a.is_public and a.live is not null;
  if not found then raise exception 'That app is not available for rating.'; end if;

  return jsonb_build_object(
    'good_votes', (select count(*) from public.app_ratings r where r.app_id = p_id and r.is_good),
    'bad_votes', (select count(*) from public.app_ratings r where r.app_id = p_id and not r.is_good),
    'my_vote', (select r.is_good from public.app_ratings r where r.app_id = p_id and r.username = who)
  );
end;
$$;

create or replace function public.hbu_app_rate(p_username text, p_password text, p_id bigint, p_good boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text;
  app_owner text;
begin
  if p_good is null then raise exception 'Choose Good or Bad.'; end if;
  who := public.hbu_login(p_username, p_password);
  select a.owner into app_owner
    from public.user_apps a
   where a.id = p_id and a.is_public and a.live is not null;
  if not found then raise exception 'That app is not available for rating.'; end if;
  if lower(app_owner) = lower(who) then raise exception 'You cannot rate your own app.'; end if;

  insert into public.app_ratings (username, app_id, is_good)
  values (who, p_id, p_good)
  on conflict (username, app_id)
  do update set is_good = excluded.is_good, updated_at = now();

  return public.hbu_app_rating_state(p_username, p_password, p_id);
end;
$$;

revoke all on function public.hbu_app_publish_with_description(text, text, bigint, text, text, boolean, integer, text, boolean, text) from public, anon, authenticated;
revoke all on function public.hbu_app_store_details(text) from public, anon, authenticated;
revoke all on function public.hbu_app_rating_state(text, text, bigint) from public, anon, authenticated;
revoke all on function public.hbu_app_rate(text, text, bigint, boolean) from public, anon, authenticated;

grant execute on function public.hbu_app_publish_with_description(text, text, bigint, text, text, boolean, integer, text, boolean, text) to anon, authenticated;
grant execute on function public.hbu_app_store_details(text) to anon, authenticated;
grant execute on function public.hbu_app_rating_state(text, text, bigint) to anon, authenticated;
grant execute on function public.hbu_app_rate(text, text, bigint, boolean) to anon, authenticated;

notify pgrst, 'reload schema';
