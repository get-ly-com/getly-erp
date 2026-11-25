-- 341: Oil and gas pack, the features that were "coming":
--   * Joint ventures: partners and working interests, cash calls invoiced to each partner (held as advances,
--     not sales), shared costs and a partner statement (share of costs against cash called and paid)
--   * Production sharing contracts: royalty, cost-oil cap, unrecovered cost carried forward, profit-oil split
--     (flat or by R-factor steps), period by period
--   * Well tests and allocation of fiscal meter volumes back to wells, posted as production
--   * AFEs (authority for expenditure): budget, supplements, approval, costs against it, overrun warnings
-- Reserves reporting and regulator production returns are in 343 (shared with mining).
-- Rates, splits and caps are entered by the company from its contracts; nothing here encodes a legal rate.

-- ---------------------------------------------------------------- joint ventures
CREATE TABLE IF NOT EXISTS mfg.og_jvs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  site_id uuid REFERENCES mfg.res_sites(id),
  we_operate boolean NOT NULL DEFAULT true,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','closed')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_jv_partners (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  jv_id uuid NOT NULL REFERENCES mfg.og_jvs(id) ON DELETE CASCADE,
  name text NOT NULL,
  is_us boolean NOT NULL DEFAULT false,
  customer_id uuid REFERENCES accounting.customers(id),
  interest_pct numeric(9,6) NOT NULL CHECK (interest_pct > 0 AND interest_pct <= 100),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_jv_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  jv_id uuid NOT NULL REFERENCES mfg.og_jvs(id),
  cost_date date NOT NULL,
  category text NOT NULL DEFAULT 'operating' CHECK (category IN ('exploration','development','operating','overhead','abandonment')),
  description text NOT NULL,
  amount numeric(16,2) NOT NULL CHECK (amount > 0),
  afe_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_cash_calls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  jv_id uuid NOT NULL REFERENCES mfg.og_jvs(id),
  call_date date NOT NULL,
  due_date date NOT NULL,
  description text NOT NULL,
  total numeric(16,2) NOT NULL CHECK (total > 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_cash_call_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  call_id uuid NOT NULL REFERENCES mfg.og_cash_calls(id),
  partner_id uuid NOT NULL REFERENCES mfg.og_jv_partners(id),
  interest_pct numeric(9,6) NOT NULL,
  amount numeric(16,2) NOT NULL,
  invoice_id uuid
);

-- ---------------------------------------------------------------- AFEs
CREATE TABLE IF NOT EXISTS mfg.og_afes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number text NOT NULL,
  title text NOT NULL,
  kind text NOT NULL DEFAULT 'drilling' CHECK (kind IN ('drilling','completion','workover','facilities','seismic','abandonment','other')),
  site_id uuid REFERENCES mfg.res_sites(id),
  jv_id uuid REFERENCES mfg.og_jvs(id),
  budget numeric(16,2) NOT NULL CHECK (budget > 0),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','closed')),
  approved_on date,
  approved_by uuid,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS mfg.og_afe_supplements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  afe_id uuid NOT NULL REFERENCES mfg.og_afes(id),
  amount numeric(16,2) NOT NULL CHECK (amount > 0),
  reason text NOT NULL,
  approved_on date NOT NULL DEFAULT current_date,
  approved_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_afe_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  afe_id uuid NOT NULL REFERENCES mfg.og_afes(id),
  cost_date date NOT NULL,
  description text NOT NULL,
  vendor text,
  reference text,
  amount numeric(16,2) NOT NULL CHECK (amount <> 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------- PSCs
CREATE TABLE IF NOT EXISTS mfg.og_pscs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  royalty_pct numeric(7,4) NOT NULL DEFAULT 0 CHECK (royalty_pct BETWEEN 0 AND 100),
  cost_cap_pct numeric(7,4) NOT NULL CHECK (cost_cap_pct BETWEEN 0 AND 100),
  contractor_pct numeric(7,4) NOT NULL CHECK (contractor_pct BETWEEN 0 AND 100),
  r_steps jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_psc_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  psc_id uuid NOT NULL REFERENCES mfg.og_pscs(id),
  cost_date date NOT NULL,
  category text NOT NULL DEFAULT 'operating' CHECK (category IN ('exploration','development','operating','abandonment')),
  description text NOT NULL,
  amount numeric(16,2) NOT NULL CHECK (amount > 0),
  recoverable boolean NOT NULL DEFAULT true,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_psc_periods (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  psc_id uuid NOT NULL REFERENCES mfg.og_pscs(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  gross_revenue numeric(18,2) NOT NULL,
  royalty numeric(18,2) NOT NULL,
  pool_open numeric(18,2) NOT NULL,
  costs_added numeric(18,2) NOT NULL,
  cost_cap numeric(18,2) NOT NULL,
  cost_oil numeric(18,2) NOT NULL,
  carry_forward numeric(18,2) NOT NULL,
  profit_oil numeric(18,2) NOT NULL,
  r_factor numeric(12,4) NOT NULL,
  contractor_pct numeric(7,4) NOT NULL,
  contractor_profit numeric(18,2) NOT NULL,
  government_profit numeric(18,2) NOT NULL,
  contractor_take numeric(18,2) NOT NULL,
  government_take numeric(18,2) NOT NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (psc_id, period_from)
);

-- ---------------------------------------------------------------- well tests and allocation
CREATE TABLE IF NOT EXISTS mfg.og_well_tests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  tested_on date NOT NULL,
  hours numeric(8,2) NOT NULL CHECK (hours > 0 AND hours <= 240),
  oil_bbl numeric(14,3) NOT NULL DEFAULT 0 CHECK (oil_bbl >= 0),
  gas_mcf numeric(14,3) NOT NULL DEFAULT 0 CHECK (gas_mcf >= 0),
  water_bbl numeric(14,3) NOT NULL DEFAULT 0 CHECK (water_bbl >= 0),
  choke text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  facility text NOT NULL,
  period_from date NOT NULL,
  period_to date NOT NULL,
  oil_bbl numeric(16,3) NOT NULL DEFAULT 0,
  gas_mcf numeric(16,3) NOT NULL DEFAULT 0,
  water_bbl numeric(16,3) NOT NULL DEFAULT 0,
  oil_factor numeric(12,6),
  gas_factor numeric(12,6),
  water_factor numeric(12,6),
  posted boolean NOT NULL DEFAULT false,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS mfg.og_allocation_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  allocation_id uuid NOT NULL REFERENCES mfg.og_allocations(id) ON DELETE CASCADE,
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  test_id uuid NOT NULL REFERENCES mfg.og_well_tests(id),
  days_on numeric(6,2) NOT NULL,
  theo_oil numeric(16,3) NOT NULL, theo_gas numeric(16,3) NOT NULL, theo_water numeric(16,3) NOT NULL,
  oil_bbl numeric(16,3) NOT NULL, gas_mcf numeric(16,3) NOT NULL, water_bbl numeric(16,3) NOT NULL,
  production_id uuid
);

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION mfg.og_jv_check(p_tenant uuid, p_jv uuid) RETURNS mfg.og_jvs
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE j mfg.og_jvs;
BEGIN
  SELECT * INTO j FROM mfg.og_jvs WHERE id = p_jv AND tenant_id = p_tenant;
  IF j.id IS NULL THEN RAISE EXCEPTION 'Joint venture not found'; END IF;
  RETURN j;
END $$;

-- ---------------------------------------------------------------- JV functions
CREATE OR REPLACE FUNCTION mfg.og_jv_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the joint venture'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.og_jvs (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.og_jvs WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Joint venture not found';
  END IF;
  UPDATE mfg.og_jvs SET name = left(trim(p_data->>'name'),120), site_id = NULLIF(p_data->>'site_id','')::uuid,
    we_operate = COALESCE((p_data->>'we_operate')::boolean, true), status = COALESCE(NULLIF(p_data->>'status',''),'active') WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_jv_partner_save(p_tenant uuid, p_jv uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; pct numeric := NULLIF(p_data->>'interest_pct','')::numeric; us boolean := COALESCE((p_data->>'is_us')::boolean, false);
  cust uuid := NULLIF(p_data->>'customer_id','')::uuid; total numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.og_jv_check(p_tenant, p_jv);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the partner'; END IF;
  IF pct IS NULL OR pct <= 0 OR pct > 100 THEN RAISE EXCEPTION 'Enter the working interest as a percentage'; END IF;
  IF NOT us AND cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF us AND EXISTS (SELECT 1 FROM mfg.og_jv_partners WHERE jv_id = p_jv AND is_us AND id IS DISTINCT FROM v) THEN RAISE EXCEPTION 'Your own company is already a partner here'; END IF;
  SELECT COALESCE(sum(interest_pct),0) INTO total FROM mfg.og_jv_partners WHERE jv_id = p_jv AND id IS DISTINCT FROM v;
  IF total + pct > 100.000001 THEN RAISE EXCEPTION 'Working interests would add up to % percent. They must total 100.', total + pct; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.og_jv_partners (tenant_id, jv_id, name, interest_pct) VALUES (p_tenant, p_jv, trim(p_data->>'name'), pct) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.og_jv_partners WHERE id = v AND jv_id = p_jv) THEN RAISE EXCEPTION 'Partner not found';
  END IF;
  UPDATE mfg.og_jv_partners SET name = left(trim(p_data->>'name'),120), interest_pct = pct, is_us = us, customer_id = CASE WHEN us THEN NULL ELSE cust END WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_jv_cost_add(p_tenant uuid, p_jv uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; a numeric := NULLIF(p_data->>'amount','')::numeric;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.og_jv_check(p_tenant, p_jv);
  IF COALESCE(trim(p_data->>'description'),'') = '' THEN RAISE EXCEPTION 'Describe the cost'; END IF;
  IF a IS NULL OR a <= 0 THEN RAISE EXCEPTION 'Enter the gross (100 percent) amount'; END IF;
  INSERT INTO mfg.og_jv_costs (tenant_id, jv_id, cost_date, category, description, amount, created_by)
  VALUES (p_tenant, p_jv, COALESCE(NULLIF(p_data->>'cost_date','')::date, current_date), COALESCE(NULLIF(p_data->>'category',''),'operating'),
    left(trim(p_data->>'description'),300), a, auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- Splits a cash call by working interest and invoices each outside partner. The invoice's sales credit is moved
-- to "Joint venture cash call advances" (a liability), since a cash call is money held for the venture, not income.
CREATE OR REPLACE FUNCTION mfg.og_cash_call_issue(p_tenant uuid, p_jv uuid, p_total numeric, p_due date, p_description text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE j mfg.og_jvs; total_pct numeric; call uuid; p record; amt numeric; inv uuid; liab uuid; rev record; done numeric := 0; n int := 0; cnt int; i int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  j := mfg.og_jv_check(p_tenant, p_jv);
  IF NOT j.we_operate THEN RAISE EXCEPTION 'Only the operator issues cash calls. Record calls you receive as bills.'; END IF;
  IF p_total IS NULL OR p_total <= 0 THEN RAISE EXCEPTION 'Enter the total amount called (100 percent)'; END IF;
  IF p_due IS NULL THEN RAISE EXCEPTION 'Enter the due date'; END IF;
  SELECT COALESCE(sum(interest_pct),0), count(*) INTO total_pct, cnt FROM mfg.og_jv_partners WHERE jv_id = j.id;
  IF abs(total_pct - 100) > 0.0001 THEN RAISE EXCEPTION 'Working interests add up to % percent. Fix them to total 100 first.', total_pct; END IF;
  IF EXISTS (SELECT 1 FROM mfg.og_jv_partners WHERE jv_id = j.id AND NOT is_us AND customer_id IS NULL) THEN RAISE EXCEPTION 'Link every outside partner to a customer so they can be invoiced'; END IF;
  INSERT INTO mfg.og_cash_calls (tenant_id, jv_id, call_date, due_date, description, total, created_by)
  VALUES (p_tenant, j.id, current_date, p_due, left(COALESCE(NULLIF(trim(p_description),''),'Cash call'),300), round(p_total,2), auth.uid()) RETURNING id INTO call;
  liab := accounting.migration_ensure_account(p_tenant, '2470', 'Joint Venture Cash Call Advances', 'liability');
  FOR p IN SELECT * FROM mfg.og_jv_partners WHERE jv_id = j.id ORDER BY is_us, interest_pct LOOP
    i := i + 1;
    amt := CASE WHEN i = cnt THEN round(p_total,2) - done ELSE round(p_total * p.interest_pct / 100, 2) END;
    done := done + amt; inv := NULL;
    IF NOT p.is_us AND amt > 0 THEN
      inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, current_date, p_due, NULL, NULL, NULL,
        jsonb_build_array(jsonb_build_object('description', left(format('%s cash call: %s (%s%% of %s)', j.name, COALESCE(NULLIF(trim(p_description),''),'Cash call'), p.interest_pct, round(p_total,2)), 500),
          'quantity', 1, 'unit_price', amt)), left(format('%s cash call', j.name), 500), true);
      FOR rev IN SELECT l.account_id, sum(l.credit - l.debit) amt FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id
                 JOIN accounting.accounts a ON a.id = l.account_id
                 WHERE e.tenant_id = p_tenant AND e.source_id = inv AND a.type IN ('revenue','income') GROUP BY l.account_id HAVING sum(l.credit - l.debit) <> 0 LOOP
        PERFORM accounting.insert_entry(p_tenant, current_date, format('%s cash call held as an advance, not sales', j.name), 'manual', call, NULL,
          jsonb_build_array(jsonb_build_object('account_id', rev.account_id, 'debit', rev.amt), jsonb_build_object('account_id', liab, 'credit', rev.amt)));
      END LOOP;
      n := n + 1;
    END IF;
    INSERT INTO mfg.og_cash_call_lines (tenant_id, call_id, partner_id, interest_pct, amount, invoice_id) VALUES (p_tenant, call, p.id, p.interest_pct, amt, inv);
  END LOOP;
  RETURN jsonb_build_object('call_id', call, 'invoices', n);
END $$;

-- Partner statement: share of costs against what was called and paid, up to a date
CREATE OR REPLACE FUNCTION mfg.og_jv_statement(p_tenant uuid, p_jv uuid, p_to date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE j mfg.og_jvs; d date := COALESCE(p_to, current_date); costs numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  j := mfg.og_jv_check(p_tenant, p_jv);
  SELECT COALESCE(sum(amount),0) INTO costs FROM mfg.og_jv_costs WHERE jv_id = j.id AND cost_date <= d;
  RETURN jsonb_build_object('jv', j.name, 'to', d, 'gross_costs', costs,
    'by_category', (SELECT COALESCE(jsonb_object_agg(category, s), '{}') FROM (SELECT category, sum(amount) s FROM mfg.og_jv_costs WHERE jv_id = j.id AND cost_date <= d GROUP BY category) x),
    'partners', (SELECT COALESCE(jsonb_agg(jsonb_build_object('partner', p.name, 'is_us', p.is_us, 'interest_pct', p.interest_pct,
        'share_of_costs', round(costs * p.interest_pct / 100, 2),
        'called', COALESCE(cl.called,0), 'paid', COALESCE(cl.paid,0),
        'balance', COALESCE(cl.called,0) - round(costs * p.interest_pct / 100, 2)) ORDER BY p.is_us DESC, p.interest_pct DESC), '[]')
      FROM mfg.og_jv_partners p
      LEFT JOIN LATERAL (SELECT sum(l.amount) called, sum(COALESCE(i.amount_paid, CASE WHEN l.invoice_id IS NULL THEN l.amount ELSE 0 END)) paid
                         FROM mfg.og_cash_call_lines l JOIN mfg.og_cash_calls c ON c.id = l.call_id LEFT JOIN accounting.invoices i ON i.id = l.invoice_id
                         WHERE l.partner_id = p.id AND c.call_date <= d) cl ON true
      WHERE p.jv_id = j.id));
END $$;

-- ---------------------------------------------------------------- AFE functions
CREATE OR REPLACE FUNCTION mfg.og_afe_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; b numeric := NULLIF(p_data->>'budget','')::numeric; jv uuid := NULLIF(p_data->>'jv_id','')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, false);
  IF jv IS NOT NULL THEN PERFORM mfg.og_jv_check(p_tenant, jv); END IF;
  IF COALESCE(trim(p_data->>'number'),'') = '' OR COALESCE(trim(p_data->>'title'),'') = '' THEN RAISE EXCEPTION 'Enter the AFE number and what it is for'; END IF;
  IF b IS NULL OR b <= 0 THEN RAISE EXCEPTION 'Enter the approved budget'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.og_afes (tenant_id, number, title, budget) VALUES (p_tenant, trim(p_data->>'number'), trim(p_data->>'title'), b) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.og_afes WHERE id = v AND tenant_id = p_tenant AND status = 'draft') THEN
    RAISE EXCEPTION 'Only a draft AFE can be changed. Add a supplement to raise an approved budget.';
  END IF;
  UPDATE mfg.og_afes SET number = left(trim(p_data->>'number'),40), title = left(trim(p_data->>'title'),200), budget = b,
    kind = COALESCE(NULLIF(p_data->>'kind',''),'drilling'), site_id = NULLIF(p_data->>'site_id','')::uuid, jv_id = jv,
    notes = NULLIF(trim(p_data->>'notes'),'') WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_afe_status(p_tenant uuid, p_afe uuid, p_status text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a mfg.og_afes;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM mfg.og_afes WHERE id = p_afe AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'AFE not found'; END IF;
  IF p_status = 'approved' AND a.status = 'draft' THEN
    UPDATE mfg.og_afes SET status = 'approved', approved_on = current_date, approved_by = auth.uid() WHERE id = a.id;
  ELSIF p_status = 'closed' AND a.status = 'approved' THEN
    UPDATE mfg.og_afes SET status = 'closed' WHERE id = a.id;
  ELSIF p_status = 'approved' AND a.status = 'closed' THEN
    UPDATE mfg.og_afes SET status = 'approved' WHERE id = a.id;
  ELSE RAISE EXCEPTION 'An AFE that is % cannot be marked %', a.status, p_status;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_afe_supplement(p_tenant uuid, p_afe uuid, p_amount numeric, p_reason text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM mfg.og_afes WHERE id = p_afe AND tenant_id = p_tenant AND status = 'approved') THEN RAISE EXCEPTION 'Supplements are added to an approved, open AFE'; END IF;
  IF COALESCE(p_amount,0) <= 0 OR COALESCE(trim(p_reason),'') = '' THEN RAISE EXCEPTION 'Enter the extra amount and the reason'; END IF;
  INSERT INTO mfg.og_afe_supplements (tenant_id, afe_id, amount, reason, approved_by) VALUES (p_tenant, p_afe, p_amount, left(trim(p_reason),300), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_afe_figures(p_afe uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('budget', a.budget, 'supplements', s.t, 'total_budget', a.budget + s.t, 'spent', c.t,
    'remaining', a.budget + s.t - c.t, 'used_pct', round(100 * c.t / NULLIF(a.budget + s.t, 0), 1), 'over_budget', c.t > a.budget + s.t)
  FROM mfg.og_afes a,
    LATERAL (SELECT COALESCE(sum(amount),0) t FROM mfg.og_afe_supplements WHERE afe_id = a.id) s,
    LATERAL (SELECT COALESCE(sum(amount),0) t FROM mfg.og_afe_costs WHERE afe_id = a.id) c
  WHERE a.id = p_afe
$$;

CREATE OR REPLACE FUNCTION mfg.og_afe_cost_add(p_tenant uuid, p_afe uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a mfg.og_afes; amt numeric := NULLIF(p_data->>'amount','')::numeric; d date := COALESCE(NULLIF(p_data->>'cost_date','')::date, current_date);
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO a FROM mfg.og_afes WHERE id = p_afe AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'AFE not found'; END IF;
  IF a.status <> 'approved' THEN RAISE EXCEPTION 'Costs can only be booked to an approved, open AFE (this one is %)', a.status; END IF;
  IF COALESCE(trim(p_data->>'description'),'') = '' OR amt IS NULL OR amt = 0 THEN RAISE EXCEPTION 'Enter what was spent and the amount'; END IF;
  INSERT INTO mfg.og_afe_costs (tenant_id, afe_id, cost_date, description, vendor, reference, amount, created_by)
  VALUES (p_tenant, a.id, d, left(trim(p_data->>'description'),300), NULLIF(trim(p_data->>'vendor'),''), NULLIF(trim(p_data->>'reference'),''), amt, auth.uid());
  -- A JV AFE also books the gross cost to the venture so partners carry their share
  IF a.jv_id IS NOT NULL AND amt > 0 THEN
    INSERT INTO mfg.og_jv_costs (tenant_id, jv_id, cost_date, category, description, amount, afe_id, created_by)
    VALUES (p_tenant, a.jv_id, d, CASE WHEN a.kind IN ('seismic') THEN 'exploration' WHEN a.kind = 'abandonment' THEN 'abandonment' ELSE 'development' END,
      left(format('AFE %s: %s', a.number, trim(p_data->>'description')),300), amt, a.id, auth.uid());
  END IF;
  RETURN mfg.og_afe_figures(a.id);
END $$;

-- ---------------------------------------------------------------- PSC functions
CREATE OR REPLACE FUNCTION mfg.og_psc_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; steps jsonb := COALESCE(p_data->'r_steps', '[]'::jsonb); st jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF COALESCE(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Name the contract'; END IF;
  IF NULLIF(p_data->>'cost_cap_pct','') IS NULL OR NULLIF(p_data->>'contractor_pct','') IS NULL THEN RAISE EXCEPTION 'Enter the cost recovery limit and your share of profit oil'; END IF;
  IF jsonb_typeof(steps) <> 'array' THEN RAISE EXCEPTION 'R-factor steps must be a list'; END IF;
  FOR st IN SELECT value FROM jsonb_array_elements(steps) LOOP
    IF NULLIF(st->>'r_from','') IS NULL OR NULLIF(st->>'contractor_pct','') IS NULL OR (st->>'contractor_pct')::numeric NOT BETWEEN 0 AND 100 THEN
      RAISE EXCEPTION 'Each R-factor step needs where it starts and your share in percent';
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM mfg.og_psc_periods WHERE psc_id = v) THEN RAISE EXCEPTION 'Periods have been worked out on these terms. Add a new contract for changed terms.'; END IF;
  IF v IS NULL THEN
    INSERT INTO mfg.og_pscs (tenant_id, name, site_id, cost_cap_pct, contractor_pct) VALUES (p_tenant, trim(p_data->>'name'), (p_data->>'site_id')::uuid, 0, 0) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM mfg.og_pscs WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contract not found';
  END IF;
  UPDATE mfg.og_pscs SET name = left(trim(p_data->>'name'),120), site_id = (p_data->>'site_id')::uuid,
    royalty_pct = COALESCE(NULLIF(p_data->>'royalty_pct','')::numeric,0), cost_cap_pct = (p_data->>'cost_cap_pct')::numeric,
    contractor_pct = (p_data->>'contractor_pct')::numeric,
    r_steps = (SELECT COALESCE(jsonb_agg(jsonb_build_object('r_from', (s->>'r_from')::numeric, 'contractor_pct', (s->>'contractor_pct')::numeric) ORDER BY (s->>'r_from')::numeric), '[]') FROM jsonb_array_elements(steps) s)
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_psc_cost_add(p_tenant uuid, p_psc uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; a numeric := NULLIF(p_data->>'amount','')::numeric; d date := COALESCE(NULLIF(p_data->>'cost_date','')::date, current_date);
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM mfg.og_pscs WHERE id = p_psc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF COALESCE(trim(p_data->>'description'),'') = '' OR a IS NULL OR a <= 0 THEN RAISE EXCEPTION 'Enter what was spent and the amount'; END IF;
  IF EXISTS (SELECT 1 FROM mfg.og_psc_periods WHERE psc_id = p_psc AND period_to >= d) THEN RAISE EXCEPTION 'That date is in a period already worked out. Date it in the next period.'; END IF;
  INSERT INTO mfg.og_psc_costs (tenant_id, psc_id, cost_date, category, description, amount, recoverable, created_by)
  VALUES (p_tenant, p_psc, d, COALESCE(NULLIF(p_data->>'category',''),'operating'), left(trim(p_data->>'description'),300), a,
    COALESCE((p_data->>'recoverable')::boolean, true), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- Cost oil and profit oil for one period. Saves the period when p_save, so the unrecovered pool carries forward.
CREATE OR REPLACE FUNCTION mfg.og_psc_run(p_tenant uuid, p_psc uuid, p_from date, p_to date, p_save boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c mfg.og_pscs; last mfg.og_psc_periods; rev numeric; roy numeric; pool numeric; added numeric; cap numeric; co numeric; po numeric;
  cum_take numeric; cum_cost numeric; r numeric; pct numeric; cp numeric; res jsonb;
BEGIN
  IF p_save THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  SELECT * INTO c FROM mfg.og_pscs WHERE id = p_psc AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_save THEN PERFORM pg_advisory_xact_lock(hashtextextended(c.id::text, 19341)); END IF;
  SELECT * INTO last FROM mfg.og_psc_periods WHERE psc_id = c.id ORDER BY period_to DESC LIMIT 1;
  IF last.id IS NOT NULL AND p_from <= last.period_to THEN RAISE EXCEPTION 'Periods run in order. The next one starts after %.', last.period_to; END IF;
  SELECT COALESCE(sum(value),0) INTO rev FROM mfg.res_production WHERE site_id = c.site_id AND log_date BETWEEN p_from AND p_to;
  roy := round(rev * c.royalty_pct / 100, 2);
  pool := COALESCE(last.carry_forward, 0)
        + CASE WHEN last.id IS NULL THEN COALESCE((SELECT sum(amount) FROM mfg.og_psc_costs WHERE psc_id = c.id AND recoverable AND cost_date < p_from),0) ELSE 0 END;
  SELECT COALESCE(sum(amount),0) INTO added FROM mfg.og_psc_costs WHERE psc_id = c.id AND recoverable AND cost_date BETWEEN p_from AND p_to
    AND (last.id IS NULL OR cost_date > last.period_to);
  cap := round((rev - roy) * c.cost_cap_pct / 100, 2);
  co := LEAST(cap, pool + added);
  po := rev - roy - co;
  SELECT COALESCE(sum(contractor_take),0) INTO cum_take FROM mfg.og_psc_periods WHERE psc_id = c.id;
  SELECT COALESCE(sum(amount),0) INTO cum_cost FROM mfg.og_psc_costs WHERE psc_id = c.id AND cost_date < p_from;
  r := CASE WHEN cum_cost > 0 THEN round(cum_take / cum_cost, 4) ELSE 0 END;
  pct := COALESCE((SELECT (s->>'contractor_pct')::numeric FROM jsonb_array_elements(c.r_steps) s WHERE (s->>'r_from')::numeric <= r ORDER BY (s->>'r_from')::numeric DESC LIMIT 1), c.contractor_pct);
  cp := round(po * pct / 100, 2);
  res := jsonb_build_object('period_from', p_from, 'period_to', p_to, 'gross_revenue', rev, 'royalty', roy, 'pool_open', pool, 'costs_added', added,
    'cost_cap', cap, 'cost_oil', co, 'carry_forward', pool + added - co, 'profit_oil', po, 'r_factor', r, 'contractor_pct', pct,
    'contractor_profit', cp, 'government_profit', po - cp, 'contractor_take', co + cp, 'government_take', roy + po - cp, 'saved', p_save);
  IF p_save THEN
    INSERT INTO mfg.og_psc_periods (tenant_id, psc_id, period_from, period_to, gross_revenue, royalty, pool_open, costs_added, cost_cap, cost_oil, carry_forward,
      profit_oil, r_factor, contractor_pct, contractor_profit, government_profit, contractor_take, government_take, created_by)
    VALUES (p_tenant, c.id, p_from, p_to, rev, roy, pool, added, cap, co, pool + added - co, po, r, pct, cp, po - cp, co + cp, roy + po - cp, auth.uid());
  END IF;
  RETURN res;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_psc_undo_last(p_tenant uuid, p_psc uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM mfg.og_psc_periods WHERE id = (SELECT id FROM mfg.og_psc_periods WHERE psc_id = p_psc AND tenant_id = p_tenant ORDER BY period_to DESC LIMIT 1);
  IF NOT FOUND THEN RAISE EXCEPTION 'No periods to undo'; END IF;
END $$;

-- ---------------------------------------------------------------- well tests and allocation
CREATE OR REPLACE FUNCTION mfg.og_well_test_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; s mfg.res_sites;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  s := mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF s.kind <> 'well' THEN RAISE EXCEPTION 'Choose a well'; END IF;
  IF COALESCE(NULLIF(p_data->>'hours','')::numeric,0) <= 0 THEN RAISE EXCEPTION 'Enter how many hours the test ran'; END IF;
  INSERT INTO mfg.og_well_tests (tenant_id, site_id, tested_on, hours, oil_bbl, gas_mcf, water_bbl, choke, notes, created_by)
  VALUES (p_tenant, s.id, COALESCE(NULLIF(p_data->>'tested_on','')::date, current_date), (p_data->>'hours')::numeric,
    COALESCE(NULLIF(p_data->>'oil_bbl','')::numeric,0), COALESCE(NULLIF(p_data->>'gas_mcf','')::numeric,0), COALESCE(NULLIF(p_data->>'water_bbl','')::numeric,0),
    NULLIF(trim(p_data->>'choke'),''), NULLIF(trim(p_data->>'notes'),''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

-- p_data: {facility, period_from, period_to, oil_bbl, gas_mcf, water_bbl, wells: [{site_id, days_on}]}
-- Each well's theoretical volume = latest test rate x days on; the fiscal meter volume is shared in proportion.
CREATE OR REPLACE FUNCTION mfg.og_allocate(p_tenant uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a uuid; w jsonb; t mfg.og_well_tests; d1 date := NULLIF(p_data->>'period_from','')::date; d2 date := NULLIF(p_data->>'period_to','')::date;
  days numeric; so numeric; sg numeric; sw numeric; fo numeric; fg numeric; fw numeric;
  mo numeric := COALESCE(NULLIF(p_data->>'oil_bbl','')::numeric,0); mg numeric := COALESCE(NULLIF(p_data->>'gas_mcf','')::numeric,0); mw numeric := COALESCE(NULLIF(p_data->>'water_bbl','')::numeric,0);
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  IF COALESCE(trim(p_data->>'facility'),'') = '' THEN RAISE EXCEPTION 'Name the facility or fiscal meter'; END IF;
  IF d1 IS NULL OR d2 IS NULL OR d2 < d1 THEN RAISE EXCEPTION 'Choose the period'; END IF;
  IF mo < 0 OR mg < 0 OR mw < 0 OR mo + mg + mw = 0 THEN RAISE EXCEPTION 'Enter the measured volumes at the fiscal meter'; END IF;
  IF jsonb_typeof(p_data->'wells') <> 'array' OR jsonb_array_length(p_data->'wells') = 0 THEN RAISE EXCEPTION 'Choose the wells that flowed to this meter'; END IF;
  INSERT INTO mfg.og_allocations (tenant_id, facility, period_from, period_to, oil_bbl, gas_mcf, water_bbl, created_by)
  VALUES (p_tenant, left(trim(p_data->>'facility'),120), d1, d2, mo, mg, mw, auth.uid()) RETURNING id INTO a;
  FOR w IN SELECT value FROM jsonb_array_elements(p_data->'wells') LOOP
    PERFORM mfg.res_site_check(p_tenant, NULLIF(w->>'site_id','')::uuid, true);
    days := COALESCE(NULLIF(w->>'days_on','')::numeric, d2 - d1 + 1);
    IF days < 0 OR days > d2 - d1 + 1 THEN RAISE EXCEPTION 'Days on must be between 0 and the days in the period'; END IF;
    SELECT * INTO t FROM mfg.og_well_tests WHERE site_id = (w->>'site_id')::uuid AND tenant_id = p_tenant AND tested_on <= d2 ORDER BY tested_on DESC, created_at DESC LIMIT 1;
    IF t.id IS NULL THEN RAISE EXCEPTION 'Well % has no test on or before %. Record a well test first.', (SELECT name FROM mfg.res_sites WHERE id = (w->>'site_id')::uuid), d2; END IF;
    INSERT INTO mfg.og_allocation_lines (tenant_id, allocation_id, site_id, test_id, days_on, theo_oil, theo_gas, theo_water, oil_bbl, gas_mcf, water_bbl)
    VALUES (p_tenant, a, t.site_id, t.id, days, round(t.oil_bbl * 24 / t.hours * days, 3), round(t.gas_mcf * 24 / t.hours * days, 3), round(t.water_bbl * 24 / t.hours * days, 3), 0, 0, 0);
  END LOOP;
  SELECT sum(theo_oil), sum(theo_gas), sum(theo_water) INTO so, sg, sw FROM mfg.og_allocation_lines WHERE allocation_id = a;
  IF (mo > 0 AND so = 0) OR (mg > 0 AND sg = 0) OR (mw > 0 AND sw = 0) THEN RAISE EXCEPTION 'The well tests show none of a fluid the meter measured, so it cannot be shared out'; END IF;
  fo := CASE WHEN so > 0 THEN mo / so END; fg := CASE WHEN sg > 0 THEN mg / sg END; fw := CASE WHEN sw > 0 THEN mw / sw END;
  UPDATE mfg.og_allocation_lines SET oil_bbl = round(theo_oil * COALESCE(fo,0), 3), gas_mcf = round(theo_gas * COALESCE(fg,0), 3), water_bbl = round(theo_water * COALESCE(fw,0), 3)
  WHERE allocation_id = a;
  UPDATE mfg.og_allocations SET oil_factor = round(fo,6), gas_factor = round(fg,6), water_factor = round(fw,6) WHERE id = a;
  RETURN jsonb_build_object('allocation_id', a, 'oil_factor', round(fo,6), 'gas_factor', round(fg,6), 'water_factor', round(fw,6),
    'lines', (SELECT jsonb_agg(jsonb_build_object('well', s.name, 'days_on', l.days_on, 'theo_oil', l.theo_oil, 'oil_bbl', l.oil_bbl, 'gas_mcf', l.gas_mcf, 'water_bbl', l.water_bbl) ORDER BY s.name)
      FROM mfg.og_allocation_lines l JOIN mfg.res_sites s ON s.id = l.site_id WHERE l.allocation_id = a));
END $$;

-- Posts each well's allocated oil as its production for the period (dated the last day), valued at the well's price
CREATE OR REPLACE FUNCTION mfg.og_allocation_post(p_tenant uuid, p_allocation uuid) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE al mfg.og_allocations; l record; pid uuid; n int := 0;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  SELECT * INTO al FROM mfg.og_allocations WHERE id = p_allocation AND tenant_id = p_tenant FOR UPDATE;
  IF al.id IS NULL THEN RAISE EXCEPTION 'Allocation not found'; END IF;
  IF al.posted THEN RAISE EXCEPTION 'This allocation is already in production'; END IF;
  FOR l IN SELECT x.*, s.unit, s.unit_price FROM mfg.og_allocation_lines x JOIN mfg.res_sites s ON s.id = x.site_id WHERE x.allocation_id = al.id AND x.oil_bbl > 0 LOOP
    INSERT INTO mfg.res_production (tenant_id, site_id, log_date, quantity, unit, value, notes, created_by)
    VALUES (p_tenant, l.site_id, al.period_to, l.oil_bbl, 'barrel', round(l.oil_bbl * COALESCE(CASE WHEN l.unit = 'barrel' THEN l.unit_price END, 0), 2),
      left(format('Allocated from %s, %s to %s (gas %s mcf, water %s bbl)', al.facility, al.period_from, al.period_to, l.gas_mcf, l.water_bbl), 300), auth.uid())
    RETURNING id INTO pid;
    UPDATE mfg.og_allocation_lines SET production_id = pid WHERE id = l.id;
    n := n + 1;
  END LOOP;
  UPDATE mfg.og_allocations SET posted = true WHERE id = al.id;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION mfg.og_allocation_remove(p_tenant uuid, p_allocation uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  DELETE FROM mfg.og_allocations WHERE id = p_allocation AND tenant_id = p_tenant AND NOT posted;
  IF NOT FOUND THEN RAISE EXCEPTION 'Allocation not found or already in production'; END IF;
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION mfg.og_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'sites', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'unit', unit) ORDER BY name), '[]') FROM mfg.res_sites WHERE tenant_id = p_tenant),
    'customers', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name), '[]') FROM accounting.customers WHERE tenant_id = p_tenant AND is_active IS NOT FALSE),
    'jvs', (SELECT COALESCE(jsonb_agg(to_jsonb(j) || jsonb_build_object(
        'partners', (SELECT COALESCE(jsonb_agg(to_jsonb(p) || jsonb_build_object('customer', c.name) ORDER BY p.is_us DESC, p.interest_pct DESC), '[]') FROM mfg.og_jv_partners p LEFT JOIN accounting.customers c ON c.id = p.customer_id WHERE p.jv_id = j.id),
        'costs', (SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.cost_date DESC), '[]') FROM (SELECT * FROM mfg.og_jv_costs WHERE jv_id = j.id ORDER BY cost_date DESC LIMIT 100) x),
        'calls', (SELECT COALESCE(jsonb_agg(to_jsonb(c) ORDER BY c.call_date DESC), '[]') FROM mfg.og_cash_calls c WHERE c.jv_id = j.id)) ORDER BY j.name), '[]')
      FROM mfg.og_jvs j WHERE j.tenant_id = p_tenant),
    'afes', (SELECT COALESCE(jsonb_agg(to_jsonb(a) || mfg.og_afe_figures(a.id) || jsonb_build_object('site', s.name,
        'costs', (SELECT COALESCE(jsonb_agg(to_jsonb(c) ORDER BY c.cost_date DESC), '[]') FROM mfg.og_afe_costs c WHERE c.afe_id = a.id),
        'supplement_list', (SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.approved_on), '[]') FROM mfg.og_afe_supplements x WHERE x.afe_id = a.id)) ORDER BY a.number), '[]')
      FROM mfg.og_afes a LEFT JOIN mfg.res_sites s ON s.id = a.site_id WHERE a.tenant_id = p_tenant),
    'pscs', (SELECT COALESCE(jsonb_agg(to_jsonb(c) || jsonb_build_object('site', s.name,
        'periods', (SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.period_from), '[]') FROM mfg.og_psc_periods x WHERE x.psc_id = c.id),
        'costs', (SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.cost_date DESC), '[]') FROM (SELECT * FROM mfg.og_psc_costs WHERE psc_id = c.id ORDER BY cost_date DESC LIMIT 100) x)) ORDER BY c.name), '[]')
      FROM mfg.og_pscs c JOIN mfg.res_sites s ON s.id = c.site_id WHERE c.tenant_id = p_tenant),
    'tests', (SELECT COALESCE(jsonb_agg(to_jsonb(t) || jsonb_build_object('well', s.name, 'oil_per_day', round(t.oil_bbl * 24 / t.hours, 2),
        'gas_per_day', round(t.gas_mcf * 24 / t.hours, 2), 'water_per_day', round(t.water_bbl * 24 / t.hours, 2),
        'water_cut_pct', round(100 * t.water_bbl / NULLIF(t.oil_bbl + t.water_bbl, 0), 1)) ORDER BY t.tested_on DESC), '[]')
      FROM (SELECT * FROM mfg.og_well_tests WHERE tenant_id = p_tenant ORDER BY tested_on DESC LIMIT 200) t JOIN mfg.res_sites s ON s.id = t.site_id),
    'allocations', (SELECT COALESCE(jsonb_agg(to_jsonb(a) || jsonb_build_object('lines', (SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object('well', s.name) ORDER BY s.name)
        FROM mfg.og_allocation_lines l JOIN mfg.res_sites s ON s.id = l.site_id WHERE l.allocation_id = a.id)) ORDER BY a.period_to DESC), '[]')
      FROM (SELECT * FROM mfg.og_allocations WHERE tenant_id = p_tenant ORDER BY period_to DESC LIMIT 60) a)
  );
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['mfg.og_jvs','mfg.og_jv_partners','mfg.og_jv_costs','mfg.og_cash_calls','mfg.og_cash_call_lines','mfg.og_afes','mfg.og_afe_supplements',
    'mfg.og_afe_costs','mfg.og_pscs','mfg.og_psc_costs','mfg.og_psc_periods','mfg.og_well_tests','mfg.og_allocations','mfg.og_allocation_lines'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_read ON %s FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'mfg' AND p.proname LIKE 'og\_%'
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname NOT IN ('og_jv_check','og_afe_figures') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
