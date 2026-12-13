-- 5200: Business Twin — rule-based "what if" projection for one company.
-- The owner moves a few levers (price, volume, new staff, cost change, one-off spend, faster
-- collection) and gets 12 months of sales, costs, profit, tax and cash side by side with "no change".
-- Starting point is the company's own latest CEO snapshot (intelligence.company_snapshots).
-- No AI: every number comes from the rules below, and each projection returns "why" lines that
-- say which input produced which effect. Access follows the CEO view (owner, admin, accountant).

CREATE TABLE IF NOT EXISTS analytics.twin_scenarios (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  levers jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS twin_scenarios_tenant_idx ON analytics.twin_scenarios (tenant_id, updated_at DESC);
ALTER TABLE analytics.twin_scenarios ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON analytics.twin_scenarios FROM PUBLIC, anon, authenticated;

-- Clamp one numeric lever to a safe range; missing or non-numeric values fall back to p_default.
CREATE OR REPLACE FUNCTION analytics.twin_lever(p_levers jsonb, p_key text, p_default numeric, p_min numeric, p_max numeric)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
DECLARE v numeric;
BEGIN
  BEGIN
    v := coalesce((p_levers->>p_key)::numeric, p_default);
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION '% must be a number', p_key USING errcode = '22023';
  END;
  RETURN least(greatest(v, p_min), p_max);
END $$;

-- Starting numbers for the twin, from the latest snapshot.
CREATE OR REPLACE FUNCTION analytics.twin_baseline(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb;
  v_tax numeric := 0;
  v_tax_set boolean := true;
  v_head numeric;
  v_exp numeric;
BEGIN
  SELECT metrics INTO m FROM intelligence.company_snapshots
   WHERE company_id = p_tenant ORDER BY snapshot_date DESC LIMIT 1;
  BEGIN
    v_tax := coalesce(accounting.tax_rate(p_tenant), 0);
  EXCEPTION WHEN others THEN
    v_tax := 0; v_tax_set := false;
  END;
  -- tax_rate may be stored as a percent (20) or a fraction (0.2)
  IF v_tax > 1 THEN v_tax := v_tax / 100; END IF;
  v_head := coalesce((m->>'headcount')::numeric, 0);
  v_exp := coalesce((m->>'expenses_30d')::numeric, 0);
  RETURN jsonb_build_object(
    'role', v_role,
    'base', accounting.base_currency(p_tenant),
    'has_data', m IS NOT NULL,
    'as_of', (SELECT max(snapshot_date) FROM intelligence.company_snapshots WHERE company_id = p_tenant),
    'revenue', coalesce((m->>'revenue_30d')::numeric, 0),
    'expenses', v_exp,
    'cash', coalesce((m->>'cash_balance')::numeric, 0),
    'ar_outstanding', coalesce((m->>'ar_outstanding')::numeric, 0),
    'dso_days', coalesce((m->>'dso_days')::numeric, 0),
    'headcount', v_head,
    'tax_rate', round(v_tax, 4),
    'tax_rate_set', v_tax_set,
    -- rough cost of one more person: monthly costs shared over headcount, half of it treated as pay
    'staff_cost_estimate', CASE WHEN v_head > 0 THEN round(v_exp / v_head * 0.5, 2) ELSE 0 END);
END $$;

-- 12-month (or 1-36) projection: "no change" next to the scenario.
CREATE OR REPLACE FUNCTION analytics.twin_project(p_tenant uuid, p_levers jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  b jsonb := analytics.twin_baseline(p_tenant);
  l jsonb := coalesce(p_levers, '{}'::jsonb);
  v_months int := analytics.twin_lever(l, 'months', 12, 1, 36)::int;
  v_price numeric := analytics.twin_lever(l, 'price_change_pct', 0, -90, 500) / 100;
  v_volume numeric := analytics.twin_lever(l, 'volume_change_pct', 0, -100, 1000) / 100;
  v_cost_pct numeric := analytics.twin_lever(l, 'expense_change_pct', 0, -90, 500) / 100;
  v_hires numeric := analytics.twin_lever(l, 'new_staff', 0, -1000, 1000);
  v_staff_cost numeric := analytics.twin_lever(l, 'staff_monthly_cost', (b->>'staff_cost_estimate')::numeric, 0, 1e9);
  v_hire_month int := analytics.twin_lever(l, 'hire_month', 1, 1, 36)::int;
  v_one_off numeric := analytics.twin_lever(l, 'one_off_spend', 0, -1e12, 1e12);
  v_one_off_month int := analytics.twin_lever(l, 'one_off_month', 1, 1, 36)::int;
  v_faster int := analytics.twin_lever(l, 'collect_faster_days', 0, 0, 365)::int;
  v_tax numeric := (b->>'tax_rate')::numeric;
  v_rev0 numeric := (b->>'revenue')::numeric;
  v_exp0 numeric := (b->>'expenses')::numeric;
  v_dso numeric := (b->>'dso_days')::numeric;
  v_ar numeric := (b->>'ar_outstanding')::numeric;
  v_release numeric := 0;
  v_rev numeric; v_exp numeric; v_profit numeric; v_taxm numeric;
  v_brev numeric; v_bprofit numeric; v_btax numeric;
  v_cash numeric := (b->>'cash')::numeric;
  v_bcash numeric := (b->>'cash')::numeric;
  v_low numeric; v_low_month int; v_blow numeric;
  v_rows jsonb := '[]'::jsonb;
  v_tot jsonb;
  v_sum_rev numeric := 0; v_sum_profit numeric := 0; v_sum_brev numeric := 0; v_sum_bprofit numeric := 0;
  v_why jsonb := '[]'::jsonb;
  i int;
BEGIN
  IF v_dso > 0 AND v_faster > 0 THEN
    v_release := round(v_ar * least(v_faster, v_dso) / v_dso, 2);
  END IF;
  v_low := v_cash; v_low_month := 0; v_blow := v_bcash;

  FOR i IN 1..v_months LOOP
    -- no change
    v_brev := v_rev0;
    v_btax := greatest(v_brev - v_exp0, 0) * v_tax;
    v_bprofit := v_brev - v_exp0 - v_btax;
    v_bcash := v_bcash + v_bprofit;
    -- scenario
    v_rev := v_rev0 * (1 + v_price) * (1 + v_volume);
    v_exp := v_exp0 * (1 + v_cost_pct)
             + CASE WHEN i >= v_hire_month THEN v_hires * v_staff_cost ELSE 0 END
             + CASE WHEN i = v_one_off_month THEN v_one_off ELSE 0 END;
    v_taxm := greatest(v_rev - v_exp, 0) * v_tax;
    v_profit := v_rev - v_exp - v_taxm;
    v_cash := v_cash + v_profit + CASE WHEN i = 1 THEN v_release ELSE 0 END;
    IF v_cash < v_low THEN v_low := v_cash; v_low_month := i; END IF;
    v_blow := least(v_blow, v_bcash);
    v_sum_rev := v_sum_rev + v_rev; v_sum_profit := v_sum_profit + v_profit;
    v_sum_brev := v_sum_brev + v_brev; v_sum_bprofit := v_sum_bprofit + v_bprofit;
    v_rows := v_rows || jsonb_build_object(
      'month', i,
      'revenue', round(v_rev, 2), 'costs', round(v_exp, 2), 'tax', round(v_taxm, 2),
      'profit', round(v_profit, 2), 'cash', round(v_cash, 2),
      'base_revenue', round(v_brev, 2), 'base_profit', round(v_bprofit, 2), 'base_cash', round(v_bcash, 2));
  END LOOP;

  -- why lines: one per lever that moved something
  IF v_price <> 0 THEN v_why := v_why || to_jsonb(format('Prices %s%s%% change monthly sales by %s.',
      CASE WHEN v_price > 0 THEN '+' ELSE '' END, round(v_price*100, 1), round(v_rev0 * v_price * (1 + v_volume), 2))); END IF;
  IF v_volume <> 0 THEN v_why := v_why || to_jsonb(format('%s%% more or less work changes monthly sales by %s.',
      round(v_volume*100, 1), round(v_rev0 * v_volume, 2))); END IF;
  IF v_cost_pct <> 0 THEN v_why := v_why || to_jsonb(format('Running costs %s%% move monthly costs by %s.',
      round(v_cost_pct*100, 1), round(v_exp0 * v_cost_pct, 2))); END IF;
  IF v_hires <> 0 THEN v_why := v_why || to_jsonb(format('%s staff at %s a month from month %s add %s a month in costs.',
      v_hires, round(v_staff_cost, 2), v_hire_month, round(v_hires * v_staff_cost, 2))); END IF;
  IF v_one_off <> 0 THEN v_why := v_why || to_jsonb(format('One-off spend of %s lands in month %s.', round(v_one_off, 2), v_one_off_month)); END IF;
  IF v_release > 0 THEN v_why := v_why || to_jsonb(format('Getting paid %s days sooner (now %s days) brings in %s of what customers owe in month 1.',
      v_faster, v_dso, v_release)); END IF;
  IF v_tax > 0 THEN v_why := v_why || to_jsonb(format('Corporate tax at %s%% is taken off profitable months.', round(v_tax*100, 2)));
  ELSE v_why := v_why || to_jsonb('No corporate tax rate is set, so no tax is taken off.'::text); END IF;
  v_why := v_why || to_jsonb('"No change" repeats the last 30 days of sales and costs every month.'::text);

  v_tot := jsonb_build_object(
    'revenue', round(v_sum_rev, 2), 'profit', round(v_sum_profit, 2), 'end_cash', round(v_cash, 2),
    'base_revenue', round(v_sum_brev, 2), 'base_profit', round(v_sum_bprofit, 2), 'base_end_cash', round(v_bcash, 2),
    'lowest_cash', round(v_low, 2), 'lowest_cash_month', v_low_month, 'base_lowest_cash', round(v_blow, 2),
    'cash_goes_negative', v_low < 0,
    'first_negative_month', (SELECT min((r->>'month')::int) FROM jsonb_array_elements(v_rows) r WHERE (r->>'cash')::numeric < 0));

  RETURN jsonb_build_object('baseline', b, 'months', v_rows, 'totals', v_tot, 'why', v_why,
    'levers', jsonb_build_object('months', v_months, 'price_change_pct', round(v_price*100, 2), 'volume_change_pct', round(v_volume*100, 2),
      'expense_change_pct', round(v_cost_pct*100, 2), 'new_staff', v_hires, 'staff_monthly_cost', v_staff_cost,
      'hire_month', v_hire_month, 'one_off_spend', v_one_off, 'one_off_month', v_one_off_month,
      'collect_faster_days', v_faster));
END $$;

CREATE OR REPLACE FUNCTION analytics.twin_scenarios_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM analytics.ceo_role(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'levers', levers, 'updated_at', updated_at)
                   ORDER BY updated_at DESC)
                   FROM analytics.twin_scenarios WHERE tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION analytics.twin_scenario_save(p_tenant uuid, p_id uuid, p_name text, p_levers jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid; v_clean jsonb;
BEGIN
  IF analytics.ceo_role(p_tenant) NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only the owner and admins can save scenarios' USING errcode = '42501';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) = 0 THEN RAISE EXCEPTION 'Give the scenario a name' USING errcode = '22023'; END IF;
  -- store only the cleaned levers, so a saved scenario always projects
  v_clean := analytics.twin_project(p_tenant, p_levers)->'levers';
  IF (SELECT count(*) FROM analytics.twin_scenarios WHERE tenant_id = p_tenant) >= 200 AND p_id IS NULL THEN
    RAISE EXCEPTION 'You can keep up to 200 scenarios; delete one first' USING errcode = '54000';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO analytics.twin_scenarios (tenant_id, name, levers, created_by)
    VALUES (p_tenant, btrim(p_name), v_clean, (SELECT auth.uid())) RETURNING id INTO v_id;
  ELSE
    UPDATE analytics.twin_scenarios SET name = btrim(p_name), levers = v_clean, updated_at = now()
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Scenario not found' USING errcode = 'P0002'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION analytics.twin_scenario_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF analytics.ceo_role(p_tenant) NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only the owner and admins can delete scenarios' USING errcode = '42501';
  END IF;
  DELETE FROM analytics.twin_scenarios WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scenario not found' USING errcode = 'P0002'; END IF;
END $$;

REVOKE ALL ON FUNCTION analytics.twin_lever(jsonb, text, numeric, numeric, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION analytics.twin_baseline(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.twin_project(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.twin_scenarios_list(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.twin_scenario_save(uuid, uuid, text, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.twin_scenario_delete(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.twin_baseline(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.twin_project(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.twin_scenarios_list(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.twin_scenario_save(uuid, uuid, text, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.twin_scenario_delete(uuid, uuid) TO authenticated;
