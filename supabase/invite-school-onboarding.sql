-- HBU invitation signup and Arlington onboarding.
-- Applied to the active Supabase project on 2026-12-07.
-- Student ID values are validated in-memory only and are never stored.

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
create index if not exists hbu_invites_inviter_unused_idx
  on public.hbu_invites (lower(inviter_username), created_at) where redeemed_at is null;
create index if not exists hbu_invites_redeemed_by_idx
  on public.hbu_invites (lower(redeemed_by)) where redeemed_by is not null;
alter table public.hbu_invites enable row level security;
revoke all on public.hbu_invites from public, anon, authenticated;
grant all on public.hbu_invites to service_role;
grant usage, select on sequence public.hbu_invites_id_seq to service_role;

comment on column public.accounts.invited_by is 'Username of the account whose single-use invitation created this account.';
comment on column public.accounts.invite_review_required is 'Set when an invited account is banned; the inviter should be reviewed by an administrator.';
comment on column public.accounts.school_onboarding_completed is 'Whether the account completed Arlington school selection; not proof of enrollment.';

do $seed_invites$
declare account_row record; generated_code text; invite_number integer;
begin
  for account_row in
    select a.username from public.accounts a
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
declare normalized_code text; inviter text; inviter_banned_until timestamptz; new_username text;
        generated_code text; invite_number integer;
begin
  if p_username !~ '^[A-Za-z0-9_]{3,20}$' then raise exception 'Username must be 3-20 letters, numbers or underscores'; end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  if lower(p_username)='everyone' then raise exception 'That username is reserved'; end if;
  if exists(select 1 from public.accounts where lower(username)=lower(p_username)) then raise exception 'That username is taken'; end if;
  normalized_code:=upper(trim(coalesce(p_invite_code,'')));
  if normalized_code !~ '^HBU-[A-F0-9]{10}$' then raise exception 'That invitation code is invalid or has already been used'; end if;
  select i.inviter_username into inviter from public.hbu_invites i
   where i.code=normalized_code and i.redeemed_at is null for update;
  if not found or inviter is null then raise exception 'That invitation code is invalid or has already been used'; end if;
  select a.banned_until into inviter_banned_until from public.accounts a where lower(a.username)=lower(inviter);
  if inviter_banned_until is not null and inviter_banned_until > now() then
    raise exception 'That invitation code is invalid or has already been used';
  end if;
  insert into public.accounts(username,password,student_id,invited_by)
  values(p_username,extensions.crypt(p_password,extensions.gen_salt('bf')),null,inviter)
  returning username into new_username;
  update public.hbu_invites set redeemed_by=new_username,redeemed_at=now()
   where code=normalized_code and redeemed_at is null;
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
  if coalesce(p_school,'') not in ('hb-woodlawn','swanson','kenmore','barrett') then
    raise exception 'Choose one of the available Arlington schools.';
  end if;
  select school,student_id_format_checked_at into existing_school,checked_at
    from public.accounts where lower(username)=lower(who) for update;
  if checked_at is null or checked_at < now()-interval '30 minutes' then
    raise exception 'Complete the student ID check first.';
  end if;
  if existing_school is not null and existing_school<>p_school then
    raise exception 'Your school is already saved on this account. Contact an administrator if it needs to be changed.';
  end if;
  update public.accounts set school=p_school,school_onboarding_completed=true,student_id_format_checked_at=null
   where lower(username)=lower(who);
  return jsonb_build_object('school',p_school,'school_onboarding_completed',true);
end;
$$;
revoke all on function public.hbu_set_school_after_id_check(text,text,text) from public,anon,authenticated;
grant execute on function public.hbu_set_school_after_id_check(text,text,text) to service_role;
notify pgrst,'reload schema';