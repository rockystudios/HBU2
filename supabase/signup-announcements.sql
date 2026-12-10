-- Stop sending automated signup notices as private mod-bot DMs.
-- Keep the "just joined!" announcement in the public main chat only.
-- This migration is safe to run again.

begin;

create or replace function public.hbu_announce_signup()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  insert into public.messages ("user", receiver, message)
  values ('mod-bot', 'everyone', new.username || ' just joined!');
  return new;
end;
$$;
revoke all on function public.hbu_announce_signup() from public, anon, authenticated;

drop trigger if exists hbu_announce_signup on public.accounts;
create trigger hbu_announce_signup after insert on public.accounts
for each row execute function public.hbu_announce_signup();

-- Remove only old automated signup notices from the private mod-bot conversation.
delete from public.messages
 where lower("user") = 'mod-bot'
   and lower(receiver) = 'rocky'
   and message ~ '^[A-Za-z0-9_]{3,20} just joined!$';

commit;
notify pgrst, 'reload schema';
