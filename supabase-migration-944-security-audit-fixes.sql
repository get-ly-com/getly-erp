-- 944: fixes from the full security audit (2026-11-21)
--
-- 1. cron job comp-apply-due called comp.apply_due_job(), which never existed, so it failed every night.
--    Pay cycles are applied by an HR user (comp.apply_cycle), so the job is removed.
-- 2. Functions that start by requiring a signed-in company member were still executable by anon/PUBLIC.
--    They always raised for anon, but there is no reason to expose them: anon and PUBLIC lose EXECUTE.
-- 3. discuss.display_name answered for any company; a signed-in caller must now belong to p_tenant.
-- 4. accounting.export_catalog looked tables up through information_schema once per registry row, which
--    made the role tests hit the 60s statement timeout. It now reads pg_catalog.

SELECT cron.unschedule('comp-apply-due') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'comp-apply-due');

DO $do$
DECLARE r record; d text; n int := 0;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig
    FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
    WHERE p.prokind = 'f' AND has_function_privilege('anon', p.oid, 'execute')
      AND (
        (ns.nspname = ANY (string_to_array('public,accounting,crm,inventory,hr,analytics,social,integrations,chat,scheduler,brain,docs,discuss,workforce,projects,billing,mfg,field,iot,comp,spend,treasury,commerce,market,learning,einvoice,grc,procure,revenue,marketing,planning,discovery,core', ','))
         AND regexp_replace(substring(pg_get_functiondef(p.oid) from 'AS \$function\$(.*)$'), '^\s*(DECLARE.*?)?BEGIN\s+', '', 'i')
             ~* '^(PERFORM|[a-z_]+ :=) *[a-z_]+\.(require_[a-z_]+|need)\(p_tenant')
        OR (ns.nspname = 'setup' AND p.proname IN ('assign_user_role', 'revoke_user_role'))
      )
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', r.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', r.sig);
    n := n + 1;
  END LOOP;
  RAISE NOTICE 'anon lost execute on % functions', n;

  -- 3
  d := pg_get_functiondef('discuss.display_name(uuid,uuid)'::regprocedure);
  IF d !~ 'tenant_members' THEN
    d := regexp_replace(d, 'WHERE u\.id = p_user',
      'WHERE u.id = p_user AND (auth.uid() IS NULL OR EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = auth.uid()))');
    IF d !~ 'tenant_members' THEN RAISE EXCEPTION 'display_name was not patched'; END IF;
    EXECUTE d;
  END IF;

  -- 4
  d := pg_get_functiondef('accounting.export_catalog(uuid)'::regprocedure);
  IF d ~ 'information_schema' THEN
    d := regexp_replace(d, 'WHERE EXISTS \(SELECT 1\s+FROM information_schema\.columns c.*?c\.column_name = ''tenant_id''\)',
      'WHERE EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a JOIN pg_catalog.pg_class c ON c.oid = a.attrelid JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = split_part(g.key, ''.'', 1) AND c.relname = split_part(g.key, ''.'', 2) AND c.relkind IN (''r'', ''p'') AND a.attname = ''tenant_id'' AND NOT a.attisdropped)');
    IF d ~ 'information_schema' THEN RAISE EXCEPTION 'export_catalog was not patched'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

NOTIFY pgrst, 'reload schema';
