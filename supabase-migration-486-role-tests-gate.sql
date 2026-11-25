-- 486: Role access tests as a database check, run before every deploy and every hour.
-- sysadmin.role_tests_body() is the test suite (moved here from scripts/role-tests.sql). It always ends by
-- raising an error, so every test user, session and change it makes is rolled back.
-- sysadmin.run_role_tests() runs it, keeps the result in sysadmin.role_test_runs, and returns it.
-- public.role_tests_gate() is what the deploy script calls with the public key: it returns a run from the
-- last minute, or runs a fresh one (at most one run a minute, so it can't be used to load the database).
-- Results say how many passed and which checks failed; nothing else.

CREATE TABLE IF NOT EXISTS sysadmin.role_test_runs (
  id bigserial PRIMARY KEY,
  at timestamptz NOT NULL DEFAULT now(),
  passed int NOT NULL,
  failed text[] NOT NULL DEFAULT '{}',
  ok boolean NOT NULL,
  source text NOT NULL
);
ALTER TABLE sysadmin.role_test_runs ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION sysadmin.role_tests_body()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $tests$
DECLARE
  passed int := 0;
  failed text := '';
  t_a uuid; t_b uuid; owner_a uuid; outsider uuid; viewer uuid; admin_id uuid;
  emp record; q record; po record; u uuid; n int; ok boolean; j jsonb;
  rt_tenant uuid; rt_owner uuid; rt_types jsonb; rt_a text; rt_b text; rt_role uuid;
  tok_c text := repeat('a', 64); tok_c2 text := repeat('b', 64); tok_s text := repeat('c', 64);

BEGIN
  -- Helpers are inline: set_config switches who "auth.uid()" is, like a signed-in request would.

  -- ---------- fixtures ----------
  SELECT tenant_id, user_id INTO t_a, owner_a FROM public.tenant_members WHERE role = 'owner' ORDER BY created_at LIMIT 1;
  SELECT id INTO t_b FROM public.tenants WHERE id <> t_a ORDER BY created_at LIMIT 1;
  SELECT id INTO outsider FROM auth.users WHERE id NOT IN (SELECT user_id FROM public.tenant_members WHERE tenant_id = t_a)
    AND id NOT IN (SELECT user_id FROM sysadmin.admins) LIMIT 1;
  SELECT user_id INTO admin_id FROM sysadmin.admins LIMIT 1;
  -- the outsider becomes a viewer in company A for these tests (rolled back)
  viewer := outsider;
  INSERT INTO public.tenant_members(tenant_id, user_id, role) VALUES (t_a, viewer, 'viewer');

  -- ========== SuperAdmin ==========
  PERFORM set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  BEGIN PERFORM public.platform_overview(); failed := failed || E'\n- platform admin without two-factor was allowed';
  EXCEPTION WHEN others THEN passed := passed + 1; END;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN PERFORM public.platform_overview(); passed := passed + 1;
  EXCEPTION WHEN others THEN failed := failed || E'\n- platform admin with two-factor was refused: ' || sqlerrm; END;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  IF owner_a <> admin_id THEN
    BEGIN PERFORM public.platform_users(NULL, 10, 0); failed := failed || E'\n- a company owner could use platform admin';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;

  IF has_function_privilege('anon', 'public.platform_overview()', 'execute') THEN
    PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
    BEGIN PERFORM public.platform_overview(); failed := failed || E'\n- anon could call platform_overview';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  ELSE passed := passed + 1; END IF;

  -- read-only support view (migration 483): view only, recorded, and fully removed when it ends
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = t_b AND user_id = admin_id) THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    PERFORM public.platform_support_start(t_b, 'Role test: support view', 5);
    IF public.access_can(t_b, 'accounting.view') AND NOT public.access_can(t_b, 'accounting.create') AND NOT public.access_can(t_b, 'accounting.approve')
    THEN passed := passed + 1; ELSE failed := failed || E'\n- support view is not view-only'; END IF;
    PERFORM public.platform_support_end();
    IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = t_b AND user_id = admin_id)
       OR EXISTS (SELECT 1 FROM access.overrides WHERE tenant_id = t_b AND user_id = admin_id)
    THEN failed := failed || E'\n- ending the support view left access behind'; ELSE passed := passed + 1; END IF;
  END IF;

  -- ========== Company owner ==========
  PERFORM set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  IF public.access_can(t_a, 'accounting.create') AND public.access_can(t_a, 'access.manage') THEN passed := passed + 1;
  ELSE failed := failed || E'\n- owner could not create in accounting or manage access in own company'; END IF;

  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = t_b AND user_id = owner_a) THEN
    IF coalesce(public.access_can(t_b, 'accounting.view'), false) THEN failed := failed || E'\n- owner of company A can view company B';
    ELSE passed := passed + 1; END IF;
    IF public.access_me(t_b) IS NULL THEN passed := passed + 1;
    ELSE failed := failed || E'\n- access_me returned permissions for a company the owner is not in'; END IF;
  END IF;

  -- ========== Employee (viewer) ==========
  PERFORM set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  IF public.access_can(t_a, 'accounting.view') THEN passed := passed + 1;
  ELSE failed := failed || E'\n- viewer could not view accounting'; END IF;
  IF public.access_can(t_a, 'accounting.create') THEN failed := failed || E'\n- viewer could create in accounting'; ELSE passed := passed + 1; END IF;
  IF public.access_can(t_a, 'accounting.approve') THEN failed := failed || E'\n- viewer could approve in accounting'; ELSE passed := passed + 1; END IF;
  IF public.access_can(t_a, 'access.manage') THEN failed := failed || E'\n- viewer could manage access'; ELSE passed := passed + 1; END IF;
  BEGIN PERFORM public.access_assign(t_a, viewer, (SELECT id FROM access.roles WHERE tenant_id = t_a LIMIT 1), NULL, false);
    failed := failed || E'\n- viewer could give themselves a role';
  EXCEPTION WHEN others THEN passed := passed + 1; END;

  -- row level security: as the API role, the viewer only sees their own company's members
  -- (a role switch isn't allowed inside a function, so check the policy itself: members see only their own rows)
  IF (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.tenant_members'::regclass)
     AND NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'public.tenant_members'::regclass AND polcmd IN ('r', '*')
                     AND pg_get_expr(polqual, polrelid) NOT LIKE '%auth.uid()%')
  THEN passed := passed + 1; ELSE failed := failed || E'\n- membership rows are readable beyond the signed-in person''s own'; END IF;

  -- ========== Staff self-service (My Work) ==========
  SELECT e.tenant_id, e.user_id INTO emp FROM hr.employees e
    JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id LIMIT 1;
  IF emp.user_id IS NOT NULL THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', emp.user_id, 'role', 'authenticated')::text, true);
    IF (hr.my_work(emp.tenant_id) ->> 'employee')::boolean THEN passed := passed + 1;
    ELSE failed := failed || E'\n- an employee got no My Work'; END IF;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
    IF (hr.my_work(emp.tenant_id) ->> 'employee')::boolean THEN failed := failed || E'\n- a stranger got someone''s My Work';
    ELSE passed := passed + 1; END IF;
  END IF;

  -- ========== Customer portal ==========
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  SELECT x.id, x.tenant_id, coalesce(co.customer_id, ct.customer_id) AS cust INTO q
    FROM crm.quotes x LEFT JOIN crm.companies co ON co.id = x.company_id LEFT JOIN crm.contacts ct ON ct.id = x.contact_id
    WHERE x.status = 'sent' AND x.valid_until >= current_date AND coalesce(co.customer_id, ct.customer_id) IS NOT NULL LIMIT 1;
  IF q.id IS NOT NULL THEN
    INSERT INTO marketing.portal_settings(tenant_id, enabled) VALUES (q.tenant_id, true) ON CONFLICT (tenant_id) DO UPDATE SET enabled = true;
    INSERT INTO marketing.portal_users(tenant_id, kind, customer_id, email, name, status)
      VALUES (q.tenant_id, 'customer', q.cust, 'role-test-customer@example.com', 'Role Test Customer', 'active') RETURNING id INTO u;
    INSERT INTO marketing.portal_sessions(tenant_id, user_id, token_hash, expires_at) VALUES (q.tenant_id, u, marketing.sha(tok_c), now() + interval '1 hour');
    INSERT INTO marketing.portal_users(tenant_id, kind, customer_id, email, name, status)
      VALUES (q.tenant_id, 'customer', (SELECT id FROM accounting.customers WHERE tenant_id = q.tenant_id AND id <> q.cust LIMIT 1),
              'role-test-other@example.com', 'Role Test Other', 'active') RETURNING id INTO u;
    INSERT INTO marketing.portal_sessions(tenant_id, user_id, token_hash, expires_at) VALUES (q.tenant_id, u, marketing.sha(tok_c2), now() + interval '1 hour');

    SELECT EXISTS (SELECT 1 FROM json_array_elements(marketing.portal_quotes(tok_c)) e WHERE e ->> 'id' = q.id::text) INTO ok;
    IF ok THEN passed := passed + 1; ELSE failed := failed || E'\n- customer could not see their own quote'; END IF;
    SELECT EXISTS (SELECT 1 FROM json_array_elements(marketing.portal_quotes(tok_c2)) e WHERE e ->> 'id' = q.id::text) INTO ok;
    IF ok THEN failed := failed || E'\n- another customer could see the quote'; ELSE passed := passed + 1; END IF;
    BEGIN PERFORM marketing.portal_quote_decide(tok_c2, q.id, true, NULL); failed := failed || E'\n- another customer could accept the quote';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    PERFORM marketing.portal_quote_decide(tok_c, q.id, true, NULL);
    IF (SELECT status FROM crm.quotes WHERE id = q.id) = 'accepted' THEN passed := passed + 1; ELSE failed := failed || E'\n- accepting a quote did not mark it accepted'; END IF;
    BEGIN PERFORM marketing.portal_quote_decide(tok_c, q.id, false, NULL); failed := failed || E'\n- a quote could be answered twice';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    BEGIN PERFORM marketing.portal_supplier(tok_c); failed := failed || E'\n- a customer could open the supplier view';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;
  BEGIN PERFORM marketing.portal_quotes(repeat('f', 64)); failed := failed || E'\n- a made-up portal session was accepted';
  EXCEPTION WHEN others THEN passed := passed + 1; END;

  -- ========== Supplier portal ==========
  SELECT id, tenant_id, vendor_id INTO po FROM accounting.purchase_orders WHERE status = 'approved' AND supplier_confirmed_at IS NULL LIMIT 1;
  IF po.id IS NOT NULL THEN
    INSERT INTO marketing.portal_settings(tenant_id, enabled) VALUES (po.tenant_id, true) ON CONFLICT (tenant_id) DO UPDATE SET enabled = true;
    INSERT INTO marketing.portal_users(tenant_id, kind, vendor_id, email, name, status)
      VALUES (po.tenant_id, 'supplier', po.vendor_id, 'role-test-supplier@example.com', 'Role Test Supplier', 'active') RETURNING id INTO u;
    INSERT INTO marketing.portal_sessions(tenant_id, user_id, token_hash, expires_at) VALUES (po.tenant_id, u, marketing.sha(tok_s), now() + interval '1 hour');

    BEGIN PERFORM marketing.portal_po_confirm(tok_s, po.id, current_date - 1, NULL); failed := failed || E'\n- supplier could confirm with a past date';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    PERFORM marketing.portal_po_confirm(tok_s, po.id, current_date + 7, NULL);
    IF (SELECT supplier_confirmed_at IS NOT NULL FROM accounting.purchase_orders WHERE id = po.id) THEN passed := passed + 1;
    ELSE failed := failed || E'\n- confirming an order did not save'; END IF;
    BEGIN PERFORM marketing.portal_po_confirm(tok_s, (SELECT id FROM accounting.purchase_orders WHERE vendor_id <> po.vendor_id AND status = 'approved' LIMIT 1), current_date + 7, NULL);
      failed := failed || E'\n- supplier could confirm another supplier''s order';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    BEGIN PERFORM marketing.portal_quotes(tok_s); failed := failed || E'\n- a supplier could read customer quotes';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    -- bills sent from the portal (migration 481): draft only, once per order
    IF NOT EXISTS (SELECT 1 FROM accounting.bills WHERE po_id = po.id AND status <> 'void') THEN
      PERFORM marketing.portal_submit_bill(tok_s, po.id, 'ROLE-TEST-INV', current_date, NULL);
      IF (SELECT status FROM accounting.bills WHERE po_id = po.id AND vendor_ref = 'ROLE-TEST-INV') = 'draft' THEN passed := passed + 1;
      ELSE failed := failed || E'\n- a portal bill was not saved as a draft'; END IF;
      BEGIN PERFORM marketing.portal_submit_bill(tok_s, po.id, 'ROLE-TEST-INV-2', current_date, NULL); failed := failed || E'\n- a second portal bill was accepted for one order';
      EXCEPTION WHEN others THEN passed := passed + 1; END;
    END IF;
    BEGIN PERFORM marketing.portal_rfqs(tok_c); failed := failed || E'\n- a customer could list requests for quotes';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    -- customer orders and bookings (migration 485) are for customers only
    BEGIN PERFORM marketing.portal_orders(tok_s); failed := failed || E'\n- a supplier could read customer orders';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    BEGIN PERFORM marketing.portal_bookings(tok_s); failed := failed || E'\n- a supplier could read customer bookings';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;

  -- ========== Industry record screens (per-screen permissions, migration 478) ==========
  SELECT tm.tenant_id, tm.user_id INTO rt_tenant, rt_owner FROM public.tenant_members tm
    WHERE tm.role = 'owner' AND EXISTS (SELECT 1 FROM core.tenant_classification c WHERE c.tenant_id = tm.tenant_id) LIMIT 1;
  IF rt_tenant IS NOT NULL THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', rt_owner, 'role', 'authenticated')::text, true);
    rt_types := commerce.ir_types(rt_tenant);
    rt_a := rt_types -> 0 ->> 'code'; rt_b := rt_types -> 1 ->> 'code';
    IF cardinality(public.records_allowed_types(rt_tenant)) = jsonb_array_length(rt_types) THEN passed := passed + 1;
    ELSE failed := failed || E'\n- owner cannot open every record screen'; END IF;
    SELECT id INTO u FROM auth.users WHERE id NOT IN (SELECT user_id FROM public.tenant_members WHERE tenant_id = rt_tenant) LIMIT 1;
    INSERT INTO public.tenant_members(tenant_id, user_id, role) VALUES (rt_tenant, u, 'viewer');
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    BEGIN PERFORM commerce.ir_list(rt_tenant, rt_a, NULL); passed := passed + 1;
    EXCEPTION WHEN others THEN failed := failed || E'\n- viewer could not list records: ' || sqlerrm; END;
    BEGIN PERFORM commerce.ir_save(rt_tenant, NULL, rt_a, NULL, NULL, 'role test', '{}'::jsonb, 'open', NULL); failed := failed || E'\n- viewer could create a record';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    -- "only screen A" role: allow rec_A.*, deny every other record screen
    INSERT INTO access.roles(tenant_id, name, tier) VALUES (rt_tenant, 'Role test: screen A only', 'staff') RETURNING id INTO rt_role;
    INSERT INTO access.role_permissions(role_id, perm_key, effect) VALUES (rt_role, 'rec_' || rt_a || '.*', 'allow'), (rt_role, 'records.*', 'deny');
    INSERT INTO access.member_roles(tenant_id, user_id, role_id) VALUES (rt_tenant, u, rt_role);
    IF access.records_can(rt_tenant, rt_a, 'edit') THEN passed := passed + 1; ELSE failed := failed || E'\n- screen-A role could not edit screen A'; END IF;
    IF access.records_can(rt_tenant, rt_b, 'view') THEN failed := failed || E'\n- screen-A role could see screen B'; ELSE passed := passed + 1; END IF;
    IF cardinality(public.records_allowed_types(rt_tenant)) = 1 THEN passed := passed + 1;
    ELSE failed := failed || E'\n- screen-A role sees more than one record screen'; END IF;
    BEGIN PERFORM commerce.ir_list(rt_tenant, rt_b, NULL); failed := failed || E'\n- screen-A role could list screen B';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    IF jsonb_array_length(commerce.ir_start(rt_tenant) -> 'types') = 1 THEN passed := passed + 1;
    ELSE failed := failed || E'\n- records page shows screen-A role more than its screen'; END IF;

    -- ready-made industry roles (migration 480): installed once, and they limit the job
    PERFORM set_config('request.jwt.claims', json_build_object('sub', rt_owner, 'role', 'authenticated')::text, true);
    DELETE FROM access.roles WHERE tenant_id = rt_tenant AND name IN ('Supervisor', 'Customer desk', 'Operations', 'Billing', 'Staff');
    IF public.access_install_industry_roles(rt_tenant) = 5 AND public.access_install_industry_roles(rt_tenant) = 0 THEN passed := passed + 1;
    ELSE failed := failed || E'\n- industry roles did not install exactly once'; END IF;
    DELETE FROM access.member_roles WHERE tenant_id = rt_tenant AND user_id = u;
    INSERT INTO access.member_roles(tenant_id, user_id, role_id) SELECT rt_tenant, u, id FROM access.roles WHERE tenant_id = rt_tenant AND name = 'Staff';
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    IF public.access_can(rt_tenant, 'payroll.view') OR public.access_can(rt_tenant, 'accounting.view') OR access.records_can(rt_tenant, rt_a, 'approve') THEN
      failed := failed || E'\n- the Staff role reaches payroll, accounting or approvals';
    ELSE passed := passed + 1; END IF;
    IF access.records_can(rt_tenant, rt_a, 'create') THEN passed := passed + 1; ELSE failed := failed || E'\n- the Staff role cannot add records'; END IF;
  END IF;

  -- new menu modules exist, and viewers get view on them like every other module
  IF (SELECT count(DISTINCT module) FROM access.permissions WHERE module IN ('records','pos','tax','contracts','sustainability','meetings','marketplace','school')) = 8
  THEN passed := passed + 1; ELSE failed := failed || E'\n- a menu permission module is missing'; END IF;

  IF failed <> '' THEN
    RAISE EXCEPTION 'ROLE TESTS FAILED (% passed):%', passed, failed;
  END IF;
  -- always end with an error, so every test change is rolled back
  RAISE EXCEPTION 'ROLE TESTS: % passed', passed;
END
$tests$;
REVOKE ALL ON FUNCTION sysadmin.role_tests_body() FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION sysadmin.run_role_tests(p_source text DEFAULT 'manual')
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  msg text;
  v_passed int;
  v_failed text[];
  r sysadmin.role_test_runs;
BEGIN
  BEGIN
    PERFORM sysadmin.role_tests_body();
    msg := 'the test suite finished without reporting';
  EXCEPTION WHEN others THEN
    msg := SQLERRM;
  END;
  PERFORM set_config('request.jwt.claims', '', true);
  IF msg ~ '^ROLE TESTS: [0-9]+ passed$' THEN
    v_passed := substring(msg FROM '([0-9]+) passed')::int;
    v_failed := '{}';
  ELSIF msg LIKE 'ROLE TESTS FAILED%' THEN
    v_passed := coalesce(substring(msg FROM '([0-9]+) passed')::int, 0);
    v_failed := array(SELECT btrim(x) FROM unnest(string_to_array(substring(msg FROM position(':' IN msg) + 1), E'\n- ')) x WHERE btrim(x) <> '');
  ELSE
    -- the suite itself broke (a changed function, a missing table): that is a failure too
    v_passed := 0;
    v_failed := ARRAY['the test suite stopped: ' || left(msg, 300)];
  END IF;
  INSERT INTO sysadmin.role_test_runs (passed, failed, ok, source)
    VALUES (v_passed, v_failed, cardinality(v_failed) = 0, left(coalesce(p_source, 'manual'), 40)) RETURNING * INTO r;
  RETURN jsonb_build_object('ok', r.ok, 'passed', r.passed, 'failed', to_jsonb(r.failed), 'at', r.at);
END;
$function$;
REVOKE ALL ON FUNCTION sysadmin.run_role_tests(text) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.role_tests_gate()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r sysadmin.role_test_runs;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('role_tests_gate'));
  SELECT * INTO r FROM sysadmin.role_test_runs ORDER BY at DESC LIMIT 1;
  IF r.id IS NOT NULL AND r.at > now() - interval '1 minute' THEN
    RETURN jsonb_build_object('ok', r.ok, 'passed', r.passed, 'failed', to_jsonb(r.failed), 'at', r.at, 'fresh', false);
  END IF;
  RETURN sysadmin.run_role_tests('deploy') || jsonb_build_object('fresh', true);
END;
$function$;
REVOKE ALL ON FUNCTION public.role_tests_gate() FROM public;
GRANT EXECUTE ON FUNCTION public.role_tests_gate() TO anon, authenticated;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'role-tests-hourly';
SELECT cron.schedule('role-tests-hourly', '17 * * * *', $$SELECT sysadmin.run_role_tests('hourly')$$);
