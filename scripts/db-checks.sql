-- Read-only database checks. Run as postgres / service role (Supabase SQL editor or psql):
--   psql "$DATABASE_URL" -f scripts/db-checks.sql
-- Every query only reads. A healthy database returns zero rows from sections 2-6
-- (apart from the known, reviewed exceptions noted inline).

-- 1. Accounting and stock integrity, every company (core.integrity_report, migration 162)
SELECT t.id AS tenant_id, t.name, f->>'check' AS check, f->>'severity' AS severity,
       (f->>'count')::int AS problems, f->'sample' AS sample
FROM public.tenants t
CROSS JOIN LATERAL core.integrity_report(t.id) r
CROSS JOIN LATERAL jsonb_array_elements(r->'findings') f
WHERE (f->>'count')::int > 0
ORDER BY (f->>'severity') = 'critical' DESC, t.name;

-- Schemas exposed through the API
CREATE TEMP TABLE IF NOT EXISTS _exposed(s text);
TRUNCATE _exposed;
INSERT INTO _exposed VALUES ('public'),('accounting'),('crm'),('inventory'),('hr'),('chat'),('scheduler'),
  ('brain'),('docs'),('discuss'),('workforce'),('projects'),('billing'),('mfg'),('field'),('iot'),('comp'),
  ('spend'),('treasury'),('commerce'),('market'),('learning'),('einvoice'),('grc'),('procure'),('revenue'),
  ('marketing'),('planning'),('discovery'),('core');

-- 2. Tables without row level security (and whether the API roles can touch them)
SELECT n.nspname || '.' || c.relname AS table_name,
       has_table_privilege('anon', c.oid, 'select,insert,update,delete') AS anon_can_use,
       has_table_privilege('authenticated', c.oid, 'select,insert,update,delete') AS signed_in_can_use
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace JOIN _exposed e ON e.s = n.nspname
WHERE c.relkind IN ('r','p') AND NOT c.relrowsecurity
ORDER BY 2 DESC, 3 DESC, 1;

-- 3. Policies that don't go through membership / access helpers. Reviewed exceptions:
--    global reference tables with no tenant_id (country/industry packs, frameworks, schemes, apps).
SELECT p.schemaname || '.' || p.tablename AS table_name, p.policyname, p.permissive, p.roles, p.cmd, p.qual, p.with_check,
       EXISTS (SELECT 1 FROM information_schema.columns ic
               WHERE ic.table_schema = p.schemaname AND ic.table_name = p.tablename AND ic.column_name = 'tenant_id') AS has_tenant_id
FROM pg_policies p JOIN _exposed e ON e.s = p.schemaname
WHERE coalesce(p.qual,'') || coalesce(p.with_check,'') !~* '(tenant_members|readable_tenants|is_member|require_member|is_manager|can_|sees|own_or|roles_allow|trip_access|auth\.uid)'
ORDER BY has_tenant_id DESC, 1;

-- 4. SECURITY DEFINER functions without a pinned search_path
SELECT p.oid::regprocedure AS function_name
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN _exposed e ON e.s = n.nspname
WHERE p.prosecdef AND NOT EXISTS (SELECT 1 FROM unnest(coalesce(p.proconfig,'{}')) c WHERE c LIKE 'search_path=%');

-- 5. SECURITY DEFINER functions anyone (anon) can run that take a tenant id but never look at
--    a token, key, session or the caller's identity. Every row here needs a human look.
SELECT p.oid::regprocedure AS function_name,
       p.prosrc ~* '\m(insert|update|delete)\M' AS writes
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN _exposed e ON e.s = n.nspname
WHERE p.prosecdef AND p.prokind = 'f'
  AND has_function_privilege('anon', p.oid, 'execute')
  AND pg_get_function_identity_arguments(p.oid) ~ 'p_tenant'
  AND p.prosrc !~* '(p_key|p_token|p_secret|p_session|auth\.uid|tenant_members|is_member|require_|is_manager|role_in|serverkey|server_key)'
ORDER BY 2 DESC, 1;

-- 6. Public storage buckets
SELECT id, name, public FROM storage.buckets WHERE public;
