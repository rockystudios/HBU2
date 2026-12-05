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
