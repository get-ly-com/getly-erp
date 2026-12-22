-- Local copy only: stand-ins for live functions the older local database doesn't have yet. Never run on the live database.
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then raise exception 'This is not the local test database'; end if;
  create schema if not exists temp_test;
  if to_regprocedure('access.request_ip()') is null then
    execute $f$create function access.request_ip() returns inet language sql stable security definer set search_path to '' as $x$ select null::inet $x$ $f$;
    execute $f$comment on function access.request_ip() is 'temp-access-test stub'$f$; end if;
  if to_regprocedure('integrations.sso_blocks(uuid)') is null then
    execute $f$create function integrations.sso_blocks(p uuid) returns boolean language sql stable security definer set search_path to '' as $x$ select false $x$ $f$;
    execute $f$comment on function integrations.sso_blocks(uuid) is 'temp-access-test stub'$f$; end if;
  if to_regprocedure('sysadmin.tenant_plan(uuid)') is null then
    execute $f$create function sysadmin.tenant_plan(p uuid) returns text language sql stable security definer set search_path to '' as $x$ select case when (select t.name from public.tenants t where t.id = p) like '%Free%' then 'free' else 'paid' end $x$ $f$;
    execute $f$comment on function sysadmin.tenant_plan(uuid) is 'temp-access-test stub'$f$; end if;
end $$;
