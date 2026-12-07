-- Run once on the existing database after backing it up. Safe to re-run.
begin;

-- The initial default marks only accounts present when this column is added.
alter table public.accounts add column if not exists recreation_required boolean not null default true;
alter table public.accounts alter column recreation_required set default false;
update public.accounts set recreation_required = false
 where lower(username) = 'rocky' and recreation_required;

create or replace function public.hbu_login(p_username text, p_password text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare real_name text; needs_recreation boolean;
begin
  select username, recreation_required into real_name, needs_recreation
    from public.accounts
   where lower(username) = lower(p_username) and password = crypt(p_password, password);
  if real_name is null then raise exception 'Wrong username or password'; end if;
  if needs_recreation then
    raise exception 'Re-create your account using the same username and password and an unused invitation code. Your data will be saved.';
  end if;
  return real_name;
end;
$$;

create or replace function public.hbu_signup_with_invite(p_username text, p_password text, p_invite_code text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  normalized_code text; inviter text; inviter_banned_until timestamptz;
  existing_account public.accounts%rowtype; new_username text;
  generated_code text; invite_number integer;
begin
  if p_username !~ '^[A-Za-z0-9_]{3,20}$' then raise exception 'Username must be 3-20 letters, numbers or underscores'; end if;
  if length(coalesce(p_password, '')) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  if lower(p_username) = 'everyone' then raise exception 'That username is reserved'; end if;

  select * into existing_account from public.accounts
   where lower(username) = lower(p_username) for update;
  if found then
    if not existing_account.recreation_required then raise exception 'That username is taken'; end if;
    if existing_account.password <> crypt(p_password, existing_account.password) then
      raise exception 'Wrong username or password';
    end if;
    new_username := existing_account.username;
  end if;

  normalized_code := upper(trim(coalesce(p_invite_code, '')));
  if normalized_code !~ '^HBU-[A-F0-9]{10}$' then raise exception 'That invitation code is invalid or has already been used'; end if;
  select i.inviter_username into inviter from public.hbu_invites i
   where i.code = normalized_code and i.redeemed_at is null for update;
  if not found or inviter is null then raise exception 'That invitation code is invalid or has already been used'; end if;
  select a.banned_until into inviter_banned_until from public.accounts a where lower(a.username) = lower(inviter);
  if inviter_banned_until is not null and inviter_banned_until > now() then raise exception 'That invitation code is invalid or has already been used'; end if;

  if new_username is null then
    insert into public.accounts(username, password, student_id, invited_by)
      values (p_username, crypt(p_password, gen_salt('bf')), null, inviter)
      returning username into new_username;
  else
    update public.accounts set recreation_required = false where username = new_username;
  end if;
  update public.hbu_invites set redeemed_by = new_username, redeemed_at = now()
   where code = normalized_code and redeemed_at is null;
  if not found then raise exception 'That invitation code is invalid or has already been used'; end if;

  -- Existing accounts keep their existing invites; only new accounts get three.
  if existing_account.username is null then
    for invite_number in 1..3 loop
      loop
        generated_code := 'HBU-' || upper(encode(extensions.gen_random_bytes(5), 'hex'));
        begin
          insert into public.hbu_invites(code, inviter_username) values (generated_code, new_username);
          exit;
        exception when unique_violation then null;
        end;
      end loop;
    end loop;
  end if;
  return new_username;
end;
$$;
revoke all on function public.hbu_signup_with_invite(text, text, text) from public, anon, authenticated;
grant execute on function public.hbu_signup_with_invite(text, text, text) to service_role;

-- These older DM functions authenticated independently of hbu_login.
create or replace function public.hbu_get_dms(p_username text, p_password text, p_other text)
returns table ("user" text, message text, created_at timestamptz)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  me := public.hbu_login(p_username, p_password);
  return query
    select t."user", t.message, t.created_at from (
      select m."user", m.message, m.created_at from messages m
       where (m."user" = me and lower(m.receiver) = lower(p_other))
          or (lower(m."user") = lower(p_other) and m.receiver = me)
       order by m.created_at desc limit 100
    ) t order by t.created_at asc;
end;
$$;

create or replace function public.hbu_dm_partners(p_username text, p_password text)
returns table (partner text)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  me := public.hbu_login(p_username, p_password);
  return query
    select distinct case when m."user" = me then m.receiver else m."user" end
      from messages m
     where m.receiver <> 'everyone' and (m."user" = me or m.receiver = me);
end;
$$;

create or replace function public.hbu_inbox(p_username text, p_password text)
returns table (partner text, last_at timestamptz, last_user text, last_message text)
language plpgsql security definer set search_path = public, extensions as $$
declare me text;
begin
  me := public.hbu_login(p_username, p_password);
  return query
    select distinct on (p) p, m.created_at, m."user", m.message
      from (
        select case when m2."user" = me then m2.receiver else m2."user" end as p, m2.id
          from messages m2
         where m2.receiver <> 'everyone' and (m2."user" = me or m2.receiver = me)
      ) x
      join messages m on m.id = x.id
     order by p, m.created_at desc;
end;
$$;

create or replace function public.hbu_send(p_username text, p_password text, p_receiver text, p_message text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare sender text; target text;
begin
  sender := public.hbu_login(p_username, p_password);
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
commit;
