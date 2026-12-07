-- HBU2 database migrations (single file). Append new changes as a new section before the final commit;.
-- REVIEW BEFORE RUNNING. Back up the database and test on a staging copy first.
-- Requires existing public.accounts and public.messages and Supabase roles.
-- This transaction changes functions, policies, triggers, privileges and data.
-- Requires an already active gateway lockdown with a configured token hash.
-- Its existing hash is preserved; confirm it matches your deployed gateway secret.
-- Running it does not deploy Edge Functions or configure their secrets.
begin;

do $bundle_guard$
begin
  if to_regclass('public.accounts') is null or to_regclass('public.messages') is null then
    raise exception 'Existing accounts and messages tables are required.';
  end if;
  if to_regclass('private.hbu_gateway_config') is null then
    raise exception 'Gateway configuration is missing. Review and configure gateway-lockdown.sql before running this bundle.';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticator'
                 and 'pgrst.db_pre_request=public.hbu_require_gateway_token' = any(rolconfig)) then
    raise exception 'Gateway lockdown is not already active. Review its setup before running this bundle.';
  end if;
  if not exists (select 1 from private.hbu_gateway_config where singleton = true and token_sha256 ~ '^[0-9a-f]{64}$') then
    raise exception 'Gateway token hash is not configured.';
  end if;
end;
$bundle_guard$;

-- ========== accounts-and-dms.sql ==========
-- Run once in the Supabase SQL editor (Dashboard -> SQL Editor).
-- Accounts and DMs go through server-side functions so passwords are hashed
-- and the public (anon) key can never read accounts or other people's DMs.

create extension if not exists pgcrypto with schema extensions;

-- accounts: username, password, student_id
alter table public.accounts add column if not exists student_id text;
alter table public.accounts alter column student_id type text using student_id::text;
-- Student ID is collected after account creation; it may be null until then.
alter table public.accounts alter column student_id drop not null;
create unique index if not exists accounts_username_key on public.accounts (lower(username));

-- Hash any passwords that are still plain text (bcrypt hashes start with $2).
update public.accounts
   set password = extensions.crypt(password, extensions.gen_salt('bf'))
 where password not like '$2%';

-- messages: receiver defaults to 'everyone' (the main chat)
alter table public.messages add column if not exists receiver text not null default 'everyone';

-- Lock tables down: the public key can only read the main chat.
alter table public.accounts enable row level security;
alter table public.messages enable row level security;
drop policy if exists "public read" on public.messages;
drop policy if exists "public insert" on public.messages;
drop policy if exists "read main chat" on public.messages;
create policy "read main chat" on public.messages for select using (receiver = 'everyone');
revoke all on public.accounts from anon, authenticated;
revoke insert, update, delete on public.messages from anon, authenticated;

create or replace function public.hbu_signup(p_username text, p_password text, p_student_id text default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_username !~ '^[A-Za-z0-9_]{3,20}$' then
    raise exception 'Username must be 3-20 letters, numbers or underscores';
  end if;
  if length(coalesce(p_password, '')) < 6 then
    raise exception 'Password must be at least 6 characters';
  end if;
  if length(coalesce(trim(p_student_id), '')) > 30 then
    raise exception 'Student ID must be 30 characters or fewer';
  end if;
  if lower(p_username) = 'everyone' then
    raise exception 'That username is reserved';
  end if;
  if exists (select 1 from accounts where lower(username) = lower(p_username)) then
    raise exception 'That username is taken';
  end if;
  insert into accounts (username, password, student_id)
  values (p_username, crypt(p_password, gen_salt('bf')), nullif(trim(p_student_id), ''));
end;
$$;

create or replace function public.hbu_login(p_username text, p_password text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare real_name text;
begin
  select username into real_name from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if real_name is null then
    raise exception 'Wrong username or password';
  end if;
  return real_name;
end;
$$;

-- Send to the main chat (p_receiver = 'everyone') or DM a user.
create or replace function public.hbu_send(p_username text, p_password text, p_receiver text, p_message text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare sender text; target text;
begin
  select username into sender from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if sender is null then raise exception 'Wrong username or password'; end if;
  if length(trim(coalesce(p_message, ''))) = 0 or length(p_message) > 500 then
    raise exception 'Message must be 1-500 characters';
  end if;
  if lower(coalesce(p_receiver, 'everyone')) = 'everyone' then
    target := 'everyone';
  else
    select username into target from accounts where lower(username) = lower(p_receiver);
    if target is null then raise exception 'That user does not exist'; end if;
    if target = sender then raise exception 'You cannot DM yourself'; end if;
  end if;
  insert into messages ("user", message, receiver) values (sender, trim(p_message), target);
end;
$$;

-- Conversation between the caller and p_other.
create or replace function public.hbu_get_dms(p_username text, p_password text, p_other text)
returns table ("user" text, message text, created_at timestamptz)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  select username into me from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if me is null then raise exception 'Wrong username or password'; end if;
  return query
    select t."user", t.message, t.created_at from (
      select m."user", m.message, m.created_at from messages m
       where (m."user" = me and lower(m.receiver) = lower(p_other))
          or (lower(m."user") = lower(p_other) and m.receiver = me)
       order by m.created_at desc limit 100
    ) t order by t.created_at asc;
end;
$$;

-- People the caller has DM'd or been DM'd by.
create or replace function public.hbu_dm_partners(p_username text, p_password text)
returns table (partner text)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  select username into me from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if me is null then raise exception 'Wrong username or password'; end if;
  return query
    select distinct case when m."user" = me then m.receiver else m."user" end
      from messages m
     where m.receiver <> 'everyone' and (m."user" = me or m.receiver = me);
end;
$$;

grant execute on function
  public.hbu_signup(text, text, text),
  public.hbu_login(text, text),
  public.hbu_send(text, text, text, text),
  public.hbu_get_dms(text, text, text),
  public.hbu_dm_partners(text, text)
to anon, authenticated;

-- Make the API pick up the new functions immediately.
notify pgrst, 'reload schema';

-- ========== optional-student-id.sql ==========
-- Run once in the Supabase SQL editor to make Student ID optional for signup.
-- Existing account data is left unchanged.

create or replace function public.hbu_signup(
  p_username text,
  p_password text,
  p_student_id text default null
)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if p_username !~ '^[A-Za-z0-9_]{3,20}$' then
    raise exception 'Username must be 3-20 letters, numbers or underscores';
  end if;
  if length(coalesce(p_password, '')) < 6 then
    raise exception 'Password must be at least 6 characters';
  end if;
  if length(coalesce(trim(p_student_id), '')) > 30 then
    raise exception 'Student ID must be 30 characters or fewer';
  end if;
  if lower(p_username) = 'everyone' then
    raise exception 'That username is reserved';
  end if;
  if exists (select 1 from public.accounts where lower(username) = lower(p_username)) then
    raise exception 'That username is taken';
  end if;
  insert into public.accounts (username, password, student_id)
  values (p_username, crypt(p_password, gen_salt('bf')), nullif(trim(p_student_id), ''));
end;
$$;

notify pgrst, 'reload schema';

-- ========== moderators.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Lets the admin (Rocky) appoint moderators who can delete main-chat messages
-- and ban users.

alter table public.accounts add column if not exists is_mod boolean not null default false;

-- The browser never reads accounts directly (all access is revoked), so is_mod
-- can only be changed through the send-message function by the admin.
notify pgrst, 'reload schema';

-- Handy admin commands:
--   List mods:   select username from accounts where is_mod;
--   Add a mod:   update accounts set is_mod = true  where lower(username) = 'someone';
--   Remove a mod: update accounts set is_mod = false where lower(username) = 'someone';

-- ========== mods-list.sql ==========
-- Run once in the Supabase SQL editor. No Edge Function change is needed.
-- Lets the chat show a check mark next to moderators' names.

create or replace function public.hbu_mod_names()
returns table (username text)
language sql security definer set search_path = public as $$
  select a.username from accounts a where a.is_mod = true;
$$;

grant execute on function public.hbu_mod_names() to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== roles.sql ==========
-- Roles and mutes. Run once in the Supabase SQL editor, then redeploy send-message.
-- accounts.role is NULL (no role), 'mod' or 'vip'. The admin (rocky) is set on the server.
--   mod: /ban /warn /mute /unmute, delete messages, manage filters
--   vip: /warn and /sugban only

alter table public.accounts add column if not exists role text;
alter table public.accounts add column if not exists muted_until timestamptz;
alter table public.accounts drop constraint if exists accounts_role_check;
-- Combined migration: role-editor.sql removes this legacy constraint; do not re-add it.

-- Carry existing moderators over from the old is_mod column (kept, but no longer used).
do $$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'accounts' and column_name = 'is_mod') then
    execute 'update public.accounts set role = ''mod'' where is_mod = true and role is null';
  end if;
end $$;

create or replace function public.hbu_roles()
returns table (username text, role text)
language sql security definer set search_path = public as $$
  select a.username, a.role from accounts a where a.role is not null;
$$;

-- Older site versions still call this one.
create or replace function public.hbu_mod_names()
returns table (username text)
language sql security definer set search_path = public as $$
  select a.username from accounts a where a.role = 'mod';
$$;

grant execute on function public.hbu_roles(), public.hbu_mod_names() to anon, authenticated;

notify pgrst, 'reload schema';

-- Handy admin commands:
--   Give a role:  update accounts set role = 'vip' where lower(username) = 'someone';
--   Remove it:    update accounts set role = null  where lower(username) = 'someone';

-- ========== role-editor.sql ==========
-- Custom roles, editable from the Owner app. Run once in the Supabase SQL editor,
-- then redeploy send-message (Verify JWT off). Safe to run again.

create table if not exists public.custom_roles (
  name text primary key,
  label text not null,
  badge text not null default '★',
  staff boolean not null default false,   -- staff roles get the admin panel, protection from non-admins, and can talk while the chat is locked
  commands text[] not null default '{}'
);
alter table public.custom_roles enable row level security;
revoke all on public.custom_roles from anon, authenticated;

-- Any role name is allowed now (the old check only allowed mod and vip).
alter table public.accounts drop constraint if exists accounts_role_check;

insert into public.custom_roles (name, label, badge, staff, commands) values
  ('mod', 'Moderator', '✔', true, array[
    'warn','ban','unban','mute','unmute','kick','clear','purge','announce','lock','unlock','slowmode',
    'botban','botunban','banlist','mutelist','whois','warns','addword','delword','words',
    'staff','me','shrug','tableflip','unflip','roll','flip','8ball','hug','highfive']),
  ('vip', 'VIP', '★', false, array[
    'warn','sugban','staff','me','shrug','tableflip','unflip','roll','flip','8ball','hug','highfive']),
  ('dev', 'Dev', '</>', false, array[]::text[])
on conflict (name) do nothing;

-- The site reads role names and badges from here (no commands are exposed).
create or replace function public.hbu_role_defs()
returns table (name text, label text, badge text)
language sql security definer set search_path = public as $$
  select r.name, r.label, r.badge from custom_roles r;
$$;
grant execute on function public.hbu_role_defs() to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== admin-role.sql ==========
-- Adds a staff role labelled "Admin" with the ♔ badge (same commands as Moderator; edit them in the Owner app).
-- Its internal name is "administrator" because "admin" is the built-in Owner (Rocky).
-- Run once in the Supabase SQL editor. Safe to run again. No Edge Function change needed.
insert into public.custom_roles (name, label, badge, staff, commands) values
  ('administrator', 'Admin', '♔', true, array[
    'warn','ban','unban','mute','unmute','kick','clear','purge','announce','lock','unlock','slowmode',
    'botban','botunban','banlist','mutelist','whois','warns','addword','delword','words',
    'staff','me','shrug','tableflip','unflip','roll','flip','8ball','hug','highfive'])
on conflict (name) do nothing;
notify pgrst, 'reload schema';

-- ========== dev-role.sql ==========
-- Add the Dev role to an existing role-editor setup without changing an existing role.
-- Run supabase/role-editor.sql first if custom roles are not set up.
insert into public.custom_roles (name, label, badge, staff, commands)
values ('dev', 'Dev', '</>', false, array[]::text[])
on conflict (name) do nothing;

-- ========== coins.sql ==========
-- HBU coins, daily wheel and name plates. Run once in the Supabase SQL editor.
-- No Edge Function change is needed; everything goes through these functions.

alter table public.accounts add column if not exists coins integer not null default 0 check (coins >= 0);
alter table public.accounts add column if not exists last_spin date;
alter table public.accounts add column if not exists owned_plates text[] not null default '{}';
alter table public.accounts add column if not exists active_plate text;

create table if not exists public.plates (
  id text primary key,
  name text not null,
  price integer not null check (price >= 0),
  name_color text not null,
  bg text not null,
  sort integer not null default 0
);
alter table public.plates enable row level security;
drop policy if exists "plates are public" on public.plates;
create policy "plates are public" on public.plates for select using (true);
grant select on public.plates to anon, authenticated;

insert into public.plates (id, name, price, name_color, bg, sort) values
  ('neon-pink', 'Neon Pink',    100, '#ff7ad9', 'rgba(255,95,210,.22)', 1),
  ('ocean',     'Ocean',        150, '#6fe3ff', 'rgba(61,217,255,.2)', 2),
  ('toxic',     'Toxic',        200, '#8dff7a', 'rgba(110,255,90,.18)', 3),
  ('ember',     'Ember',        300, '#ffb347', 'linear-gradient(105deg, rgba(255,120,40,.35), rgba(255,60,60,.25))', 4),
  ('gold',      'Gold',         500, '#ffe066', 'linear-gradient(105deg, rgba(255,214,70,.38), rgba(190,130,20,.25))', 5),
  ('galaxy',    'Galaxy',       750, '#d9b8ff', 'linear-gradient(105deg, rgba(88,40,200,.55), rgba(220,60,200,.3))', 6),
  ('rainbow',   'Rainbow',     1000, '#ffffff', 'linear-gradient(105deg, rgba(255,60,60,.35), rgba(255,200,40,.3), rgba(60,255,120,.3), rgba(60,160,255,.35), rgba(190,90,255,.35))', 7),
  ('arctic',    'Arctic Ice',   175, '#bff5ff', 'linear-gradient(105deg, rgba(32,115,180,.55), rgba(135,230,255,.3))', 8),
  ('sunset',    'Sunset',       250, '#ffd0a3', 'linear-gradient(105deg, rgba(245,90,70,.5), rgba(234,124,39,.32))', 9),
  ('forest',    'Enchanted Forest', 350, '#b4ffbd', 'linear-gradient(105deg, rgba(15,100,65,.6), rgba(55,160,92,.32))', 10),
  ('lavender',  'Lavender Dream', 400, '#f0d7ff', 'linear-gradient(105deg, rgba(127,72,194,.58), rgba(220,133,235,.3))', 11),
  ('storm',     'Thunderstorm', 450, '#d7eaff', 'linear-gradient(105deg, rgba(38,51,96,.7), rgba(88,112,150,.4))', 12),
  ('cherry',    'Cherry Blossom', 550, '#ffd7ec', 'linear-gradient(105deg, rgba(198,53,112,.55), rgba(255,161,205,.3))', 13),
  ('aurora',    'Aurora',       650, '#c6ffe9', 'linear-gradient(105deg, rgba(29,147,148,.55), rgba(105,71,196,.48), rgba(50,185,122,.35))', 14),
  ('inferno',   'Inferno',      800, '#ffe1a3', 'linear-gradient(105deg, rgba(155,35,29,.7), rgba(255,125,23,.4))', 15),
  ('cosmic',    'Cosmic Nebula', 900, '#e8d0ff', 'linear-gradient(105deg, rgba(40,25,105,.72), rgba(163,49,164,.48), rgba(45,99,184,.45))', 16),
  ('diamond',   'Diamond',     1200, '#e9fcff', 'linear-gradient(105deg, rgba(31,127,164,.65), rgba(169,236,255,.38), rgba(87,130,208,.48))', 17)
on conflict (id) do update
  set name = excluded.name, price = excluded.price, name_color = excluded.name_color, bg = excluded.bg, sort = excluded.sort;

create or replace function public.hbu_wallet(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; a accounts%rowtype; today date := (now() at time zone 'utc')::date;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from accounts where username = who;
  return jsonb_build_object(
    'coins', a.coins,
    'owned', to_jsonb(a.owned_plates),
    'active', a.active_plate,
    'can_spin', a.last_spin is null or a.last_spin < today,
    'next_spin', ((today + 1)::timestamp at time zone 'utc')
  );
end;
$$;

-- One spin per UTC day. The prize is chosen here, never by the browser.
create or replace function public.hbu_spin(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; today date := (now() at time zone 'utc')::date; roll int := floor(random() * 100)::int; prize int; total int;
begin
  who := public.hbu_login(p_username, p_password);
  prize := case when roll < 35 then 10 when roll < 65 then 25 when roll < 83 then 50
                when roll < 93 then 75 when roll < 98 then 100 else 250 end;
  update accounts set coins = coins + prize, last_spin = today
   where username = who and (last_spin is null or last_spin < today)
   returning coins into total;
  if total is null then raise exception 'You already spun today. Come back tomorrow!'; end if;
  return jsonb_build_object('prize', prize, 'coins', total);
end;
$$;

create or replace function public.hbu_buy_plate(p_username text, p_password text, p_plate text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; cost int; total int;
begin
  who := public.hbu_login(p_username, p_password);
  select price into cost from plates where id = p_plate;
  if cost is null then raise exception 'Unknown name plate'; end if;
  update accounts set coins = coins - cost, owned_plates = array_append(owned_plates, p_plate)
   where username = who and coins >= cost and not (p_plate = any(owned_plates))
   returning coins into total;
  if total is null then raise exception 'Not enough coins, or you already own it'; end if;
  return jsonb_build_object('coins', total);
end;
$$;

-- p_plate = '' takes the plate off.
create or replace function public.hbu_equip_plate(p_username text, p_password text, p_plate text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if coalesce(p_plate, '') = '' then
    update accounts set active_plate = null where username = who;
  else
    update accounts set active_plate = p_plate where username = who and p_plate = any(owned_plates);
    if not found then raise exception 'You do not own that name plate'; end if;
  end if;
end;
$$;

-- Public: which plate each player wears (used to colour the chat).
create or replace function public.hbu_plates()
returns table (username text, plate text) language sql security definer set search_path = public as $$
  select username, active_plate from accounts where active_plate is not null;
$$;

grant execute on function
  public.hbu_wallet(text, text),
  public.hbu_spin(text, text),
  public.hbu_buy_plate(text, text, text),
  public.hbu_equip_plate(text, text, text),
  public.hbu_plates()
to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== streaks-ips.sql ==========
-- Daily streaks and the owner's account/IP list. Run once in the Supabase SQL editor,
-- then redeploy send-message (Verify JWT off). Safe to run again.

-- Streaks: spin on consecutive UTC days. Day 2 gives +5 bonus coins, day 3 +10, ... up to +50.
alter table public.accounts add column if not exists streak integer not null default 0;
alter table public.accounts add column if not exists best_streak integer not null default 0;

-- IPs: send-message records the last IP each account used (only the owner can read them).
alter table public.accounts add column if not exists last_ip text;
alter table public.accounts add column if not exists last_seen timestamptz;

create or replace function public.hbu_wallet(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; a accounts%rowtype; today date := (now() at time zone 'utc')::date;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from accounts where username = who;
  return jsonb_build_object(
    'coins', a.coins,
    'owned', to_jsonb(a.owned_plates),
    'active', a.active_plate,
    'can_spin', a.last_spin is null or a.last_spin < today,
    'next_spin', ((today + 1)::timestamp at time zone 'utc'),
    -- A streak is only alive if you spun today or yesterday.
    'streak', case when a.last_spin is not null and a.last_spin >= today - 1 then a.streak else 0 end,
    'best_streak', a.best_streak
  );
end;
$$;

create or replace function public.hbu_spin(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text; today date := (now() at time zone 'utc')::date; roll int := floor(random() * 100)::int;
  prize int; bonus int; total int; prev date; new_streak int;
begin
  who := public.hbu_login(p_username, p_password);
  prize := case when roll < 35 then 10 when roll < 65 then 25 when roll < 83 then 50
                when roll < 93 then 75 when roll < 98 then 100 else 250 end;
  select last_spin, streak into prev, new_streak from accounts where username = who for update;
  new_streak := case when prev = today - 1 then new_streak + 1 else 1 end;
  bonus := least(new_streak - 1, 10) * 5;
  update accounts
     set coins = coins + prize + bonus, last_spin = today,
         streak = new_streak, best_streak = greatest(best_streak, new_streak)
   where username = who and (last_spin is null or last_spin < today)
   returning coins into total;
  if total is null then raise exception 'You already spun today. Come back tomorrow!'; end if;
  return jsonb_build_object('prize', prize, 'bonus', bonus, 'streak', new_streak, 'coins', total);
end;
$$;

notify pgrst, 'reload schema';

-- ========== gambling.sql ==========
-- Casino app: coin flip, dice and slots using coins. Run once in the Supabase SQL editor. No Edge Function change needed.
-- All rolls happen here on the server so players can't cheat from the browser. Safe to run again.

create or replace function public.hbu_gamble(p_username text, p_password text, p_game text, p_bet integer, p_pick text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text; have int; payout int := 0; total int; roll int; res jsonb;
  sym text[] := array['🍒','🍋','🔔','⭐','💎','7️⃣']; r1 int; r2 int; r3 int;
begin
  who := public.hbu_login(p_username, p_password);
  if p_bet is null or p_bet < 1 or p_bet > 1000 then raise exception 'Bet between 1 and 1000 coins.'; end if;
  select coins into have from accounts where username = who for update;
  if have < p_bet then raise exception 'Not enough coins.'; end if;

  if p_game = 'flip' then
    if p_pick not in ('heads','tails') then raise exception 'Pick heads or tails.'; end if;
    roll := floor(random() * 100)::int;
    -- 48% win, pays 2x
    if roll < 48 then payout := p_bet * 2; res := jsonb_build_object('side', p_pick);
    else res := jsonb_build_object('side', case when p_pick = 'heads' then 'tails' else 'heads' end); end if;
  elsif p_game = 'dice' then
    if p_pick not in ('high','low') then raise exception 'Pick high or low.'; end if;
    roll := floor(random() * 100)::int + 1;
    -- low = 1-48, high = 53-100 (49 to 52 always loses), pays 2x
    if (p_pick = 'low' and roll <= 48) or (p_pick = 'high' and roll >= 53) then payout := p_bet * 2; end if;
    res := jsonb_build_object('roll', roll);
  elsif p_game = 'slots' then
    r1 := floor(random() * 6)::int + 1; r2 := floor(random() * 6)::int + 1; r3 := floor(random() * 6)::int + 1;
    if r1 = r2 and r2 = r3 then payout := p_bet * (case when r1 = 6 then 20 else 8 end);
    elsif r1 = r2 or r2 = r3 or r1 = r3 then payout := (p_bet * 3) / 2; end if;
    res := jsonb_build_object('reels', jsonb_build_array(sym[r1], sym[r2], sym[r3]));
  else
    raise exception 'Unknown game.';
  end if;

  update accounts set coins = coins - p_bet + payout where username = who returning coins into total;
  -- Counts toward quests (needs supabase/quests.sql; ignored if it hasn't been run).
  begin
    perform public.hbu_quest_bump(who, 'casino', 1);
    if payout > p_bet then perform public.hbu_quest_bump(who, 'casino_win', 1); end if;
  exception when others then null;
  end;
  return res || jsonb_build_object('payout', payout, 'bet', p_bet, 'coins', total, 'won', payout > p_bet);
end;
$$;

grant execute on function public.hbu_gamble(text, text, text, integer, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== polls.sql ==========
-- Chat polls (/poll and /endpoll). Run once in the Supabase SQL editor, then redeploy send-message.
-- Safe to run again.

create table if not exists public.polls (
  id bigint generated always as identity primary key,
  question text not null,
  options text[] not null,
  created_by text not null,
  created_at timestamptz not null default now(),
  closed boolean not null default false
);
create table if not exists public.poll_votes (
  poll_id bigint not null references public.polls(id) on delete cascade,
  username text not null,
  option_index integer not null,
  primary key (poll_id, username)
);
alter table public.polls enable row level security;
alter table public.poll_votes enable row level security;
revoke all on public.polls, public.poll_votes from anon, authenticated;

-- A poll stays open for 10 minutes unless a moderator ends it. Returns null when none is open.
create or replace function public.hbu_poll_get(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; p polls%rowtype; counts jsonb; mine int;
begin
  who := public.hbu_login(p_username, p_password);
  select * into p from polls
   where not closed and created_at > now() - interval '10 minutes'
   order by id desc limit 1;
  if not found then return null; end if;
  select coalesce(jsonb_agg(coalesce(c.n, 0) order by g.i), '[]'::jsonb) into counts
    from generate_series(0, array_length(p.options, 1) - 1) g(i)
    left join (select option_index, count(*) n from poll_votes where poll_id = p.id group by option_index) c
      on c.option_index = g.i;
  select option_index into mine from poll_votes where poll_id = p.id and username = who;
  return jsonb_build_object(
    'id', p.id, 'question', p.question, 'options', to_jsonb(p.options), 'by', p.created_by,
    'ends_at', p.created_at + interval '10 minutes', 'votes', counts, 'mine', mine);
end;
$$;

create or replace function public.hbu_poll_vote(p_username text, p_password text, p_poll bigint, p_option integer)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; p polls%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  select * into p from polls where id = p_poll and not closed and created_at > now() - interval '10 minutes';
  if not found then raise exception 'This poll has ended.'; end if;
  if p_option < 0 or p_option >= array_length(p.options, 1) then raise exception 'Invalid choice.'; end if;
  insert into poll_votes (poll_id, username, option_index) values (p_poll, who, p_option)
  on conflict (poll_id, username) do update set option_index = excluded.option_index;
end;
$$;

grant execute on function public.hbu_poll_get(text, text), public.hbu_poll_vote(text, text, bigint, integer) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== quests.sql ==========
-- Daily and weekly quests that pay coins. Run once in the Supabase SQL editor, THEN run supabase/gambling.sql again
-- (it now counts casino rounds). No Edge Function change needed. Safe to run again.

create table if not exists public.quests (
  id text primary key,
  title text not null,
  event text not null,           -- message | spin | casino | casino_win | poll | arcade | streak
  goal integer not null check (goal > 0),
  reward integer not null check (reward > 0),
  period text not null check (period in ('daily', 'weekly')),
  sort integer not null default 0,
  active boolean not null default true
);
create table if not exists public.quest_progress (
  username text not null,
  quest_id text not null references public.quests(id) on delete cascade,
  period_start date not null,
  progress integer not null default 0,
  claimed boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (username, quest_id, period_start)
);
alter table public.quests enable row level security;
alter table public.quest_progress enable row level security;
revoke all on public.quests, public.quest_progress from anon, authenticated;

insert into public.quests (id, title, event, goal, reward, period, sort) values
  ('d_msg',    'Send 5 messages in the main chat',  'message',    5,  20, 'daily',  1),
  ('d_spin',   'Spin the daily wheel',               'spin',       1,  15, 'daily',  2),
  ('d_casino', 'Play 3 casino rounds',               'casino',     3,  25, 'daily',  3),
  ('d_poll',   'Vote in a poll',                     'poll',       1,  20, 'daily',  4),
  ('d_arcade', 'Play an arcade game',                'arcade',     1,  15, 'daily',  5),
  ('w_msg',    'Send 50 messages in the main chat', 'message',    50, 150, 'weekly', 1),
  ('w_streak', 'Reach a 5-day spin streak',          'streak',     5, 250, 'weekly', 2),
  ('w_arcade', 'Play 10 arcade games',               'arcade',     10, 200, 'weekly', 3),
  ('w_win',    'Win 5 casino rounds',                'casino_win', 5, 300, 'weekly', 4)
on conflict (id) do nothing;

create or replace function public.hbu_quest_period(p_period text)
returns date language sql immutable as $$
  select case when p_period = 'weekly' then date_trunc('week', (now() at time zone 'utc'))::date
              else (now() at time zone 'utc')::date end;
$$;

-- Server-only: counts progress for every active quest listening to p_event.
create or replace function public.hbu_quest_bump(p_username text, p_event text, p_amount integer default 1)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare q quests%rowtype;
begin
  for q in select * from quests where event = p_event and active loop
    insert into quest_progress (username, quest_id, period_start, progress)
    values (p_username, q.id, public.hbu_quest_period(q.period), least(q.goal, p_amount))
    on conflict (username, quest_id, period_start)
    do update set progress = least(q.goal, quest_progress.progress + p_amount), updated_at = now();
  end loop;
end;
$$;
revoke all on function public.hbu_quest_bump(text, text, integer) from public, anon, authenticated;

-- Triggers so no Edge Function change is needed. They never block the real action.
create or replace function public.hbu_quest_trg_message() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.receiver = 'everyone' and new."user" <> 'mod-bot' then perform public.hbu_quest_bump(new."user", 'message', 1); end if;
  return new;
exception when others then return new;
end;
$$;
drop trigger if exists hbu_quest_message on public.messages;
create trigger hbu_quest_message after insert on public.messages for each row execute function public.hbu_quest_trg_message();

create or replace function public.hbu_quest_trg_spin() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.last_spin is distinct from old.last_spin then perform public.hbu_quest_bump(new.username, 'spin', 1); end if;
  return new;
exception when others then return new;
end;
$$;
drop trigger if exists hbu_quest_spin on public.accounts;
create trigger hbu_quest_spin after update of last_spin on public.accounts for each row execute function public.hbu_quest_trg_spin();

create or replace function public.hbu_quest_trg_poll() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.hbu_quest_bump(new.username, 'poll', 1);
  return new;
exception when others then return new;
end;
$$;
drop trigger if exists hbu_quest_poll on public.poll_votes;
create trigger hbu_quest_poll after insert on public.poll_votes for each row execute function public.hbu_quest_trg_poll();

-- Arcade plays are reported by the browser, so they count at most once per minute per account.
create or replace function public.hbu_quest_play(p_username text, p_password text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; last_at timestamptz;
begin
  who := public.hbu_login(p_username, p_password);
  select max(updated_at) into last_at from quest_progress qp join quests q on q.id = qp.quest_id
   where qp.username = who and q.event = 'arcade';
  if last_at is null or last_at < now() - interval '60 seconds' then
    perform public.hbu_quest_bump(who, 'arcade', 1);
  end if;
end;
$$;

create or replace function public.hbu_quests_get(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; a accounts%rowtype; today date := (now() at time zone 'utc')::date; live int;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from accounts where username = who;
  live := case when a.last_spin is not null and a.last_spin >= today - 1 then a.streak else 0 end;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', q.id, 'title', q.title, 'period', q.period, 'goal', q.goal, 'reward', q.reward,
      'progress', case when q.event = 'streak' then least(q.goal, live) else least(q.goal, coalesce(p.progress, 0)) end,
      'claimed', coalesce(p.claimed, false),
      'ends_at', case when q.period = 'weekly' then ((public.hbu_quest_period('weekly') + 7)::timestamp at time zone 'utc')
                      else ((today + 1)::timestamp at time zone 'utc') end
    ) order by q.period desc, q.sort)
    from quests q
    left join quest_progress p on p.quest_id = q.id and p.username = who and p.period_start = public.hbu_quest_period(q.period)
    where q.active), '[]'::jsonb);
end;
$$;

create or replace function public.hbu_quest_claim(p_username text, p_password text, p_quest text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; q quests%rowtype; a accounts%rowtype; today date := (now() at time zone 'utc')::date; prog int; total int; ps date;
begin
  who := public.hbu_login(p_username, p_password);
  select * into q from quests where id = p_quest and active;
  if q.id is null then raise exception 'That quest does not exist.'; end if;
  ps := public.hbu_quest_period(q.period);
  insert into quest_progress (username, quest_id, period_start, progress) values (who, q.id, ps, 0)
  on conflict do nothing;
  select progress into prog from quest_progress where username = who and quest_id = q.id and period_start = ps for update;
  if q.event = 'streak' then
    select * into a from accounts where username = who;
    prog := case when a.last_spin is not null and a.last_spin >= today - 1 then a.streak else 0 end;
  end if;
  if prog < q.goal then raise exception 'Quest not finished yet.'; end if;
  update quest_progress set claimed = true where username = who and quest_id = q.id and period_start = ps and not claimed;
  if not found then raise exception 'Already claimed.'; end if;
  update accounts set coins = coins + q.reward where username = who returning coins into total;
  return jsonb_build_object('reward', q.reward, 'coins', total);
end;
$$;

grant execute on function public.hbu_quest_play(text, text), public.hbu_quests_get(text, text), public.hbu_quest_claim(text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== gambling-streak-boost.sql ==========
-- Improved HBU Casino odds and daily streak rewards.
-- Run after supabase/coins.sql, supabase/streaks-ips.sql, and supabase/gambling.sql.

create or replace function public.hbu_wallet(p_username text, p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  who text;
  a accounts%rowtype;
  today date := (now() at time zone 'utc')::date;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from public.accounts where username = who;
  return jsonb_build_object(
    'coins', a.coins,
    'owned', to_jsonb(a.owned_plates),
    'active', a.active_plate,
    'can_spin', a.last_spin is null or a.last_spin < today,
    'next_spin', ((today + 1)::timestamp at time zone 'utc'),
    'streak', case when a.last_spin is not null and a.last_spin >= today - 1 then a.streak else 0 end,
    'best_streak', a.best_streak
  );
end;
$$;

create or replace function public.hbu_spin(p_username text, p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  who text;
  today date := (now() at time zone 'utc')::date;
  roll int := floor(random() * 100)::int;
  prize int;
  bonus int;
  total int;
  prev date;
  current_streak int;
  new_streak int;
  current_owned text[];
  reward_plate text;
  reward_name text;
  streak_reward text := null;
begin
  who := public.hbu_login(p_username, p_password);

  -- Better daily prize distribution: higher prizes are more common than before.
  prize := case
    when roll < 25 then 10
    when roll < 50 then 25
    when roll < 75 then 50
    when roll < 90 then 75
    when roll < 98 then 100
    else 250
  end;

  select last_spin, streak, owned_plates
    into prev, current_streak, current_owned
    from public.accounts
    where username = who
    for update;

  new_streak := case when prev = today - 1 then coalesce(current_streak, 0) + 1 else 1 end;

  -- Every consecutive day now grants extra coins, increasing through day 10.
  bonus := least(new_streak, 10) * 10;

  -- Every third day adds another milestone bonus.
  if new_streak % 3 = 0 then
    bonus := bonus + 50;
    streak_reward := '3-day streak milestone';
  end if;

  -- Every seventh day grants a random unowned name plate.
  if new_streak % 7 = 0 then
    select id, name
      into reward_plate, reward_name
      from public.plates
      where not (id = any(coalesce(current_owned, '{}'::text[])))
      order by random()
      limit 1;

    if reward_plate is not null then
      streak_reward := concat_ws(' · ', nullif(streak_reward, ''), 'Free name plate: ' || reward_name);
    else
      bonus := bonus + 250;
      streak_reward := concat_ws(' · ', nullif(streak_reward, ''), 'All name plates unlocked');
    end if;
  end if;

  update public.accounts
     set coins = coins + prize + bonus,
         last_spin = today,
         streak = new_streak,
         best_streak = greatest(best_streak, new_streak),
         owned_plates = case
           when reward_plate is not null then array_append(coalesce(owned_plates, '{}'::text[]), reward_plate)
           else owned_plates
         end
   where username = who
     and (last_spin is null or last_spin < today)
   returning coins into total;

  if total is null then
    raise exception 'You already spun today. Come back tomorrow!';
  end if;

  return jsonb_build_object(
    'prize', prize,
    'bonus', bonus,
    'streak', new_streak,
    'streak_reward', streak_reward,
    'free_plate', reward_plate,
    'coins', total
  );
end;
$$;

create or replace function public.hbu_gamble(
  p_username text,
  p_password text,
  p_game text,
  p_bet integer,
  p_pick text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  who text;
  have int;
  payout int := 0;
  total int;
  roll int;
  res jsonb;
  sym text[] := array['🍒','🍋','🔔','⭐','7️⃣'];
  r1 int;
  r2 int;
  r3 int;
begin
  who := public.hbu_login(p_username, p_password);
  if p_bet is null or p_bet < 1 or p_bet > 1000 then
    raise exception 'Bet between 1 and 1000 coins.';
  end if;

  select coins into have from public.accounts where username = who for update;
  if have < p_bet then raise exception 'Not enough coins.'; end if;

  if p_game = 'flip' then
    if coalesce(p_pick, '') not in ('heads', 'tails') then
      raise exception 'Pick heads or tails.';
    end if;
    roll := floor(random() * 100)::int;
    -- 52% chance to win, still pays 2x.
    if roll < 52 then
      payout := p_bet * 2;
      res := jsonb_build_object('side', p_pick);
    else
      res := jsonb_build_object('side', case when p_pick = 'heads' then 'tails' else 'heads' end);
    end if;
  elsif p_game = 'dice' then
    if coalesce(p_pick, '') not in ('high', 'low') then
      raise exception 'Pick high or low.';
    end if;
    roll := floor(random() * 100)::int + 1;
    -- Each choice wins on 52 of 100 outcomes; four middle values favor either pick.
    if (p_pick = 'low' and roll <= 52) or (p_pick = 'high' and roll >= 49) then
      payout := p_bet * 2;
    end if;
    res := jsonb_build_object('roll', roll);
  elsif p_game = 'slots' then
    -- Five symbols instead of six raises the chance of a matching payout to 48%.
    r1 := floor(random() * 5)::int + 1;
    r2 := floor(random() * 5)::int + 1;
    r3 := floor(random() * 5)::int + 1;
    if r1 = r2 and r2 = r3 then
      payout := p_bet * (case when r1 = 5 then 20 else 8 end);
    elsif r1 = r2 or r2 = r3 or r1 = r3 then
      payout := greatest(p_bet + 1, (p_bet * 5) / 4);
    end if;
    res := jsonb_build_object('reels', jsonb_build_array(sym[r1], sym[r2], sym[r3]));
  else
    raise exception 'Unknown game.';
  end if;

  update public.accounts
     set coins = coins - p_bet + payout
   where username = who
   returning coins into total;

  -- Counts toward quests when the optional quests migration is installed.
  begin
    perform public.hbu_quest_bump(who, 'casino', 1);
    if payout > p_bet then perform public.hbu_quest_bump(who, 'casino_win', 1); end if;
  exception when others then
    null;
  end;

  return res || jsonb_build_object(
    'payout', payout,
    'bet', p_bet,
    'coins', total,
    'won', payout > p_bet
  );
end;
$$;

revoke all on function public.hbu_wallet(text, text) from public;
revoke all on function public.hbu_spin(text, text) from public;
revoke all on function public.hbu_gamble(text, text, text, integer, text) from public;

grant execute on function public.hbu_wallet(text, text) to anon, authenticated;
grant execute on function public.hbu_spin(text, text) to anon, authenticated;
grant execute on function public.hbu_gamble(text, text, text, integer, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== new-nameplates.sql ==========
-- Run after coins.sql to add these plates to an existing setup. Safe to run again.
insert into public.plates (id, name, price, name_color, bg, sort) values
  ('arctic',    'Arctic Ice',   175, '#bff5ff', 'linear-gradient(105deg, rgba(32,115,180,.55), rgba(135,230,255,.3))', 8),
  ('sunset',    'Sunset',       250, '#ffd0a3', 'linear-gradient(105deg, rgba(245,90,70,.5), rgba(234,124,39,.32))', 9),
  ('forest',    'Enchanted Forest', 350, '#b4ffbd', 'linear-gradient(105deg, rgba(15,100,65,.6), rgba(55,160,92,.32))', 10),
  ('lavender',  'Lavender Dream', 400, '#f0d7ff', 'linear-gradient(105deg, rgba(127,72,194,.58), rgba(220,133,235,.3))', 11),
  ('storm',     'Thunderstorm', 450, '#d7eaff', 'linear-gradient(105deg, rgba(38,51,96,.7), rgba(88,112,150,.4))', 12),
  ('cherry',    'Cherry Blossom', 550, '#ffd7ec', 'linear-gradient(105deg, rgba(198,53,112,.55), rgba(255,161,205,.3))', 13),
  ('aurora',    'Aurora',       650, '#c6ffe9', 'linear-gradient(105deg, rgba(29,147,148,.55), rgba(105,71,196,.48), rgba(50,185,122,.35))', 14),
  ('inferno',   'Inferno',      800, '#ffe1a3', 'linear-gradient(105deg, rgba(155,35,29,.7), rgba(255,125,23,.4))', 15),
  ('cosmic',    'Cosmic Nebula', 900, '#e8d0ff', 'linear-gradient(105deg, rgba(40,25,105,.72), rgba(163,49,164,.48), rgba(45,99,184,.45))', 16),
  ('diamond',   'Diamond',     1200, '#e9fcff', 'linear-gradient(105deg, rgba(31,127,164,.65), rgba(169,236,255,.38), rgba(87,130,208,.48))', 17)
on conflict (id) do nothing;

-- ========== social.sql ==========
-- HBU Social: text and image posts, likes and followers.
-- Run once in the Supabase SQL editor. Safe to run again. No Edge Function change.
create table if not exists public.social_posts (
  id bigint generated always as identity primary key,
  author text not null,
  body text not null default '',
  image text,
  created_at timestamptz not null default now(),
  deleted_at timestamptz
);
create index if not exists social_posts_author_idx on public.social_posts (lower(author), id desc);

create or replace function public.hbu_format_social_post(p_text text)
returns text language plpgsql immutable set search_path = pg_catalog as $$
declare
  pattern constant text := '(https?://[^[:space:]]+|[[:alnum:]]+([''’][[:alnum:]]+)*)';
  tokens text[];
  token text;
  first_letter text;
  letter_at integer;
  pos integer := 1;
  at_pos integer;
  word_count integer;
  word_index integer := 0;
  result text := '';
begin
  if p_text is null then return null; end if;
  select count(*) into word_count
    from regexp_matches(p_text, pattern, 'gi') as m
   where m[1] !~* '^https?://' and m[1] ~ '[[:alpha:]]';
  for tokens in select regexp_matches(p_text, pattern, 'gi') loop
    token := tokens[1];
    at_pos := pos + strpos(substring(p_text from pos), token) - 1;
    result := result || substring(p_text from pos for at_pos - pos);
    pos := at_pos + char_length(token);
    if token !~* '^https?://' and token ~ '[[:alpha:]]' then
      word_index := word_index + 1;
      first_letter := substring(token from '[[:alpha:]]');
      letter_at := strpos(token, first_letter);
      token := substring(token from 1 for letter_at - 1)
        || case when word_index = 1 or word_index = word_count or char_length(token) > 3
                then upper(first_letter) else lower(first_letter) end
        || substring(token from letter_at + 1);
    end if;
    result := result || token;
  end loop;
  return result || substring(p_text from pos);
end;
$$;

create or replace function public.hbu_format_social_post_trigger()
returns trigger language plpgsql set search_path = pg_catalog, public as $$
begin
  new.body := public.hbu_format_social_post(new.body);
  return new;
end;
$$;
drop trigger if exists hbu_format_social_post on public.social_posts;
create trigger hbu_format_social_post before insert or update of body on public.social_posts
for each row execute function public.hbu_format_social_post_trigger();
update public.social_posts set body = public.hbu_format_social_post(body)
where body is distinct from public.hbu_format_social_post(body);

create table if not exists public.social_likes (
  post_id bigint not null references public.social_posts(id) on delete cascade,
  username text not null,
  primary key (post_id, username)
);
create table if not exists public.social_comments (
  id bigint generated always as identity primary key,
  post_id bigint not null references public.social_posts(id) on delete cascade,
  author text not null,
  body text not null check (char_length(body) between 1 and 300),
  created_at timestamptz not null default now(),
  deleted_at timestamptz
);
create index if not exists social_comments_post_idx on public.social_comments(post_id, id);

create table if not exists public.social_follows (
  follower text not null,
  followee text not null,
  created_at timestamptz not null default now(),
  primary key (follower, followee),
  check (lower(follower) <> lower(followee))
);
alter table public.social_posts enable row level security;
alter table public.social_likes enable row level security;
alter table public.social_comments enable row level security;
alter table public.social_follows enable row level security;

create or replace function public.hbu_social_staff(who text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare r text; s boolean := false;
begin
  if lower(who) = 'rocky' then return true; end if;
  select role into r from accounts where username = who;
  begin
    select coalesce(bool_or(c.staff), false) into s from custom_roles c where c.name = r;
  exception when undefined_table then s := false;
  end;
  return s;
end;
$$;
revoke all on function public.hbu_social_staff(text) from public, anon, authenticated;

-- Feed. p_mode: 'all', 'following' (people you follow plus you) or 'user' (one person's posts).
create or replace function public.hbu_social_feed(p_username text, p_password text, p_mode text default 'all', p_user text default null, p_before bigint default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; staff boolean; rows jsonb;
begin
  who := public.hbu_login(p_username, p_password);
  staff := public.hbu_social_staff(who);
  select coalesce(jsonb_agg(x order by (x->>'id')::bigint desc), '[]'::jsonb) into rows from (
    select jsonb_build_object(
      'id', p.id, 'author', p.author, 'body', p.body, 'image', p.image, 'created_at', p.created_at,
      'likes', (select count(*) from social_likes l where l.post_id = p.id),
      'comments', (select count(*) from social_comments c where c.post_id = p.id and c.deleted_at is null),
      'liked', exists (select 1 from social_likes l where l.post_id = p.id and l.username = who),
      'mine', lower(p.author) = lower(who),
      'can_delete', staff or lower(p.author) = lower(who),
      'following', exists (select 1 from social_follows f where f.follower = who and lower(f.followee) = lower(p.author))
    ) as x
    from social_posts p
    where p.deleted_at is null
      and (p_before is null or p.id < p_before)
      and (
        coalesce(p_mode, 'all') = 'all'
        or (p_mode = 'following' and (lower(p.author) = lower(who) or exists (select 1 from social_follows f where f.follower = who and lower(f.followee) = lower(p.author))))
        or (p_mode = 'user' and lower(p.author) = lower(coalesce(p_user, '')))
      )
    order by p.id desc
    limit 15
  ) t;
  return rows;
end;
$$;

create or replace function public.hbu_social_post(p_username text, p_password text, p_body text, p_image text default null)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare who text; b text := trim(coalesce(p_body, '')); new_id bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if length(b) > 500 then raise exception 'Posts can be up to 500 characters.'; end if;
  if p_image is not null and p_image <> '' then
    if p_image !~ '^data:image/(png|webp|jpeg);base64,' or length(p_image) > 200000 then raise exception 'Only small png, jpeg or webp images are allowed (no videos or gifs).'; end if;
  else
    p_image := null;
  end if;
  if b = '' and p_image is null then raise exception 'Write something or add a picture.'; end if;
  begin
    if exists (select 1 from banned_words w where lower(b) like '%' || lower(w.word) || '%') then raise exception 'That post has a word that is not allowed.'; end if;
  exception when undefined_table then null;
  end;
  if exists (select 1 from social_posts where lower(author) = lower(who) and created_at > now() - interval '15 seconds') then raise exception 'Slow down a little before posting again.'; end if;
  if (select count(*) from social_posts where lower(author) = lower(who) and created_at > now() - interval '1 day' and deleted_at is null) >= 30 then raise exception 'That is the limit of 30 posts a day.'; end if;
  insert into social_posts (author, body, image) values (who, b, p_image) returning id into new_id;
  return new_id;
end;
$$;

-- Like or unlike. Returns the new like count and whether you like it now.
create or replace function public.hbu_social_like(p_username text, p_password text, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; liked boolean;
begin
  who := public.hbu_login(p_username, p_password);
  if not exists (select 1 from social_posts where id = p_id and deleted_at is null) then raise exception 'That post is gone.'; end if;
  delete from social_likes where post_id = p_id and username = who;
  if not found then
    insert into social_likes (post_id, username) values (p_id, who);
    liked := true;
  else
    liked := false;
  end if;
  return jsonb_build_object('liked', liked, 'likes', (select count(*) from social_likes where post_id = p_id));
end;
$$;

create or replace function public.hbu_social_follow(p_username text, p_password text, p_target text, p_on boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; t text;
begin
  who := public.hbu_login(p_username, p_password);
  select username into t from accounts where lower(username) = lower(trim(coalesce(p_target, '')));
  if t is null then raise exception 'That user does not exist.'; end if;
  if lower(t) = lower(who) then raise exception 'You cannot follow yourself.'; end if;
  if p_on then
    insert into social_follows (follower, followee) values (who, t) on conflict do nothing;
  else
    delete from social_follows where follower = who and lower(followee) = lower(t);
  end if;
  return jsonb_build_object('following', p_on, 'followers', (select count(*) from social_follows where lower(followee) = lower(t)));
end;
$$;

create or replace function public.hbu_social_profile(p_username text, p_password text, p_target text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; t text;
begin
  who := public.hbu_login(p_username, p_password);
  select username into t from accounts where lower(username) = lower(trim(coalesce(p_target, '')));
  if t is null then raise exception 'That user does not exist.'; end if;
  return jsonb_build_object(
    'username', t,
    'me', lower(t) = lower(who),
    'followers', (select count(*) from social_follows where lower(followee) = lower(t)),
    'following', (select count(*) from social_follows where lower(follower) = lower(t)),
    'posts', (select count(*) from social_posts where lower(author) = lower(t) and deleted_at is null),
    'followed', exists (select 1 from social_follows where follower = who and lower(followee) = lower(t))
  );
end;
$$;

-- Authors delete their own posts; staff (and Rocky) can delete anyone's. Posts are hidden, not erased.
create or replace function public.hbu_social_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; a text;
begin
  who := public.hbu_login(p_username, p_password);
  select author into a from social_posts where id = p_id and deleted_at is null;
  if a is null then return; end if;
  if lower(a) <> lower(who) and not public.hbu_social_staff(who) then raise exception 'You can only delete your own posts.'; end if;
  update social_posts set deleted_at = now() where id = p_id;
end;
$$;


-- Comments on posts. All reads/writes go through password-authenticated RPCs.
create or replace function public.hbu_social_comments(p_username text, p_password text, p_post_id bigint)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; rows jsonb;
begin
  who := public.hbu_login(p_username, p_password);
  if not exists (select 1 from social_posts where id = p_post_id and deleted_at is null) then
    raise exception 'That post is gone.';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id, 'author', c.author, 'body', c.body, 'created_at', c.created_at,
    'mine', lower(c.author) = lower(who),
    'can_delete', lower(c.author) = lower(who) or public.hbu_social_staff(who)
  ) order by c.id asc), '[]'::jsonb)
  into rows from social_comments c
  where c.post_id = p_post_id and c.deleted_at is null;
  return rows;
end;
$$;

create or replace function public.hbu_social_comment(p_username text, p_password text, p_post_id bigint, p_body text)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare who text; b text := trim(coalesce(p_body, '')); new_id bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if not exists (select 1 from social_posts where id = p_post_id and deleted_at is null) then raise exception 'That post is gone.'; end if;
  if b = '' or length(b) > 300 then raise exception 'Comments must be 1-300 characters.'; end if;
  if exists (select 1 from social_comments where lower(author) = lower(who) and created_at > now() - interval '5 seconds') then raise exception 'Wait a few seconds before commenting again.'; end if;
  if (select count(*) from social_comments where lower(author) = lower(who) and created_at > now() - interval '1 day' and deleted_at is null) >= 60 then raise exception 'That is the limit of 60 comments a day.'; end if;
  begin
    if exists (select 1 from banned_words w where lower(b) like '%' || lower(w.word) || '%') then raise exception 'That comment has a word that is not allowed.'; end if;
  exception when undefined_table then null;
  end;
  insert into social_comments(post_id, author, body) values (p_post_id, who, b) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hbu_social_comment_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; a text;
begin
  who := public.hbu_login(p_username, p_password);
  select author into a from social_comments where id = p_id and deleted_at is null;
  if a is null then return; end if;
  if lower(a) <> lower(who) and not public.hbu_social_staff(who) then raise exception 'You can only delete your own comments.'; end if;
  update social_comments set deleted_at = now() where id = p_id;
end;
$$;

grant execute on function
  public.hbu_social_feed(text, text, text, text, bigint),
  public.hbu_social_post(text, text, text, text),
  public.hbu_social_like(text, text, bigint),
  public.hbu_social_follow(text, text, text, boolean),
  public.hbu_social_profile(text, text, text),
  public.hbu_social_delete(text, text, bigint),
  public.hbu_social_comments(text, text, bigint),
  public.hbu_social_comment(text, text, bigint, text),
  public.hbu_social_comment_delete(text, text, bigint)
to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== profiles-and-transfers.sql ==========
-- Run after accounts-and-dms.sql, coins.sql and social.sql.
-- Safe to run again. No Edge Function deployment is needed.

create or replace function public.hbu_profile_followers(p_username text, p_password text, p_target text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; target text; followers jsonb;
begin
  who := public.hbu_login(p_username, p_password);
  select username into target from accounts where lower(username) = lower(trim(coalesce(p_target, '')));
  if target is null then raise exception 'That user does not exist.'; end if;
  select coalesce(jsonb_agg(f.username order by lower(f.username)), '[]'::jsonb) into followers
  from (
    select a.username
    from social_follows s join accounts a on lower(a.username) = lower(s.follower)
    where lower(s.followee) = lower(target)
    order by lower(a.username)
    limit 100
  ) f;
  return followers;
end;
$$;

create or replace function public.hbu_transfer_coins(p_username text, p_password text, p_target text, p_amount integer)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; target text; sender_balance integer; recipient_balance integer; locked_count integer;
begin
  who := public.hbu_login(p_username, p_password);
  if p_amount is null or p_amount <= 0 then raise exception 'Enter a positive whole number of coins.'; end if;
  select username into target from accounts where lower(username) = lower(trim(coalesce(p_target, '')));
  if target is null then raise exception 'That user does not exist.'; end if;
  if lower(target) = lower(who) then raise exception 'You cannot send coins to yourself.'; end if;

  perform username from accounts where username in (who, target) order by lower(username) for update;
  get diagnostics locked_count = row_count;
  if locked_count <> 2 then raise exception 'An account no longer exists. Try again.'; end if;
  select coins into sender_balance from accounts where username = who;
  select coins into recipient_balance from accounts where username = target;
  if sender_balance < p_amount then raise exception 'Not enough coins.'; end if;
  if recipient_balance > 2147483647 - p_amount then raise exception 'The recipient cannot hold that many coins.'; end if;

  update accounts set coins = coins - p_amount where username = who returning coins into sender_balance;
  update accounts set coins = coins + p_amount where username = target;
  return jsonb_build_object('username', target, 'coins', sender_balance, 'amount', p_amount);
end;
$$;

revoke all on function public.hbu_profile_followers(text, text, text), public.hbu_transfer_coins(text, text, text, integer) from public;
grant execute on function public.hbu_profile_followers(text, text, text), public.hbu_transfer_coins(text, text, text, integer) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== links.sql ==========
-- Shared "unblocked links" app. Run once in the Supabase SQL editor. No Edge Function change needed. Safe to run again.

create table if not exists public.shared_links (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  posted_by text not null,
  title text not null,
  url text not null,
  copies integer not null default 0
);
alter table public.shared_links enable row level security;
revoke all on public.shared_links from anon, authenticated;

-- Anyone can read the list (no login needed).
create or replace function public.hbu_links_get()
returns table (id bigint, created_at timestamptz, posted_by text, title text, url text, copies integer)
language sql security definer set search_path = public as $$
  select id, created_at, posted_by, title, url, copies from shared_links order by created_at desc limit 200;
$$;

create or replace function public.hbu_link_post(p_username text, p_password text, p_title text, p_url text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; u text := trim(coalesce(p_url, '')); t text := trim(coalesce(p_title, ''));
begin
  who := public.hbu_login(p_username, p_password);
  if length(t) < 2 or length(t) > 40 then raise exception 'Give it a name (2-40 characters).'; end if;
  if u !~* '^https?://[^\s/$.?#][^\s]*\.[^\s]{2,}$' or length(u) > 300 then raise exception 'That does not look like a valid link (start with https://).'; end if;
  if exists (select 1 from shared_links where lower(url) = lower(u)) then raise exception 'That link was already posted.'; end if;
  if (select count(*) from shared_links where lower(posted_by) = lower(who) and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'You can post 5 links per hour. Try again later.';
  end if;
  insert into shared_links (posted_by, title, url) values (who, t, u);
end;
$$;

-- Owners of a link, mods and the admin can remove it.
create or replace function public.hbu_link_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; r text; l shared_links%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  select * into l from shared_links where id = p_id;
  if l.id is null then return; end if;
  select role into r from accounts where username = who;
  if lower(l.posted_by) <> lower(who) and coalesce(r, '') <> 'mod' and lower(who) <> 'rocky' then
    raise exception 'You can only remove your own links.';
  end if;
  delete from shared_links where id = p_id;
end;
$$;

create or replace function public.hbu_link_copied(p_id bigint)
returns void language sql security definer set search_path = public as $$
  update shared_links set copies = copies + 1 where id = p_id;
$$;

grant execute on function public.hbu_links_get(), public.hbu_link_post(text, text, text, text),
  public.hbu_link_delete(text, text, bigint), public.hbu_link_copied(bigint) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== app-creator.sql ==========
-- App Creator + App Store + AI credits + paid apps. Run once in the Supabase SQL editor (safe to run again). No Edge Function change for paid apps.
-- Safe to run again.
-- Run supabase/social.sql first for public.hbu_format_social_post.

create table if not exists public.user_apps (
  id bigint generated always as identity primary key,
  owner text not null,
  name text not null default 'Untitled app',
  icon text,
  draft jsonb not null default '{}'::jsonb,   -- the working copy {html, css, js}
  live jsonb,                                 -- the published copy people run
  is_public boolean not null default false,   -- listed in the App Store
  version integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.app_installs (
  username text not null,
  app_id bigint not null references public.user_apps(id) on delete cascade,
  installed_at timestamptz not null default now(),
  primary key (username, app_id)
);
create table if not exists public.ai_credits (
  username text primary key,
  month text not null,
  used integer not null default 0,
  extra integer not null default 0
);
alter table public.user_apps enable row level security;
alter table public.app_installs enable row level security;
alter table public.ai_credits enable row level security;
revoke all on public.user_apps, public.app_installs, public.ai_credits from anon, authenticated;

-- ---------- AI credits (free monthly allowance + extra credits the owner gives) ----------
create or replace function public.hbu_ai_free() returns integer language sql immutable as $$ select 10 $$;

create or replace function public.hbu_ai_state(p_who text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r ai_credits%rowtype; m text := to_char(now() at time zone 'utc', 'YYYY-MM');
begin
  insert into ai_credits (username, month) values (p_who, m) on conflict (username) do nothing;
  update ai_credits set month = m, used = 0 where username = p_who and month <> m;
  select * into r from ai_credits where username = p_who;
  return jsonb_build_object('free_left', greatest(public.hbu_ai_free() - r.used, 0), 'free_total', public.hbu_ai_free(), 'extra', r.extra);
end;
$$;

-- Server-only: spend one credit. Returns 'free' or 'extra' (so a failed request can be refunded).
create or replace function public.hbu_ai_take(p_who text) returns text
language plpgsql security definer set search_path = public as $$
begin
  perform public.hbu_ai_state(p_who);
  update ai_credits set used = used + 1 where username = p_who and used < public.hbu_ai_free();
  if found then return 'free'; end if;
  update ai_credits set extra = extra - 1 where username = p_who and extra > 0;
  if found then return 'extra'; end if;
  raise exception 'You are out of AI credits. Free credits come back next month.';
end;
$$;

create or replace function public.hbu_ai_refund(p_who text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_kind = 'extra' then update ai_credits set extra = extra + 1 where username = p_who;
  else update ai_credits set used = greatest(used - 1, 0) where username = p_who; end if;
end;
$$;

create or replace function public.hbu_ai_give(p_who text, p_amount integer) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.hbu_ai_state(p_who);
  update ai_credits set extra = greatest(extra + p_amount, 0) where username = p_who;
  return public.hbu_ai_state(p_who);
end;
$$;
revoke all on function public.hbu_ai_state(text), public.hbu_ai_take(text), public.hbu_ai_refund(text, text), public.hbu_ai_give(text, integer) from public, anon, authenticated;
grant execute on function public.hbu_ai_state(text), public.hbu_ai_take(text), public.hbu_ai_refund(text, text), public.hbu_ai_give(text, integer) to service_role;

create or replace function public.hbu_ai_credits(p_username text, p_password text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  return public.hbu_ai_state(public.hbu_login(p_username, p_password));
end;
$$;

-- ---------- Paid apps ----------
alter table public.user_apps add column if not exists price integer not null default 0 check (price >= 0 and price <= 1000);
alter table public.user_apps add column if not exists price_per text not null default 'once' check (price_per in ('once', 'day'));
alter table public.user_apps add column if not exists is_game boolean;

create or replace function public.hbu_format_game_title_trigger()
returns trigger language plpgsql set search_path = pg_catalog, public as $$
begin
  if new.is_game is true then new.name := public.hbu_format_social_post(new.name); end if;
  return new;
end;
$$;
drop trigger if exists hbu_format_game_title on public.user_apps;
create trigger hbu_format_game_title before insert or update of name, is_game on public.user_apps
for each row execute function public.hbu_format_game_title_trigger();
update public.user_apps set name = public.hbu_format_social_post(name)
where is_game is true and name is distinct from public.hbu_format_social_post(name);
create table if not exists public.app_purchases (
  username text not null,
  app_id bigint not null references public.user_apps(id) on delete cascade,
  paid_until timestamptz,                    -- null = bought for good
  total_paid integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (username, app_id)
);
alter table public.app_purchases enable row level security;
alter table public.user_apps enable row level security;
alter table public.app_installs enable row level security;

-- Rocky can use games and legacy unclassified apps for free; other paid apps require a purchase.
create or replace function public.hbu_app_unlocked(p_who text, p_id bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from user_apps a where a.id = p_id and (
    lower(a.owner) = lower(p_who) or a.price = 0
    or (lower(p_who) = 'rocky' and a.is_game is not false)
    or exists (select 1 from app_purchases u where u.app_id = a.id and u.username = p_who and (u.paid_until is null or u.paid_until > now()))
  ));
$$;
revoke all on function public.hbu_app_unlocked(text, bigint) from public, anon, authenticated;

drop function if exists public.hbu_app_publish(text, text, bigint, text, text, boolean);
drop function if exists public.hbu_app_mine(text, text);
drop function if exists public.hbu_app_store(text);
drop function if exists public.hbu_app_installed(text, text);

-- ---------- Apps ----------
-- Save the working copy (creates the app on first save).
create or replace function public.hbu_app_save(p_username text, p_password text, p_id bigint, p_draft jsonb)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare who text; new_id bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if p_draft is null or jsonb_typeof(p_draft) <> 'object' or length(p_draft::text) > 250000 then raise exception 'That app is too big (limit about 250 KB).'; end if;
  if p_id is null then
    if (select count(*) from user_apps where lower(owner) = lower(who)) >= 20 then raise exception 'You can have up to 20 apps. Delete one first.'; end if;
    insert into user_apps (owner, draft) values (who, p_draft) returning id into new_id;
    return new_id;
  end if;
  update user_apps set draft = p_draft, updated_at = now() where id = p_id and lower(owner) = lower(who);
  if not found then raise exception 'That app is not yours.'; end if;
  return p_id;
end;
$$;

-- Publish (or republish): the working copy becomes the live copy.
create or replace function public.hbu_app_publish(p_username text, p_password text, p_id bigint, p_name text, p_icon text, p_public boolean, p_price integer default 0, p_per text default 'once')
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text; n text := trim(coalesce(p_name, '')); v integer;
begin
  who := public.hbu_login(p_username, p_password);
  if length(n) < 2 or length(n) > 24 then raise exception 'Give your app a name (2-24 characters).'; end if;
  if p_icon is not null and (p_icon !~ '^data:image/(png|webp|jpeg);base64,' or length(p_icon) > 50000) then raise exception 'That image is not allowed or is too big.'; end if;
  if coalesce(p_price, 0) < 0 or coalesce(p_price, 0) > 1000 then raise exception 'Price must be 0 to 1000 coins.'; end if;
  if coalesce(p_per, 'once') not in ('once', 'day') then raise exception 'Pick "once" or "per day".'; end if;
  begin
    if exists (select 1 from banned_words b where lower(n) like '%' || lower(b.word) || '%') then raise exception 'That name is not allowed.'; end if;
  exception when undefined_table then null;
  end;
  update user_apps set name = n, icon = p_icon, is_public = coalesce(p_public, false), live = draft,
         price = coalesce(p_price, 0), price_per = coalesce(p_per, 'once'),
         version = version + 1, updated_at = now()
   where id = p_id and lower(owner) = lower(who) returning version into v;
  if v is null then raise exception 'That app is not yours.'; end if;
  insert into app_installs (username, app_id) values (who, p_id) on conflict do nothing;
  return v;
end;
$$;

-- Classification and publish happen together so a failed publish changes nothing.
create or replace function public.hbu_app_publish_typed(p_username text, p_password text, p_id bigint, p_name text, p_icon text, p_public boolean, p_price integer, p_per text, p_is_game boolean)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  if p_is_game is null then raise exception 'Choose whether this is a game or another app.'; end if;
  who := public.hbu_login(p_username, p_password);
  update public.user_apps set is_game = p_is_game where id = p_id and lower(owner) = lower(who);
  if not found then raise exception 'That app is not yours.'; end if;
  return public.hbu_app_publish(p_username, p_password, p_id, p_name, p_icon, p_public, p_price, p_per);
end;
$$;

-- Existing creators can classify a game without republishing its code.
create or replace function public.hbu_app_set_kind(p_username text, p_password text, p_id bigint, p_is_game boolean)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare who text; app_name text;
begin
  if p_is_game is null then raise exception 'Choose whether this is a game or another app.'; end if;
  who := public.hbu_login(p_username, p_password);
  update public.user_apps set is_game = p_is_game where id = p_id and lower(owner) = lower(who) returning name into app_name;
  if not found then raise exception 'That app is not yours.'; end if;
  return app_name;
end;
$$;
revoke all on function public.hbu_app_publish_typed(text, text, bigint, text, text, boolean, integer, text, boolean), public.hbu_app_set_kind(text, text, bigint, boolean) from public;
grant execute on function public.hbu_app_publish_typed(text, text, bigint, text, text, boolean, integer, text, boolean), public.hbu_app_set_kind(text, text, bigint, boolean) to anon, authenticated;

create or replace function public.hbu_app_mine(p_username text, p_password text)
returns table (id bigint, name text, icon text, is_public boolean, version integer, published boolean, updated_at timestamptz, price integer, price_per text)
language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  return query select a.id, a.name, a.icon, a.is_public, a.version, a.live is not null, a.updated_at, a.price, a.price_per
    from user_apps a where lower(a.owner) = lower(who) order by a.updated_at desc;
end;
$$;

-- One app's code. p_draft = true gives the working copy (owner only).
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
      'is_public', a.is_public, 'published', a.live is not null, 'price', a.price, 'price_per', a.price_per, 'is_game', a.is_game, 'code', a.draft);
  end if;
  if a.live is null or not (a.is_public or mine or exists (select 1 from app_installs i where i.app_id = a.id and i.username = who)) then
    raise exception 'That app is not available.';
  end if;
  if not public.hbu_app_unlocked(who, a.id) then
    return jsonb_build_object('id', a.id, 'name', a.name, 'owner', a.owner, 'locked', true, 'price', a.price, 'price_per', a.price_per);
  end if;
  return jsonb_build_object('id', a.id, 'name', a.name, 'icon', a.icon, 'owner', a.owner, 'version', a.version, 'price', a.price, 'price_per', a.price_per, 'code', a.live);
end;
$$;

-- The App Store: public apps, no login needed. Code is not included.
create or replace function public.hbu_app_store(p_search text default null)
returns table (id bigint, name text, icon text, owner text, version integer, installs bigint, updated_at timestamptz, price integer, price_per text, is_game boolean)
language sql security definer set search_path = public as $$
  select a.id, a.name, a.icon, a.owner, a.version, (select count(*) from app_installs i where i.app_id = a.id), a.updated_at, a.price, a.price_per, a.is_game
    from user_apps a
   where a.is_public and a.live is not null
     and (p_search is null or p_search = '' or lower(a.name) like '%' || lower(p_search) || '%' or lower(a.owner) like '%' || lower(p_search) || '%')
   order by (select count(*) from app_installs i where i.app_id = a.id) desc, a.updated_at desc
   limit 60;
$$;

create or replace function public.hbu_app_installed(p_username text, p_password text)
returns table (id bigint, name text, icon text, owner text, version integer, mine boolean, price integer, price_per text, unlocked boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  return query select a.id, a.name, a.icon, a.owner, a.version, lower(a.owner) = lower(who), a.price, a.price_per, public.hbu_app_unlocked(who, a.id)
    from app_installs i join user_apps a on a.id = i.app_id
   where i.username = who and a.live is not null and (a.is_public or lower(a.owner) = lower(who))
   order by i.installed_at;
end;
$$;

create or replace function public.hbu_app_install(p_username text, p_password text, p_id bigint, p_on boolean)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; a user_apps%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  if not p_on then
    delete from app_installs where username = who and app_id = p_id;
    return;
  end if;
  select * into a from user_apps where id = p_id;
  if a.id is null or a.live is null or not (a.is_public or lower(a.owner) = lower(who)) then raise exception 'That app is not available.'; end if;
  if (select count(*) from app_installs where username = who) >= 40 then raise exception 'You can install up to 40 apps.'; end if;
  insert into app_installs (username, app_id) values (who, p_id) on conflict do nothing;
end;
$$;

-- Buy an app (or more days of it). The coins go straight to the creator.
create or replace function public.hbu_app_buy(p_username text, p_password text, p_id bigint, p_days integer default 1)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; a user_apps%rowtype; cost integer; until_ts timestamptz; cur timestamptz; bal integer; days integer := greatest(1, least(coalesce(p_days, 1), 30));
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from user_apps where id = p_id for update;
  if a.id is null or a.live is null or not (a.is_public or lower(a.owner) = lower(who)) then raise exception 'That app is not available.'; end if;
  if lower(a.owner) = lower(who) or a.price = 0 then raise exception 'You do not need to buy this one.'; end if;
  if lower(who) = 'rocky' and a.is_game is not false then raise exception 'This game is free for the owner. Install it instead.'; end if;
  if a.price_per = 'day' then
    cost := a.price * days;
    select paid_until into cur from app_purchases where username = who and app_id = a.id;
    until_ts := greatest(now(), coalesce(cur, now())) + make_interval(days => days);
  else
    if exists (select 1 from app_purchases where username = who and app_id = a.id and paid_until is null) then raise exception 'You already own this app.'; end if;
    cost := a.price;
    until_ts := null;
  end if;
  update accounts set coins = coins - cost where username = who and coins >= cost returning coins into bal;
  if bal is null then raise exception 'Not enough coins (you need %).', cost; end if;
  update accounts set coins = coins + cost where lower(username) = lower(a.owner);
  insert into app_purchases (username, app_id, paid_until, total_paid) values (who, a.id, until_ts, cost)
    on conflict (username, app_id) do update set paid_until = excluded.paid_until, total_paid = app_purchases.total_paid + cost, updated_at = now();
  insert into app_installs (username, app_id) values (who, a.id) on conflict do nothing;
  return jsonb_build_object('coins', bal, 'paid', cost, 'paid_until', until_ts);
end;
$$;

-- Owners can delete their apps. Moderators/admins (staff roles) and Rocky can remove anyone's.
create or replace function public.hbu_app_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; a user_apps%rowtype; r text; staff boolean := false;
begin
  who := public.hbu_login(p_username, p_password);
  select * into a from user_apps where id = p_id;
  if a.id is null then return; end if;
  select role into r from accounts where username = who;
  begin
    select coalesce(bool_or(c.staff), false) into staff from custom_roles c where c.name = r;
  exception when undefined_table then staff := false;
  end;
  if lower(a.owner) <> lower(who) and not staff and lower(who) <> 'rocky' then raise exception 'You can only delete your own apps.'; end if;
  delete from user_apps where id = p_id;
end;
$$;

grant execute on function public.hbu_ai_credits(text, text), public.hbu_app_save(text, text, bigint, jsonb),
  public.hbu_app_publish(text, text, bigint, text, text, boolean, integer, text), public.hbu_app_mine(text, text),
  public.hbu_app_get(text, text, bigint, boolean), public.hbu_app_store(text), public.hbu_app_installed(text, text),
  public.hbu_app_install(text, text, bigint, boolean), public.hbu_app_delete(text, text, bigint),
  public.hbu_app_buy(text, text, bigint, integer) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== more-apps.sql ==========
-- Pet, Clicker, Achievements and Game Requests apps. Run once in the Supabase SQL editor.
-- No Edge Function change needed. Safe to run again. (Run quests.sql, links.sql and app-creator.sql too if you want
-- their achievements to count; achievements for tables that don't exist yet simply stay at 0.)

-- ---------------------------------------------------------------- helpers
create or replace function public.hbu_is_staff(p_who text)
returns boolean language plpgsql security definer set search_path = public as $$
declare ok boolean := false;
begin
  if lower(p_who) = 'rocky' then return true; end if;
  begin
    select coalesce(r.staff, false) into ok
      from accounts a join custom_roles r on r.name = a.role where a.username = p_who;
  exception when others then
    select coalesce(a.role in ('mod', 'administrator'), false) into ok from accounts a where a.username = p_who;
  end;
  return coalesce(ok, false);
end;
$$;
revoke all on function public.hbu_is_staff(text) from public, anon, authenticated;

create or replace function public.hbu_name_ok(p_text text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  return not exists (select 1 from banned_words b where lower(p_text) like '%' || lower(b.word) || '%');
exception when others then
  return true;
end;
$$;
revoke all on function public.hbu_name_ok(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- Pet
create table if not exists public.pets (
  username text primary key,
  name text not null,
  species text not null,
  xp integer not null default 0,
  fullness integer not null default 70,
  joy integer not null default 70,
  fed_at timestamptz not null default now(),
  played_at timestamptz not null default now(),
  last_play timestamptz,
  created_at timestamptz not null default now()
);
alter table public.pets enable row level security;
revoke all on public.pets from anon, authenticated;

-- Fullness drops 4 per hour and joy 3 per hour. Pets never die, they just get sad.
create or replace function public.hbu_pet_json(p public.pets)
returns jsonb language sql stable as $$
  select jsonb_build_object(
    'name', p.name, 'species', p.species, 'xp', p.xp,
    'level', p.xp / 50 + 1, 'next_xp', (p.xp / 50 + 1) * 50,
    'fullness', greatest(0, p.fullness - floor(extract(epoch from now() - p.fed_at) / 3600 * 4)::int),
    'joy', greatest(0, p.joy - floor(extract(epoch from now() - p.played_at) / 3600 * 3)::int),
    'play_wait', greatest(0, 300 - floor(extract(epoch from now() - coalesce(p.last_play, now() - interval '1 day')))::int)
  );
$$;

create or replace function public.hbu_pet_get(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; p pets%rowtype; c int;
begin
  who := public.hbu_login(p_username, p_password);
  select coins into c from accounts where username = who;
  select * into p from pets where username = who;
  return jsonb_build_object('coins', c, 'pet', case when p.username is null then null else public.hbu_pet_json(p) end);
end;
$$;

create or replace function public.hbu_pet_adopt(p_username text, p_password text, p_name text, p_species text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; n text := trim(coalesce(p_name, '')); have int; p pets%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  if p_species is null or p_species <> all (array['cat','dog','fox','dragon','bunny','panda','alien','frog']) then
    raise exception 'Pick one of the pets.';
  end if;
  if length(n) < 2 or length(n) > 16 then raise exception 'Name your pet (2-16 characters).'; end if;
  if not public.hbu_name_ok(n) then raise exception 'That name is not allowed.'; end if;
  if exists (select 1 from pets where username = who) then raise exception 'You already have a pet.'; end if;
  select coins into have from accounts where username = who for update;
  if have < 100 then raise exception 'Adopting costs 100 coins.'; end if;
  update accounts set coins = coins - 100 where username = who returning coins into have;
  insert into pets (username, name, species) values (who, n, p_species) returning * into p;
  return jsonb_build_object('coins', have, 'pet', public.hbu_pet_json(p));
end;
$$;

create or replace function public.hbu_pet_feed(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; p pets%rowtype; have int; cur int;
begin
  who := public.hbu_login(p_username, p_password);
  select * into p from pets where username = who for update;
  if p.username is null then raise exception 'Adopt a pet first.'; end if;
  cur := (public.hbu_pet_json(p)->>'fullness')::int;
  if cur >= 90 then raise exception '% is too full right now.', p.name; end if;
  select coins into have from accounts where username = who for update;
  if have < 5 then raise exception 'Food costs 5 coins.'; end if;
  update accounts set coins = coins - 5 where username = who returning coins into have;
  update pets set fullness = least(100, cur + 35), fed_at = now(), xp = xp + 5 where username = who returning * into p;
  return jsonb_build_object('coins', have, 'pet', public.hbu_pet_json(p));
end;
$$;

create or replace function public.hbu_pet_play(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; p pets%rowtype; cur int; c int;
begin
  who := public.hbu_login(p_username, p_password);
  select * into p from pets where username = who for update;
  if p.username is null then raise exception 'Adopt a pet first.'; end if;
  if (public.hbu_pet_json(p)->>'play_wait')::int > 0 then raise exception '% needs a little rest. Try again soon.', p.name; end if;
  cur := (public.hbu_pet_json(p)->>'joy')::int;
  update pets set joy = least(100, cur + 30), played_at = now(), last_play = now(), xp = xp + 3 where username = who returning * into p;
  select coins into c from accounts where username = who;
  return jsonb_build_object('coins', c, 'pet', public.hbu_pet_json(p));
end;
$$;

create or replace function public.hbu_pet_rename(p_username text, p_password text, p_name text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; n text := trim(coalesce(p_name, '')); p pets%rowtype; c int;
begin
  who := public.hbu_login(p_username, p_password);
  if length(n) < 2 or length(n) > 16 then raise exception 'Name your pet (2-16 characters).'; end if;
  if not public.hbu_name_ok(n) then raise exception 'That name is not allowed.'; end if;
  update pets set name = n where username = who returning * into p;
  if p.username is null then raise exception 'Adopt a pet first.'; end if;
  select coins into c from accounts where username = who;
  return jsonb_build_object('coins', c, 'pet', public.hbu_pet_json(p));
end;
$$;

-- ---------------------------------------------------------------- Clicker
-- Bits are separate from coins. The server limits clicks to ~10 per second, adds idle income (max 8 hours),
-- and turning bits into coins is slow and capped per day, so it can't wreck the coin economy.
create table if not exists public.clicker (
  username text primary key,
  bits bigint not null default 0,
  total_bits bigint not null default 0,
  tap integer not null default 0,
  auto integer not null default 0,
  last_sync timestamptz not null default now(),
  cash_day date,
  cash_today integer not null default 0
);
alter table public.clicker enable row level security;
revoke all on public.clicker from anon, authenticated;

create or replace function public.hbu_clicker_json(c public.clicker, p_coins integer)
returns jsonb language sql stable as $$
  select jsonb_build_object(
    'bits', c.bits, 'total', c.total_bits, 'tap', c.tap, 'auto', c.auto,
    'tap_cost', case when c.tap >= 30 then null else floor(20 * power(1.6, c.tap))::bigint end,
    'auto_cost', case when c.auto >= 30 then null else floor(50 * power(1.5, c.auto))::bigint end,
    'per_click', 1 + c.tap, 'per_sec', c.auto,
    'rate', 2500, 'cap', 15,
    'cashed_today', case when c.cash_day = (now() at time zone 'utc')::date then c.cash_today else 0 end,
    'coins', p_coins
  );
$$;

create or replace function public.hbu_clicker(p_username text, p_password text, p_clicks integer default 0, p_buy text default null, p_cash boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text; c clicker%rowtype; el numeric; ok_clicks int; gain bigint; cost bigint; take int; paid int := 0;
  skipped boolean := false; today date := (now() at time zone 'utc')::date; cn int;
begin
  who := public.hbu_login(p_username, p_password);
  insert into clicker (username) values (who) on conflict do nothing;
  select * into c from clicker where username = who for update;
  el := least(extract(epoch from now() - c.last_sync), 28800);
  if el < 1 and p_buy is null and not p_cash then
    skipped := true;
  else
    ok_clicks := greatest(0, least(coalesce(p_clicks, 0), floor(el * 10)::int + 5, 500));
    gain := ok_clicks::bigint * (1 + c.tap) + floor(el * c.auto)::bigint;
    c.bits := c.bits + gain;
    c.total_bits := c.total_bits + gain;
    c.last_sync := now();
    if p_buy = 'tap' then
      if c.tap >= 30 then raise exception 'Already maxed out.'; end if;
      cost := floor(20 * power(1.6, c.tap))::bigint;
      if c.bits < cost then raise exception 'Not enough bits.'; end if;
      c.bits := c.bits - cost; c.tap := c.tap + 1;
    elsif p_buy = 'auto' then
      if c.auto >= 30 then raise exception 'Already maxed out.'; end if;
      cost := floor(50 * power(1.5, c.auto))::bigint;
      if c.bits < cost then raise exception 'Not enough bits.'; end if;
      c.bits := c.bits - cost; c.auto := c.auto + 1;
    elsif p_buy is not null then
      raise exception 'Unknown upgrade.';
    end if;
    if p_cash then
      if c.cash_day is distinct from today then c.cash_day := today; c.cash_today := 0; end if;
      if c.cash_today >= 15 then raise exception 'Daily cash-out limit reached (15 coins). Come back tomorrow!'; end if;
      take := least((c.bits / 2500)::int, 15 - c.cash_today);
      if take < 1 then
        raise exception 'Nothing to cash out: you need 2,500 bits per coin (max 15 coins a day, %/15 used).', c.cash_today;
      end if;
      c.bits := c.bits - take::bigint * 2500;
      c.cash_today := c.cash_today + take;
      update accounts set coins = coins + take where username = who;
      paid := take;
    end if;
    update clicker set bits = c.bits, total_bits = c.total_bits, tap = c.tap, auto = c.auto, last_sync = c.last_sync,
      cash_day = c.cash_day, cash_today = c.cash_today where username = who;
  end if;
  select coins into cn from accounts where username = who;
  return public.hbu_clicker_json(c, cn) || jsonb_build_object('skipped', skipped, 'paid', paid);
end;
$$;

-- ---------------------------------------------------------------- Game requests
create table if not exists public.game_requests (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  requested_by text not null,
  title text not null,
  note text,
  status text not null default 'open' check (status in ('open', 'added', 'declined')),
  votes integer not null default 0
);
create table if not exists public.game_request_votes (
  request_id bigint not null references public.game_requests(id) on delete cascade,
  username text not null,
  primary key (request_id, username)
);
alter table public.game_requests enable row level security;
alter table public.game_request_votes enable row level security;
revoke all on public.game_requests, public.game_request_votes from anon, authenticated;

-- Anyone can read. If valid login details are given, "voted" and "mine" are filled in too.
create or replace function public.hbu_requests_get(p_username text default null, p_password text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text := null; staff boolean := false;
begin
  if p_username is not null and p_password is not null then
    begin who := public.hbu_login(p_username, p_password); exception when others then who := null; end;
  end if;
  if who is not null then staff := public.hbu_is_staff(who); end if;
  return jsonb_build_object('staff', staff, 'rows', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'title', r.title, 'note', r.note, 'by', r.requested_by, 'status', r.status, 'votes', r.votes,
      'voted', who is not null and exists (select 1 from game_request_votes v where v.request_id = r.id and v.username = who),
      'mine', who is not null and lower(r.requested_by) = lower(who)
    ) order by (r.status = 'open') desc, r.votes desc, r.created_at desc)
    from (select * from game_requests order by (status = 'open') desc, votes desc, created_at desc limit 100) r
  ), '[]'::jsonb));
end;
$$;

create or replace function public.hbu_request_post(p_username text, p_password text, p_title text, p_note text default null)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; t text := trim(coalesce(p_title, '')); n text := nullif(trim(coalesce(p_note, '')), ''); rid bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if length(t) < 2 or length(t) > 60 then raise exception 'Name the game (2-60 characters).'; end if;
  if n is not null and length(n) > 200 then raise exception 'Keep the note under 200 characters.'; end if;
  if not public.hbu_name_ok(t || ' ' || coalesce(n, '')) then raise exception 'Please keep it school-friendly.'; end if;
  if exists (select 1 from game_requests where lower(title) = lower(t) and status = 'open') then
    raise exception 'That game was already requested. Go vote for it!';
  end if;
  if (select count(*) from game_requests where lower(requested_by) = lower(who) and created_at > now() - interval '1 day') >= 3 then
    raise exception 'You can request 3 games a day.';
  end if;
  insert into game_requests (requested_by, title, note, votes) values (who, t, n, 1) returning id into rid;
  insert into game_request_votes (request_id, username) values (rid, who);
end;
$$;

create or replace function public.hbu_request_vote(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; r game_requests%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  select * into r from game_requests where id = p_id for update;
  if r.id is null then raise exception 'That request is gone.'; end if;
  if r.status <> 'open' then raise exception 'Voting is closed for this one.'; end if;
  if exists (select 1 from game_request_votes where request_id = p_id and username = who) then
    delete from game_request_votes where request_id = p_id and username = who;
  else
    insert into game_request_votes (request_id, username) values (p_id, who);
  end if;
  update game_requests set votes = (select count(*) from game_request_votes where request_id = p_id) where id = p_id;
end;
$$;

create or replace function public.hbu_request_set(p_username text, p_password text, p_id bigint, p_status text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if not public.hbu_is_staff(who) then raise exception 'Only staff can do that.'; end if;
  if p_status not in ('open', 'added', 'declined') then raise exception 'Unknown status.'; end if;
  update game_requests set status = p_status where id = p_id;
end;
$$;

create or replace function public.hbu_request_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; r game_requests%rowtype;
begin
  who := public.hbu_login(p_username, p_password);
  select * into r from game_requests where id = p_id;
  if r.id is null then return; end if;
  if lower(r.requested_by) <> lower(who) and not public.hbu_is_staff(who) then raise exception 'You can only remove your own requests.'; end if;
  delete from game_requests where id = p_id;
end;
$$;

-- ---------------------------------------------------------------- Achievements
create table if not exists public.achievements (
  username text not null,
  key text not null,
  unlocked_at timestamptz not null default now(),
  primary key (username, key)
);
alter table public.achievements enable row level security;
revoke all on public.achievements from anon, authenticated;

-- Counts something for one account; returns 0 if that app's table hasn't been created yet.
create or replace function public.hbu_ach_count(p_sql text, p_who text)
returns integer language plpgsql security definer set search_path = public as $$
declare n bigint;
begin
  execute p_sql using p_who into n;
  return least(coalesce(n, 0), 2000000000)::int;
exception when others then
  return 0;
end;
$$;
revoke all on function public.hbu_ach_count(text, text) from public, anon, authenticated;

-- Unlocking happens here, once, and pays the coin reward once.
create or replace function public.hbu_achievements(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  who text; stats jsonb; a record; v int; newly jsonb := '[]'::jsonb; got int; total int;
begin
  who := public.hbu_login(p_username, p_password);
  stats := jsonb_build_object(
    'msgs',   public.hbu_ach_count('select count(*) from messages where "user" = $1 and receiver = ''everyone''', who),
    'streak', public.hbu_ach_count('select best_streak from accounts where username = $1', who),
    'coins',  public.hbu_ach_count('select coins from accounts where username = $1', who),
    'quests', public.hbu_ach_count('select count(*) from quest_progress where username = $1 and claimed', who),
    'links',  public.hbu_ach_count('select count(*) from shared_links where lower(posted_by) = lower($1)', who),
    'apps',   public.hbu_ach_count('select count(*) from user_apps where lower(owner) = lower($1) and live is not null', who),
    'pet',    public.hbu_ach_count('select xp / 50 + 1 from pets where username = $1', who),
    'bits',   public.hbu_ach_count('select total_bits from clicker where username = $1', who),
    'reqs',   public.hbu_ach_count('select count(*) from game_requests where lower(requested_by) = lower($1)', who)
  );
  for a in select * from public.hbu_ach_list() loop
    v := (stats->>a.stat)::int;
    if v >= a.goal then
      insert into achievements (username, key) values (who, a.key) on conflict do nothing;
      get diagnostics got = row_count;
      if got = 1 then
        update accounts set coins = coins + a.reward where username = who;
        newly := newly || jsonb_build_array(jsonb_build_object('title', a.title, 'icon', a.icon, 'reward', a.reward));
      end if;
    end if;
  end loop;
  select coins into total from accounts where username = who;
  return jsonb_build_object('coins', total, 'new', newly, 'list', (
    select jsonb_agg(jsonb_build_object(
      'key', l.key, 'title', l.title, 'desc', l.descr, 'icon', l.icon, 'goal', l.goal, 'reward', l.reward,
      'progress', least(l.goal, (stats->>l.stat)::int), 'unlocked', u.key is not null
    ) order by (u.key is null), l.sort)
    from public.hbu_ach_list() l left join achievements u on u.key = l.key and u.username = who
  ));
end;
$$;

create or replace function public.hbu_ach_list()
returns table (sort int, key text, title text, descr text, icon text, stat text, goal int, reward int)
language sql immutable as $$
  select row_number() over ()::int, * from (values
    ('chat_1',    'First words',     'Send a message in the main chat',     '💬', 'msgs',   1,    10),
    ('chat_100',  'Chatterbox',      'Send 100 messages in the main chat',  '🗣️', 'msgs',   100,  50),
    ('chat_1000', 'Chat legend',     'Send 1,000 messages in the main chat','📣', 'msgs',   1000, 250),
    ('streak_3',  'On a roll',       'Reach a 3-day spin streak',           '🔥', 'streak', 3,    25),
    ('streak_7',  'Week warrior',    'Reach a 7-day spin streak',           '⚡', 'streak', 7,    75),
    ('streak_30', 'Unstoppable',     'Reach a 30-day spin streak',          '👑', 'streak', 30,   300),
    ('coins_500', 'Saver',           'Hold 500 coins at once',              '💰', 'coins',  500,  25),
    ('coins_5k',  'Big spender',     'Hold 5,000 coins at once',            '💎', 'coins',  5000, 100),
    ('quest_1',   'Quest starter',   'Claim a quest',                       '🎯', 'quests', 1,    15),
    ('quest_25',  'Quest master',    'Claim 25 quests',                     '🏆', 'quests', 25,   150),
    ('link_1',    'Sharer',          'Post an unblocked link',              '🔗', 'links',  1,    10),
    ('link_10',   'Link hero',       'Post 10 unblocked links',             '🌐', 'links',  10,   75),
    ('app_1',     'Maker',           'Publish an app in App Creator',       '🛠️', 'apps',   1,    50),
    ('pet_1',     'Pet parent',      'Adopt a pet',                         '🐾', 'pet',    1,    15),
    ('pet_5',     'Pet whisperer',   'Get your pet to level 5',             '🐶', 'pet',    5,    75),
    ('click_1k',  'Clicker',         'Earn 1,000 bits in Clicker',          '🖱️', 'bits',   1000, 10),
    ('click_100k','Click addict',    'Earn 100,000 bits in Clicker',        '🚀', 'bits',   100000, 75),
    ('req_1',     'Game scout',      'Request a game',                      '🎮', 'reqs',   1,    10)
  ) as t(key, title, descr, icon, stat, goal, reward);
$$;
revoke all on function public.hbu_ach_list() from public, anon, authenticated;

grant execute on function
  public.hbu_pet_get(text, text), public.hbu_pet_adopt(text, text, text, text), public.hbu_pet_feed(text, text),
  public.hbu_pet_play(text, text), public.hbu_pet_rename(text, text, text),
  public.hbu_clicker(text, text, integer, text, boolean),
  public.hbu_requests_get(text, text), public.hbu_request_post(text, text, text, text), public.hbu_request_vote(text, text, bigint),
  public.hbu_request_set(text, text, bigint, text), public.hbu_request_delete(text, text, bigint),
  public.hbu_achievements(text, text)
to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== avatars.sql ==========
-- Profile pictures. Run once in the Supabase SQL editor. No Edge Function change is needed.
-- An avatar is either a small image (a data: URL made by the site, about 96x96)
-- or a single emoji.

alter table public.accounts add column if not exists avatar text;

create or replace function public.hbu_set_avatar(p_username text, p_password text, p_avatar text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare who text; val text := nullif(trim(coalesce(p_avatar, '')), '');
begin
  who := public.hbu_login(p_username, p_password);
  if val is not null then
    if val like 'data:image/%;base64,%' then
      if length(val) > 30000 then raise exception 'That picture is too big'; end if;
      if val !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' then raise exception 'Unsupported picture'; end if;
    elsif char_length(val) > 8 or val ~ '[<>"''/\\]' then
      raise exception 'Invalid avatar';
    end if;
  end if;
  update accounts set avatar = val where username = who;
  return val;
end;
$$;

create or replace function public.hbu_avatars()
returns table (username text, avatar text)
language sql security definer set search_path = public as $$
  select a.username, a.avatar from accounts a where a.avatar is not null;
$$;

grant execute on function public.hbu_set_avatar(text, text, text), public.hbu_avatars() to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== leaderboard.sql ==========
-- HBU leaderboard. Run once in the Supabase SQL editor (after coins.sql).
create or replace function public.hbu_leaderboard()
returns table (username text, coins integer, avatar text) language sql security definer set search_path = public as $$
  select a.username, a.coins, a.avatar from accounts a order by a.coins desc, a.username limit 20;
$$;
grant execute on function public.hbu_leaderboard() to anon, authenticated;

-- ========== settings.sql ==========
-- Settings: blocking users and changing your username.
-- Run once in the Supabase SQL editor. No Edge Function change is needed.

alter table public.accounts add column if not exists blocked_users text[] not null default '{}';

create or replace function public.hbu_get_blocked(p_username text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; list text[];
begin
  who := public.hbu_login(p_username, p_password);
  select blocked_users into list from accounts where username = who;
  return to_jsonb(coalesce(list, '{}'));
end;
$$;

create or replace function public.hbu_set_block(p_username text, p_password text, p_target text, p_block boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; real_target text; list text[];
begin
  who := public.hbu_login(p_username, p_password);
  select username into real_target from accounts where lower(username) = lower(trim(p_target));
  if real_target is null then raise exception 'No user with that name'; end if;
  if lower(real_target) = lower(who) then raise exception 'You cannot block yourself'; end if;
  if p_block then
    update accounts set blocked_users = array_append(array_remove(blocked_users, lower(real_target)), lower(real_target))
     where username = who returning blocked_users into list;
  else
    update accounts set blocked_users = array_remove(blocked_users, lower(real_target))
     where username = who returning blocked_users into list;
  end if;
  return to_jsonb(list);
end;
$$;

-- Changing your name needs your current password. History follows your new name.
create or replace function public.hbu_rename(p_username text, p_password text, p_new text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare who text; new_name text := trim(p_new);
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) = 'rocky' then raise exception 'The admin account cannot be renamed'; end if;
  if new_name !~ '^[A-Za-z0-9_]{3,20}$' then
    raise exception 'Username must be 3-20 letters, numbers or underscores';
  end if;
  if lower(new_name) in ('everyone', 'mod-bot', 'modbot', 'rocky', 'admin') then
    raise exception 'That username is reserved';
  end if;
  if new_name = who then raise exception 'That is already your username'; end if;
  if exists (select 1 from accounts where lower(username) = lower(new_name) and lower(username) <> lower(who)) then
    raise exception 'That username is taken';
  end if;

  update accounts set username = new_name where username = who;
  update messages set "user" = new_name where "user" = who;
  update messages set receiver = new_name where receiver = who;
  update mod_log set username = new_name where username = who;
  update mod_log set receiver = new_name where receiver = who;
  update accounts set blocked_users = array_replace(blocked_users, lower(who), lower(new_name))
   where lower(who) = any(blocked_users);
  return new_name;
end;
$$;

grant execute on function
  public.hbu_get_blocked(text, text),
  public.hbu_set_block(text, text, text, boolean),
  public.hbu_rename(text, text, text)
to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== change-password.sql ==========
-- Change your own password from Settings. Run once in the Supabase SQL editor. Safe to run again. No Edge Function change.
-- Passwords are checked on every request, so changing it signs out every other open browser automatically.
create or replace function public.hbu_change_password(p_username text, p_password text, p_new text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if length(coalesce(p_new, '')) < 6 or length(p_new) > 100 then raise exception 'Password must be at least 6 characters'; end if;
  if p_new = p_password then raise exception 'Pick a different password than your old one'; end if;
  update accounts set password = crypt(p_new, gen_salt('bf')) where username = who;
end;
$$;
grant execute on function public.hbu_change_password(text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== password-reset.sql ==========
-- Owner password resets. Run once in the Supabase SQL editor (after accounts-and-dms.sql).
-- Rocky (owner app) allows a reset for a username. The next time someone tries to log in
-- with that username, the site lets them pick a new password. A reset works once and
-- expires after 48 hours. No Edge Function change is needed.

create table if not exists public.password_resets (
  username text primary key,
  requested_at timestamptz not null default now()
);
alter table public.password_resets enable row level security;
revoke all on public.password_resets from anon, authenticated;

create or replace function public.hbu_owner_check(p_username text, p_password text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Owner only'; end if;
end;
$$;

create or replace function public.hbu_owner_resets(p_username text, p_password text)
returns table (username text, requested_at timestamptz, expires_at timestamptz)
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.hbu_owner_check(p_username, p_password);
  delete from password_resets r where r.requested_at < now() - interval '48 hours';
  return query
    select r.username, r.requested_at, r.requested_at + interval '48 hours'
      from password_resets r order by r.requested_at desc;
end;
$$;

create or replace function public.hbu_owner_allow_reset(p_username text, p_password text, p_target text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare real_name text;
begin
  perform public.hbu_owner_check(p_username, p_password);
  select username into real_name from accounts where lower(username) = lower(trim(p_target));
  if real_name is null then raise exception 'No account called %', trim(p_target); end if;
  if lower(real_name) = 'rocky' then raise exception 'The owner account cannot be reset this way'; end if;
  insert into password_resets (username, requested_at) values (lower(real_name), now())
  on conflict (username) do update set requested_at = now();
  return real_name;
end;
$$;

create or replace function public.hbu_owner_cancel_reset(p_username text, p_password text, p_target text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.hbu_owner_check(p_username, p_password);
  delete from password_resets where username = lower(trim(p_target));
end;
$$;

-- Public: does this username have an open reset? (the login screen asks before checking a password)
create or replace function public.hbu_reset_pending(p_username text)
returns boolean language sql security definer set search_path = public as $$
  select exists (
    select 1 from password_resets
     where username = lower(trim(p_username)) and requested_at > now() - interval '48 hours'
  );
$$;

-- Public: set a new password, but only while the owner has allowed a reset for that username.
create or replace function public.hbu_reset_password(p_username text, p_new text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare real_name text;
begin
  if length(coalesce(p_new, '')) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  if not public.hbu_reset_pending(p_username) then
    raise exception 'No password reset is open for that username';
  end if;
  update accounts set password = crypt(p_new, gen_salt('bf'))
   where lower(username) = lower(trim(p_username)) and lower(username) <> 'rocky'
  returning username into real_name;
  if real_name is null then raise exception 'No password reset is open for that username'; end if;
  delete from password_resets where username = lower(trim(p_username));
  return real_name;
end;
$$;

grant execute on function
  public.hbu_owner_resets(text, text),
  public.hbu_owner_allow_reset(text, text, text),
  public.hbu_owner_cancel_reset(text, text, text),
  public.hbu_reset_pending(text),
  public.hbu_reset_password(text, text)
to anon, authenticated;
revoke execute on function public.hbu_owner_check(text, text) from anon, authenticated;

notify pgrst, 'reload schema';

-- ========== device-security.sql ==========
-- HBU2 device security and active-user presence.
-- Run in Supabase SQL Editor before deploying the updated Edge Function.
create table if not exists public.hbu_devices (
  device_id text primary key check (device_id ~ '^[a-f0-9-]{36}$'),
  banned boolean not null default false,
  ban_reason text,
  created_at timestamptz not null default now(),
  banned_at timestamptz
);
create table if not exists public.hbu_device_accounts (
  device_id text not null references public.hbu_devices(device_id) on delete cascade,
  username text not null,
  linked_at timestamptz not null default now(),
  primary key (device_id, username)
);
create index if not exists hbu_device_accounts_username_idx on public.hbu_device_accounts(lower(username));
create table if not exists public.hbu_presence (
  username text primary key,
  last_seen timestamptz not null default now()
);
alter table public.hbu_devices enable row level security;
alter table public.hbu_device_accounts enable row level security;
alter table public.hbu_presence enable row level security;

create or replace function public.hbu_device_signup_check(p_device_id text, p_username text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare used_count integer;
begin
  if coalesce(p_device_id, '') !~ '^[a-f0-9-]{36}$' then raise exception 'This browser could not identify its device. Refresh and try again.'; end if;
  insert into hbu_devices(device_id) values (p_device_id) on conflict do nothing;
  if exists (select 1 from hbu_devices where device_id = p_device_id and banned) then
    raise exception 'This device is blocked from creating or using HBU accounts.';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_device_id));
  select count(distinct username) into used_count from hbu_device_accounts where device_id = p_device_id;
  if not exists (select 1 from hbu_device_accounts where device_id = p_device_id and lower(username) = lower(p_username))
     and used_count >= 2 then
    raise exception 'This device has reached its limit of two HBU accounts.';
  end if;
end;
$$;

create or replace function public.hbu_device_attach(p_username text, p_password text, p_device_id text)
returns void language plpgsql security definer set search_path = public, extensions as $
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if coalesce(p_device_id, '') !~ '^[a-f0-9-]{36}

create or replace function public.hbu_owner_device_ban(p_username text, p_password text, p_target_username text, p_reason text default null)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text; affected integer;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can device-ban accounts.'; end if;
  update hbu_devices d set banned = true, ban_reason = left(coalesce(p_reason, 'Owner device ban'), 200), banned_at = now()
  where d.device_id in (
    select da.device_id from hbu_device_accounts da where lower(da.username) = lower(trim(p_target_username))
  );
  get diagnostics affected = row_count;
  if affected = 0 then raise exception 'No registered device was found for that username.'; end if;
  return affected;
end;
$$;

create or replace function public.hbu_presence_ping(p_username text, p_password text, p_device_id text default null)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text; n integer;
begin
  who := public.hbu_login(p_username, p_password);
  insert into hbu_presence(username, last_seen) values (who, now())
  on conflict (username) do update set last_seen = excluded.last_seen;
  delete from hbu_presence where last_seen < now() - interval '3 minutes';
  select count(*) into n from hbu_presence where last_seen >= now() - interval '2 minutes';
  return n;
end;
$$;

revoke all on function public.hbu_device_signup_check(text,text) from public;
revoke all on function public.hbu_device_attach(text,text,text) from public;
revoke all on function public.hbu_owner_device_ban(text,text,text,text) from public;
revoke all on function public.hbu_presence_ping(text,text,text) from public;
grant execute on function public.hbu_device_signup_check(text,text),
  public.hbu_device_attach(text,text,text),
  public.hbu_owner_device_ban(text,text,text,text),
  public.hbu_presence_ping(text,text,text) to anon, authenticated;
grant execute on function public.hbu_presence_ping(text,text,text) to service_role;
notify pgrst, 'reload schema';

-- ========== presence-service-role.sql ==========
-- Run after device-security.sql so the Edge Function can call this authenticated RPC.
do $$
begin
  if to_regprocedure('public.hbu_presence_ping(text,text,text)') is null then
    raise exception 'Install supabase/device-security.sql before presence-service-role.sql.';
  end if;
end;
$$;

grant execute on function public.hbu_presence_ping(text,text,text) to service_role;
notify pgrst, 'reload schema';

-- ========== commands.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Adds the settings table used by the /lock, /unlock and /slowmode commands.

create table if not exists public.chat_settings (
  key text primary key,
  value text not null
);
alter table public.chat_settings enable row level security;
revoke all on public.chat_settings from anon, authenticated;

notify pgrst, 'reload schema';

-- ========== mod-bot.sql ==========
-- Run once in the Supabase SQL editor, after accounts-and-dms.sql.
-- Adds chat bans and a moderation log, and forces all sending through the
-- send-message Edge Function (mod-bot) by locking the old hbu_send function.

alter table public.accounts add column if not exists banned_until timestamptz;
alter table public.accounts add column if not exists ban_reason text;

create table if not exists public.mod_log (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  username text,
  receiver text,
  original text,
  edited text,
  action text,
  reason text
);
alter table public.mod_log enable row level security;
revoke all on public.mod_log from anon, authenticated;

revoke execute on function public.hbu_send(text, text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_send(text, text, text, text) to service_role;

notify pgrst, 'reload schema';

-- Handy admin commands:
--   Unban:      update accounts set banned_until = null, ban_reason = null where username = 'someone';
--   Ban 1 week: update accounts set banned_until = now() + interval '7 days', ban_reason = 'reason' where username = 'someone';
--   Review:     select * from mod_log order by created_at desc limit 50;

-- ========== bot-abuse.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Lets moderators block a user from talking to mod-bot. mod-bot also blocks
-- people automatically after 3 spam attempts until a moderator restores them.

alter table public.accounts add column if not exists bot_banned boolean not null default false;
alter table public.accounts add column if not exists bot_strikes integer not null default 0;

notify pgrst, 'reload schema';

-- Handy admin commands:
--   List blocked:  select username from accounts where bot_banned;
--   Restore:       update accounts set bot_banned = false, bot_strikes = 0 where lower(username) = 'someone';

-- ========== word-filter.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Chat messages are no longer checked by AI. Instead, any word or phrase in this
-- table is replaced with *** (moderators add, edit and delete them in the chat's
-- admin panel).

create table if not exists public.banned_words (
  id bigint generated always as identity primary key,
  word text not null,
  created_by text,
  created_at timestamptz not null default now()
);
create unique index if not exists banned_words_word_key on public.banned_words (lower(word));

alter table public.banned_words enable row level security;
revoke all on public.banned_words from anon, authenticated;

-- A few starters. Edit or delete them from the admin panel.
insert into public.banned_words (word, created_by) values
  ('fuck', 'setup'), ('shit', 'setup'), ('bitch', 'setup'), ('asshole', 'setup'),
  ('dick', 'setup'), ('pussy', 'setup'), ('porn', 'setup'), ('cock', 'setup')
on conflict do nothing;

notify pgrst, 'reload schema';

-- ========== typing.sql ==========
-- "Someone is typing…" for the main chat. Run once in the Supabase SQL editor. No Edge Function change needed.

create table if not exists public.typing (
  username text primary key,
  at timestamptz not null default now()
);
alter table public.typing enable row level security;
revoke all on public.typing from anon, authenticated;

create or replace function public.hbu_typing_ping(p_username text, p_password text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  insert into typing (username, at) values (who, now())
  on conflict (username) do update set at = now();
end;
$$;

create or replace function public.hbu_typing_who(p_username text, p_password text)
returns table (username text)
language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  return query select t.username from typing t where t.at > now() - interval '4 seconds' and t.username <> who order by t.at desc limit 5;
end;
$$;

grant execute on function public.hbu_typing_ping(text, text), public.hbu_typing_who(text, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== notifications.sql ==========
-- Inbox summary for notifications and "most recent chat first" ordering.
-- Run once in the Supabase SQL editor. No Edge Function change is needed.

create or replace function public.hbu_inbox(p_username text, p_password text)
returns table (partner text, last_at timestamptz, last_user text, last_message text)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  select username into me from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if me is null then raise exception 'Wrong username or password'; end if;
  return query
    select distinct on (p)
           p, m.created_at, m."user", m.message
      from (
        select case when m2."user" = me then m2.receiver else m2."user" end as p, m2.id
          from messages m2
         where m2.receiver <> 'everyone' and (m2."user" = me or m2.receiver = me)
      ) x
      join messages m on m.id = x.id
     order by p, m.created_at desc;
end;
$$;

grant execute on function public.hbu_inbox(text, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== logs.sql ==========
-- Update logs. Run once in the Supabase SQL editor. Safe to run again. No Edge Function change.
create table if not exists public.update_logs (
  id bigint generated always as identity primary key,
  title text not null,
  body text not null default '',
  created_at timestamptz not null default now()
);
alter table public.update_logs enable row level security;

-- Everyone can read the logs (no login needed).
create or replace function public.hbu_logs_get() returns table (id bigint, title text, body text, created_at timestamptz)
language sql security definer set search_path = public as $$
  select l.id, l.title, l.body, l.created_at from update_logs l order by l.created_at desc, l.id desc limit 100;
$$;

-- Only rocky can add or remove logs.
create or replace function public.hbu_log_add(p_username text, p_password text, p_title text, p_body text)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare who text; t text := trim(coalesce(p_title, '')); b text := trim(coalesce(p_body, '')); new_id bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can add logs.'; end if;
  if length(t) < 1 or length(t) > 80 then raise exception 'Give the log a title (up to 80 characters).'; end if;
  if length(b) > 2000 then raise exception 'That log is too long (2000 characters max).'; end if;
  insert into update_logs (title, body) values (t, b) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hbu_log_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can remove logs.'; end if;
  delete from update_logs where id = p_id;
end;
$$;

grant execute on function public.hbu_logs_get(), public.hbu_log_add(text, text, text, text), public.hbu_log_delete(text, text, bigint) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== soft-delete.sql ==========
-- Deleted messages are hidden, not erased. Run once in the Supabase SQL editor. Safe to run again.
-- Redeploy the send-message Edge Function afterwards (Verify JWT off).
alter table public.messages add column if not exists deleted_at timestamptz;
alter table public.messages add column if not exists deleted_by text;

-- Hidden messages disappear for everyone reading the main chat.
drop policy if exists "read main chat" on public.messages;
create policy "read main chat" on public.messages for select using (receiver = 'everyone' and deleted_at is null);

create index if not exists messages_deleted_idx on public.messages (deleted_at desc) where deleted_at is not null;
notify pgrst, 'reload schema';

-- ========== chat-text-color.sql ==========
-- Optional per-message text colors for global chat.
-- Run once in the Supabase SQL editor.
alter table public.messages add column if not exists text_color text;
alter table public.messages drop constraint if exists messages_text_color_format;
alter table public.messages add constraint messages_text_color_format
  check (text_color is null or text_color ~ '^#[0-9A-Fa-f]{6}$');
notify pgrst, 'reload schema';

-- ========== message-archives.sql ==========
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

-- ========== role-policy-acceptance.sql ==========
-- HBU Staff Abuse & Consequences Policy acceptance.
-- Run once in the Supabase SQL Editor. Safe to run more than once.
-- Only the send-message Edge Function service role should read or write this table.

create table if not exists public.role_policy_acceptances (
  username text primary key,
  role_name text not null,
  policy_version text not null,
  accepted_at timestamptz not null default now()
);

alter table public.role_policy_acceptances enable row level security;
revoke all on public.role_policy_acceptances from anon, authenticated;
grant all on public.role_policy_acceptances to service_role;

create index if not exists role_policy_acceptances_version_idx
  on public.role_policy_acceptances (policy_version, role_name);

notify pgrst, 'reload schema';

-- ========== advertising.sql ==========
-- HBU direct advertising requests and approved home-screen ad.
-- Run once in the Supabase SQL editor. Deploy the updated send-message Edge Function
-- so the Owner app can review requests.

create table if not exists public.hbu_ad_requests (
  id bigint generated by default as identity primary key,
  advertiser_name text not null,
  contact text not null,
  image_data text not null,
  target_url text not null,
  duration_days integer not null check (duration_days between 1 and 30),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'expired')),
  requested_at timestamptz not null default now(),
  starts_at timestamptz,
  expires_at timestamptz,
  reviewed_at timestamptz,
  reviewed_by text,
  submitted_by text,
  ip_address text
);

alter table public.hbu_ad_requests add column if not exists submitted_by text;
alter table public.hbu_ad_requests add column if not exists ip_address text;

create index if not exists hbu_ad_requests_status_requested_idx
  on public.hbu_ad_requests (status, requested_at desc);
create index if not exists hbu_ad_requests_contact_requested_idx
  on public.hbu_ad_requests (lower(contact), requested_at desc);

alter table public.hbu_ad_requests enable row level security;
revoke all on public.hbu_ad_requests from anon, authenticated;
grant all on public.hbu_ad_requests to service_role;
grant usage, select on sequence public.hbu_ad_requests_id_seq to service_role;

create or replace function public.hbu_submit_ad(
  p_advertiser_name text,
  p_contact text,
  p_image_data text,
  p_target_url text,
  p_duration_days integer
)
returns bigint
language plpgsql
security definer
set search_path = public, extensions
as $$
declare new_id bigint;
begin
  if length(trim(coalesce(p_advertiser_name, ''))) < 2
     or length(trim(p_advertiser_name)) > 60 then
    raise exception 'Enter an advertiser or business name (2-60 characters).';
  end if;
  if length(trim(coalesce(p_contact, ''))) < 3
     or length(trim(p_contact)) > 160 then
    raise exception 'Enter contact information (3-160 characters).';
  end if;
  if p_image_data is null
     or length(p_image_data) > 900000
     or p_image_data !~ '^data:image/(png|jpeg|webp|gif);base64,[A-Za-z0-9+/]+=*$' then
    raise exception 'Upload a PNG, JPG, WEBP, or GIF image no larger than 650 KB.';
  end if;
  if p_target_url is null
     or length(p_target_url) > 2048
     or p_target_url !~ '^https://[^[:space:]]+$' then
    raise exception 'The ad destination must be a valid HTTPS link.';
  end if;
  if p_duration_days is null or p_duration_days < 1 or p_duration_days > 30 then
    raise exception 'Choose an ad duration from 1 to 30 days.';
  end if;
  if (select count(*) from public.hbu_ad_requests
      where lower(contact) = lower(trim(p_contact))
        and requested_at > now() - interval '24 hours') >= 3 then
    raise exception 'This contact has already submitted 3 requests in the last 24 hours.';
  end if;

  insert into public.hbu_ad_requests
    (advertiser_name, contact, image_data, target_url, duration_days)
  values
    (trim(p_advertiser_name), trim(p_contact), p_image_data, trim(p_target_url), p_duration_days)
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hbu_get_active_ad()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare result jsonb;
begin
  select jsonb_build_object(
    'id', id,
    'advertiser_name', advertiser_name,
    'image_data', image_data,
    'target_url', target_url,
    'starts_at', starts_at,
    'expires_at', expires_at
  )
  into result
  from public.hbu_ad_requests
  where status = 'approved'
    and starts_at <= now()
    and expires_at > now()
  order by starts_at desc, id desc
  limit 1;
  return result;
end;
$$;

revoke all on function public.hbu_submit_ad(text, text, text, text, integer) from public;
revoke all on function public.hbu_get_active_ad() from public;
revoke execute on function public.hbu_submit_ad(text, text, text, text, integer) from anon, authenticated;
grant execute on function public.hbu_get_active_ad() to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== altcha.sql ==========
-- Run after deploying send-message with ALTCHA signup verification.
-- Set ALTCHA_HMAC_SECRET in the Edge Function secrets before enabling signup.
create table if not exists public.hbu_altcha_used_challenges (
  signature text primary key,
  expires_at timestamptz not null
);

alter table public.hbu_altcha_used_challenges enable row level security;
revoke all on public.hbu_altcha_used_challenges from public, anon, authenticated;
grant select, insert, delete on public.hbu_altcha_used_challenges to service_role;

-- Route account creation through send-message so it can verify ALTCHA.
revoke execute on function public.hbu_signup(text, text, text) from anon, authenticated, public;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- ========== image-verification.sql ==========
-- Run before deploying send-message with image signup verification.
create table if not exists public.hbu_image_challenges (
  id uuid primary key,
  answer_signature text not null,
  expires_at timestamptz not null
);

alter table public.hbu_image_challenges enable row level security;
revoke all on public.hbu_image_challenges from public, anon, authenticated;
grant select, insert, delete on public.hbu_image_challenges to service_role;

-- Account creation must remain behind the Edge Function.
revoke execute on function public.hbu_signup(text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- ========== platformer-rooms.sql ==========
-- Online multiplayer rooms for the platformer.
-- Room membership is enforced by the Edge Function using hashed, per-seat tokens.
-- Browser clients must never access this table directly.
create table if not exists public.platformer_rooms (
  room_code text primary key check (room_code ~ '^[A-Z0-9]{6}$'),
  is_public boolean not null default false,
  level_name text not null,
  level_data jsonb not null,
  status text not null default 'waiting' check (status in ('waiting','playing','closed')),
  host_token_hash text not null,
  guest_token_hash text,
  host_state jsonb not null default '{}'::jsonb,
  guest_state jsonb not null default '{}'::jsonb,
  host_seen_at timestamptz not null default now(),
  guest_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '2 hours')
);

alter table public.platformer_rooms enable row level security;
revoke all on table public.platformer_rooms from anon, authenticated;
grant all on table public.platformer_rooms to service_role;

-- ========== hbu-survival.sql ==========
-- HBU Survival shared-world multiplayer and player saves.
-- Run this once in Supabase SQL Editor AFTER supabase/accounts-and-dms.sql.
-- The browser calls this only through the HBU2 Cloudflare gateway.

DO $$
BEGIN
  IF to_regprocedure('public.hbu_login(text,text)') IS NULL THEN
    RAISE EXCEPTION 'Install supabase/accounts-and-dms.sql before hbu-survival.sql; public.hbu_login(text,text) is missing.';
  END IF;
END;
$$;

CREATE TABLE IF NOT EXISTS public.hbu_survival_players (
  username text PRIMARY KEY,
  x double precision NOT NULL DEFAULT 1200,
  y double precision NOT NULL DEFAULT 900,
  yaw double precision NOT NULL DEFAULT 0,
  health numeric NOT NULL DEFAULT 100,
  hunger numeric NOT NULL DEFAULT 100,
  thirst numeric NOT NULL DEFAULT 100,
  inventory jsonb NOT NULL DEFAULT '{"wood":0,"stone":0,"berries":0,"fiber":0}'::jsonb,
  crafted jsonb NOT NULL DEFAULT '{"axe":0,"pickaxe":0,"torch":0,"hammer":0,"walls":0}'::jsonb,
  last_seen timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hbu_survival_players_inventory_object CHECK (jsonb_typeof(inventory) = 'object'),
  CONSTRAINT hbu_survival_players_crafted_object CHECK (jsonb_typeof(crafted) = 'object')
);

CREATE INDEX IF NOT EXISTS hbu_survival_players_last_seen_idx
  ON public.hbu_survival_players (last_seen DESC);

-- Separate existing first-time accounts that were previously stacked at the
-- shared default spawn. The coordinates are stable for each username.
WITH default_spawn_players AS (
  SELECT username, row_number() OVER (ORDER BY username) - 1 AS spawn_slot
  FROM public.hbu_survival_players
  WHERE x = 1200 AND y = 900
)
UPDATE public.hbu_survival_players AS player
SET
  x = 1200 + ((default_spawn_players.spawn_slot % 9) - 4) * 72,
  y = 900 + ((default_spawn_players.spawn_slot / 9) - 4) * 72,
  updated_at = now()
FROM default_spawn_players
WHERE player.username = default_spawn_players.username;

CREATE TABLE IF NOT EXISTS public.hbu_survival_world (
  world_id text PRIMARY KEY DEFAULT 'greenwild' CHECK (world_id = 'greenwild'),
  removed text[] NOT NULL DEFAULT '{}',
  camps jsonb NOT NULL DEFAULT '[]'::jsonb,
  walls jsonb NOT NULL DEFAULT '[]'::jsonb,
  world_minutes numeric NOT NULL DEFAULT 480,
  day integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hbu_survival_world_camps_array CHECK (jsonb_typeof(camps) = 'array'),
  CONSTRAINT hbu_survival_world_walls_array CHECK (jsonb_typeof(walls) = 'array')
);

INSERT INTO public.hbu_survival_world (world_id)
VALUES ('greenwild')
ON CONFLICT (world_id) DO NOTHING;

ALTER TABLE public.hbu_survival_players ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.hbu_survival_world ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hbu_survival_players FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.hbu_survival_world FROM PUBLIC, anon, authenticated;

-- Converts only small, non-negative integer strings and ignores unexpected values.
CREATE OR REPLACE FUNCTION public.hbu_survival_safe_count(p_data jsonb, p_key text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog
AS $$
  SELECT CASE
    WHEN COALESCE(p_data ->> p_key, '') ~ '^[0-9]{1,6}$'
      THEN LEAST(999999, (p_data ->> p_key)::integer)
    ELSE 0
  END;
$$;
REVOKE ALL ON FUNCTION public.hbu_survival_safe_count(jsonb, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.hbu_survival_sync(
  p_username text,
  p_password text,
  p_initialize boolean,
  p_leave boolean,
  p_x double precision,
  p_y double precision,
  p_yaw double precision,
  p_health numeric,
  p_hunger numeric,
  p_thirst numeric,
  p_inventory jsonb,
  p_crafted jsonb,
  p_removed text[],
  p_camps jsonb,
  p_walls jsonb,
  p_world_minutes numeric,
  p_day integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_username text;
  v_inventory jsonb;
  v_crafted jsonb;
  v_self public.hbu_survival_players%ROWTYPE;
  v_world public.hbu_survival_world%ROWTYPE;
  v_players jsonb;
  v_spawn_hash bigint;
  v_spawn_x double precision;
  v_spawn_y double precision;
BEGIN
  -- Authenticate every call against the existing HBU2 account table.
  SELECT public.hbu_login(p_username, p_password) INTO v_username;
  IF v_username IS NULL THEN
    RAISE EXCEPTION 'Wrong username or password';
  END IF;

  IF jsonb_typeof(COALESCE(p_inventory, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(COALESCE(p_crafted, '{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'Invalid survivor inventory data';
  END IF;
  IF jsonb_typeof(COALESCE(p_camps, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid campfire data';
  END IF;
  IF jsonb_array_length(COALESCE(p_camps, '[]'::jsonb)) > 500 THEN
    RAISE EXCEPTION 'Too many campfires';
  END IF;
  IF jsonb_typeof(COALESCE(p_walls, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid building data';
  END IF;
  IF jsonb_array_length(COALESCE(p_walls, '[]'::jsonb)) > 500 THEN
    RAISE EXCEPTION 'Too many walls';
  END IF;
  IF COALESCE(array_length(p_removed, 1), 0) > 5000 THEN
    RAISE EXCEPTION 'Too many removed resources';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(COALESCE(p_removed, '{}'::text[])) AS items(item)
    WHERE item !~ '^[A-Za-z0-9_-]{1,64}$'
  ) THEN
    RAISE EXCEPTION 'Invalid resource identifier';
  END IF;

  v_inventory := jsonb_build_object(
    'wood', public.hbu_survival_safe_count(p_inventory, 'wood'),
    'stone', public.hbu_survival_safe_count(p_inventory, 'stone'),
    'berries', public.hbu_survival_safe_count(p_inventory, 'berries'),
    'fiber', public.hbu_survival_safe_count(p_inventory, 'fiber')
  );
  v_crafted := jsonb_build_object(
    'axe', public.hbu_survival_safe_count(p_crafted, 'axe'),
    'pickaxe', public.hbu_survival_safe_count(p_crafted, 'pickaxe'),
    'torch', public.hbu_survival_safe_count(p_crafted, 'torch'),
    'hammer', public.hbu_survival_safe_count(p_crafted, 'hammer'),
    'walls', public.hbu_survival_safe_count(p_crafted, 'walls')
  );

  -- The first request for an account creates its save. Later initialization
  -- requests preserve the server save and only refresh online presence.
  IF COALESCE(p_initialize, false) THEN
    -- Allocate a nearby free grid cell so new accounts do not overlap.
    -- The transaction lock prevents two simultaneous first joins selecting
    -- the same cell.
    PERFORM pg_advisory_xact_lock(hashtext('hbu_survival_spawn'));
    v_spawn_hash := abs(hashtext(lower(v_username))::bigint);
    SELECT
      1200 + ((slots.slot % 9) - 4) * 72,
      900 + ((slots.slot / 9) - 4) * 72
    INTO v_spawn_x, v_spawn_y
    FROM generate_series(0, 80) AS slots(slot)
    WHERE NOT EXISTS (
      SELECT 1
      FROM public.hbu_survival_players AS existing
      WHERE abs(existing.x - (1200 + ((slots.slot % 9) - 4) * 72)) < 36
        AND abs(existing.y - (900 + ((slots.slot / 9) - 4) * 72)) < 36
    )
    ORDER BY mod(slots.slot + v_spawn_hash, 81)
    LIMIT 1;

    IF v_spawn_x IS NULL OR v_spawn_y IS NULL THEN
      RAISE EXCEPTION 'The shared world has no available survivor spawn positions';
    END IF;

    INSERT INTO public.hbu_survival_players (
      username, x, y, yaw, health, hunger, thirst, inventory, crafted, last_seen, updated_at
    ) VALUES (
      v_username,
      v_spawn_x,
      v_spawn_y,
      GREATEST(-100000, LEAST(100000, COALESCE(p_yaw, 0))),
      GREATEST(0, LEAST(100, COALESCE(p_health, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_hunger, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_thirst, 100))),
      v_inventory, v_crafted, now(), now()
    )
    ON CONFLICT (username) DO UPDATE SET last_seen = now();
  ELSE
    INSERT INTO public.hbu_survival_players (
      username, x, y, yaw, health, hunger, thirst, inventory, crafted, last_seen, updated_at
    ) VALUES (
      v_username,
      GREATEST(-100000, LEAST(100000, COALESCE(p_x, 1200))),
      GREATEST(-100000, LEAST(100000, COALESCE(p_y, 900))),
      GREATEST(-100000, LEAST(100000, COALESCE(p_yaw, 0))),
      GREATEST(0, LEAST(100, COALESCE(p_health, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_hunger, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_thirst, 100))),
      v_inventory, v_crafted,
      CASE WHEN COALESCE(p_leave, false) THEN now() - interval '1 hour' ELSE now() END,
      now()
    )
    ON CONFLICT (username) DO UPDATE SET
      x = EXCLUDED.x,
      y = EXCLUDED.y,
      yaw = EXCLUDED.yaw,
      health = EXCLUDED.health,
      hunger = EXCLUDED.hunger,
      thirst = EXCLUDED.thirst,
      inventory = EXCLUDED.inventory,
      crafted = EXCLUDED.crafted,
      last_seen = EXCLUDED.last_seen,
      updated_at = now();
  END IF;

  -- Shared-world changes are merged, never replaced by one browser's snapshot.
  INSERT INTO public.hbu_survival_world (
    world_id, removed, camps, walls, world_minutes, day, updated_at
  ) VALUES (
    'greenwild',
    COALESCE(p_removed, '{}'::text[]),
    COALESCE(p_camps, '[]'::jsonb),
    COALESCE(p_walls, '[]'::jsonb),
    GREATEST(0, LEAST(1439, COALESCE(p_world_minutes, 480))),
    GREATEST(1, LEAST(1000000, COALESCE(p_day, 1))),
    now()
  )
  ON CONFLICT (world_id) DO UPDATE SET
    removed = (
      SELECT COALESCE(array_agg(DISTINCT resource_id ORDER BY resource_id), '{}'::text[])
      FROM unnest(public.hbu_survival_world.removed || EXCLUDED.removed) AS merged_ids(resource_id)
    ),
    camps = (
      SELECT COALESCE(jsonb_agg(value), '[]'::jsonb)
      FROM (SELECT DISTINCT value FROM jsonb_array_elements(public.hbu_survival_world.camps || EXCLUDED.camps) AS entries(value)) merged
    ),
    walls = (
      SELECT COALESCE(jsonb_agg(value), '[]'::jsonb)
      FROM (SELECT DISTINCT value FROM jsonb_array_elements(public.hbu_survival_world.walls || EXCLUDED.walls) AS entries(value)) merged
    ),
    world_minutes = EXCLUDED.world_minutes,
    day = GREATEST(public.hbu_survival_world.day, EXCLUDED.day),
    updated_at = now();

  SELECT * INTO v_self
  FROM public.hbu_survival_players
  WHERE username = v_username;

  SELECT * INTO v_world
  FROM public.hbu_survival_world
  WHERE world_id = 'greenwild';

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'name', player.username,
        'x', player.x,
        'y', player.y,
        'yaw', player.yaw,
        'last_seen', player.last_seen
      ) ORDER BY player.username
    ),
    '[]'::jsonb
  ) INTO v_players
  FROM (
    SELECT username, x, y, yaw, last_seen
    FROM public.hbu_survival_players
    WHERE last_seen > now() - interval '90 seconds'
    ORDER BY last_seen DESC
    LIMIT 60
  ) AS player;

  RETURN jsonb_build_object(
    'self', jsonb_build_object(
      'x', v_self.x,
      'y', v_self.y,
      'yaw', v_self.yaw,
      'health', v_self.health,
      'hunger', v_self.hunger,
      'thirst', v_self.thirst,
      'inventory', v_self.inventory,
      'crafted', v_self.crafted
    ),
    'world', jsonb_build_object(
      'removed', to_jsonb(v_world.removed),
      'camps', v_world.camps,
      'walls', v_world.walls,
      'world_minutes', v_world.world_minutes,
      'day', v_world.day
    ),
    'players', v_players
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hbu_survival_sync(
  text, text, boolean, boolean, double precision, double precision, double precision,
  numeric, numeric, numeric, jsonb, jsonb, text[], jsonb, jsonb, numeric, integer
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hbu_survival_sync(
  text, text, boolean, boolean, double precision, double precision, double precision,
  numeric, numeric, numeric, jsonb, jsonb, text[], jsonb, jsonb, numeric, integer
) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- ========== whats-new.sql ==========
-- Per-account dismissal state for the HBU What's New announcement.
-- Run once in the Supabase SQL editor.

create table if not exists public.hbu_whats_new_dismissals (
  username text primary key,
  notice_id text not null,
  dismissed_at timestamptz not null default now()
);

alter table public.hbu_whats_new_dismissals enable row level security;
revoke all on public.hbu_whats_new_dismissals from anon, authenticated;
grant all on public.hbu_whats_new_dismissals to service_role;

create or replace function public.hbu_whats_new_status(
  p_username text,
  p_password text,
  p_notice_id text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  who text;
  saved_notice text;
begin
  who := public.hbu_login(p_username, p_password);
  if p_notice_id is null or length(trim(p_notice_id)) < 1 or length(trim(p_notice_id)) > 80 then
    raise exception 'Invalid announcement identifier.';
  end if;
  select notice_id into saved_notice
    from public.hbu_whats_new_dismissals
    where username = who;
  return jsonb_build_object('show', saved_notice is distinct from p_notice_id);
end;
$$;

create or replace function public.hbu_whats_new_dismiss(
  p_username text,
  p_password text,
  p_notice_id text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if p_notice_id is null or length(trim(p_notice_id)) < 1 or length(trim(p_notice_id)) > 80 then
    raise exception 'Invalid announcement identifier.';
  end if;
  insert into public.hbu_whats_new_dismissals (username, notice_id, dismissed_at)
  values (who, p_notice_id, now())
  on conflict (username) do update
    set notice_id = excluded.notice_id, dismissed_at = excluded.dismissed_at;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.hbu_whats_new_status(text, text, text) from public;
revoke all on function public.hbu_whats_new_dismiss(text, text, text) from public;
grant execute on function public.hbu_whats_new_status(text, text, text) to anon, authenticated;
grant execute on function public.hbu_whats_new_dismiss(text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== security-hardening.sql ==========
-- HBU2 SECURITY HARDENING (migration 1)
-- Run this file ONCE in Supabase Dashboard -> SQL Editor before deploying
-- the updated send-message Edge Function.
-- Limits are isolated per account + action. One user cannot consume another
-- user's quota. IP limits for Edge Function actions are stored separately.

create table if not exists public.hbu_edge_rate_buckets (
  subject text not null,
  action text not null,
  window_start bigint not null,
  hits integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (subject, action, window_start)
);

create table if not exists public.hbu_write_events (
  id bigint generated always as identity primary key,
  actor text not null,
  action text not null,
  created_at timestamptz not null default now()
);
create index if not exists hbu_write_events_actor_action_time_idx
  on public.hbu_write_events (lower(actor), action, created_at desc);

alter table public.hbu_edge_rate_buckets enable row level security;
alter table public.hbu_write_events enable row level security;
revoke all on public.hbu_edge_rate_buckets, public.hbu_write_events from public, anon, authenticated;
grant select, insert, update, delete on public.hbu_edge_rate_buckets to service_role;
grant select, insert on public.hbu_write_events to service_role;
grant usage, select on sequence public.hbu_write_events_id_seq to service_role;

-- Atomic fixed-window limiter for trusted Edge Function calls. Returns false
-- instead of raising, so rejected attempts are committed and counted.
create or replace function public.hbu_edge_rate_limit(
  p_subject text,
  p_action text,
  p_limit integer,
  p_window_seconds integer
) returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  bucket bigint;
  current_hits integer;
  clean_subject text := left(coalesce(nullif(trim(p_subject), ''), 'unknown'), 160);
  clean_action text := left(coalesce(nullif(trim(p_action), ''), 'unknown'), 80);
  max_hits integer := greatest(1, least(coalesce(p_limit, 1), 10000));
  window_size integer := greatest(1, least(coalesce(p_window_seconds, 60), 86400));
begin
  bucket := floor(extract(epoch from clock_timestamp()) / window_size)::bigint * window_size;
  delete from public.hbu_edge_rate_buckets
   where subject = clean_subject and action = clean_action
     and window_start < bucket - (window_size * 2);
  perform pg_advisory_xact_lock(hashtextextended(clean_subject || ':' || clean_action || ':' || bucket::text, 0));
  insert into public.hbu_edge_rate_buckets as existing(subject, action, window_start, hits, updated_at)
  values (clean_subject, clean_action, bucket, 1, now())
  on conflict (subject, action, window_start)
  do update set hits = least(existing.hits + 1, max_hits + 1), updated_at = now()
  returning hits into current_hits;
  return current_hits <= max_hits;
end;
$$;
revoke all on function public.hbu_edge_rate_limit(text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.hbu_edge_rate_limit(text, text, integer, integer) to service_role;

-- Trigger-based limits apply even when a copied client calls PostgREST directly
-- instead of going through the Edge Function. Successful writes are recorded.
create or replace function public.hbu_guard_write_rate()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_name text;
  action_name text := tg_argv[1];
  max_hits integer := tg_argv[2]::integer;
  window_seconds integer := tg_argv[3]::integer;
  recent_hits integer;
begin
  actor_name := lower(trim(coalesce(to_jsonb(new)->>tg_argv[0], '')));
  if actor_name = '' then
    raise exception 'A valid account is required for this action.' using errcode = '22023';
  end if;
  -- Serialize concurrent requests for the same user/action before counting.
  perform pg_advisory_xact_lock(hashtextextended(actor_name || ':' || action_name, 0));
  if tg_when = 'BEFORE' then
    select count(*)::integer into recent_hits
      from public.hbu_write_events
     where lower(actor) = actor_name
       and action = action_name
       and created_at > now() - make_interval(secs => window_seconds);
    if recent_hits >= max_hits then
      raise exception 'You are doing this too quickly. Please wait a little and try again.'
        using errcode = 'P0001', detail = 'HBU_RATE_LIMIT';
    end if;
    return new;
  end if;
  insert into public.hbu_write_events(actor, action) values (actor_name, action_name);
  return new;
end;
$$;
revoke all on function public.hbu_guard_write_rate() from public, anon, authenticated;

-- Account coin debits (bets, purchases, transfers) are limited separately.
-- Incoming transfers do not consume the recipient's quota.
create or replace function public.hbu_guard_coin_debit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_name text := lower(trim(coalesce(new.username, '')));
  recent_hits integer;
begin
  if old.coins is null or new.coins is null or new.coins >= old.coins then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(actor_name || ':coin_debit', 0));
  if tg_when = 'BEFORE' then
    select count(*)::integer into recent_hits
      from public.hbu_write_events
     where lower(actor) = actor_name
       and action = 'coin_debit'
       and created_at > now() - interval '1 minute';
    if recent_hits >= 30 then
      raise exception 'Too many coin transactions. Please wait a minute and try again.'
        using errcode = 'P0001', detail = 'HBU_RATE_LIMIT';
    end if;
    return new;
  end if;
  insert into public.hbu_write_events(actor, action) values (actor_name, 'coin_debit');
  return new;
end;
$$;
revoke all on function public.hbu_guard_coin_debit() from public, anon, authenticated;

-- Remove prior copies so this migration is safe to rerun.
do $$
declare item record;
begin
  for item in select * from (values
    ('accounts', 'username', 'signup', 3, 3600, 'INSERT'),
    ('messages', 'user', 'chat_message', 10, 30, 'INSERT'),
    ('social_posts', 'author', 'social_post', 3, 600, 'INSERT'),
    ('social_likes', 'username', 'social_like', 40, 60, 'INSERT'),
    ('social_follows', 'follower', 'social_follow', 20, 600, 'INSERT'),
    ('poll_votes', 'username', 'poll_vote', 12, 60, 'INSERT OR UPDATE'),
    ('shared_links', 'posted_by', 'shared_link', 5, 3600, 'INSERT'),
    ('user_apps', 'owner', 'app_save', 12, 60, 'INSERT OR UPDATE'),
    ('app_installs', 'username', 'app_install', 30, 60, 'INSERT'),
    ('game_requests', 'requested_by', 'game_request', 3, 600, 'INSERT'),
    ('game_request_votes', 'username', 'game_request_vote', 30, 60, 'INSERT'),
    ('custom_nameplates', 'username', 'custom_nameplate', 5, 3600, 'INSERT OR UPDATE')
  ) as v(table_name, actor_column, action_name, max_hits, window_seconds, operations)
  loop
    if to_regclass('public.' || item.table_name) is not null then
      execute format('drop trigger if exists hbu_rate_%I_before on public.%I', item.action_name, item.table_name);
      execute format('drop trigger if exists hbu_rate_%I_after on public.%I', item.action_name, item.table_name);
      execute format(
        'create trigger %I before %s on public.%I for each row execute function public.hbu_guard_write_rate(%L, %L, %L, %L)',
        'hbu_rate_' || item.action_name || '_before', item.operations, item.table_name,
        item.actor_column, item.action_name, item.max_hits, item.window_seconds
      );
      execute format(
        'create trigger %I after %s on public.%I for each row execute function public.hbu_guard_write_rate(%L, %L, %L, %L)',
        'hbu_rate_' || item.action_name || '_after', item.operations, item.table_name,
        item.actor_column, item.action_name, item.max_hits, item.window_seconds
      );
    end if;
  end loop;
end;
$$;

-- Enforce RLS on sensitive tables if present, even if a previous setup missed it.
do $$
declare table_name text;
begin
  foreach table_name in array array[
    'accounts', 'messages', 'social_posts', 'social_likes', 'social_follows',
    'polls', 'poll_votes', 'shared_links', 'user_apps', 'app_installs',
    'ai_credits', 'app_purchases', 'custom_nameplates', 'game_requests',
    'game_request_votes', 'pets', 'clicker', 'quest_progress', 'typing'
  ] loop
    if to_regclass('public.' || table_name) is not null then
      execute format('alter table public.%I enable row level security', table_name);
    end if;
  end loop;
end;
$$;

-- Limit only debits. A transfer recipient's incoming coins do not consume quota.
do $$
begin
  if to_regclass('public.accounts') is not null then
    drop trigger if exists hbu_coin_debit_before on public.accounts;
    drop trigger if exists hbu_coin_debit_after on public.accounts;
    create trigger hbu_coin_debit_before before update of coins on public.accounts
      for each row execute function public.hbu_guard_coin_debit();
    create trigger hbu_coin_debit_after after update of coins on public.accounts
      for each row execute function public.hbu_guard_coin_debit();
  end if;
end;
$$;

-- The website already authenticates through send-message. Do not let copied
-- static clients brute-force passwords by calling hbu_login directly.
revoke execute on function public.hbu_login(text, text) from public, anon, authenticated;
grant execute on function public.hbu_login(text, text) to service_role;
revoke execute on function public.hbu_signup(text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- Keep sensitive tables inaccessible to direct browser writes. Their approved
-- RPCs / Edge Function paths perform authentication and validation.
revoke insert, update, delete on public.messages from public, anon, authenticated;
revoke all on public.accounts from public, anon, authenticated;
revoke all on public.social_posts, public.social_likes, public.social_follows from public, anon, authenticated;
revoke all on public.polls, public.poll_votes from public, anon, authenticated;
revoke all on public.shared_links from public, anon, authenticated;
revoke all on public.user_apps, public.app_installs, public.ai_credits, public.app_purchases from public, anon, authenticated;

-- Useful monitoring queries (run manually in SQL Editor):
-- Most active successful writes in the last hour:
-- select actor, action, count(*) as writes from public.hbu_write_events
-- where created_at > now() - interval '1 hour' group by actor, action order by writes desc;
-- Edge rate-limit buckets active in the last day:
-- select subject, action, sum(hits) as attempts from public.hbu_edge_rate_buckets
-- where window_start > extract(epoch from now() - interval '1 day')::bigint
-- group by subject, action order by attempts desc;
-- Cleanup old monitoring data (run periodically):
-- delete from public.hbu_write_events where created_at < now() - interval '30 days';
-- delete from public.hbu_edge_rate_buckets where window_start < extract(epoch from now() - interval '2 days')::bigint;

notify pgrst, 'reload schema';

-- ========== gateway-lockdown.sql ==========
-- HBU2 gateway lockdown
-- Installs a database-side gate for Supabase Data API (PostgREST).
-- Only the Cloudflare Worker should possess the raw HBU_GATEWAY_TOKEN.
-- The send-message Edge Function checks that same secret independently.
-- This script stores only the SHA-256 hash, never the raw token.
--
-- Before running: set HBU_GATEWAY_TOKEN as a SECRET in both:
--   1) Cloudflare Worker "hbu2" > Settings > Variables and Secrets
--   2) Supabase > Edge Functions > Secrets
-- Use the exact same 64-character hex value in both locations.

create schema if not exists private;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists private.hbu_gateway_config (
  singleton boolean primary key default true check (singleton),
  token_sha256 text not null check (token_sha256 ~ '^[0-9a-f]{64}$'),
  updated_at timestamptz not null default now()
);

revoke all on schema private from public, anon, authenticated;
revoke all on private.hbu_gateway_config from public, anon, authenticated, service_role;

-- Combined migration: preserve the existing gateway token hash checked by the preflight.

create or replace function public.hbu_require_gateway_token()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions
as $$
declare
  claims jsonb;
  request_role text;
  request_headers jsonb;
  supplied_token text;
  expected_hash text;
begin
  claims := coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    '{}'::jsonb
  );

  request_role := coalesce(
    nullif(current_setting('request.jwt.claim.role', true), ''),
    claims ->> 'role',
    ''
  );

  -- Trusted Edge Functions use the service_role key and are server-side.
  if request_role = 'service_role' then
    return;
  end if;

  request_headers := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb,
    '{}'::jsonb
  );
  supplied_token := request_headers ->> 'x-hbu-gateway-token';

  select token_sha256
    into expected_hash
    from private.hbu_gateway_config
   where singleton = true;

  if supplied_token is null
     or length(supplied_token) <> 64
     or expected_hash is null
     or encode(digest(convert_to(supplied_token, 'UTF8'), 'sha256'), 'hex') <> expected_hash
  then
    raise sqlstate 'PGRST'
      using
        message = json_build_object(
          'code', 'HBU_GATEWAY_REQUIRED',
          'message', 'HBU2 gateway authorization required',
          'details', null,
          'hint', null
        )::text,
        detail = json_build_object(
          'status', 403,
          'status_text', 'Forbidden',
          'headers', '{}'::json
        )::text;
  end if;
end;
$$;

revoke all on function public.hbu_require_gateway_token() from public;
grant execute on function public.hbu_require_gateway_token() to anon, authenticated, service_role;

alter role authenticator
  set pgrst.db_pre_request = 'public.hbu_require_gateway_token';

notify pgrst, 'reload config';

-- Verification after install:
-- SELECT current_setting('pgrst.db_pre_request', true);
-- Direct REST requests without the token should return HTTP 403.
-- Requests through https://hbu2.schooogle.workers.dev should continue working.

-- ========== ad-expiry-cleanup ==========
create extension if not exists pg_cron with schema pg_catalog;

create index if not exists hbu_ad_requests_expiry_idx
  on public.hbu_ad_requests (expires_at) where status = 'approved';

create or replace function public.hbu_delete_expired_ads()
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare removed integer;
begin
  delete from public.hbu_ad_requests
  where status = 'expired' or (status = 'approved' and expires_at <= now());
  get diagnostics removed = row_count;
  return removed;
end;
$$;
revoke all on function public.hbu_delete_expired_ads() from public, anon, authenticated;

select public.hbu_delete_expired_ads();
select cron.schedule('hbu-ad-expiry-cleanup', '* * * * *', 'select public.hbu_delete_expired_ads();');

-- ========== signup-announcements.sql ==========
create or replace function public.hbu_announce_signup()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare owner_name text;
begin
  insert into public.messages ("user", receiver, message)
  values ('mod-bot', 'everyone', new.username || ' just joined!');
  select username into owner_name from public.accounts where lower(username) = 'rocky';
  if owner_name is not null then
    insert into public.messages ("user", receiver, message)
    values ('mod-bot', owner_name, new.username || ' just joined!');
  end if;
  return new;
end;
$$;
revoke all on function public.hbu_announce_signup() from public, anon, authenticated;
drop trigger if exists hbu_announce_signup on public.accounts;
create trigger hbu_announce_signup after insert on public.accounts
for each row execute function public.hbu_announce_signup();

commit;
 then
    raise exception 'Device verification is required. Refresh the page and log in again.';
  end if;

  insert into hbu_devices(device_id) values (p_device_id) on conflict do nothing;
  if exists (select 1 from hbu_devices where device_id = p_device_id and banned) then
    raise exception 'This device is blocked from using HBU accounts.';
  end if;

  -- Existing accounts can load messages and use their account on additional devices.
  -- The separate hbu_device_signup_check still limits account creation to two accounts per device.
  insert into hbu_device_accounts(device_id, username) values (p_device_id, who) on conflict do nothing;
end;
$;

create or replace function public.hbu_owner_device_ban(p_username text, p_password text, p_target_username text, p_reason text default null)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text; affected integer;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can device-ban accounts.'; end if;
  update hbu_devices d set banned = true, ban_reason = left(coalesce(p_reason, 'Owner device ban'), 200), banned_at = now()
  where d.device_id in (
    select da.device_id from hbu_device_accounts da where lower(da.username) = lower(trim(p_target_username))
  );
  get diagnostics affected = row_count;
  if affected = 0 then raise exception 'No registered device was found for that username.'; end if;
  return affected;
end;
$$;

create or replace function public.hbu_presence_ping(p_username text, p_password text, p_device_id text default null)
returns integer language plpgsql security definer set search_path = public, extensions as $$
declare who text; n integer;
begin
  who := public.hbu_login(p_username, p_password);
  insert into hbu_presence(username, last_seen) values (who, now())
  on conflict (username) do update set last_seen = excluded.last_seen;
  delete from hbu_presence where last_seen < now() - interval '3 minutes';
  select count(*) into n from hbu_presence where last_seen >= now() - interval '2 minutes';
  return n;
end;
$$;

revoke all on function public.hbu_device_signup_check(text,text) from public;
revoke all on function public.hbu_device_attach(text,text,text) from public;
revoke all on function public.hbu_owner_device_ban(text,text,text,text) from public;
revoke all on function public.hbu_presence_ping(text,text,text) from public;
grant execute on function public.hbu_device_signup_check(text,text),
  public.hbu_device_attach(text,text,text),
  public.hbu_owner_device_ban(text,text,text,text),
  public.hbu_presence_ping(text,text,text) to anon, authenticated;
grant execute on function public.hbu_presence_ping(text,text,text) to service_role;
notify pgrst, 'reload schema';

-- ========== presence-service-role.sql ==========
-- Run after device-security.sql so the Edge Function can call this authenticated RPC.
do $$
begin
  if to_regprocedure('public.hbu_presence_ping(text,text,text)') is null then
    raise exception 'Install supabase/device-security.sql before presence-service-role.sql.';
  end if;
end;
$$;

grant execute on function public.hbu_presence_ping(text,text,text) to service_role;
notify pgrst, 'reload schema';

-- ========== commands.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Adds the settings table used by the /lock, /unlock and /slowmode commands.

create table if not exists public.chat_settings (
  key text primary key,
  value text not null
);
alter table public.chat_settings enable row level security;
revoke all on public.chat_settings from anon, authenticated;

notify pgrst, 'reload schema';

-- ========== mod-bot.sql ==========
-- Run once in the Supabase SQL editor, after accounts-and-dms.sql.
-- Adds chat bans and a moderation log, and forces all sending through the
-- send-message Edge Function (mod-bot) by locking the old hbu_send function.

alter table public.accounts add column if not exists banned_until timestamptz;
alter table public.accounts add column if not exists ban_reason text;

create table if not exists public.mod_log (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  username text,
  receiver text,
  original text,
  edited text,
  action text,
  reason text
);
alter table public.mod_log enable row level security;
revoke all on public.mod_log from anon, authenticated;

revoke execute on function public.hbu_send(text, text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_send(text, text, text, text) to service_role;

notify pgrst, 'reload schema';

-- Handy admin commands:
--   Unban:      update accounts set banned_until = null, ban_reason = null where username = 'someone';
--   Ban 1 week: update accounts set banned_until = now() + interval '7 days', ban_reason = 'reason' where username = 'someone';
--   Review:     select * from mod_log order by created_at desc limit 50;

-- ========== bot-abuse.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Lets moderators block a user from talking to mod-bot. mod-bot also blocks
-- people automatically after 3 spam attempts until a moderator restores them.

alter table public.accounts add column if not exists bot_banned boolean not null default false;
alter table public.accounts add column if not exists bot_strikes integer not null default 0;

notify pgrst, 'reload schema';

-- Handy admin commands:
--   List blocked:  select username from accounts where bot_banned;
--   Restore:       update accounts set bot_banned = false, bot_strikes = 0 where lower(username) = 'someone';

-- ========== word-filter.sql ==========
-- Run once in the Supabase SQL editor, then redeploy the send-message function.
-- Chat messages are no longer checked by AI. Instead, any word or phrase in this
-- table is replaced with *** (moderators add, edit and delete them in the chat's
-- admin panel).

create table if not exists public.banned_words (
  id bigint generated always as identity primary key,
  word text not null,
  created_by text,
  created_at timestamptz not null default now()
);
create unique index if not exists banned_words_word_key on public.banned_words (lower(word));

alter table public.banned_words enable row level security;
revoke all on public.banned_words from anon, authenticated;

-- A few starters. Edit or delete them from the admin panel.
insert into public.banned_words (word, created_by) values
  ('fuck', 'setup'), ('shit', 'setup'), ('bitch', 'setup'), ('asshole', 'setup'),
  ('dick', 'setup'), ('pussy', 'setup'), ('porn', 'setup'), ('cock', 'setup')
on conflict do nothing;

notify pgrst, 'reload schema';

-- ========== typing.sql ==========
-- "Someone is typing…" for the main chat. Run once in the Supabase SQL editor. No Edge Function change needed.

create table if not exists public.typing (
  username text primary key,
  at timestamptz not null default now()
);
alter table public.typing enable row level security;
revoke all on public.typing from anon, authenticated;

create or replace function public.hbu_typing_ping(p_username text, p_password text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  insert into typing (username, at) values (who, now())
  on conflict (username) do update set at = now();
end;
$$;

create or replace function public.hbu_typing_who(p_username text, p_password text)
returns table (username text)
language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  return query select t.username from typing t where t.at > now() - interval '4 seconds' and t.username <> who order by t.at desc limit 5;
end;
$$;

grant execute on function public.hbu_typing_ping(text, text), public.hbu_typing_who(text, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== notifications.sql ==========
-- Inbox summary for notifications and "most recent chat first" ordering.
-- Run once in the Supabase SQL editor. No Edge Function change is needed.

create or replace function public.hbu_inbox(p_username text, p_password text)
returns table (partner text, last_at timestamptz, last_user text, last_message text)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  select username into me from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if me is null then raise exception 'Wrong username or password'; end if;
  return query
    select distinct on (p)
           p, m.created_at, m."user", m.message
      from (
        select case when m2."user" = me then m2.receiver else m2."user" end as p, m2.id
          from messages m2
         where m2.receiver <> 'everyone' and (m2."user" = me or m2.receiver = me)
      ) x
      join messages m on m.id = x.id
     order by p, m.created_at desc;
end;
$$;

grant execute on function public.hbu_inbox(text, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== logs.sql ==========
-- Update logs. Run once in the Supabase SQL editor. Safe to run again. No Edge Function change.
create table if not exists public.update_logs (
  id bigint generated always as identity primary key,
  title text not null,
  body text not null default '',
  created_at timestamptz not null default now()
);
alter table public.update_logs enable row level security;

-- Everyone can read the logs (no login needed).
create or replace function public.hbu_logs_get() returns table (id bigint, title text, body text, created_at timestamptz)
language sql security definer set search_path = public as $$
  select l.id, l.title, l.body, l.created_at from update_logs l order by l.created_at desc, l.id desc limit 100;
$$;

-- Only rocky can add or remove logs.
create or replace function public.hbu_log_add(p_username text, p_password text, p_title text, p_body text)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare who text; t text := trim(coalesce(p_title, '')); b text := trim(coalesce(p_body, '')); new_id bigint;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can add logs.'; end if;
  if length(t) < 1 or length(t) > 80 then raise exception 'Give the log a title (up to 80 characters).'; end if;
  if length(b) > 2000 then raise exception 'That log is too long (2000 characters max).'; end if;
  insert into update_logs (title, body) values (t, b) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hbu_log_delete(p_username text, p_password text, p_id bigint)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if lower(who) <> 'rocky' then raise exception 'Only the owner can remove logs.'; end if;
  delete from update_logs where id = p_id;
end;
$$;

grant execute on function public.hbu_logs_get(), public.hbu_log_add(text, text, text, text), public.hbu_log_delete(text, text, bigint) to anon, authenticated;
notify pgrst, 'reload schema';

-- ========== soft-delete.sql ==========
-- Deleted messages are hidden, not erased. Run once in the Supabase SQL editor. Safe to run again.
-- Redeploy the send-message Edge Function afterwards (Verify JWT off).
alter table public.messages add column if not exists deleted_at timestamptz;
alter table public.messages add column if not exists deleted_by text;

-- Hidden messages disappear for everyone reading the main chat.
drop policy if exists "read main chat" on public.messages;
create policy "read main chat" on public.messages for select using (receiver = 'everyone' and deleted_at is null);

create index if not exists messages_deleted_idx on public.messages (deleted_at desc) where deleted_at is not null;
notify pgrst, 'reload schema';

-- ========== chat-text-color.sql ==========
-- Optional per-message text colors for global chat.
-- Run once in the Supabase SQL editor.
alter table public.messages add column if not exists text_color text;
alter table public.messages drop constraint if exists messages_text_color_format;
alter table public.messages add constraint messages_text_color_format
  check (text_color is null or text_color ~ '^#[0-9A-Fa-f]{6}$');
notify pgrst, 'reload schema';

-- ========== message-archives.sql ==========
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

-- ========== role-policy-acceptance.sql ==========
-- HBU Staff Abuse & Consequences Policy acceptance.
-- Run once in the Supabase SQL Editor. Safe to run more than once.
-- Only the send-message Edge Function service role should read or write this table.

create table if not exists public.role_policy_acceptances (
  username text primary key,
  role_name text not null,
  policy_version text not null,
  accepted_at timestamptz not null default now()
);

alter table public.role_policy_acceptances enable row level security;
revoke all on public.role_policy_acceptances from anon, authenticated;
grant all on public.role_policy_acceptances to service_role;

create index if not exists role_policy_acceptances_version_idx
  on public.role_policy_acceptances (policy_version, role_name);

notify pgrst, 'reload schema';

-- ========== advertising.sql ==========
-- HBU direct advertising requests and approved home-screen ad.
-- Run once in the Supabase SQL editor. Deploy the updated send-message Edge Function
-- so the Owner app can review requests.

create table if not exists public.hbu_ad_requests (
  id bigint generated by default as identity primary key,
  advertiser_name text not null,
  contact text not null,
  image_data text not null,
  target_url text not null,
  duration_days integer not null check (duration_days between 1 and 30),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'expired')),
  requested_at timestamptz not null default now(),
  starts_at timestamptz,
  expires_at timestamptz,
  reviewed_at timestamptz,
  reviewed_by text,
  submitted_by text,
  ip_address text
);

alter table public.hbu_ad_requests add column if not exists submitted_by text;
alter table public.hbu_ad_requests add column if not exists ip_address text;

create index if not exists hbu_ad_requests_status_requested_idx
  on public.hbu_ad_requests (status, requested_at desc);
create index if not exists hbu_ad_requests_contact_requested_idx
  on public.hbu_ad_requests (lower(contact), requested_at desc);

alter table public.hbu_ad_requests enable row level security;
revoke all on public.hbu_ad_requests from anon, authenticated;
grant all on public.hbu_ad_requests to service_role;
grant usage, select on sequence public.hbu_ad_requests_id_seq to service_role;

create or replace function public.hbu_submit_ad(
  p_advertiser_name text,
  p_contact text,
  p_image_data text,
  p_target_url text,
  p_duration_days integer
)
returns bigint
language plpgsql
security definer
set search_path = public, extensions
as $$
declare new_id bigint;
begin
  if length(trim(coalesce(p_advertiser_name, ''))) < 2
     or length(trim(p_advertiser_name)) > 60 then
    raise exception 'Enter an advertiser or business name (2-60 characters).';
  end if;
  if length(trim(coalesce(p_contact, ''))) < 3
     or length(trim(p_contact)) > 160 then
    raise exception 'Enter contact information (3-160 characters).';
  end if;
  if p_image_data is null
     or length(p_image_data) > 900000
     or p_image_data !~ '^data:image/(png|jpeg|webp|gif);base64,[A-Za-z0-9+/]+=*$' then
    raise exception 'Upload a PNG, JPG, WEBP, or GIF image no larger than 650 KB.';
  end if;
  if p_target_url is null
     or length(p_target_url) > 2048
     or p_target_url !~ '^https://[^[:space:]]+$' then
    raise exception 'The ad destination must be a valid HTTPS link.';
  end if;
  if p_duration_days is null or p_duration_days < 1 or p_duration_days > 30 then
    raise exception 'Choose an ad duration from 1 to 30 days.';
  end if;
  if (select count(*) from public.hbu_ad_requests
      where lower(contact) = lower(trim(p_contact))
        and requested_at > now() - interval '24 hours') >= 3 then
    raise exception 'This contact has already submitted 3 requests in the last 24 hours.';
  end if;

  insert into public.hbu_ad_requests
    (advertiser_name, contact, image_data, target_url, duration_days)
  values
    (trim(p_advertiser_name), trim(p_contact), p_image_data, trim(p_target_url), p_duration_days)
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hbu_get_active_ad()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare result jsonb;
begin
  select jsonb_build_object(
    'id', id,
    'advertiser_name', advertiser_name,
    'image_data', image_data,
    'target_url', target_url,
    'starts_at', starts_at,
    'expires_at', expires_at
  )
  into result
  from public.hbu_ad_requests
  where status = 'approved'
    and starts_at <= now()
    and expires_at > now()
  order by starts_at desc, id desc
  limit 1;
  return result;
end;
$$;

revoke all on function public.hbu_submit_ad(text, text, text, text, integer) from public;
revoke all on function public.hbu_get_active_ad() from public;
revoke execute on function public.hbu_submit_ad(text, text, text, text, integer) from anon, authenticated;
grant execute on function public.hbu_get_active_ad() to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== altcha.sql ==========
-- Run after deploying send-message with ALTCHA signup verification.
-- Set ALTCHA_HMAC_SECRET in the Edge Function secrets before enabling signup.
create table if not exists public.hbu_altcha_used_challenges (
  signature text primary key,
  expires_at timestamptz not null
);

alter table public.hbu_altcha_used_challenges enable row level security;
revoke all on public.hbu_altcha_used_challenges from public, anon, authenticated;
grant select, insert, delete on public.hbu_altcha_used_challenges to service_role;

-- Route account creation through send-message so it can verify ALTCHA.
revoke execute on function public.hbu_signup(text, text, text) from anon, authenticated, public;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- ========== image-verification.sql ==========
-- Run before deploying send-message with image signup verification.
create table if not exists public.hbu_image_challenges (
  id uuid primary key,
  answer_signature text not null,
  expires_at timestamptz not null
);

alter table public.hbu_image_challenges enable row level security;
revoke all on public.hbu_image_challenges from public, anon, authenticated;
grant select, insert, delete on public.hbu_image_challenges to service_role;

-- Account creation must remain behind the Edge Function.
revoke execute on function public.hbu_signup(text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- ========== platformer-rooms.sql ==========
-- Online multiplayer rooms for the platformer.
-- Room membership is enforced by the Edge Function using hashed, per-seat tokens.
-- Browser clients must never access this table directly.
create table if not exists public.platformer_rooms (
  room_code text primary key check (room_code ~ '^[A-Z0-9]{6}$'),
  is_public boolean not null default false,
  level_name text not null,
  level_data jsonb not null,
  status text not null default 'waiting' check (status in ('waiting','playing','closed')),
  host_token_hash text not null,
  guest_token_hash text,
  host_state jsonb not null default '{}'::jsonb,
  guest_state jsonb not null default '{}'::jsonb,
  host_seen_at timestamptz not null default now(),
  guest_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '2 hours')
);

alter table public.platformer_rooms enable row level security;
revoke all on table public.platformer_rooms from anon, authenticated;
grant all on table public.platformer_rooms to service_role;

-- ========== hbu-survival.sql ==========
-- HBU Survival shared-world multiplayer and player saves.
-- Run this once in Supabase SQL Editor AFTER supabase/accounts-and-dms.sql.
-- The browser calls this only through the HBU2 Cloudflare gateway.

DO $$
BEGIN
  IF to_regprocedure('public.hbu_login(text,text)') IS NULL THEN
    RAISE EXCEPTION 'Install supabase/accounts-and-dms.sql before hbu-survival.sql; public.hbu_login(text,text) is missing.';
  END IF;
END;
$$;

CREATE TABLE IF NOT EXISTS public.hbu_survival_players (
  username text PRIMARY KEY,
  x double precision NOT NULL DEFAULT 1200,
  y double precision NOT NULL DEFAULT 900,
  yaw double precision NOT NULL DEFAULT 0,
  health numeric NOT NULL DEFAULT 100,
  hunger numeric NOT NULL DEFAULT 100,
  thirst numeric NOT NULL DEFAULT 100,
  inventory jsonb NOT NULL DEFAULT '{"wood":0,"stone":0,"berries":0,"fiber":0}'::jsonb,
  crafted jsonb NOT NULL DEFAULT '{"axe":0,"pickaxe":0,"torch":0,"hammer":0,"walls":0}'::jsonb,
  last_seen timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hbu_survival_players_inventory_object CHECK (jsonb_typeof(inventory) = 'object'),
  CONSTRAINT hbu_survival_players_crafted_object CHECK (jsonb_typeof(crafted) = 'object')
);

CREATE INDEX IF NOT EXISTS hbu_survival_players_last_seen_idx
  ON public.hbu_survival_players (last_seen DESC);

-- Separate existing first-time accounts that were previously stacked at the
-- shared default spawn. The coordinates are stable for each username.
WITH default_spawn_players AS (
  SELECT username, row_number() OVER (ORDER BY username) - 1 AS spawn_slot
  FROM public.hbu_survival_players
  WHERE x = 1200 AND y = 900
)
UPDATE public.hbu_survival_players AS player
SET
  x = 1200 + ((default_spawn_players.spawn_slot % 9) - 4) * 72,
  y = 900 + ((default_spawn_players.spawn_slot / 9) - 4) * 72,
  updated_at = now()
FROM default_spawn_players
WHERE player.username = default_spawn_players.username;

CREATE TABLE IF NOT EXISTS public.hbu_survival_world (
  world_id text PRIMARY KEY DEFAULT 'greenwild' CHECK (world_id = 'greenwild'),
  removed text[] NOT NULL DEFAULT '{}',
  camps jsonb NOT NULL DEFAULT '[]'::jsonb,
  walls jsonb NOT NULL DEFAULT '[]'::jsonb,
  world_minutes numeric NOT NULL DEFAULT 480,
  day integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hbu_survival_world_camps_array CHECK (jsonb_typeof(camps) = 'array'),
  CONSTRAINT hbu_survival_world_walls_array CHECK (jsonb_typeof(walls) = 'array')
);

INSERT INTO public.hbu_survival_world (world_id)
VALUES ('greenwild')
ON CONFLICT (world_id) DO NOTHING;

ALTER TABLE public.hbu_survival_players ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.hbu_survival_world ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hbu_survival_players FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.hbu_survival_world FROM PUBLIC, anon, authenticated;

-- Converts only small, non-negative integer strings and ignores unexpected values.
CREATE OR REPLACE FUNCTION public.hbu_survival_safe_count(p_data jsonb, p_key text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog
AS $$
  SELECT CASE
    WHEN COALESCE(p_data ->> p_key, '') ~ '^[0-9]{1,6}$'
      THEN LEAST(999999, (p_data ->> p_key)::integer)
    ELSE 0
  END;
$$;
REVOKE ALL ON FUNCTION public.hbu_survival_safe_count(jsonb, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.hbu_survival_sync(
  p_username text,
  p_password text,
  p_initialize boolean,
  p_leave boolean,
  p_x double precision,
  p_y double precision,
  p_yaw double precision,
  p_health numeric,
  p_hunger numeric,
  p_thirst numeric,
  p_inventory jsonb,
  p_crafted jsonb,
  p_removed text[],
  p_camps jsonb,
  p_walls jsonb,
  p_world_minutes numeric,
  p_day integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_username text;
  v_inventory jsonb;
  v_crafted jsonb;
  v_self public.hbu_survival_players%ROWTYPE;
  v_world public.hbu_survival_world%ROWTYPE;
  v_players jsonb;
  v_spawn_hash bigint;
  v_spawn_x double precision;
  v_spawn_y double precision;
BEGIN
  -- Authenticate every call against the existing HBU2 account table.
  SELECT public.hbu_login(p_username, p_password) INTO v_username;
  IF v_username IS NULL THEN
    RAISE EXCEPTION 'Wrong username or password';
  END IF;

  IF jsonb_typeof(COALESCE(p_inventory, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(COALESCE(p_crafted, '{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'Invalid survivor inventory data';
  END IF;
  IF jsonb_typeof(COALESCE(p_camps, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid campfire data';
  END IF;
  IF jsonb_array_length(COALESCE(p_camps, '[]'::jsonb)) > 500 THEN
    RAISE EXCEPTION 'Too many campfires';
  END IF;
  IF jsonb_typeof(COALESCE(p_walls, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid building data';
  END IF;
  IF jsonb_array_length(COALESCE(p_walls, '[]'::jsonb)) > 500 THEN
    RAISE EXCEPTION 'Too many walls';
  END IF;
  IF COALESCE(array_length(p_removed, 1), 0) > 5000 THEN
    RAISE EXCEPTION 'Too many removed resources';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(COALESCE(p_removed, '{}'::text[])) AS items(item)
    WHERE item !~ '^[A-Za-z0-9_-]{1,64}$'
  ) THEN
    RAISE EXCEPTION 'Invalid resource identifier';
  END IF;

  v_inventory := jsonb_build_object(
    'wood', public.hbu_survival_safe_count(p_inventory, 'wood'),
    'stone', public.hbu_survival_safe_count(p_inventory, 'stone'),
    'berries', public.hbu_survival_safe_count(p_inventory, 'berries'),
    'fiber', public.hbu_survival_safe_count(p_inventory, 'fiber')
  );
  v_crafted := jsonb_build_object(
    'axe', public.hbu_survival_safe_count(p_crafted, 'axe'),
    'pickaxe', public.hbu_survival_safe_count(p_crafted, 'pickaxe'),
    'torch', public.hbu_survival_safe_count(p_crafted, 'torch'),
    'hammer', public.hbu_survival_safe_count(p_crafted, 'hammer'),
    'walls', public.hbu_survival_safe_count(p_crafted, 'walls')
  );

  -- The first request for an account creates its save. Later initialization
  -- requests preserve the server save and only refresh online presence.
  IF COALESCE(p_initialize, false) THEN
    -- Allocate a nearby free grid cell so new accounts do not overlap.
    -- The transaction lock prevents two simultaneous first joins selecting
    -- the same cell.
    PERFORM pg_advisory_xact_lock(hashtext('hbu_survival_spawn'));
    v_spawn_hash := abs(hashtext(lower(v_username))::bigint);
    SELECT
      1200 + ((slots.slot % 9) - 4) * 72,
      900 + ((slots.slot / 9) - 4) * 72
    INTO v_spawn_x, v_spawn_y
    FROM generate_series(0, 80) AS slots(slot)
    WHERE NOT EXISTS (
      SELECT 1
      FROM public.hbu_survival_players AS existing
      WHERE abs(existing.x - (1200 + ((slots.slot % 9) - 4) * 72)) < 36
        AND abs(existing.y - (900 + ((slots.slot / 9) - 4) * 72)) < 36
    )
    ORDER BY mod(slots.slot + v_spawn_hash, 81)
    LIMIT 1;

    IF v_spawn_x IS NULL OR v_spawn_y IS NULL THEN
      RAISE EXCEPTION 'The shared world has no available survivor spawn positions';
    END IF;

    INSERT INTO public.hbu_survival_players (
      username, x, y, yaw, health, hunger, thirst, inventory, crafted, last_seen, updated_at
    ) VALUES (
      v_username,
      v_spawn_x,
      v_spawn_y,
      GREATEST(-100000, LEAST(100000, COALESCE(p_yaw, 0))),
      GREATEST(0, LEAST(100, COALESCE(p_health, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_hunger, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_thirst, 100))),
      v_inventory, v_crafted, now(), now()
    )
    ON CONFLICT (username) DO UPDATE SET last_seen = now();
  ELSE
    INSERT INTO public.hbu_survival_players (
      username, x, y, yaw, health, hunger, thirst, inventory, crafted, last_seen, updated_at
    ) VALUES (
      v_username,
      GREATEST(-100000, LEAST(100000, COALESCE(p_x, 1200))),
      GREATEST(-100000, LEAST(100000, COALESCE(p_y, 900))),
      GREATEST(-100000, LEAST(100000, COALESCE(p_yaw, 0))),
      GREATEST(0, LEAST(100, COALESCE(p_health, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_hunger, 100))),
      GREATEST(0, LEAST(100, COALESCE(p_thirst, 100))),
      v_inventory, v_crafted,
      CASE WHEN COALESCE(p_leave, false) THEN now() - interval '1 hour' ELSE now() END,
      now()
    )
    ON CONFLICT (username) DO UPDATE SET
      x = EXCLUDED.x,
      y = EXCLUDED.y,
      yaw = EXCLUDED.yaw,
      health = EXCLUDED.health,
      hunger = EXCLUDED.hunger,
      thirst = EXCLUDED.thirst,
      inventory = EXCLUDED.inventory,
      crafted = EXCLUDED.crafted,
      last_seen = EXCLUDED.last_seen,
      updated_at = now();
  END IF;

  -- Shared-world changes are merged, never replaced by one browser's snapshot.
  INSERT INTO public.hbu_survival_world (
    world_id, removed, camps, walls, world_minutes, day, updated_at
  ) VALUES (
    'greenwild',
    COALESCE(p_removed, '{}'::text[]),
    COALESCE(p_camps, '[]'::jsonb),
    COALESCE(p_walls, '[]'::jsonb),
    GREATEST(0, LEAST(1439, COALESCE(p_world_minutes, 480))),
    GREATEST(1, LEAST(1000000, COALESCE(p_day, 1))),
    now()
  )
  ON CONFLICT (world_id) DO UPDATE SET
    removed = (
      SELECT COALESCE(array_agg(DISTINCT resource_id ORDER BY resource_id), '{}'::text[])
      FROM unnest(public.hbu_survival_world.removed || EXCLUDED.removed) AS merged_ids(resource_id)
    ),
    camps = (
      SELECT COALESCE(jsonb_agg(value), '[]'::jsonb)
      FROM (SELECT DISTINCT value FROM jsonb_array_elements(public.hbu_survival_world.camps || EXCLUDED.camps) AS entries(value)) merged
    ),
    walls = (
      SELECT COALESCE(jsonb_agg(value), '[]'::jsonb)
      FROM (SELECT DISTINCT value FROM jsonb_array_elements(public.hbu_survival_world.walls || EXCLUDED.walls) AS entries(value)) merged
    ),
    world_minutes = EXCLUDED.world_minutes,
    day = GREATEST(public.hbu_survival_world.day, EXCLUDED.day),
    updated_at = now();

  SELECT * INTO v_self
  FROM public.hbu_survival_players
  WHERE username = v_username;

  SELECT * INTO v_world
  FROM public.hbu_survival_world
  WHERE world_id = 'greenwild';

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'name', player.username,
        'x', player.x,
        'y', player.y,
        'yaw', player.yaw,
        'last_seen', player.last_seen
      ) ORDER BY player.username
    ),
    '[]'::jsonb
  ) INTO v_players
  FROM (
    SELECT username, x, y, yaw, last_seen
    FROM public.hbu_survival_players
    WHERE last_seen > now() - interval '90 seconds'
    ORDER BY last_seen DESC
    LIMIT 60
  ) AS player;

  RETURN jsonb_build_object(
    'self', jsonb_build_object(
      'x', v_self.x,
      'y', v_self.y,
      'yaw', v_self.yaw,
      'health', v_self.health,
      'hunger', v_self.hunger,
      'thirst', v_self.thirst,
      'inventory', v_self.inventory,
      'crafted', v_self.crafted
    ),
    'world', jsonb_build_object(
      'removed', to_jsonb(v_world.removed),
      'camps', v_world.camps,
      'walls', v_world.walls,
      'world_minutes', v_world.world_minutes,
      'day', v_world.day
    ),
    'players', v_players
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hbu_survival_sync(
  text, text, boolean, boolean, double precision, double precision, double precision,
  numeric, numeric, numeric, jsonb, jsonb, text[], jsonb, jsonb, numeric, integer
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hbu_survival_sync(
  text, text, boolean, boolean, double precision, double precision, double precision,
  numeric, numeric, numeric, jsonb, jsonb, text[], jsonb, jsonb, numeric, integer
) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- ========== whats-new.sql ==========
-- Per-account dismissal state for the HBU What's New announcement.
-- Run once in the Supabase SQL editor.

create table if not exists public.hbu_whats_new_dismissals (
  username text primary key,
  notice_id text not null,
  dismissed_at timestamptz not null default now()
);

alter table public.hbu_whats_new_dismissals enable row level security;
revoke all on public.hbu_whats_new_dismissals from anon, authenticated;
grant all on public.hbu_whats_new_dismissals to service_role;

create or replace function public.hbu_whats_new_status(
  p_username text,
  p_password text,
  p_notice_id text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  who text;
  saved_notice text;
begin
  who := public.hbu_login(p_username, p_password);
  if p_notice_id is null or length(trim(p_notice_id)) < 1 or length(trim(p_notice_id)) > 80 then
    raise exception 'Invalid announcement identifier.';
  end if;
  select notice_id into saved_notice
    from public.hbu_whats_new_dismissals
    where username = who;
  return jsonb_build_object('show', saved_notice is distinct from p_notice_id);
end;
$$;

create or replace function public.hbu_whats_new_dismiss(
  p_username text,
  p_password text,
  p_notice_id text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  if p_notice_id is null or length(trim(p_notice_id)) < 1 or length(trim(p_notice_id)) > 80 then
    raise exception 'Invalid announcement identifier.';
  end if;
  insert into public.hbu_whats_new_dismissals (username, notice_id, dismissed_at)
  values (who, p_notice_id, now())
  on conflict (username) do update
    set notice_id = excluded.notice_id, dismissed_at = excluded.dismissed_at;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.hbu_whats_new_status(text, text, text) from public;
revoke all on function public.hbu_whats_new_dismiss(text, text, text) from public;
grant execute on function public.hbu_whats_new_status(text, text, text) to anon, authenticated;
grant execute on function public.hbu_whats_new_dismiss(text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- ========== security-hardening.sql ==========
-- HBU2 SECURITY HARDENING (migration 1)
-- Run this file ONCE in Supabase Dashboard -> SQL Editor before deploying
-- the updated send-message Edge Function.
-- Limits are isolated per account + action. One user cannot consume another
-- user's quota. IP limits for Edge Function actions are stored separately.

create table if not exists public.hbu_edge_rate_buckets (
  subject text not null,
  action text not null,
  window_start bigint not null,
  hits integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (subject, action, window_start)
);

create table if not exists public.hbu_write_events (
  id bigint generated always as identity primary key,
  actor text not null,
  action text not null,
  created_at timestamptz not null default now()
);
create index if not exists hbu_write_events_actor_action_time_idx
  on public.hbu_write_events (lower(actor), action, created_at desc);

alter table public.hbu_edge_rate_buckets enable row level security;
alter table public.hbu_write_events enable row level security;
revoke all on public.hbu_edge_rate_buckets, public.hbu_write_events from public, anon, authenticated;
grant select, insert, update, delete on public.hbu_edge_rate_buckets to service_role;
grant select, insert on public.hbu_write_events to service_role;
grant usage, select on sequence public.hbu_write_events_id_seq to service_role;

-- Atomic fixed-window limiter for trusted Edge Function calls. Returns false
-- instead of raising, so rejected attempts are committed and counted.
create or replace function public.hbu_edge_rate_limit(
  p_subject text,
  p_action text,
  p_limit integer,
  p_window_seconds integer
) returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  bucket bigint;
  current_hits integer;
  clean_subject text := left(coalesce(nullif(trim(p_subject), ''), 'unknown'), 160);
  clean_action text := left(coalesce(nullif(trim(p_action), ''), 'unknown'), 80);
  max_hits integer := greatest(1, least(coalesce(p_limit, 1), 10000));
  window_size integer := greatest(1, least(coalesce(p_window_seconds, 60), 86400));
begin
  bucket := floor(extract(epoch from clock_timestamp()) / window_size)::bigint * window_size;
  delete from public.hbu_edge_rate_buckets
   where subject = clean_subject and action = clean_action
     and window_start < bucket - (window_size * 2);
  perform pg_advisory_xact_lock(hashtextextended(clean_subject || ':' || clean_action || ':' || bucket::text, 0));
  insert into public.hbu_edge_rate_buckets as existing(subject, action, window_start, hits, updated_at)
  values (clean_subject, clean_action, bucket, 1, now())
  on conflict (subject, action, window_start)
  do update set hits = least(existing.hits + 1, max_hits + 1), updated_at = now()
  returning hits into current_hits;
  return current_hits <= max_hits;
end;
$$;
revoke all on function public.hbu_edge_rate_limit(text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.hbu_edge_rate_limit(text, text, integer, integer) to service_role;

-- Trigger-based limits apply even when a copied client calls PostgREST directly
-- instead of going through the Edge Function. Successful writes are recorded.
create or replace function public.hbu_guard_write_rate()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_name text;
  action_name text := tg_argv[1];
  max_hits integer := tg_argv[2]::integer;
  window_seconds integer := tg_argv[3]::integer;
  recent_hits integer;
begin
  actor_name := lower(trim(coalesce(to_jsonb(new)->>tg_argv[0], '')));
  if actor_name = '' then
    raise exception 'A valid account is required for this action.' using errcode = '22023';
  end if;
  -- Serialize concurrent requests for the same user/action before counting.
  perform pg_advisory_xact_lock(hashtextextended(actor_name || ':' || action_name, 0));
  if tg_when = 'BEFORE' then
    select count(*)::integer into recent_hits
      from public.hbu_write_events
     where lower(actor) = actor_name
       and action = action_name
       and created_at > now() - make_interval(secs => window_seconds);
    if recent_hits >= max_hits then
      raise exception 'You are doing this too quickly. Please wait a little and try again.'
        using errcode = 'P0001', detail = 'HBU_RATE_LIMIT';
    end if;
    return new;
  end if;
  insert into public.hbu_write_events(actor, action) values (actor_name, action_name);
  return new;
end;
$$;
revoke all on function public.hbu_guard_write_rate() from public, anon, authenticated;

-- Account coin debits (bets, purchases, transfers) are limited separately.
-- Incoming transfers do not consume the recipient's quota.
create or replace function public.hbu_guard_coin_debit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_name text := lower(trim(coalesce(new.username, '')));
  recent_hits integer;
begin
  if old.coins is null or new.coins is null or new.coins >= old.coins then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(actor_name || ':coin_debit', 0));
  if tg_when = 'BEFORE' then
    select count(*)::integer into recent_hits
      from public.hbu_write_events
     where lower(actor) = actor_name
       and action = 'coin_debit'
       and created_at > now() - interval '1 minute';
    if recent_hits >= 30 then
      raise exception 'Too many coin transactions. Please wait a minute and try again.'
        using errcode = 'P0001', detail = 'HBU_RATE_LIMIT';
    end if;
    return new;
  end if;
  insert into public.hbu_write_events(actor, action) values (actor_name, 'coin_debit');
  return new;
end;
$$;
revoke all on function public.hbu_guard_coin_debit() from public, anon, authenticated;

-- Remove prior copies so this migration is safe to rerun.
do $$
declare item record;
begin
  for item in select * from (values
    ('accounts', 'username', 'signup', 3, 3600, 'INSERT'),
    ('messages', 'user', 'chat_message', 10, 30, 'INSERT'),
    ('social_posts', 'author', 'social_post', 3, 600, 'INSERT'),
    ('social_likes', 'username', 'social_like', 40, 60, 'INSERT'),
    ('social_follows', 'follower', 'social_follow', 20, 600, 'INSERT'),
    ('poll_votes', 'username', 'poll_vote', 12, 60, 'INSERT OR UPDATE'),
    ('shared_links', 'posted_by', 'shared_link', 5, 3600, 'INSERT'),
    ('user_apps', 'owner', 'app_save', 12, 60, 'INSERT OR UPDATE'),
    ('app_installs', 'username', 'app_install', 30, 60, 'INSERT'),
    ('game_requests', 'requested_by', 'game_request', 3, 600, 'INSERT'),
    ('game_request_votes', 'username', 'game_request_vote', 30, 60, 'INSERT'),
    ('custom_nameplates', 'username', 'custom_nameplate', 5, 3600, 'INSERT OR UPDATE')
  ) as v(table_name, actor_column, action_name, max_hits, window_seconds, operations)
  loop
    if to_regclass('public.' || item.table_name) is not null then
      execute format('drop trigger if exists hbu_rate_%I_before on public.%I', item.action_name, item.table_name);
      execute format('drop trigger if exists hbu_rate_%I_after on public.%I', item.action_name, item.table_name);
      execute format(
        'create trigger %I before %s on public.%I for each row execute function public.hbu_guard_write_rate(%L, %L, %L, %L)',
        'hbu_rate_' || item.action_name || '_before', item.operations, item.table_name,
        item.actor_column, item.action_name, item.max_hits, item.window_seconds
      );
      execute format(
        'create trigger %I after %s on public.%I for each row execute function public.hbu_guard_write_rate(%L, %L, %L, %L)',
        'hbu_rate_' || item.action_name || '_after', item.operations, item.table_name,
        item.actor_column, item.action_name, item.max_hits, item.window_seconds
      );
    end if;
  end loop;
end;
$$;

-- Enforce RLS on sensitive tables if present, even if a previous setup missed it.
do $$
declare table_name text;
begin
  foreach table_name in array array[
    'accounts', 'messages', 'social_posts', 'social_likes', 'social_follows',
    'polls', 'poll_votes', 'shared_links', 'user_apps', 'app_installs',
    'ai_credits', 'app_purchases', 'custom_nameplates', 'game_requests',
    'game_request_votes', 'pets', 'clicker', 'quest_progress', 'typing'
  ] loop
    if to_regclass('public.' || table_name) is not null then
      execute format('alter table public.%I enable row level security', table_name);
    end if;
  end loop;
end;
$$;

-- Limit only debits. A transfer recipient's incoming coins do not consume quota.
do $$
begin
  if to_regclass('public.accounts') is not null then
    drop trigger if exists hbu_coin_debit_before on public.accounts;
    drop trigger if exists hbu_coin_debit_after on public.accounts;
    create trigger hbu_coin_debit_before before update of coins on public.accounts
      for each row execute function public.hbu_guard_coin_debit();
    create trigger hbu_coin_debit_after after update of coins on public.accounts
      for each row execute function public.hbu_guard_coin_debit();
  end if;
end;
$$;

-- The website already authenticates through send-message. Do not let copied
-- static clients brute-force passwords by calling hbu_login directly.
revoke execute on function public.hbu_login(text, text) from public, anon, authenticated;
grant execute on function public.hbu_login(text, text) to service_role;
revoke execute on function public.hbu_signup(text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_signup(text, text, text) to service_role;

-- Keep sensitive tables inaccessible to direct browser writes. Their approved
-- RPCs / Edge Function paths perform authentication and validation.
revoke insert, update, delete on public.messages from public, anon, authenticated;
revoke all on public.accounts from public, anon, authenticated;
revoke all on public.social_posts, public.social_likes, public.social_follows from public, anon, authenticated;
revoke all on public.polls, public.poll_votes from public, anon, authenticated;
revoke all on public.shared_links from public, anon, authenticated;
revoke all on public.user_apps, public.app_installs, public.ai_credits, public.app_purchases from public, anon, authenticated;

-- Useful monitoring queries (run manually in SQL Editor):
-- Most active successful writes in the last hour:
-- select actor, action, count(*) as writes from public.hbu_write_events
-- where created_at > now() - interval '1 hour' group by actor, action order by writes desc;
-- Edge rate-limit buckets active in the last day:
-- select subject, action, sum(hits) as attempts from public.hbu_edge_rate_buckets
-- where window_start > extract(epoch from now() - interval '1 day')::bigint
-- group by subject, action order by attempts desc;
-- Cleanup old monitoring data (run periodically):
-- delete from public.hbu_write_events where created_at < now() - interval '30 days';
-- delete from public.hbu_edge_rate_buckets where window_start < extract(epoch from now() - interval '2 days')::bigint;

notify pgrst, 'reload schema';

-- ========== gateway-lockdown.sql ==========
-- HBU2 gateway lockdown
-- Installs a database-side gate for Supabase Data API (PostgREST).
-- Only the Cloudflare Worker should possess the raw HBU_GATEWAY_TOKEN.
-- The send-message Edge Function checks that same secret independently.
-- This script stores only the SHA-256 hash, never the raw token.
--
-- Before running: set HBU_GATEWAY_TOKEN as a SECRET in both:
--   1) Cloudflare Worker "hbu2" > Settings > Variables and Secrets
--   2) Supabase > Edge Functions > Secrets
-- Use the exact same 64-character hex value in both locations.

create schema if not exists private;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists private.hbu_gateway_config (
  singleton boolean primary key default true check (singleton),
  token_sha256 text not null check (token_sha256 ~ '^[0-9a-f]{64}$'),
  updated_at timestamptz not null default now()
);

revoke all on schema private from public, anon, authenticated;
revoke all on private.hbu_gateway_config from public, anon, authenticated, service_role;

-- Combined migration: preserve the existing gateway token hash checked by the preflight.

create or replace function public.hbu_require_gateway_token()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions
as $$
declare
  claims jsonb;
  request_role text;
  request_headers jsonb;
  supplied_token text;
  expected_hash text;
begin
  claims := coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    '{}'::jsonb
  );

  request_role := coalesce(
    nullif(current_setting('request.jwt.claim.role', true), ''),
    claims ->> 'role',
    ''
  );

  -- Trusted Edge Functions use the service_role key and are server-side.
  if request_role = 'service_role' then
    return;
  end if;

  request_headers := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb,
    '{}'::jsonb
  );
  supplied_token := request_headers ->> 'x-hbu-gateway-token';

  select token_sha256
    into expected_hash
    from private.hbu_gateway_config
   where singleton = true;

  if supplied_token is null
     or length(supplied_token) <> 64
     or expected_hash is null
     or encode(digest(convert_to(supplied_token, 'UTF8'), 'sha256'), 'hex') <> expected_hash
  then
    raise sqlstate 'PGRST'
      using
        message = json_build_object(
          'code', 'HBU_GATEWAY_REQUIRED',
          'message', 'HBU2 gateway authorization required',
          'details', null,
          'hint', null
        )::text,
        detail = json_build_object(
          'status', 403,
          'status_text', 'Forbidden',
          'headers', '{}'::json
        )::text;
  end if;
end;
$$;

revoke all on function public.hbu_require_gateway_token() from public;
grant execute on function public.hbu_require_gateway_token() to anon, authenticated, service_role;

alter role authenticator
  set pgrst.db_pre_request = 'public.hbu_require_gateway_token';

notify pgrst, 'reload config';

-- Verification after install:
-- SELECT current_setting('pgrst.db_pre_request', true);
-- Direct REST requests without the token should return HTTP 403.
-- Requests through https://hbu2.schooogle.workers.dev should continue working.

-- ========== ad-expiry-cleanup ==========
create extension if not exists pg_cron with schema pg_catalog;

create index if not exists hbu_ad_requests_expiry_idx
  on public.hbu_ad_requests (expires_at) where status = 'approved';

create or replace function public.hbu_delete_expired_ads()
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare removed integer;
begin
  delete from public.hbu_ad_requests
  where status = 'expired' or (status = 'approved' and expires_at <= now());
  get diagnostics removed = row_count;
  return removed;
end;
$$;
revoke all on function public.hbu_delete_expired_ads() from public, anon, authenticated;

select public.hbu_delete_expired_ads();
select cron.schedule('hbu-ad-expiry-cleanup', '* * * * *', 'select public.hbu_delete_expired_ads();');

-- ========== signup-announcements.sql ==========
create or replace function public.hbu_announce_signup()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare owner_name text;
begin
  insert into public.messages ("user", receiver, message)
  values ('mod-bot', 'everyone', new.username || ' just joined!');
  select username into owner_name from public.accounts where lower(username) = 'rocky';
  if owner_name is not null then
    insert into public.messages ("user", receiver, message)
    values ('mod-bot', owner_name, new.username || ' just joined!');
  end if;
  return new;
end;
$$;
revoke all on function public.hbu_announce_signup() from public, anon, authenticated;
drop trigger if exists hbu_announce_signup on public.accounts;
create trigger hbu_announce_signup after insert on public.accounts
for each row execute function public.hbu_announce_signup();

commit;


-- ========== direct-message-encryption.sql ==========
-- HBU direct-message encryption
-- Apply once to the active HBU Supabase project.
create table if not exists public.hbu_dm_keys (
  username text primary key references public.accounts(username) on update cascade on delete cascade,
  public_jwk jsonb not null,
  wrapped_private text not null,
  salt text not null,
  updated_at timestamptz not null default now()
);
alter table public.hbu_dm_keys enable row level security;
revoke all on public.hbu_dm_keys from anon, authenticated;

create or replace function public.hbu_dm_key_get(p_username text, p_password text)
returns table(public_jwk jsonb, wrapped_private text, salt text)
language plpgsql security definer set search_path = public, extensions as $$
declare who text;
begin
  who := public.hbu_login(p_username, p_password);
  return query select k.public_jwk, k.wrapped_private, k.salt
    from public.hbu_dm_keys k where lower(k.username) = lower(who);
end;
$$;

create or replace function public.hbu_dm_key_set(
  p_username text, p_password text, p_public_jwk jsonb, p_wrapped_private text, p_salt text
)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare who text; existing_key jsonb;
begin
  who := public.hbu_login(p_username, p_password);
  if p_public_jwk is null or jsonb_typeof(p_public_jwk) <> 'object'
     or p_public_jwk->>'kty' <> 'EC' or p_public_jwk->>'crv' <> 'P-256'
     or p_public_jwk ? 'd' then raise exception 'Invalid public encryption key'; end if;
  if length(coalesce(p_wrapped_private,'')) < 40 or length(p_wrapped_private) > 12000
     or p_salt !~ '^[A-Za-z0-9_-]{20,80}$' then raise exception 'Invalid encrypted private key package'; end if;
  select public_jwk into existing_key from public.hbu_dm_keys where lower(username) = lower(who) for update;
  if existing_key is not null and existing_key <> p_public_jwk then
    raise exception 'The public DM key cannot be replaced. Contact support if your key was lost.';
  end if;
  insert into public.hbu_dm_keys(username, public_jwk, wrapped_private, salt)
  values (who, p_public_jwk, p_wrapped_private, p_salt)
  on conflict (username) do update set wrapped_private = excluded.wrapped_private,
    salt = excluded.salt, updated_at = now();
end;
$$;

create or replace function public.hbu_dm_public_key(p_username text, p_password text, p_other text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare who text; result jsonb;
begin
  who := public.hbu_login(p_username, p_password);
  select k.public_jwk into result from public.hbu_dm_keys k
   where lower(k.username) = lower(trim(p_other));
  if result is null then raise exception 'That person has not set up encrypted DMs yet'; end if;
  return result;
end;
$$;

grant execute on function public.hbu_dm_key_get(text,text),
 public.hbu_dm_key_set(text,text,jsonb,text,text),
 public.hbu_dm_public_key(text,text,text) to anon, authenticated;

-- Block the old plaintext direct-message RPC path. Group headers remain supported.
create or replace function public.hbu_send(p_username text, p_password text, p_receiver text, p_message text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare sender text; target text;
begin
  select username into sender from accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if sender is null then raise exception 'Wrong username or password'; end if;
  if length(trim(coalesce(p_message, ''))) = 0 or length(p_message) > 2500 then
    raise exception 'Message must be 1-2500 characters'; end if;
  if lower(coalesce(p_receiver, 'everyone')) = 'everyone' then target := 'everyone';
  else
    select username into target from accounts where lower(username) = lower(p_receiver);
    if target is null then raise exception 'That user does not exist'; end if;
    if target = sender then raise exception 'You cannot DM yourself'; end if;
    if left(p_message, 6) <> '[[g:' and left(p_message, 13) <> 'HBU_E2EE_V1:' then
      raise exception 'Direct messages must use end-to-end encryption'; end if;
  end if;
  insert into messages ("user", message, receiver) values (sender, trim(p_message), target);
end;
$$;
notify pgrst, 'reload schema';


-- ========== invite-school-onboarding.sql ==========
-- The new HBU invite and school-onboarding migration is also available as
-- supabase/invite-school-onboarding.sql. It is safe to re-run.

alter table public.accounts
  add column if not exists invited_by text,
  add column if not exists invite_review_required boolean not null default false,
  add column if not exists invite_review_reason text,
  add column if not exists invite_reviewed_at timestamptz,
  add column if not exists school_onboarding_completed boolean not null default false,
  add column if not exists student_id_format_checked_at timestamptz;
create index if not exists accounts_invited_by_idx on public.accounts (lower(invited_by));
create table if not exists public.hbu_invites (
  id bigint generated always as identity primary key,
  code text not null unique check (code ~ '^HBU-[A-F0-9]{10}$'),
  inviter_username text not null,
  redeemed_by text,
  created_at timestamptz not null default now(),
  redeemed_at timestamptz,
  constraint hbu_invites_redemption_pair check ((redeemed_by is null) = (redeemed_at is null))
);
create index if not exists hbu_invites_inviter_unused_idx on public.hbu_invites (lower(inviter_username), created_at) where redeemed_at is null;
create index if not exists hbu_invites_redeemed_by_idx on public.hbu_invites (lower(redeemed_by)) where redeemed_by is not null;
alter table public.hbu_invites enable row level security;
revoke all on public.hbu_invites from public, anon, authenticated;
grant all on public.hbu_invites to service_role;
grant usage, select on sequence public.hbu_invites_id_seq to service_role;
do $seed_invites$
declare account_row record; generated_code text; invite_number integer;
begin
  for account_row in select a.username from public.accounts a
    where not exists (select 1 from public.hbu_invites i where lower(i.inviter_username)=lower(a.username))
  loop
    for invite_number in 1..3 loop
      loop
        generated_code := 'HBU-' || upper(encode(extensions.gen_random_bytes(5), 'hex'));
        begin
          insert into public.hbu_invites(code, inviter_username) values(generated_code, account_row.username);
          exit;
        exception when unique_violation then null;
        end;
      end loop;
    end loop;
  end loop;
end;
$seed_invites$;
create or replace function public.hbu_signup_with_invite(p_username text,p_password text,p_invite_code text)
returns text language plpgsql security definer set search_path=public,extensions as $$
declare normalized_code text; inviter text; inviter_banned_until timestamptz; new_username text; generated_code text; invite_number integer;
begin
  if p_username !~ '^[A-Za-z0-9_]{3,20}$' then raise exception 'Username must be 3-20 letters, numbers or underscores'; end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  if lower(p_username)='everyone' then raise exception 'That username is reserved'; end if;
  if exists(select 1 from public.accounts where lower(username)=lower(p_username)) then raise exception 'That username is taken'; end if;
  normalized_code:=upper(trim(coalesce(p_invite_code,'')));
  if normalized_code !~ '^HBU-[A-F0-9]{10}$' then raise exception 'That invitation code is invalid or has already been used'; end if;
  select i.inviter_username into inviter from public.hbu_invites i where i.code=normalized_code and i.redeemed_at is null for update;
  if not found or inviter is null then raise exception 'That invitation code is invalid or has already been used'; end if;
  select a.banned_until into inviter_banned_until from public.accounts a where lower(a.username)=lower(inviter);
  if inviter_banned_until is not null and inviter_banned_until > now() then raise exception 'That invitation code is invalid or has already been used'; end if;
  insert into public.accounts(username,password,student_id,invited_by) values(p_username,extensions.crypt(p_password,extensions.gen_salt('bf')),null,inviter) returning username into new_username;
  update public.hbu_invites set redeemed_by=new_username,redeemed_at=now() where code=normalized_code and redeemed_at is null;
  if not found then raise exception 'That invitation code is invalid or has already been used'; end if;
  for invite_number in 1..3 loop
    loop
      generated_code:='HBU-'||upper(encode(extensions.gen_random_bytes(5),'hex'));
      begin
        insert into public.hbu_invites(code,inviter_username) values(generated_code,new_username);
        exit;
      exception when unique_violation then null;
      end;
    end loop;
  end loop;
  return new_username;
end;
$$;
revoke all on function public.hbu_signup_with_invite(text,text,text) from public,anon,authenticated;
grant execute on function public.hbu_signup_with_invite(text,text,text) to service_role;
revoke execute on function public.hbu_signup(text,text,text) from public,anon,authenticated;
grant execute on function public.hbu_signup(text,text,text) to service_role;
create or replace function public.hbu_validate_student_id(p_username text,p_password text,p_student_id text)
returns boolean language plpgsql security definer set search_path=public,extensions as $$
declare who text;
begin
  who:=public.hbu_login(p_username,p_password);
  if coalesce(p_student_id,'') !~ '^10[0-9]{5}$' then return false; end if;
  update public.accounts set student_id_format_checked_at=now() where lower(username)=lower(who);
  return true;
end;
$$;
revoke all on function public.hbu_validate_student_id(text,text,text) from public,anon,authenticated;
grant execute on function public.hbu_validate_student_id(text,text,text) to service_role;
create or replace function public.hbu_set_school_after_id_check(p_username text,p_password text,p_school text)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare who text; existing_school text; checked_at timestamptz;
begin
  who:=public.hbu_login(p_username,p_password);
  if coalesce(p_school,'') not in ('hb-woodlawn','swanson','kenmore','barrett') then raise exception 'Choose one of the available Arlington schools.'; end if;
  select school,student_id_format_checked_at into existing_school,checked_at from public.accounts where lower(username)=lower(who) for update;
  if checked_at is null or checked_at < now()-interval '30 minutes' then raise exception 'Complete the student ID check first.'; end if;
  if existing_school is not null and existing_school<>p_school then raise exception 'Your school is already saved on this account. Contact an administrator if it needs to be changed.'; end if;
  update public.accounts set school=p_school,school_onboarding_completed=true,student_id_format_checked_at=null where lower(username)=lower(who);
  return jsonb_build_object('school',p_school,'school_onboarding_completed',true);
end;
$$;
revoke all on function public.hbu_set_school_after_id_check(text,text,text) from public,anon,authenticated;
grant execute on function public.hbu_set_school_after_id_check(text,text,text) to service_role;
notify pgrst,'reload schema';
