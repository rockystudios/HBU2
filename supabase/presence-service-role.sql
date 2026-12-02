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
