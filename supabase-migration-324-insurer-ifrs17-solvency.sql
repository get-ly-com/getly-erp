-- 324: Insurers (pack insurer): IFRS 17 measurement (premium allocation approach) and solvency returns. Run after 192b, 320.
-- IFRS 17 (premium allocation approach, PAA). Contracts are grouped by product line and the year cover started.
--   Liability for remaining coverage (LRC) = premium invoiced - insurance revenue earned so far (time apportioned).
--   Onerous test: expected claims and expenses on the cover still to run (expected loss ratio + expense ratio, settings)
--   above the premium for that cover = loss component, booked to 2384 Onerous Contract Loss Component.
--   Liability for incurred claims (LIC) = case reserves (Claims page) + IBNR (incurred but not reported: a percentage of
--   premium earned in the last 12 months) + risk adjustment (a percentage of case + IBNR). IBNR and risk adjustment can be
--   discounted at a rate over the average settlement period.
--   Posting brings 2382 IBNR Reserve, 2383 Risk Adjustment and 2384 Loss Component to the measured figures
--   (other side 5302 Insurance Service Expense - IBNR and Risk Adjustment, 5303 Onerous Contract Losses).
-- Solvency: a standard-formula style capital requirement with your regulator's factors:
--   premium risk = premium written net of reinsurance (last 12 months) x factor
--   reserve risk = claims reserves + IBNR net of reinsurance x factor
--   SCR = sqrt(P^2 + R^2 + 2 x correlation x P x R) + catastrophe charge + operational risk (% of premium)
--   own funds = assets - liabilities + capital items you add (Tier 2) - deductions; ratio = own funds / SCR; MCR = max(floor, 35% SCR)
--   A return is frozen and marked submitted with the regulator's reference (fin_reg_returns from 320).

CREATE TABLE accounting.ins_ifrs17_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  ibnr_pct numeric NOT NULL DEFAULT 5 CHECK (ibnr_pct BETWEEN 0 AND 100),
  ra_pct numeric NOT NULL DEFAULT 8 CHECK (ra_pct BETWEEN 0 AND 100),
  expected_loss_ratio numeric NOT NULL DEFAULT 60 CHECK (expected_loss_ratio BETWEEN 0 AND 500),
  expense_ratio numeric NOT NULL DEFAULT 15 CHECK (expense_ratio BETWEEN 0 AND 200),
  discount_rate numeric NOT NULL DEFAULT 0 CHECK (discount_rate BETWEEN 0 AND 50),
  settle_years numeric NOT NULL DEFAULT 1 CHECK (settle_years BETWEEN 0 AND 30),
  -- per product line overrides: {"motor": {"expected_loss_ratio": 75, "ibnr_pct": 8}}
  line_overrides jsonb NOT NULL DEFAULT '{}',
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_ifrs17_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  ibnr numeric NOT NULL, ra numeric NOT NULL, loss_component numeric NOT NULL,
  groups jsonb NOT NULL,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_solvency_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  premium_factor numeric NOT NULL DEFAULT 15 CHECK (premium_factor BETWEEN 0 AND 100),
  reserve_factor numeric NOT NULL DEFAULT 20 CHECK (reserve_factor BETWEEN 0 AND 100),
  correlation numeric NOT NULL DEFAULT 0.5 CHECK (correlation BETWEEN -1 AND 1),
  cat_charge numeric NOT NULL DEFAULT 0 CHECK (cat_charge >= 0),
  op_pct numeric NOT NULL DEFAULT 3 CHECK (op_pct BETWEEN 0 AND 100),
  mcr_floor numeric NOT NULL DEFAULT 0 CHECK (mcr_floor >= 0),
  min_ratio numeric NOT NULL DEFAULT 100 CHECK (min_ratio BETWEEN 0 AND 1000),
  regulator text CHECK (length(regulator) <= 120),
  updated_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ins_ifrs17_settings', 'ins_ifrs17_runs', 'ins_solvency_settings'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION accounting.save_ifrs17_settings(p_tenant uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ins_ifrs17_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  IF p_data ? 'line_overrides' AND jsonb_typeof(p_data->'line_overrides') <> 'object' THEN RAISE EXCEPTION 'Line overrides must be a list by product line'; END IF;
  UPDATE accounting.ins_ifrs17_settings SET
    ibnr_pct = coalesce(nullif(p_data->>'ibnr_pct', '')::numeric, ibnr_pct),
    ra_pct = coalesce(nullif(p_data->>'ra_pct', '')::numeric, ra_pct),
    expected_loss_ratio = coalesce(nullif(p_data->>'expected_loss_ratio', '')::numeric, expected_loss_ratio),
    expense_ratio = coalesce(nullif(p_data->>'expense_ratio', '')::numeric, expense_ratio),
    discount_rate = coalesce(nullif(p_data->>'discount_rate', '')::numeric, discount_rate),
    settle_years = coalesce(nullif(p_data->>'settle_years', '')::numeric, settle_years),
    line_overrides = coalesce(p_data->'line_overrides', line_overrides), updated_at = now()
  WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ifrs17_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date); s accounting.ins_ifrs17_settings; v_df numeric; groups jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO accounting.ins_ifrs17_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.ins_ifrs17_settings WHERE tenant_id = p_tenant;
  v_df := CASE WHEN s.discount_rate > 0 THEN 1 / power(1 + s.discount_rate / 100, s.settle_years) ELSE 1 END;
  WITH sch AS (
    SELECT pr.line, extract(year FROM p.start_date)::int AS cohort, sc.amount, sc.invoice_id, sc.period_start, sc.period_end,
      CASE WHEN v_as_of < sc.period_start THEN 0 WHEN v_as_of >= sc.period_end THEN 1
           ELSE (v_as_of - sc.period_start + 1)::numeric / (sc.period_end - sc.period_start + 1) END AS elapsed,
      CASE WHEN sc.period_end < v_as_of - 365 THEN 0 WHEN sc.period_start > v_as_of THEN 0
           ELSE (least(sc.period_end, v_as_of) - greatest(sc.period_start, v_as_of - 364) + 1)::numeric / (sc.period_end - sc.period_start + 1) END AS last12
    FROM accounting.ins_premium_schedule sc JOIN accounting.ins_policies p ON p.id = sc.policy_id JOIN accounting.ins_products pr ON pr.id = p.product_id
    WHERE sc.tenant_id = p_tenant AND NOT sc.cancelled AND p.start_date <= v_as_of),
  g AS (
    SELECT line, cohort,
      round(sum(amount) FILTER (WHERE invoice_id IS NOT NULL), 2) AS invoiced,
      round(sum(amount * elapsed), 2) AS earned,
      round(sum(amount * greatest(last12, 0)), 2) AS earned_12m,
      round(sum(amount * (1 - elapsed)), 2) AS unexpired
    FROM sch GROUP BY line, cohort),
  c AS (
    SELECT pr.line, extract(year FROM p.start_date)::int AS cohort, sum(k.reserve) AS case_reserve,
      sum(k.paid_amount) FILTER (WHERE k.paid_on <= v_as_of) AS paid
    FROM accounting.ins_claims k JOIN accounting.ins_policies p ON p.id = k.policy_id JOIN accounting.ins_products pr ON pr.id = p.product_id
    WHERE k.tenant_id = p_tenant AND k.notified_on <= v_as_of GROUP BY 1, 2),
  m AS (
    SELECT g.*, coalesce(c.case_reserve, 0) AS case_reserve, coalesce(c.paid, 0) AS claims_paid,
      coalesce((s.line_overrides->g.line->>'ibnr_pct')::numeric, s.ibnr_pct) AS ibnr_pct,
      coalesce((s.line_overrides->g.line->>'expected_loss_ratio')::numeric, s.expected_loss_ratio) AS elr,
      coalesce((s.line_overrides->g.line->>'expense_ratio')::numeric, s.expense_ratio) AS exr
    FROM g LEFT JOIN c ON c.line = g.line AND c.cohort = g.cohort),
  r AS (
    SELECT m.*, round(earned_12m * ibnr_pct / 100 * v_df, 2) AS ibnr,
      round((case_reserve + earned_12m * ibnr_pct / 100) * s.ra_pct / 100 * v_df, 2) AS ra,
      round(greatest(unexpired * (elr + exr) / 100 - unexpired, 0), 2) AS loss_component
    FROM m)
  SELECT coalesce(jsonb_agg(jsonb_build_object('line', line, 'cohort', cohort, 'invoiced', coalesce(invoiced, 0), 'earned', earned, 'lrc', coalesce(invoiced, 0) - earned,
      'unexpired', unexpired, 'onerous', loss_component > 0, 'loss_component', loss_component, 'case_reserve', case_reserve, 'ibnr', ibnr, 'ra', ra,
      'lic', case_reserve + ibnr + ra, 'claims_paid', claims_paid, 'expected_ratio', elr + exr) ORDER BY line, cohort), '[]') INTO groups FROM r;
  RETURN jsonb_build_object('as_of', v_as_of, 'settings', to_jsonb(s) - 'tenant_id', 'discount_factor', round(v_df, 6), 'groups', groups,
    'totals', (SELECT jsonb_build_object('lrc', coalesce(sum((x->>'lrc')::numeric), 0), 'loss_component', coalesce(sum((x->>'loss_component')::numeric), 0),
        'case_reserve', coalesce(sum((x->>'case_reserve')::numeric), 0), 'ibnr', coalesce(sum((x->>'ibnr')::numeric), 0), 'ra', coalesce(sum((x->>'ra')::numeric), 0),
        'lic', coalesce(sum((x->>'lic')::numeric), 0), 'earned', coalesce(sum((x->>'earned')::numeric), 0)) FROM jsonb_array_elements(groups) x),
    'booked', jsonb_build_object('ibnr', -accounting.fin_balance(p_tenant, '2382'), 'ra', -accounting.fin_balance(p_tenant, '2383'), 'loss_component', -accounting.fin_balance(p_tenant, '2384')),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('as_of', x.as_of, 'ibnr', x.ibnr, 'ra', x.ra, 'loss_component', x.loss_component, 'created_at', x.created_at) ORDER BY x.created_at DESC)
      FROM (SELECT * FROM accounting.ins_ifrs17_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 12) x), '[]'),
    'is_manager', accounting.fin_is_manager(p_tenant));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.post_ifrs17(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE rep jsonb; lines jsonb := '[]'; d numeric; v_run uuid; v_entry uuid; v_exp uuid; v_one uuid; k text; acc text; tgt numeric; booked numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN RAISE EXCEPTION 'Choose a date that is not in the future'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32401));
  rep := accounting.ifrs17_report(p_tenant, p_as_of);
  v_exp := accounting.ind_account(p_tenant, '5302', 'Insurance Service Expense - IBNR and Risk Adjustment', 'expense');
  v_one := accounting.ind_account(p_tenant, '5303', 'Onerous Contract Losses', 'expense');
  FOREACH k IN ARRAY ARRAY['ibnr', 'ra', 'loss_component'] LOOP
    acc := CASE k WHEN 'ibnr' THEN '2382' WHEN 'ra' THEN '2383' ELSE '2384' END;
    PERFORM accounting.ind_account(p_tenant, acc, CASE k WHEN 'ibnr' THEN 'IBNR Reserve' WHEN 'ra' THEN 'Risk Adjustment for Non-financial Risk' ELSE 'Onerous Contract Loss Component' END, 'liability');
    tgt := (rep->'totals'->>k)::numeric; booked := (rep->'booked'->>k)::numeric; d := tgt - booked;
    IF d <> 0 THEN
      lines := lines || jsonb_build_array(
        jsonb_build_object('account_id', CASE WHEN k = 'loss_component' THEN v_one ELSE v_exp END, 'debit', greatest(d, 0), 'credit', greatest(-d, 0)),
        jsonb_build_object('account_id', (SELECT id FROM accounting.accounts WHERE tenant_id = p_tenant AND code = acc), 'debit', greatest(-d, 0), 'credit', greatest(d, 0)));
    END IF;
  END LOOP;
  INSERT INTO accounting.ins_ifrs17_runs (tenant_id, as_of, ibnr, ra, loss_component, groups)
    VALUES (p_tenant, p_as_of, (rep->'totals'->>'ibnr')::numeric, (rep->'totals'->>'ra')::numeric, (rep->'totals'->>'loss_component')::numeric, rep->'groups') RETURNING id INTO v_run;
  IF jsonb_array_length(lines) > 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_as_of, 'IFRS 17 measurement as of ' || to_char(p_as_of, 'DD Mon YYYY'), 'manual', NULL, NULL, lines);
    UPDATE accounting.ins_ifrs17_runs SET entry_id = v_entry WHERE id = v_run;
  END IF;
  RETURN jsonb_build_object('posted', jsonb_array_length(lines) > 0, 'totals', rep->'totals');
END;
$$;

-- Solvency ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_solvency_settings(p_tenant uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ins_solvency_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE accounting.ins_solvency_settings SET
    premium_factor = coalesce(nullif(p_data->>'premium_factor', '')::numeric, premium_factor),
    reserve_factor = coalesce(nullif(p_data->>'reserve_factor', '')::numeric, reserve_factor),
    correlation = coalesce(nullif(p_data->>'correlation', '')::numeric, correlation),
    cat_charge = coalesce(nullif(p_data->>'cat_charge', '')::numeric, cat_charge),
    op_pct = coalesce(nullif(p_data->>'op_pct', '')::numeric, op_pct),
    mcr_floor = coalesce(nullif(p_data->>'mcr_floor', '')::numeric, mcr_floor),
    min_ratio = coalesce(nullif(p_data->>'min_ratio', '')::numeric, min_ratio),
    regulator = CASE WHEN p_data ? 'regulator' THEN nullif(btrim(left(p_data->>'regulator', 120)), '') ELSE regulator END,
    updated_at = now()
  WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.solvency_report(p_tenant uuid, p_as_of date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_as_of date := coalesce(p_as_of, current_date); s accounting.ins_solvency_settings; i17 jsonb;
  v_prem numeric; v_res numeric; p numeric; r numeric; v_op numeric; v_scr numeric; v_assets numeric; v_liab numeric; v_add numeric; v_ded numeric; v_t2 numeric; v_own numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO accounting.ins_solvency_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.ins_solvency_settings WHERE tenant_id = p_tenant;
  -- Premium written in the last 12 months, net of the reinsurers' share
  SELECT coalesce(sum(sc.amount * (1 - pl.reinsurance_share / 100)), 0) INTO v_prem
    FROM accounting.ins_premium_schedule sc JOIN accounting.ins_policies pl ON pl.id = sc.policy_id
    WHERE sc.tenant_id = p_tenant AND NOT sc.cancelled AND sc.due_date BETWEEN v_as_of - 364 AND v_as_of;
  i17 := accounting.ifrs17_report(p_tenant, v_as_of);
  SELECT coalesce(sum(k.reserve * (1 - pl.reinsurance_share / 100)), 0) INTO v_res
    FROM accounting.ins_claims k JOIN accounting.ins_policies pl ON pl.id = k.policy_id WHERE k.tenant_id = p_tenant AND k.status IN ('notified', 'approved');
  v_res := v_res + (i17->'totals'->>'ibnr')::numeric;
  p := v_prem * s.premium_factor / 100; r := v_res * s.reserve_factor / 100; v_op := v_prem * s.op_pct / 100;
  v_scr := round(sqrt(greatest(p * p + r * r + 2 * s.correlation * p * r, 0)) + s.cat_charge + v_op, 2);
  SELECT coalesce(sum(balance) FILTER (WHERE type = 'asset'), 0), coalesce(-sum(balance) FILTER (WHERE type = 'liability'), 0)
    INTO v_assets, v_liab FROM accounting.ind_balances(p_tenant, v_as_of);
  SELECT coalesce(sum(amount) FILTER (WHERE tier = 'tier1_add'), 0), coalesce(sum(amount) FILTER (WHERE tier = 'tier1_deduct'), 0), coalesce(sum(amount) FILTER (WHERE tier = 'tier2'), 0)
    INTO v_add, v_ded, v_t2 FROM accounting.fin_capital_items WHERE tenant_id = p_tenant;
  v_own := v_assets - v_liab + v_add - v_ded + v_t2;
  RETURN jsonb_build_object('as_of', v_as_of, 'settings', to_jsonb(s) - 'tenant_id', 'is_manager', accounting.fin_is_manager(p_tenant),
    'net_premium_12m', round(v_prem, 2), 'net_reserves', round(v_res, 2), 'premium_risk', round(p, 2), 'reserve_risk', round(r, 2),
    'cat_charge', s.cat_charge, 'operational_risk', round(v_op, 2), 'scr', v_scr, 'mcr', greatest(s.mcr_floor, round(v_scr * 0.35, 2)),
    'assets', v_assets, 'liabilities', v_liab, 'additions', v_add, 'deductions', v_ded, 'tier2', v_t2, 'own_funds', v_own,
    'ratio', CASE WHEN v_scr > 0 THEN round(v_own / v_scr * 100, 2) END,
    'mcr_ratio', CASE WHEN greatest(s.mcr_floor, v_scr * 0.35) > 0 THEN round(v_own / greatest(s.mcr_floor, v_scr * 0.35) * 100, 2) END,
    'items', coalesce((SELECT jsonb_agg(to_jsonb(i) - 'tenant_id' ORDER BY i.tier, i.label) FROM accounting.fin_capital_items i WHERE i.tenant_id = p_tenant), '[]'),
    'by_line', coalesce((SELECT jsonb_agg(z ORDER BY z->>'line') FROM (
        SELECT jsonb_build_object('line', pr.line,
          'policies', count(DISTINCT pl.id) FILTER (WHERE pl.status = 'active' AND pl.end_date >= v_as_of),
          'written_12m', coalesce(sum(sc.amount) FILTER (WHERE NOT sc.cancelled AND sc.due_date BETWEEN v_as_of - 364 AND v_as_of), 0),
          'ceded_12m', coalesce(sum(sc.amount * pl.reinsurance_share / 100) FILTER (WHERE NOT sc.cancelled AND sc.due_date BETWEEN v_as_of - 364 AND v_as_of), 0),
          'claims_paid_12m', (SELECT coalesce(sum(k.paid_amount), 0) FROM accounting.ins_claims k JOIN accounting.ins_policies p2 ON p2.id = k.policy_id JOIN accounting.ins_products pr2 ON pr2.id = p2.product_id
              WHERE k.tenant_id = p_tenant AND pr2.line = pr.line AND k.paid_on BETWEEN v_as_of - 364 AND v_as_of),
          'outstanding', (SELECT coalesce(sum(k.reserve), 0) FROM accounting.ins_claims k JOIN accounting.ins_policies p2 ON p2.id = k.policy_id JOIN accounting.ins_products pr2 ON pr2.id = p2.product_id
              WHERE k.tenant_id = p_tenant AND pr2.line = pr.line AND k.status IN ('notified', 'approved'))) z
        FROM accounting.ins_policies pl JOIN accounting.ins_products pr ON pr.id = pl.product_id
        LEFT JOIN accounting.ins_premium_schedule sc ON sc.policy_id = pl.id
        WHERE pl.tenant_id = p_tenant GROUP BY pr.line) q), '[]'),
    'ifrs17', i17->'totals',
    'returns', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'as_of', x.as_of, 'status', x.status, 'reference', x.reference, 'submitted_at', x.submitted_at, 'created_at', x.created_at) ORDER BY x.as_of DESC, x.created_at DESC)
        FROM accounting.fin_reg_returns x WHERE x.tenant_id = p_tenant AND x.kind = 'insurer_solvency'), '[]'));
END;
$$;

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_ifrs17_settings(uuid,jsonb)', 'ifrs17_report(uuid,date)', 'post_ifrs17(uuid,date)', 'save_solvency_settings(uuid,jsonb)', 'solvency_report(uuid,date)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
