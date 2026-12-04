-- Back up the database before installing. Announces new accounts only; no backfill.
begin;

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
