-- 488: Role access tests, round 2. Redefines sysadmin.role_tests_body (migration 486) with checks for
-- features added after the first suite was written:
--   482 demo portal button: platform admin with two-factor only; owners and anon refused
--   483 support view: only platform admins can start one, and it cannot hand out roles
--   436 school bus text alerts: viewers cannot change them
--   437/474 car park pay online: the 64-character secret is required, the booking code alone is refused
--   484 My Work payslip: own payslip only
--   481/485 portal: customers open their orders and bookings, suppliers their RFQs; neither can use the
--   other side's actions, and a supplier cannot bill another supplier's order
-- Runner and gate (sysadmin.run_role_tests, public.role_tests_gate) are unchanged.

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

  -- ========== Added in migration 488: features built after the first suite ==========
  -- demo portal button (migration 482): platform admins with two-factor only
  PERFORM set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  BEGIN PERFORM public.platform_demo_portal_link('customer'); failed := failed || E'\n- platform admin without two-factor could open the demo portal';
  EXCEPTION WHEN others THEN passed := passed + 1; END;
  IF owner_a <> admin_id THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    BEGIN PERFORM public.platform_demo_portal_link('supplier'); failed := failed || E'\n- a company owner could open the demo portal';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    -- support view (migration 483) is for platform admins only
    BEGIN PERFORM public.platform_support_start(t_b, 'Role test: not an admin', 5); failed := failed || E'\n- a company owner could start a support view';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;
  IF has_function_privilege('anon', 'public.platform_demo_portal_link(text)', 'execute')
     OR has_function_privilege('anon', 'public.platform_support_start(uuid,text,integer)', 'execute')
  THEN failed := failed || E'\n- anon can call the demo portal or support view functions'; ELSE passed := passed + 1; END IF;
  -- the support view itself cannot hand out access
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = t_b AND user_id = admin_id) THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    PERFORM public.platform_support_start(t_b, 'Role test: support view writes', 5);
    BEGIN PERFORM public.access_assign(t_b, admin_id, (SELECT id FROM access.roles WHERE tenant_id = t_b LIMIT 1), NULL, false);
      failed := failed || E'\n- support view could give itself a role';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    PERFORM public.platform_support_end();
  END IF;

  -- school bus texts (migration 436): only managers can change them
  PERFORM set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  BEGIN PERFORM learning.school_bus_sms_set(t_a, false, true, false); failed := failed || E'\n- a viewer could change school bus text alerts';
  EXCEPTION WHEN others THEN passed := passed + 1; END;

  -- car park pay online (migrations 437, 474): needs the booking secret; the guessable code alone is refused
  IF to_regprocedure('commerce.pk_public_pay(uuid,text)') IS NULL THEN passed := passed + 1;
  ELSE failed := failed || E'\n- car park pay by booking code alone still exists'; END IF;
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  j := NULL;
  SELECT jsonb_build_object('t', tenant_id, 'c', code) INTO j FROM commerce.pk_bookings WHERE source = 'online' LIMIT 1;
  IF j IS NOT NULL THEN
    BEGIN PERFORM commerce.pk_public_pay((j ->> 't')::uuid, j ->> 'c', repeat('0', 64)); failed := failed || E'\n- a car park booking could be paid with a wrong secret';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
    BEGIN PERFORM commerce.pk_public_pay((j ->> 't')::uuid, j ->> 'c', NULL); failed := failed || E'\n- a car park booking could be paid with no secret';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;

  -- My Work payslip (migration 484): own payslip only
  IF emp.user_id IS NOT NULL THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', emp.user_id, 'role', 'authenticated')::text, true);
    IF hr.my_work(emp.tenant_id) ? 'last_payslip' THEN passed := passed + 1; ELSE failed := failed || E'\n- My Work has no payslip section'; END IF;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
    IF hr.my_work(emp.tenant_id) ? 'last_payslip' THEN failed := failed || E'\n- a stranger got someone''s payslip'; ELSE passed := passed + 1; END IF;
  END IF;

  -- portal: each side opens its own tabs (migrations 481, 485) and can't use the other side's actions
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
  IF q.id IS NOT NULL THEN
    BEGIN PERFORM marketing.portal_orders(tok_c); PERFORM marketing.portal_bookings(tok_c); passed := passed + 1;
    EXCEPTION WHEN others THEN failed := failed || E'\n- a customer could not open their orders or bookings: ' || sqlerrm; END;
    IF po.id IS NOT NULL THEN
      BEGIN PERFORM marketing.portal_submit_bill(tok_c, po.id, 'ROLE-TEST-CUST', current_date, NULL); failed := failed || E'\n- a customer could send a supplier bill';
      EXCEPTION WHEN others THEN passed := passed + 1; END;
      BEGIN PERFORM marketing.portal_po_confirm(tok_c, po.id, current_date + 7, NULL); failed := failed || E'\n- a customer could confirm a purchase order';
      EXCEPTION WHEN others THEN passed := passed + 1; END;
    END IF;
  END IF;
  IF po.id IS NOT NULL THEN
    BEGIN PERFORM marketing.portal_rfqs(tok_s); passed := passed + 1;
    EXCEPTION WHEN others THEN failed := failed || E'\n- a supplier could not list their requests for quotes: ' || sqlerrm; END;
    BEGIN PERFORM marketing.portal_submit_bill(tok_s, (SELECT id FROM accounting.purchase_orders WHERE vendor_id <> po.vendor_id AND status = 'approved' LIMIT 1), 'ROLE-TEST-OTHER', current_date, NULL);
      failed := failed || E'\n- a supplier could bill another supplier''s order';
    EXCEPTION WHEN others THEN passed := passed + 1; END;
  END IF;

  IF failed <> '' THEN
    RAISE EXCEPTION 'ROLE TESTS FAILED (% passed):%', passed, failed;
  END IF;
  -- always end with an error, so every test change is rolled back
  RAISE EXCEPTION 'ROLE TESTS: % passed', passed;
END
$tests$;
REVOKE ALL ON FUNCTION sysadmin.role_tests_body() FROM public, anon, authenticated;
