-- LOCAL TEST DATABASE ONLY. Copies of live helper functions that the older local database does not have yet, plus a server
-- key check that accepts one fixed test key. Never run this on the live database.
do $$ begin if to_regclass('supabase_migrations.schema_migrations') is not null then raise exception 'This looks like the live database'; end if; end $$;
create schema if not exists platform; create schema if not exists sysadmin;
create or replace function platform.trust_export_skip(p_schema text) returns boolean language sql immutable set search_path to '' as $f$
  select p_schema like 'pg\_%' or p_schema in ('information_schema', 'auth', 'storage', 'cron', 'net', 'vault', 'realtime',
    'supabase_functions', 'supabase_migrations', 'graphql', 'graphql_public', 'pgsodium', 'pgsodium_masks', 'extensions',
    '_realtime', '_analytics', 'pgbouncer', 'platform', 'sysadmin', 'guard') $f$;
create or replace function platform.lock_heavy(p_limit integer default null) returns boolean language sql set search_path to '' as $f$
  select count(*) > coalesce(p_limit, nullif(current_setting('erpjoy.lock_limit', true), '')::int, 1000) from pg_catalog.pg_locks where pid = pg_catalog.pg_backend_pid() $f$;
create or replace function platform.lifecycle_state(p_tenant uuid) returns text language sql stable security definer set search_path to '' as $f$
  select case when t.is_active is false then 'suspended' else 'active' end from public.tenants t where t.id = p_tenant $f$;
create or replace function accounting.portability_skip_schema(p_schema text) returns boolean language sql immutable set search_path to '' as $f$ select p_schema in ('demo', 'demo_seed', 'godseed') $f$;
create or replace function accounting.portability_secret_column(p_name text) returns boolean language sql immutable set search_path to '' as $f$
  select p_name ~ '^(token|secret|password|passwd|password_hash|pin_hash|key_hash|token_hash|code_hash|access_hash|key_cipher|api_key|private_key|wrapped_key|wrapped_private|recovery_private)$'
      or p_name ~ '_(token|secret|secret_id|cipher|password|passwd|enc|key_hash|token_hash|pin_hash|code_hash|access_hash|state_hash|api_key|private_key)$'
      or p_name ~ '^(token|secret|password)_' $f$;
create or replace function accounting.portability_module_label(p_schema text) returns text language sql immutable set search_path to '' as $f$
  select case p_schema when 'public' then 'Company' when 'core' then 'Core settings' when 'accounting' then 'Accounting' when 'commerce' then 'Shop and sales'
    when 'hr' then 'People (HR)' when 'comp' then 'Pay and rewards' when 'payroll' then 'Payroll' when 'crm' then 'Customers (CRM)' when 'mfg' then 'Manufacturing'
    when 'procure' then 'Purchasing' when 'spend' then 'Spending' when 'grc' then 'Governance and risk' when 'docs' then 'Documents' else initcap(replace(p_schema, '_', ' ')) end $f$;
create or replace function sysadmin.server_key_check(p_key text) returns text language sql stable security definer set search_path to '' as $f$
  select case when p_key = 'local-test-only-backups-key-0000000000' then 'backups' end $f$;
create or replace function platform.trust_export_queries(p_tenant uuid) returns table(schema_name text, table_name text, how text, select_sql text)
language sql stable security definer set search_path to '' as $f$
  with tabs as (
    select c.oid, n.nspname::text as nsp, c.relname::text as rel,
      (select string_agg(quote_ident(a.attname), ', ' order by a.attnum) from pg_catalog.pg_attribute a where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '') as cols,
      (select string_agg('c.' || quote_ident(a.attname), ', ' order by a.attnum) from pg_catalog.pg_attribute a where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '') as ccols
    from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r', 'p') and not c.relispartition and not platform.trust_export_skip(n.nspname)
  ), direct as (
    select t.* from tabs t join pg_catalog.pg_attribute a on a.attrelid = t.oid and a.attname = 'tenant_id' and not a.attisdropped and a.atttypid = 'uuid'::regtype
  ), child as (
    select distinct on (t.oid) t.oid, t.nsp, t.rel, t.cols, t.ccols, ca.attname::text as col, pn.nspname::text as pnsp, pc.relname::text as prel, pa.attname::text as pcol, pc.oid = 'public.tenants'::regclass as to_tenants
    from tabs t join pg_catalog.pg_constraint k on k.conrelid = t.oid and k.contype = 'f' and array_length(k.conkey, 1) = 1
    join pg_catalog.pg_attribute ca on ca.attrelid = t.oid and ca.attnum = k.conkey[1]
    join pg_catalog.pg_class pc on pc.oid = k.confrelid join pg_catalog.pg_namespace pn on pn.oid = pc.relnamespace
    join pg_catalog.pg_attribute pa on pa.attrelid = pc.oid and pa.attnum = k.confkey[1]
    where t.oid not in (select d.oid from direct d) and t.oid <> 'public.tenants'::regclass and (pc.oid in (select d.oid from direct d) or pc.oid = 'public.tenants'::regclass)
    order by t.oid, (pc.oid = 'public.tenants'::regclass) desc, k.conname
  )
  select * from (
    select 'public'::text, 'tenants'::text, 'company'::text, format('select %s from public.tenants where id = %L', (select t.cols from tabs t where t.oid = 'public.tenants'::regclass), p_tenant)
    union all select d.nsp, d.rel, 'tenant_id', format('select %s from %I.%I where tenant_id = %L', d.cols, d.nsp, d.rel, p_tenant) from direct d
    union all select c.nsp, c.rel, 'parent:' || c.pnsp || '.' || c.prel,
      case when c.to_tenants then format('select %s from %I.%I where %I = %L', c.cols, c.nsp, c.rel, c.col, p_tenant)
           else format('select %s from %I.%I c where c.%I in (select p.%I from %I.%I p where p.tenant_id = %L)', c.ccols, c.nsp, c.rel, c.col, c.pcol, c.pnsp, c.prel, p_tenant) end from child c
  ) q(schema_name, table_name, how, select_sql) order by 1, 2 $f$;
