-- 270: Department budgets, monthly budget vs actual, and the monthly board pack.
-- Additive only. The existing account-level budgets (accounting.budgets / budget_lines, migration 009)
-- stay as they are; department budgets sit beside them in budget_department_lines.
--   budget_month_variance  month and year-to-date budget vs actual, by account and by department
--   board_pack_build       one read of everything a board pack needs, reusing profit_and_loss,
--                          balance_sheet, cash_flow_statement and cash_forecast_13w
--   save_board_pack        stores a snapshot (numbers + commentary) so a shared link never changes
--   share_board_pack / board_pack_shared   a revocable, expiring read-only link

CREATE TABLE IF NOT EXISTS accounting.budget_department_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  budget_id UUID NOT NULL REFERENCES accounting.budgets(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  cost_center_id UUID NOT NULL REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  month INT NOT NULL CHECK (month BETWEEN 1 AND 12),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  UNIQUE (budget_id, account_id, cost_center_id, month)
);
CREATE INDEX IF NOT EXISTS idx_budget_dept_lines_tenant ON accounting.budget_department_lines(tenant_id);
ALTER TABLE accounting.budget_department_lines ENABLE ROW LEVEL SECURITY;
CREATE POLICY budget_dept_lines_read ON accounting.budget_department_lines FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));

CREATE TABLE IF NOT EXISTS accounting.board_packs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  month DATE NOT NULL,
  budget_id UUID REFERENCES accounting.budgets(id) ON DELETE SET NULL,
  data JSONB NOT NULL,
  commentary JSONB NOT NULL DEFAULT '{}'::jsonb,
  commentary_source TEXT NOT NULL DEFAULT 'rules' CHECK (commentary_source IN ('claude', 'rules', 'edited')),
  share_token TEXT UNIQUE,
  share_expires TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_board_packs_tenant ON accounting.board_packs(tenant_id, month DESC);
ALTER TABLE accounting.board_packs ENABLE ROW LEVEL SECURITY;
CREATE POLICY board_packs_read ON accounting.board_packs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));

-- Department budget lines: [{account_id, cost_center_id, month, amount}], replaces the budget's department lines
CREATE OR REPLACE FUNCTION accounting.save_department_budget(p_tenant UUID, p_budget UUID, p_lines JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.budgets WHERE id = p_budget AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  DELETE FROM accounting.budget_department_lines WHERE budget_id = p_budget AND tenant_id = p_tenant;
  INSERT INTO accounting.budget_department_lines (tenant_id, budget_id, account_id, cost_center_id, month, amount)
  SELECT p_tenant, p_budget, a.id, c.id, (x->>'month')::int, round((x->>'amount')::numeric, 2)
  FROM jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x
  JOIN accounting.accounts a ON a.id = (x->>'account_id')::uuid AND a.tenant_id = p_tenant AND a.type IN ('revenue', 'expense')
  JOIN accounting.cost_centers c ON c.id = (x->>'cost_center_id')::uuid AND c.tenant_id = p_tenant
  WHERE coalesce((x->>'amount')::numeric, 0) > 0
  ON CONFLICT (budget_id, account_id, cost_center_id, month) DO UPDATE SET amount = EXCLUDED.amount;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- Budget vs actual for one month of the budget's year, and year to date.
-- Budget per account = account-level lines + department lines. Variance is favourable when positive
-- (revenue above budget, costs below budget).
CREATE OR REPLACE FUNCTION accounting.budget_month_variance(p_tenant UUID, p_budget UUID, p_month INT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b RECORD; r JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM accounting.budgets WHERE id = p_budget AND tenant_id = p_tenant;
  IF b.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_month NOT BETWEEN 1 AND 12 THEN RAISE EXCEPTION 'Month must be 1 to 12'; END IF;
  WITH plan AS (
    SELECT account_id, NULL::uuid AS cost_center_id, month, amount FROM accounting.budget_lines WHERE budget_id = p_budget
    UNION ALL
    SELECT account_id, cost_center_id, month, amount FROM accounting.budget_department_lines WHERE budget_id = p_budget
  ), act AS (
    SELECT l.account_id, l.cost_center_id, extract(month FROM e.entry_date)::int AS month,
      sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END) AS amount
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND e.source_type <> 'closing'
      AND extract(year FROM e.entry_date) = b.fiscal_year AND extract(month FROM e.entry_date) <= p_month
    GROUP BY 1, 2, 3
  ), acct AS (
    SELECT a.id, a.code, a.name, a.type,
      coalesce((SELECT sum(amount) FROM plan p WHERE p.account_id = a.id AND p.month = p_month), 0) AS budget_month,
      coalesce((SELECT sum(amount) FROM act x WHERE x.account_id = a.id AND x.month = p_month), 0) AS actual_month,
      coalesce((SELECT sum(amount) FROM plan p WHERE p.account_id = a.id AND p.month <= p_month), 0) AS budget_ytd,
      coalesce((SELECT sum(amount) FROM act x WHERE x.account_id = a.id), 0) AS actual_ytd
    FROM accounting.accounts a
    WHERE a.tenant_id = p_tenant AND a.type IN ('revenue', 'expense')
      AND (EXISTS (SELECT 1 FROM plan p WHERE p.account_id = a.id) OR EXISTS (SELECT 1 FROM act x WHERE x.account_id = a.id))
  ), dept AS (
    SELECT c.id, c.code, c.name,
      coalesce((SELECT sum(CASE WHEN a.type = 'revenue' THEN -p.amount ELSE p.amount END) FROM plan p JOIN accounting.accounts a ON a.id = p.account_id
                WHERE p.cost_center_id = c.id AND p.month = p_month), 0) AS budget_month,
      coalesce((SELECT sum(CASE WHEN a.type = 'revenue' THEN -x.amount ELSE x.amount END) FROM act x JOIN accounting.accounts a ON a.id = x.account_id
                WHERE x.cost_center_id = c.id AND x.month = p_month), 0) AS actual_month,
      coalesce((SELECT sum(CASE WHEN a.type = 'revenue' THEN -p.amount ELSE p.amount END) FROM plan p JOIN accounting.accounts a ON a.id = p.account_id
                WHERE p.cost_center_id = c.id AND p.month <= p_month), 0) AS budget_ytd,
      coalesce((SELECT sum(CASE WHEN a.type = 'revenue' THEN -x.amount ELSE x.amount END) FROM act x JOIN accounting.accounts a ON a.id = x.account_id
                WHERE x.cost_center_id = c.id), 0) AS actual_ytd
    FROM accounting.cost_centers c WHERE c.tenant_id = p_tenant
  )
  SELECT jsonb_build_object(
    'budget', jsonb_build_object('id', b.id, 'name', b.name, 'fiscal_year', b.fiscal_year),
    'month', p_month,
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', id, 'code', code, 'name', name, 'type', type,
        'budget_month', budget_month, 'actual_month', actual_month,
        'variance_month', CASE WHEN type = 'revenue' THEN actual_month - budget_month ELSE budget_month - actual_month END,
        'budget_ytd', budget_ytd, 'actual_ytd', actual_ytd,
        'variance_ytd', CASE WHEN type = 'revenue' THEN actual_ytd - budget_ytd ELSE budget_ytd - actual_ytd END) ORDER BY code) FROM acct), '[]'::jsonb),
    -- departments: net cost (costs minus revenue); favourable when under budget
    'departments', coalesce((SELECT jsonb_agg(jsonb_build_object('cost_center_id', id, 'code', code, 'name', name,
        'budget_month', budget_month, 'actual_month', actual_month, 'variance_month', budget_month - actual_month,
        'budget_ytd', budget_ytd, 'actual_ytd', actual_ytd, 'variance_ytd', budget_ytd - actual_ytd) ORDER BY code)
      FROM dept WHERE budget_month <> 0 OR actual_month <> 0 OR budget_ytd <> 0 OR actual_ytd <> 0), '[]'::jsonb)
  ) INTO r;
  RETURN r;
END;
$$;

-- Everything a monthly board pack needs, for the month that contains p_month.
CREATE OR REPLACE FUNCTION accounting.board_pack_build(p_tenant UUID, p_month DATE, p_budget UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  m0 DATE := date_trunc('month', p_month)::date;
  m1 DATE := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  pm0 DATE := (date_trunc('month', p_month) - interval '1 month')::date;
  pm1 DATE := (date_trunc('month', p_month) - interval '1 day')::date;
  y0 DATE := date_trunc('year', p_month)::date;
  pl JSON; pl_prior JSON; pl_ytd JSON; bs JSON; bs_prior JSON; cf JSONB; fc JSONB; bva JSONB;
  v_budget UUID := p_budget; v_name TEXT; v_currency TEXT;
  rev NUMERIC; ar NUMERIC; ap NUMERIC; cash NUMERIC; burn NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  pl := accounting.profit_and_loss(p_tenant, m0, m1);
  pl_prior := accounting.profit_and_loss(p_tenant, pm0, pm1);
  pl_ytd := accounting.profit_and_loss(p_tenant, y0, m1);
  bs := accounting.balance_sheet(p_tenant, m1);
  bs_prior := accounting.balance_sheet(p_tenant, pm1);
  cf := accounting.cash_flow_statement(p_tenant, m0, m1);
  fc := accounting.cash_forecast_13w(p_tenant);
  IF v_budget IS NULL THEN
    SELECT id INTO v_budget FROM accounting.budgets WHERE tenant_id = p_tenant AND fiscal_year = extract(year FROM m0)::int
    ORDER BY created_at DESC LIMIT 1;
  END IF;
  IF v_budget IS NOT NULL THEN bva := accounting.budget_month_variance(p_tenant, v_budget, extract(month FROM m0)::int); END IF;
  SELECT name INTO v_name FROM public.tenants WHERE id = p_tenant;
  v_currency := coalesce(cf->>'currency', fc->>'currency');

  rev := coalesce((pl->>'total_revenue')::numeric, 0);
  cash := coalesce((cf->>'closing_cash')::numeric, 0);
  SELECT coalesce(sum((x->>'amount')::numeric), 0) INTO ar FROM json_array_elements(bs->'assets') x WHERE x->>'code' LIKE '12%';
  SELECT coalesce(sum((x->>'amount')::numeric), 0) INTO ap FROM json_array_elements(bs->'liabilities') x WHERE x->>'code' LIKE '20%';
  burn := -least(coalesce((cf->>'net_change')::numeric, 0), 0);

  RETURN jsonb_build_object(
    'company', v_name, 'currency', v_currency, 'month', m0, 'period_end', m1, 'generated_at', now(),
    'pl', pl, 'pl_prior', pl_prior, 'pl_ytd', pl_ytd,
    'balance_sheet', bs, 'balance_sheet_prior', bs_prior,
    'cash_flow', cf - 'line_options' - 'accounts',
    'forecast', fc,
    'budget', bva,
    'kpis', jsonb_build_object(
      'revenue', rev,
      'revenue_prior', coalesce((pl_prior->>'total_revenue')::numeric, 0),
      'revenue_growth_pct', CASE WHEN coalesce((pl_prior->>'total_revenue')::numeric, 0) <> 0
        THEN round((rev / (pl_prior->>'total_revenue')::numeric - 1) * 100, 1) END,
      'gross_profit', (pl->>'gross_profit')::numeric,
      'gross_margin_pct', CASE WHEN rev <> 0 THEN round((pl->>'gross_profit')::numeric / rev * 100, 1) END,
      'net_income', (pl->>'net_income')::numeric,
      'net_margin_pct', CASE WHEN rev <> 0 THEN round((pl->>'net_income')::numeric / rev * 100, 1) END,
      'net_income_ytd', (pl_ytd->>'net_income')::numeric,
      'cash', cash,
      'operating_cash_flow', (cf->>'operating')::numeric,
      'receivables', ar,
      'payables', ap,
      'dso_days', CASE WHEN rev > 0 THEN round(ar / rev * extract(day FROM m1), 0) END,
      'runway_months', CASE WHEN burn > 0 THEN round(cash / burn, 1) END,
      'forecast_low', fc->'lowest',
      'budget_variance_month', (SELECT sum((x->>'variance_month')::numeric) FROM jsonb_array_elements(coalesce(bva->'accounts', '[]'::jsonb)) x),
      'budget_variance_ytd', (SELECT sum((x->>'variance_ytd')::numeric) FROM jsonb_array_elements(coalesce(bva->'accounts', '[]'::jsonb)) x)
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_board_pack(p_tenant UUID, p_month DATE, p_budget UUID, p_data JSONB, p_commentary JSONB, p_source TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  INSERT INTO accounting.board_packs (tenant_id, month, budget_id, data, commentary, commentary_source, created_by)
  VALUES (p_tenant, date_trunc('month', p_month)::date, p_budget, p_data, coalesce(p_commentary, '{}'::jsonb),
          CASE WHEN p_source IN ('claude', 'rules', 'edited') THEN p_source ELSE 'rules' END, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.update_board_pack_commentary(p_tenant UUID, p_pack UUID, p_commentary JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.board_packs SET commentary = coalesce(p_commentary, '{}'::jsonb), commentary_source = 'edited'
  WHERE id = p_pack AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Share: a fresh random token valid for p_days (1 to 90). p_days = 0 revokes the link.
CREATE OR REPLACE FUNCTION accounting.share_board_pack(p_tenant UUID, p_pack UUID, p_days INT DEFAULT 30)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_token TEXT; v_exp TIMESTAMPTZ;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_days, 0) <= 0 THEN
    UPDATE accounting.board_packs SET share_token = NULL, share_expires = NULL WHERE id = p_pack AND tenant_id = p_tenant;
  ELSE
    v_token := replace(replace(encode(extensions.gen_random_bytes(24), 'base64'), '/', '_'), '+', '-');
    v_exp := now() + make_interval(days => least(p_days, 90));
    UPDATE accounting.board_packs SET share_token = v_token, share_expires = v_exp WHERE id = p_pack AND tenant_id = p_tenant;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('token', v_token, 'expires', v_exp);
END;
$$;

-- Public read of a shared pack (the snapshot only; nothing live)
CREATE OR REPLACE FUNCTION accounting.board_pack_shared(p_token TEXT)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', id, 'month', month, 'data', data, 'commentary', commentary, 'expires', share_expires)
  FROM accounting.board_packs
  WHERE share_token = p_token AND length(p_token) >= 24 AND share_expires > now();
$$;

REVOKE EXECUTE ON FUNCTION
  accounting.save_department_budget(UUID, UUID, JSONB),
  accounting.budget_month_variance(UUID, UUID, INT),
  accounting.board_pack_build(UUID, DATE, UUID),
  accounting.save_board_pack(UUID, DATE, UUID, JSONB, JSONB, TEXT),
  accounting.update_board_pack_commentary(UUID, UUID, JSONB),
  accounting.share_board_pack(UUID, UUID, INT),
  accounting.board_pack_shared(TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.save_department_budget(UUID, UUID, JSONB),
  accounting.budget_month_variance(UUID, UUID, INT),
  accounting.board_pack_build(UUID, DATE, UUID),
  accounting.save_board_pack(UUID, DATE, UUID, JSONB, JSONB, TEXT),
  accounting.update_board_pack_commentary(UUID, UUID, JSONB),
  accounting.share_board_pack(UUID, UUID, INT)
  TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.board_pack_shared(TEXT) TO anon, authenticated;

-- anon has no access to the accounting schema, so the shared link reads through public
CREATE OR REPLACE FUNCTION public.board_pack_shared(p_token TEXT)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT accounting.board_pack_shared(p_token);
$$;
REVOKE EXECUTE ON FUNCTION public.board_pack_shared(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.board_pack_shared(TEXT) TO anon, authenticated;

GRANT SELECT ON accounting.budget_department_lines, accounting.board_packs TO authenticated;
NOTIFY pgrst, 'reload schema';
