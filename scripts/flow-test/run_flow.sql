-- Get-ly flow test: one brand-new company, one country, one trade, A to Z.
-- LOCAL TEST DATABASE ONLY. It refuses to install where supabase_migrations exists (every live Supabase project has it).
-- Call it inside BEGIN ... ROLLBACK so nothing is kept:  BEGIN; SELECT flowtest.run_flow('AE','<trade code>'); ROLLBACK;
-- Each step reports {step, ok, detail}. ok = true (pass), false (fail), null (info only).

DO $guard$
BEGIN
  IF to_regclass('supabase_migrations.schema_migrations') IS NOT NULL THEN
    RAISE EXCEPTION 'flowtest is for the local test database only (supabase_migrations found: this looks like a live project)';
  END IF;
END
$guard$;

CREATE SCHEMA IF NOT EXISTS flowtest;
REVOKE ALL ON SCHEMA flowtest FROM PUBLIC;

-- one step result
CREATE OR REPLACE FUNCTION flowtest.res(p_step text, p_ok boolean, p_detail jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('step', p_step, 'ok', p_ok, 'detail', p_detail));
$$;

-- act as a signed-in user (MFA done) or as the engine (postgres)
CREATE OR REPLACE FUNCTION flowtest.act_as(p_user uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_user IS NULL THEN
    EXECUTE 'RESET ROLE';
    PERFORM set_config('request.jwt.claims', '', true);
  ELSE
    PERFORM set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    EXECUTE 'SET LOCAL ROLE authenticated';
  END IF;
END $$;

-- trade list for the runner: level-3 taxonomy rows and the pack each one installs
CREATE OR REPLACE VIEW flowtest.trades AS
  SELECT x.code, x.name, coalesce(x.pack, p.pack, s.pack) AS pack, s.name AS sector
  FROM core.industry_taxonomy x
  LEFT JOIN core.industry_taxonomy p ON p.code = x.parent
  LEFT JOIN core.industry_taxonomy s ON s.code = p.parent
  WHERE x.level = 3;

-- extra steps for trades whose pack has its own flow. Returns a list of results.
CREATE OR REPLACE FUNCTION flowtest.trade_steps(p_tenant uuid, p_pack text, p_customer uuid, p_zone text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := '[]'; v jsonb; n int;
BEGIN
  IF p_pack = 'cleaning_facility' THEN
    BEGIN
      PERFORM field.save_agreement(p_tenant, null, jsonb_build_object('title','Common areas Mon-Fri','customer_id',p_customer,
        'visit_days',jsonb_build_array(1,2,3,4,5),'next_visit',current_date,'status','active','bill_visits',false));
      PERFORM field.run_agreements(p_tenant);
      SELECT count(*), jsonb_agg(DISTINCT extract(isodow FROM j.window_start AT TIME ZONE p_zone))
        INTO n, v FROM field.jobs j WHERE j.tenant_id = p_tenant;
      r := r || flowtest.res('trade: weekday visits created (Mon-Fri, 14 days = 10)', n = 10, jsonb_build_object('visits', n, 'weekdays', v));
    EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('trade: weekday visits created (Mon-Fri, 14 days = 10)', false, to_jsonb(SQLERRM)); END;
    BEGIN
      r := r || flowtest.res('trade: dispatch board in company time zone', (field.board(p_tenant, current_date))::jsonb->>'zone' = p_zone,
        jsonb_build_object('board', (field.board(p_tenant, current_date))::jsonb->>'zone', 'expected', p_zone));
    EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('trade: dispatch board in company time zone', false, to_jsonb(SQLERRM)); END;
  END IF;
  RETURN r;
END $$;

CREATE OR REPLACE FUNCTION flowtest.run_flow(p_country text, p_trade text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  uid uuid := gen_random_uuid();
  outsider uuid := gen_random_uuid();
  cp accounting.country_packs;
  tr record;
  r jsonb := '[]';
  t uuid; cust uuid; inv uuid; emp uuid; run uuid; bank uuid; trn uuid;
  cur text; zone text; std_rate numeric; v jsonb; n int; x numeric; y numeric;
  i accounting.invoices;
BEGIN
  SELECT * INTO cp FROM accounting.country_packs WHERE country = upper(p_country);
  SELECT * INTO tr FROM flowtest.trades WHERE code = p_trade;
  IF cp.country IS NULL THEN RETURN jsonb_build_array(flowtest.res('country pack exists', false, to_jsonb(p_country))); END IF;
  IF tr.code IS NULL THEN RETURN jsonb_build_array(flowtest.res('trade exists', false, to_jsonb(p_trade))); END IF;
  cur := cp.pack #>> '{locale,currency}';
  zone := coalesce(cp.pack #>> '{locale,timezone}', cp.pack #>> '{locale,tz}');
  SELECT max((rt->>'rate')::numeric) INTO std_rate
    FROM jsonb_array_elements(coalesce(cp.pack->'taxes', '[]')) tx, jsonb_array_elements(coalesce(tx->'rates', '[]')) rt
    WHERE tx->>'kind' IN ('vat', 'gst') AND coalesce(nullif(rt->>'category', ''), 'standard') = 'standard' AND rt->>'rate' IS NOT NULL;

  INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, email_confirmed_at)
  VALUES (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'flow-' || uid || '@example.invalid', '', now(), now(), '{}', '{}', now()),
         (outsider, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'flow-' || outsider || '@example.invalid', '', now(), now(), '{}', '{}', now());
  PERFORM flowtest.act_as(uid);

  -- 1. sign up and open a company
  BEGIN
    t := (public.create_tenant('Flow Test ' || tr.name)).id;
    r := r || flowtest.res('open company', t IS NOT NULL);
  EXCEPTION WHEN OTHERS THEN
    RETURN r || flowtest.res('open company', false, to_jsonb(SQLERRM));
  END;

  -- 2. country pack: currency, tax rates
  BEGIN
    v := accounting.install_country_pack(t, cp.country);
    r := r || flowtest.res('install country pack', true, jsonb_build_object('pack_status', cp.status));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('install country pack', false, to_jsonb(SQLERRM)); END;
  r := r || flowtest.res('base currency = ' || coalesce(cur, '?'), accounting.base_currency(t) = cur,
    jsonb_build_object('got', accounting.base_currency(t)));
  IF std_rate IS NULL THEN
    r := r || flowtest.res('standard VAT/GST rate', NULL, to_jsonb('pack has no VAT/GST standard rate'::text));
  ELSE
    SELECT id INTO trn FROM accounting.tax_rates WHERE tenant_id = t AND rate = std_rate AND is_active ORDER BY created_at LIMIT 1;
    r := r || flowtest.res('standard VAT/GST rate ' || trim_scale(std_rate) || '% ready on invoices', trn IS NOT NULL,
      (SELECT jsonb_agg(jsonb_build_object('name', name, 'rate', rate)) FROM accounting.tax_rates WHERE tenant_id = t));
  END IF;

  -- 2b. signup asks for the VAT/GST number (onboarding calls set_tax_number since 1672); a registered company enters it
  IF std_rate IS NOT NULL THEN
    BEGIN
      PERFORM accounting.set_tax_number(t, '100000000000003');
      r := r || flowtest.res('save VAT/GST number at signup', true);
    EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('save VAT/GST number at signup', false, to_jsonb(SQLERRM)); END;
  END IF;

  -- 3. trade pack
  BEGIN
    v := to_jsonb(accounting.install_industry_pack(t, tr.pack));
    r := r || flowtest.res('install trade pack ' || coalesce(tr.pack, '?'), tr.pack IS NOT NULL);
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('install trade pack ' || coalesce(tr.pack, '?'), false, to_jsonb(SQLERRM)); END;

  -- 4. company profile
  BEGIN
    PERFORM accounting.save_company_profile(t, jsonb_build_object('profile', jsonb_build_object('summary', tr.name)));
    r := r || flowtest.res('save company profile', true);
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('save company profile', false, to_jsonb(SQLERRM)); END;

  -- 5. customer
  BEGIN
    INSERT INTO accounting.customers (tenant_id, name, email) VALUES (t, 'First Customer', 'customer@example.invalid') RETURNING id INTO cust;
    r := r || flowtest.res('add customer', true);
  EXCEPTION WHEN OTHERS THEN RETURN r || flowtest.res('add customer', false, to_jsonb(SQLERRM)); END;

  -- 6. trade steps (pack-specific)
  BEGIN
    r := r || flowtest.trade_steps(t, tr.pack, cust, coalesce(zone, 'UTC'));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('trade steps', false, to_jsonb(SQLERRM)); END;

  -- 7. tax invoice: 2 x 500 + standard rate.
  -- Same as the accounting-service POST /invoices then PUT status=sent: the backend checks membership, then writes with the service key.
  BEGIN
    PERFORM flowtest.act_as(NULL);
    INSERT INTO accounting.invoices (tenant_id, customer_id, due_date, description, amount, line_items)
      VALUES (t, cust, current_date + 30, 'Flow test invoice', 0,
        jsonb_build_array(jsonb_build_object('description', 'Service', 'quantity', 2, 'unit_price', 500, 'tax_rate_id', trn)))
      RETURNING id INTO inv;
    UPDATE accounting.invoices SET status = 'sent', updated_at = now() WHERE id = inv;
    PERFORM flowtest.act_as(uid);
    SELECT * INTO i FROM accounting.invoices WHERE id = inv;
    x := 1000 + round(1000 * coalesce(std_rate, 0) / 100, 2);
    r := r || flowtest.res('issue invoice ' || i.invoice_number || ' in ' || coalesce(cur, '?'),
      i.currency = cur AND i.amount = x AND i.status = 'sent',
      jsonb_build_object('currency', i.currency, 'amount', i.amount, 'expected', x, 'status', i.status));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('issue invoice', false, to_jsonb(SQLERRM)); END;

  -- 8. invoice shows the seller tax number (VAT countries)
  -- what the printed invoice actually shows
  BEGIN
    v := to_jsonb(accounting.document_branding(t));  -- what the print screen reads
    r := r || flowtest.res('seller tax number on tax invoice', CASE WHEN std_rate IS NULL THEN NULL
        ELSE v->>'tax_number' = '100000000000003' END,
      jsonb_build_object('printed', v->>'tax_number', 'label', v->>'tax_label'));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('seller tax number on tax invoice', false, to_jsonb(SQLERRM)); END;

  -- 9. invoice posted to the books
  SELECT count(*), sum(l.debit), sum(l.credit) INTO n, x, y
    FROM accounting.journal_entries j JOIN accounting.journal_lines l ON l.entry_id = j.id
    WHERE j.tenant_id = t AND j.source_id = inv;
  r := r || flowtest.res('invoice posted, debits = credits', n > 0 AND x = y, jsonb_build_object('lines', n, 'debit', x, 'credit', y));

  -- 10. customer pays in full
  BEGIN
    SELECT id INTO bank FROM accounting.accounts WHERE tenant_id = t AND is_active AND is_cash ORDER BY code LIMIT 1;
    PERFORM accounting.record_payment(t, inv, NULL, bank, current_date, i.amount, 'FLOW-1');
    SELECT * INTO i FROM accounting.invoices WHERE id = inv;
    r := r || flowtest.res('record payment, invoice paid', i.status = 'paid', jsonb_build_object('status', i.status, 'paid', i.amount_paid));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('record payment, invoice paid', false, to_jsonb(SQLERRM)); END;

  -- 11. staff and payroll
  BEGIN
    emp := ((hr.save_employee(t, NULL, jsonb_build_object('first_name', 'Amina', 'last_name', 'Test', 'start_date', date_trunc('month', current_date) - interval '2 months',
      'pay_type', 'salary', 'pay_amount', 60000, 'job_title', 'Supervisor')))::jsonb->>'id')::uuid;
    r := r || flowtest.res('add employee', true);
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('add employee', false, to_jsonb(SQLERRM)); END;
  BEGIN
    run := ((hr.create_pay_run(t, (date_trunc('month', current_date) - interval '1 month')::date, current_date))::jsonb->>'id')::uuid;
    SELECT count(*), sum(gross), sum(net) INTO n, x, y FROM hr.pay_lines WHERE run_id = run;
    r := r || flowtest.res('pay run calculates', n > 0 AND x > 0 AND y > 0 AND y <= x, jsonb_build_object('lines', n, 'gross', x, 'net', y));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('pay run calculates', false, to_jsonb(SQLERRM)); END;
  BEGIN
    PERFORM hr.approve_pay_run(t, run);
    r := r || flowtest.res('approve pay run', (SELECT status FROM hr.pay_runs WHERE id = run) NOT IN ('draft', 'void'),
      to_jsonb((SELECT status FROM hr.pay_runs WHERE id = run)));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('approve pay run', false, to_jsonb(SQLERRM)); END;
  BEGIN
    v := to_jsonb(hr.pay_run_files(t, run));
    r := r || flowtest.res('bank/salary file', v IS NOT NULL AND v::text NOT IN ('null', '[]', '{}'), jsonb_build_object('size', length(v::text)));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('bank/salary file', false, to_jsonb(SQLERRM)); END;

  -- 12. books balance overall
  BEGIN
    SELECT sum(debit), sum(credit) INTO x, y FROM accounting.trial_balance(t, current_date + 31);
    r := r || flowtest.res('trial balance balances', x = y AND x > 0, jsonb_build_object('debit', x, 'credit', y));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('trial balance balances', false, to_jsonb(SQLERRM)); END;

  -- 13. what the app itself says is still missing
  BEGIN
    r := r || flowtest.res('setup check (info)', NULL, accounting.setup_check(t));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('setup check (info)', false, to_jsonb(SQLERRM)); END;

  -- 14. another signed-in user must not reach this company
  PERFORM flowtest.act_as(outsider);
  BEGIN
    PERFORM accounting.issue_invoice_from_lines(t, cust, current_date, current_date, NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('quantity', 1, 'unit_price', 1)), 'x', false);
    r := r || flowtest.res('outsider blocked', false, to_jsonb('outsider issued an invoice'::text));
  EXCEPTION WHEN OTHERS THEN r := r || flowtest.res('outsider blocked', true); END;
  SELECT count(*) INTO n FROM accounting.invoices WHERE tenant_id = t;
  r := r || flowtest.res('outsider sees no invoices', n = 0, jsonb_build_object('visible', n));

  PERFORM flowtest.act_as(NULL);
  RETURN r;
END $$;

-- never let one crash stop a batch: report it as a failed step
CREATE OR REPLACE FUNCTION flowtest.run_safe(p_country text, p_trade text)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  RETURN flowtest.run_flow(p_country, p_trade);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_array(flowtest.res('crash', false, to_jsonb(SQLERRM)));
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA flowtest FROM PUBLIC;
-- the flow runs mostly as the signed-in test user, so that role needs the helpers (local test database only)
GRANT USAGE ON SCHEMA flowtest TO authenticated;
GRANT EXECUTE ON FUNCTION flowtest.res(text, boolean, jsonb), flowtest.act_as(uuid), flowtest.trade_steps(uuid, text, uuid, text) TO authenticated;
