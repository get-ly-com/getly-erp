-- 320: Banks and co-ops (pack bank_coop): expected credit loss and capital adequacy with regulatory returns.
-- Run after 192b (deposits, loan provisions) and 174 (loans).
--
-- 1. Expected credit loss (IFRS 9 style, three stages). Every loan is put in a stage:
--      stage 1  performing          ECL = exposure x 12-month PD x LGD
--      stage 2  credit risk up      ECL = exposure x lifetime PD x LGD   (more than stage2_days late, or moved there by hand)
--      stage 3  credit impaired     ECL = exposure x 100% x LGD          (more than stage3_days late, or moved there by hand)
--    Exposure is principal left plus interest that is due and unpaid. PDs and LGD can be set per loan product
--    (falling back to the company default), and a weighted set of economic scenarios scales the result.
--    Posting brings 1226 Loan Loss Allowance to the ECL figure (Dr/Cr 6461 Loan Loss Provision).
--    Use this or the simpler "Loan provisions" by age bands, not both.
-- 2. Capital adequacy. Each asset account gets a risk weight (cash 0%, everything else 100% until you change it).
--    Risk-weighted assets = sum of balance x weight. Tier 1 capital = equity + profit to date - deductions you enter,
--    Tier 2 = items you enter + stage 1 and 2 ECL up to 1.25% of risk-weighted assets.
--    Capital adequacy ratio = (Tier 1 + Tier 2) / risk-weighted assets, checked against the minimum you set.
--    Liquidity ratio = cash and bank / member deposits.
-- 3. Regulatory returns. A return is a frozen snapshot (balance sheet, capital, loans by stage, deposits by product,
--    largest borrowers against capital). Draft, then mark submitted with the regulator's reference. The screen exports CSV.
-- All figures, rates and minimums are settings the institution enters from its regulator's rules.

CREATE OR REPLACE FUNCTION accounting.ind_account(p_tenant uuid, p_code text, p_name text, p_type text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF v_id IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash) VALUES (p_tenant, p_code, p_name, p_type, true, false)
      ON CONFLICT (tenant_id, code) DO NOTHING;
    SELECT id INTO v_id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  END IF;
  RETURN v_id;
END;
$$;

CREATE TABLE accounting.fin_ecl_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  stage2_days int NOT NULL DEFAULT 30 CHECK (stage2_days BETWEEN 1 AND 365),
  stage3_days int NOT NULL DEFAULT 90 CHECK (stage3_days BETWEEN 1 AND 1000),
  pd_12m numeric NOT NULL DEFAULT 2 CHECK (pd_12m BETWEEN 0 AND 100),
  pd_lifetime numeric NOT NULL DEFAULT 15 CHECK (pd_lifetime BETWEEN 0 AND 100),
  lgd numeric NOT NULL DEFAULT 45 CHECK (lgd BETWEEN 0 AND 100),
  -- [{name, weight (percent), factor}] - factor scales PD (1 = base case)
  scenarios jsonb NOT NULL DEFAULT '[{"name":"Base case","weight":60,"factor":1},{"name":"Better","weight":15,"factor":0.8},{"name":"Worse","weight":25,"factor":1.4}]',
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (stage3_days > stage2_days)
);

CREATE TABLE accounting.fin_ecl_product_params (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_id uuid NOT NULL,
  pd_12m numeric CHECK (pd_12m BETWEEN 0 AND 100),
  pd_lifetime numeric CHECK (pd_lifetime BETWEEN 0 AND 100),
  lgd numeric CHECK (lgd BETWEEN 0 AND 100),
  PRIMARY KEY (tenant_id, product_id)
);

CREATE TABLE accounting.fin_ecl_overrides (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_id uuid NOT NULL REFERENCES accounting.loans(id) ON DELETE CASCADE,
  stage int NOT NULL CHECK (stage IN (1, 2, 3)),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  set_by uuid DEFAULT auth.uid(),
  set_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, loan_id)
);

CREATE TABLE accounting.fin_ecl_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  ecl numeric NOT NULL,
  previous numeric NOT NULL,
  by_stage jsonb NOT NULL,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.fin_capital_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_car numeric NOT NULL DEFAULT 10.5 CHECK (min_car BETWEEN 0 AND 100),
  min_tier1 numeric NOT NULL DEFAULT 8.5 CHECK (min_tier1 BETWEEN 0 AND 100),
  min_liquidity numeric NOT NULL DEFAULT 10 CHECK (min_liquidity BETWEEN 0 AND 100),
  large_exposure_pct numeric NOT NULL DEFAULT 10 CHECK (large_exposure_pct BETWEEN 0 AND 100),
  regulator text CHECK (length(regulator) <= 120),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.fin_risk_weights (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  weight numeric NOT NULL CHECK (weight BETWEEN 0 AND 1250),
  PRIMARY KEY (tenant_id, account_id)
);

CREATE TABLE accounting.fin_capital_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tier text NOT NULL CHECK (tier IN ('tier1_add', 'tier1_deduct', 'tier2')),
  label text NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 160),
  amount numeric NOT NULL CHECK (amount >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Shared by banks and insurers: frozen returns sent to the regulator
CREATE TABLE accounting.fin_reg_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('bank_prudential', 'insurer_solvency')),
  as_of date NOT NULL,
  data jsonb NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted')),
  submitted_at timestamptz,
  submitted_by uuid,
  reference text CHECK (length(reference) <= 120),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.fin_reg_returns (tenant_id, kind, as_of);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['fin_ecl_settings', 'fin_ecl_product_params', 'fin_ecl_overrides', 'fin_ecl_runs', 'fin_capital_settings',
    'fin_risk_weights', 'fin_capital_items', 'fin_reg_returns'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- ECL ------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_ecl_settings(p_tenant uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_sc jsonb := p_data->'scenarios'; v_w numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.fin_ecl_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  IF v_sc IS NOT NULL THEN
    IF jsonb_typeof(v_sc) <> 'array' OR jsonb_array_length(v_sc) = 0 THEN RAISE EXCEPTION 'Add at least one economic scenario'; END IF;
    SELECT sum((s->>'weight')::numeric) INTO v_w FROM jsonb_array_elements(v_sc) s;
    IF round(v_w, 4) <> 100 THEN RAISE EXCEPTION 'Scenario weights must add up to 100%% (they add up to %)', v_w; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_sc) s WHERE coalesce((s->>'factor')::numeric, -1) < 0 OR btrim(coalesce(s->>'name', '')) = '') THEN
      RAISE EXCEPTION 'Each scenario needs a name and a factor of zero or more';
    END IF;
  END IF;
  UPDATE accounting.fin_ecl_settings SET
    stage2_days = coalesce(nullif(p_data->>'stage2_days', '')::int, stage2_days),
    stage3_days = coalesce(nullif(p_data->>'stage3_days', '')::int, stage3_days),
    pd_12m = coalesce(nullif(p_data->>'pd_12m', '')::numeric, pd_12m),
    pd_lifetime = coalesce(nullif(p_data->>'pd_lifetime', '')::numeric, pd_lifetime),
    lgd = coalesce(nullif(p_data->>'lgd', '')::numeric, lgd),
    scenarios = coalesce(v_sc, scenarios), updated_at = now()
  WHERE tenant_id = p_tenant;
  IF p_data ? 'products' THEN
    DELETE FROM accounting.fin_ecl_product_params WHERE tenant_id = p_tenant;
    INSERT INTO accounting.fin_ecl_product_params (tenant_id, product_id, pd_12m, pd_lifetime, lgd)
      SELECT p_tenant, (x->>'product_id')::uuid, nullif(x->>'pd_12m', '')::numeric, nullif(x->>'pd_lifetime', '')::numeric, nullif(x->>'lgd', '')::numeric
      FROM jsonb_array_elements(p_data->'products') x
      WHERE nullif(x->>'product_id', '') IS NOT NULL
        AND coalesce(x->>'pd_12m', x->>'pd_lifetime', x->>'lgd', '') <> '';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.set_ecl_stage(p_tenant uuid, p_loan uuid, p_stage int, p_reason text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.loans WHERE id = p_loan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Loan not found'; END IF;
  IF p_stage IS NULL THEN
    DELETE FROM accounting.fin_ecl_overrides WHERE tenant_id = p_tenant AND loan_id = p_loan;
    RETURN;
  END IF;
  IF p_stage NOT IN (1, 2, 3) THEN RAISE EXCEPTION 'Choose stage 1, 2 or 3'; END IF;
  IF btrim(coalesce(p_reason, '')) = '' THEN RAISE EXCEPTION 'Say why you are moving this loan'; END IF;
  INSERT INTO accounting.fin_ecl_overrides (tenant_id, loan_id, stage, reason) VALUES (p_tenant, p_loan, p_stage, btrim(left(p_reason, 500)))
    ON CONFLICT (tenant_id, loan_id) DO UPDATE SET stage = EXCLUDED.stage, reason = EXCLUDED.reason, set_by = auth.uid(), set_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ecl_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date); s accounting.fin_ecl_settings; v_factor numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO accounting.fin_ecl_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.fin_ecl_settings WHERE tenant_id = p_tenant;
  SELECT coalesce(sum((x->>'weight')::numeric / 100 * (x->>'factor')::numeric), 1) INTO v_factor FROM jsonb_array_elements(s.scenarios) x;
  RETURN (
    WITH l AS (
      SELECT ln.id, ln.number, ln.product_id, c.name AS borrower,
        coalesce((SELECT sum(principal_due - principal_paid) FROM accounting.loan_schedule x WHERE x.loan_id = ln.id), 0) AS principal_left,
        coalesce((SELECT sum(interest_due - interest_paid) FROM accounting.loan_schedule x WHERE x.loan_id = ln.id AND x.due_date <= v_as_of), 0) AS interest_due,
        coalesce((SELECT v_as_of - min(due_date) FROM accounting.loan_schedule x WHERE x.loan_id = ln.id AND x.due_date < v_as_of
          AND principal_paid + interest_paid < principal_due + interest_due), 0) AS days,
        o.stage AS manual_stage, o.reason AS manual_reason
      FROM accounting.loans ln JOIN crm.contacts c ON c.id = ln.contact_id
      LEFT JOIN accounting.fin_ecl_overrides o ON o.loan_id = ln.id AND o.tenant_id = p_tenant
      WHERE ln.tenant_id = p_tenant AND ln.status = 'active' AND ln.disbursed_on <= v_as_of),
    st AS (
      SELECT l.*, coalesce(l.manual_stage, CASE WHEN l.days > s.stage3_days THEN 3 WHEN l.days > s.stage2_days THEN 2 ELSE 1 END) AS stage,
        coalesce(pp.pd_12m, s.pd_12m) AS pd12, coalesce(pp.pd_lifetime, s.pd_lifetime) AS pdl, coalesce(pp.lgd, s.lgd) AS lgd
      FROM l LEFT JOIN accounting.fin_ecl_product_params pp ON pp.tenant_id = p_tenant AND pp.product_id = l.product_id),
    calc AS (
      SELECT st.*, greatest(principal_left + interest_due, 0) AS ead,
        CASE stage WHEN 3 THEN 100 WHEN 2 THEN least(pdl * v_factor, 100) ELSE least(pd12 * v_factor, 100) END AS pd
      FROM st),
    fin AS (SELECT calc.*, round(ead * pd / 100 * lgd / 100, 2) AS ecl FROM calc)
    SELECT jsonb_build_object(
      'as_of', v_as_of,
      'settings', to_jsonb(s) - 'tenant_id',
      'scenario_factor', round(v_factor, 4),
      'product_params', coalesce((SELECT jsonb_agg(jsonb_build_object('product_id', lp.id, 'name', lp.name, 'pd_12m', pp.pd_12m, 'pd_lifetime', pp.pd_lifetime, 'lgd', pp.lgd) ORDER BY lp.name)
        FROM accounting.loan_products lp LEFT JOIN accounting.fin_ecl_product_params pp ON pp.product_id = lp.id AND pp.tenant_id = p_tenant WHERE lp.tenant_id = p_tenant), '[]'),
      'stages', (SELECT jsonb_agg(jsonb_build_object('stage', g, 'loans', (SELECT count(*) FROM fin WHERE stage = g),
          'exposure', (SELECT coalesce(sum(ead), 0) FROM fin WHERE stage = g), 'ecl', (SELECT coalesce(sum(ecl), 0) FROM fin WHERE stage = g)) ORDER BY g)
        FROM generate_series(1, 3) g),
      'exposure', (SELECT coalesce(sum(ead), 0) FROM fin),
      'ecl', (SELECT coalesce(sum(ecl), 0) FROM fin),
      'allowance', -accounting.fin_balance(p_tenant, '1226'),
      'loans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'number', number, 'borrower', borrower, 'days', days, 'stage', stage,
          'manual', manual_stage IS NOT NULL, 'reason', manual_reason, 'ead', ead, 'pd', round(pd, 4), 'lgd', lgd, 'ecl', ecl) ORDER BY stage DESC, ecl DESC) FROM fin), '[]'),
      'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('as_of', r.as_of, 'ecl', r.ecl, 'previous', r.previous, 'created_at', r.created_at) ORDER BY r.created_at DESC)
        FROM (SELECT * FROM accounting.fin_ecl_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 12) r), '[]'),
      'is_manager', accounting.fin_is_manager(p_tenant))
  );
END;
$$;

CREATE OR REPLACE FUNCTION accounting.post_ecl(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE rep jsonb; v_req numeric; v_prev numeric; v_delta numeric; v_entry uuid; v_run uuid; v_alw uuid; v_exp uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19203));
  rep := accounting.ecl_report(p_tenant, p_as_of);
  v_req := (rep->>'ecl')::numeric; v_prev := (rep->>'allowance')::numeric; v_delta := v_req - v_prev;
  INSERT INTO accounting.fin_ecl_runs (tenant_id, as_of, ecl, previous, by_stage) VALUES (p_tenant, p_as_of, v_req, v_prev, rep->'stages') RETURNING id INTO v_run;
  IF v_delta <> 0 THEN
    v_alw := accounting.fin_account(p_tenant, '1226'); v_exp := accounting.fin_account(p_tenant, '6461');
    v_entry := accounting.insert_entry(p_tenant, p_as_of, 'Expected credit loss allowance brought to ' || v_req || ' as of ' || to_char(p_as_of, 'DD Mon YYYY'),
      'loan_provision', v_run, NULL,
      CASE WHEN v_delta > 0 THEN jsonb_build_array(jsonb_build_object('account_id', v_exp, 'debit', v_delta), jsonb_build_object('account_id', v_alw, 'credit', v_delta))
      ELSE jsonb_build_array(jsonb_build_object('account_id', v_alw, 'debit', -v_delta), jsonb_build_object('account_id', v_exp, 'credit', -v_delta)) END);
    UPDATE accounting.fin_ecl_runs SET entry_id = v_entry WHERE id = v_run;
  END IF;
  RETURN jsonb_build_object('ecl', v_req, 'previous', v_prev, 'change', v_delta);
END;
$$;

-- Capital adequacy -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_capital_settings(p_tenant uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.fin_capital_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE accounting.fin_capital_settings SET
    min_car = coalesce(nullif(p_data->>'min_car', '')::numeric, min_car),
    min_tier1 = coalesce(nullif(p_data->>'min_tier1', '')::numeric, min_tier1),
    min_liquidity = coalesce(nullif(p_data->>'min_liquidity', '')::numeric, min_liquidity),
    large_exposure_pct = coalesce(nullif(p_data->>'large_exposure_pct', '')::numeric, large_exposure_pct),
    regulator = CASE WHEN p_data ? 'regulator' THEN nullif(btrim(left(p_data->>'regulator', 120)), '') ELSE regulator END,
    updated_at = now()
  WHERE tenant_id = p_tenant;
  IF p_data ? 'weights' THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_data->'weights') w LEFT JOIN accounting.accounts a ON a.id::text = w->>'account_id' AND a.tenant_id = p_tenant AND a.type = 'asset'
               WHERE a.id IS NULL OR coalesce((w->>'weight')::numeric, -1) NOT BETWEEN 0 AND 1250) THEN
      RAISE EXCEPTION 'Each risk weight needs an asset account and a weight between 0 and 1250%%';
    END IF;
    DELETE FROM accounting.fin_risk_weights WHERE tenant_id = p_tenant;
    INSERT INTO accounting.fin_risk_weights (tenant_id, account_id, weight)
      SELECT p_tenant, (w->>'account_id')::uuid, (w->>'weight')::numeric FROM jsonb_array_elements(p_data->'weights') w;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_capital_item(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL THEN DELETE FROM accounting.fin_capital_items WHERE id = p_id AND tenant_id = p_tenant; RETURN p_id; END IF;
  IF coalesce(p_data->>'tier', '') NOT IN ('tier1_add', 'tier1_deduct', 'tier2') THEN RAISE EXCEPTION 'Choose what kind of capital item this is'; END IF;
  IF btrim(coalesce(p_data->>'label', '')) = '' THEN RAISE EXCEPTION 'Describe the item'; END IF;
  IF coalesce(nullif(p_data->>'amount', '')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter an amount of zero or more'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.fin_capital_items (tenant_id, tier, label, amount) VALUES (p_tenant, p_data->>'tier', btrim(left(p_data->>'label', 160)), round((p_data->>'amount')::numeric, 2)) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.fin_capital_items SET tier = p_data->>'tier', label = btrim(left(p_data->>'label', 160)), amount = round((p_data->>'amount')::numeric, 2)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Account balances at a date (debit minus credit), for the asset/liability/equity/revenue/expense accounts
CREATE OR REPLACE FUNCTION accounting.ind_balances(p_tenant uuid, p_as_of date)
 RETURNS TABLE (account_id uuid, code text, name text, type text, is_cash boolean, balance numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT a.id, a.code, a.name, a.type, a.is_cash, coalesce(sum(jl.debit - jl.credit), 0)
  FROM accounting.accounts a
  LEFT JOIN accounting.journal_lines jl ON jl.account_id = a.id AND jl.tenant_id = p_tenant
    AND EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.id = jl.entry_id AND e.entry_date <= p_as_of)
  WHERE a.tenant_id = p_tenant
  GROUP BY a.id, a.code, a.name, a.type, a.is_cash;
$$;

CREATE OR REPLACE FUNCTION accounting.capital_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date); s accounting.fin_capital_settings; ecl jsonb;
  v_rwa numeric; v_equity numeric; v_profit numeric; v_add numeric; v_ded numeric; v_t1 numeric; v_t2items numeric; v_ecl12 numeric; v_t2 numeric;
  v_cash numeric; v_deposits numeric; v_assets numeric; v_liab numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO accounting.fin_capital_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.fin_capital_settings WHERE tenant_id = p_tenant;
  CREATE TEMP TABLE IF NOT EXISTS _cap_bal (account_id uuid, code text, name text, type text, is_cash boolean, balance numeric, weight numeric) ON COMMIT DROP;
  DELETE FROM _cap_bal;
  INSERT INTO _cap_bal SELECT b.*, coalesce(w.weight, CASE WHEN b.is_cash THEN 0 ELSE 100 END)
    FROM accounting.ind_balances(p_tenant, v_as_of) b LEFT JOIN accounting.fin_risk_weights w ON w.account_id = b.account_id AND w.tenant_id = p_tenant;
  -- Contra-asset balances (such as the loan loss allowance) reduce exposure; never weight a negative balance
  SELECT coalesce(sum(greatest(balance, 0) * weight / 100), 0) INTO v_rwa FROM _cap_bal WHERE type = 'asset';
  SELECT coalesce(sum(balance), 0) INTO v_assets FROM _cap_bal WHERE type = 'asset';
  SELECT coalesce(-sum(balance), 0) INTO v_liab FROM _cap_bal WHERE type = 'liability';
  SELECT coalesce(-sum(balance), 0) INTO v_equity FROM _cap_bal WHERE type = 'equity';
  SELECT coalesce(-sum(balance), 0) INTO v_profit FROM _cap_bal WHERE type IN ('revenue', 'expense');
  SELECT coalesce(sum(balance), 0) INTO v_cash FROM _cap_bal WHERE is_cash;
  SELECT coalesce(-sum(balance), 0) INTO v_deposits FROM _cap_bal WHERE code IN ('2361', '2362');
  SELECT coalesce(sum(amount) FILTER (WHERE tier = 'tier1_add'), 0), coalesce(sum(amount) FILTER (WHERE tier = 'tier1_deduct'), 0),
         coalesce(sum(amount) FILTER (WHERE tier = 'tier2'), 0)
    INTO v_add, v_ded, v_t2items FROM accounting.fin_capital_items WHERE tenant_id = p_tenant;
  ecl := accounting.ecl_report(p_tenant, v_as_of);
  SELECT coalesce(sum((x->>'ecl')::numeric), 0) INTO v_ecl12 FROM jsonb_array_elements(ecl->'stages') x WHERE (x->>'stage')::int IN (1, 2);
  v_t1 := v_equity + v_profit + v_add - v_ded;
  v_t2 := v_t2items + least(v_ecl12, round(v_rwa * 0.0125, 2));
  RETURN jsonb_build_object(
    'as_of', v_as_of, 'settings', to_jsonb(s) - 'tenant_id', 'is_manager', accounting.fin_is_manager(p_tenant),
    'total_assets', v_assets, 'total_liabilities', v_liab, 'equity', v_equity, 'profit_to_date', v_profit,
    'tier1', v_t1, 'tier2', v_t2, 'tier2_items', v_t2items, 'tier2_ecl', least(v_ecl12, round(v_rwa * 0.0125, 2)), 'tier1_additions', v_add, 'tier1_deductions', v_ded,
    'total_capital', v_t1 + v_t2, 'rwa', round(v_rwa, 2),
    'car', CASE WHEN v_rwa > 0 THEN round((v_t1 + v_t2) / v_rwa * 100, 2) END,
    'tier1_ratio', CASE WHEN v_rwa > 0 THEN round(v_t1 / v_rwa * 100, 2) END,
    'cash', v_cash, 'deposits', v_deposits,
    'liquidity_ratio', CASE WHEN v_deposits > 0 THEN round(v_cash / v_deposits * 100, 2) END,
    'items', coalesce((SELECT jsonb_agg(to_jsonb(i) - 'tenant_id' ORDER BY i.tier, i.label) FROM accounting.fin_capital_items i WHERE i.tenant_id = p_tenant), '[]'),
    'assets', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'balance', balance, 'weight', weight,
        'rwa', round(greatest(balance, 0) * weight / 100, 2)) ORDER BY code) FROM _cap_bal WHERE type = 'asset' AND (balance <> 0 OR weight <> 100)), '[]'),
    'all_asset_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'weight', weight) ORDER BY code) FROM _cap_bal WHERE type = 'asset'), '[]'),
    'large_exposures', coalesce((SELECT jsonb_agg(z ORDER BY (z->>'exposure')::numeric DESC) FROM (
        SELECT jsonb_build_object('borrower', c.name, 'loans', count(*), 'exposure', sum(x.left_), 'of_capital',
          CASE WHEN v_t1 + v_t2 > 0 THEN round(sum(x.left_) / (v_t1 + v_t2) * 100, 2) END) z
        FROM (SELECT ln.contact_id, (SELECT coalesce(sum(principal_due - principal_paid), 0) FROM accounting.loan_schedule q WHERE q.loan_id = ln.id) AS left_
              FROM accounting.loans ln WHERE ln.tenant_id = p_tenant AND ln.status = 'active') x
        JOIN crm.contacts c ON c.id = x.contact_id GROUP BY c.id, c.name ORDER BY sum(x.left_) DESC LIMIT 20) q), '[]'),
    'deposits_by_product', coalesce((SELECT jsonb_agg(jsonb_build_object('product', p.name, 'kind', p.kind,
        'accounts', (SELECT count(*) FROM accounting.deposit_accounts d WHERE d.product_id = p.id AND d.status = 'open'),
        'balance', (SELECT coalesce(sum(d.balance), 0) FROM accounting.deposit_accounts d WHERE d.product_id = p.id AND d.status = 'open')) ORDER BY p.name)
        FROM accounting.deposit_products p WHERE p.tenant_id = p_tenant), '[]'),
    'ecl_stages', ecl->'stages',
    'returns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'as_of', r.as_of, 'status', r.status, 'reference', r.reference, 'submitted_at', r.submitted_at, 'created_at', r.created_at) ORDER BY r.as_of DESC, r.created_at DESC)
        FROM accounting.fin_reg_returns r WHERE r.tenant_id = p_tenant AND r.kind = 'bank_prudential'), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.make_reg_return(p_tenant uuid, p_kind text, p_as_of date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_data jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN RAISE EXCEPTION 'Choose a reporting date that is not in the future'; END IF;
  IF p_kind = 'bank_prudential' THEN v_data := accounting.capital_report(p_tenant, p_as_of) - 'returns' - 'all_asset_accounts' - 'is_manager';
  ELSIF p_kind = 'insurer_solvency' THEN v_data := accounting.solvency_report(p_tenant, p_as_of) - 'returns' - 'is_manager';
  ELSE RAISE EXCEPTION 'Unknown return'; END IF;
  INSERT INTO accounting.fin_reg_returns (tenant_id, kind, as_of, data) VALUES (p_tenant, p_kind, p_as_of,
    v_data || jsonb_build_object('institution', (SELECT name FROM public.tenants WHERE id = p_tenant), 'currency', accounting.base_currency(p_tenant)))
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.reg_return(p_tenant uuid, p_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT to_jsonb(r) - 'tenant_id' FROM accounting.fin_reg_returns r WHERE r.id = p_id AND r.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.submit_reg_return(p_tenant uuid, p_id uuid, p_reference text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_reference, '')) = '' THEN RAISE EXCEPTION 'Enter the reference the regulator gave you'; END IF;
  UPDATE accounting.fin_reg_returns SET status = 'submitted', submitted_at = now(), submitted_by = auth.uid(), reference = btrim(left(p_reference, 120))
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Draft return not found'; END IF;
END;
$$;

-- Placeholder so make_reg_return compiles before 327 defines the real insurer report
CREATE OR REPLACE FUNCTION accounting.solvency_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$ BEGIN RAISE EXCEPTION 'Solvency returns are not set up yet'; END; $$;

REVOKE ALL ON FUNCTION accounting.ind_account(uuid, text, text, text), accounting.ind_balances(uuid, date) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_ecl_settings(uuid,jsonb)', 'set_ecl_stage(uuid,uuid,integer,text)', 'ecl_report(uuid,date)', 'post_ecl(uuid,date)',
    'save_capital_settings(uuid,jsonb)', 'save_capital_item(uuid,uuid,jsonb)', 'capital_report(uuid,date)', 'make_reg_return(uuid,text,date)',
    'reg_return(uuid,uuid)', 'submit_reg_return(uuid,uuid,text)', 'solvency_report(uuid,date)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
