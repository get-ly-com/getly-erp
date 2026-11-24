-- 099: IAS 7 statement of cash flows (indirect method) and a 13-week cash forecast.
-- Every non-cash account is classified into a cash-flow line by code range (tenants can override per
-- account). Each account's debits and credits for the period can go to different lines, so e.g.
-- fixed asset additions (debits) are investing outflows while disposals (credits) feed proceeds.
-- Because every non-cash movement lands on some line, the statement always reconciles:
-- opening cash + net change = closing cash, and reconciliation_difference is returned as a check.

CREATE TABLE accounting.cash_flow_map (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_code TEXT NOT NULL,
  debit_line TEXT NOT NULL,
  credit_line TEXT NOT NULL,
  updated_by UUID,
  updated_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (tenant_id, account_code)
);
ALTER TABLE accounting.cash_flow_map ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.cash_flow_map FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.cash_flow_map TO authenticated;

CREATE TABLE accounting.cash_forecast_adjustments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  on_date DATE NOT NULL,
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 200),
  amount NUMERIC NOT NULL CHECK (amount <> 0),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX cash_forecast_adjustments_tenant ON accounting.cash_forecast_adjustments (tenant_id, on_date);
ALTER TABLE accounting.cash_forecast_adjustments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.cash_forecast_adjustments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.cash_forecast_adjustments TO authenticated;

-- The fixed list of statement lines.
CREATE FUNCTION accounting.cash_flow_lines()
 RETURNS TABLE(line_key text, section text, label text, sort_order int)
 LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  VALUES
    ('pbt', 'operating', 'Profit before tax', 10),
    ('adj_depr', 'operating', 'Depreciation, amortisation and impairment', 20),
    ('adj_ecl', 'operating', 'Expected credit losses', 22),
    ('adj_provisions', 'operating', 'Movement in provisions and employee benefits', 24),
    ('adj_inv_writedown', 'operating', 'Inventory write-downs', 26),
    ('adj_fx', 'operating', 'Unrealised exchange differences', 28),
    ('adj_disposal', 'operating', 'Loss / (gain) on disposal of assets', 30),
    ('adj_interest', 'operating', 'Interest expense', 32),
    ('adj_other', 'operating', 'Other non-cash items', 34),
    ('wc_receivables', 'operating', '(Increase) / decrease in receivables', 40),
    ('wc_prepayments', 'operating', '(Increase) / decrease in prepayments', 42),
    ('wc_inventory', 'operating', '(Increase) / decrease in inventory', 44),
    ('wc_payables', 'operating', 'Increase / (decrease) in payables', 46),
    ('wc_other_payables', 'operating', 'Increase / (decrease) in sales tax and other payables', 48),
    ('wc_deferred_revenue', 'operating', 'Increase / (decrease) in deferred revenue', 50),
    ('wc_payroll', 'operating', 'Increase / (decrease) in payroll liabilities', 52),
    ('wc_accruals', 'operating', 'Increase / (decrease) in accruals', 54),
    ('wc_group', 'operating', 'Movement in group company balances', 56),
    ('tax_paid', 'operating', 'Income tax paid', 60),
    ('inv_ppe', 'investing', 'Purchase of property, plant and equipment', 110),
    ('inv_intangible', 'investing', 'Purchase of intangible assets', 120),
    ('inv_disposal', 'investing', 'Proceeds from disposal of assets', 130),
    ('inv_other', 'investing', 'Other investing cash flows', 140),
    ('fin_equity', 'financing', 'Proceeds from share capital / owner contributions', 210),
    ('fin_dividends', 'financing', 'Dividends paid / owner drawings', 220),
    ('fin_lease', 'financing', 'Lease principal paid', 230),
    ('fin_interest', 'financing', 'Interest paid', 240),
    ('fin_borrowings', 'financing', 'Borrowings received / (repaid)', 250)
$function$;

-- Default classification by code range: returns debit line, credit line.
CREATE FUNCTION accounting.cash_flow_default_line(p_code text, p_type text, OUT debit_line text, OUT credit_line text)
 LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE n INT;
BEGIN
  n := CASE WHEN p_code ~ '^[0-9]+$' THEN p_code::int ELSE NULL END;
  IF p_type IN ('revenue', 'expense') THEN
    IF n BETWEEN 8000 AND 8999 THEN debit_line := 'tax_paid'; ELSE debit_line := 'pbt'; END IF;
  ELSIF n IS NULL THEN debit_line := 'adj_other';
  ELSIF n = 1290 THEN debit_line := 'adj_ecl';
  ELSIF n BETWEEN 1250 AND 1289 THEN debit_line := 'wc_prepayments';
  ELSIF n BETWEEN 1300 AND 1399 THEN debit_line := 'wc_group';
  ELSIF n BETWEEN 1100 AND 1399 THEN debit_line := 'wc_receivables';
  ELSIF n BETWEEN 1400 AND 1499 THEN debit_line := 'wc_inventory';
  ELSIF n BETWEEN 1500 AND 1549 THEN debit_line := 'inv_ppe'; credit_line := 'inv_disposal';
  ELSIF n BETWEEN 1550 AND 1589 THEN debit_line := 'fin_lease'; credit_line := 'adj_depr';   -- new ROU is non-cash: offsets the new lease liability
  ELSIF n BETWEEN 1590 AND 1599 THEN debit_line := 'inv_disposal'; credit_line := 'adj_depr';
  ELSIF n BETWEEN 1600 AND 1699 THEN debit_line := 'inv_other';
  ELSIF n BETWEEN 1700 AND 1799 THEN debit_line := 'tax_paid';
  ELSIF n BETWEEN 1800 AND 1889 THEN debit_line := 'inv_intangible'; credit_line := 'inv_disposal';
  ELSIF n BETWEEN 1890 AND 1899 THEN debit_line := 'inv_disposal'; credit_line := 'adj_depr';
  ELSIF n BETWEEN 1900 AND 1999 THEN debit_line := 'adj_other';
  ELSIF n BETWEEN 1000 AND 1999 THEN debit_line := 'inv_other';
  ELSIF n BETWEEN 2000 AND 2099 THEN debit_line := 'wc_payables';
  ELSIF n BETWEEN 2100 AND 2159 THEN debit_line := 'wc_other_payables';
  ELSIF n BETWEEN 2160 AND 2199 THEN debit_line := 'tax_paid';
  ELSIF n BETWEEN 2200 AND 2299 THEN debit_line := 'wc_deferred_revenue';
  ELSIF n BETWEEN 2300 AND 2399 THEN debit_line := 'wc_group';
  ELSIF n BETWEEN 2450 AND 2499 THEN debit_line := 'adj_provisions';
  ELSIF n BETWEEN 2400 AND 2509 THEN debit_line := 'wc_payroll';
  ELSIF n BETWEEN 2510 AND 2599 THEN debit_line := 'wc_accruals';
  ELSIF n BETWEEN 2600 AND 2699 THEN debit_line := 'fin_lease';
  ELSIF n BETWEEN 2700 AND 2749 THEN debit_line := 'adj_provisions';
  ELSIF n BETWEEN 2750 AND 2799 THEN debit_line := 'tax_paid';
  ELSIF n BETWEEN 2800 AND 2899 THEN debit_line := 'fin_dividends';
  ELSIF n BETWEEN 2900 AND 2949 THEN debit_line := 'adj_provisions';
  ELSIF n BETWEEN 2950 AND 2999 THEN debit_line := 'adj_other';
  ELSIF n BETWEEN 2000 AND 2999 THEN debit_line := 'wc_other_payables';
  ELSIF n BETWEEN 3100 AND 3199 THEN debit_line := 'pbt';            -- year-end close moves P&L here; keeps profit intact
  ELSIF n BETWEEN 3300 AND 3399 THEN debit_line := 'adj_other';      -- OCI reserves
  ELSIF n BETWEEN 3400 AND 3499 THEN debit_line := 'fin_dividends';
  ELSIF n BETWEEN 3000 AND 3999 THEN debit_line := 'fin_equity';
  ELSE debit_line := 'adj_other';
  END IF;
  credit_line := coalesce(credit_line, debit_line);
END;
$function$;

CREATE FUNCTION accounting.save_cash_flow_mapping(p_tenant uuid, p_code text, p_debit_line text, p_credit_line text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_debit_line IS NULL OR p_debit_line = '' THEN
    DELETE FROM accounting.cash_flow_map WHERE tenant_id = p_tenant AND account_code = p_code;
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.code = p_code AND NOT a.is_cash) THEN
    RAISE EXCEPTION 'Account % not found or is a cash account', p_code;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.cash_flow_lines() l WHERE l.line_key = p_debit_line)
     OR NOT EXISTS (SELECT 1 FROM accounting.cash_flow_lines() l WHERE l.line_key = coalesce(nullif(p_credit_line, ''), p_debit_line)) THEN
    RAISE EXCEPTION 'Unknown cash flow line';
  END IF;
  INSERT INTO accounting.cash_flow_map (tenant_id, account_code, debit_line, credit_line, updated_by)
  VALUES (p_tenant, p_code, p_debit_line, coalesce(nullif(p_credit_line, ''), p_debit_line), auth.uid())
  ON CONFLICT (tenant_id, account_code) DO UPDATE
    SET debit_line = excluded.debit_line, credit_line = excluded.credit_line, updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

CREATE FUNCTION accounting.cash_flow_statement(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_open NUMERIC; v_close NUMERIC; v_change NUMERIC; v_lines_total NUMERIC;
  v_lines JSONB; v_accounts JSONB; v_noncash JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Invalid period'; END IF;

  SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, p_from - 1)), 0),
         coalesce(sum(accounting.account_balance_at(p_tenant, a.code, p_to)), 0)
    INTO v_open, v_close
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.cf_mov (code text, name text, type text, is_cash boolean,
    dr numeric, cr numeric, debit_line text, credit_line text, overridden boolean) ON COMMIT DROP;
  DELETE FROM pg_temp.cf_mov;

  INSERT INTO pg_temp.cf_mov
  SELECT a.code, a.name, a.type, a.is_cash, coalesce(m.dr, 0), coalesce(m.cr, 0),
         coalesce(o.debit_line, d.debit_line), coalesce(o.credit_line, d.credit_line), o.account_code IS NOT NULL
    FROM accounting.accounts a
    LEFT JOIN (SELECT l.account_id, sum(l.debit) dr, sum(l.credit) cr
                 FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
                WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN p_from AND p_to
                GROUP BY l.account_id) m ON m.account_id = a.id
    LEFT JOIN accounting.cash_flow_map o ON o.tenant_id = p_tenant AND o.account_code = a.code
    CROSS JOIN LATERAL accounting.cash_flow_default_line(a.code, a.type) d
   WHERE a.tenant_id = p_tenant;

  SELECT coalesce(sum(dr - cr), 0) INTO v_change FROM pg_temp.cf_mov WHERE is_cash;

  WITH contrib AS (
    -- debits of a non-cash account use cash (negative), credits provide cash (positive)
    SELECT debit_line AS line_key, -dr AS amount FROM pg_temp.cf_mov WHERE NOT is_cash
    UNION ALL SELECT credit_line, cr FROM pg_temp.cf_mov WHERE NOT is_cash
    -- presentation reclasses: P&L items shown as adjustments (add back) and moved to their real line
    UNION ALL
    SELECT r.adj, (m.dr - m.cr) FROM pg_temp.cf_mov m
      JOIN (VALUES ('7000', 'adj_disposal', 'inv_disposal'), ('7200', 'adj_interest', 'fin_interest'),
                   ('5110', 'adj_inv_writedown', 'wc_inventory'), ('7110', 'adj_fx', 'wc_receivables')) r(code, adj, target)
        ON r.code = m.code WHERE NOT m.is_cash AND m.debit_line = 'pbt' AND m.credit_line = 'pbt'
    UNION ALL
    SELECT r.target, -(m.dr - m.cr) FROM pg_temp.cf_mov m
      JOIN (VALUES ('7000', 'adj_disposal', 'inv_disposal'), ('7200', 'adj_interest', 'fin_interest'),
                   ('5110', 'adj_inv_writedown', 'wc_inventory'), ('7110', 'adj_fx', 'wc_receivables')) r(code, adj, target)
        ON r.code = m.code WHERE NOT m.is_cash AND m.debit_line = 'pbt' AND m.credit_line = 'pbt'
  ), agg AS (
    SELECT line_key, round(sum(amount), 2) AS amount FROM contrib GROUP BY line_key
  )
  SELECT jsonb_agg(jsonb_build_object('key', l.line_key, 'section', l.section, 'label', l.label,
           'amount', coalesce(g.amount, 0)) ORDER BY l.sort_order),
         coalesce(sum(g.amount), 0)
    INTO v_lines, v_lines_total
    FROM accounting.cash_flow_lines() l LEFT JOIN agg g ON g.line_key = l.line_key;

  SELECT jsonb_agg(jsonb_build_object('code', code, 'name', name, 'type', type,
           'debits', round(dr, 2), 'credits', round(cr, 2), 'debit_line', debit_line, 'credit_line', credit_line,
           'overridden', overridden) ORDER BY code)
    INTO v_accounts FROM pg_temp.cf_mov WHERE NOT is_cash;

  SELECT jsonb_build_object(
           'new_leases', count(*),
           'rou_assets', coalesce(round(sum(ls.rou_asset), 2), 0),
           'lease_liabilities', coalesce(round(sum(ls.liability), 2), 0))
    INTO v_noncash
    FROM accounting.leases ls
   WHERE ls.tenant_id = p_tenant AND ls.start_date BETWEEN p_from AND p_to
     AND coalesce(ls.status, '') NOT IN ('draft', 'cancelled');

  RETURN jsonb_build_object(
    'from', p_from, 'to', p_to, 'currency', accounting.base_currency(p_tenant),
    'lines', v_lines,
    'operating', (SELECT coalesce(sum((x->>'amount')::numeric), 0) FROM jsonb_array_elements(v_lines) x WHERE x->>'section' = 'operating'),
    'investing', (SELECT coalesce(sum((x->>'amount')::numeric), 0) FROM jsonb_array_elements(v_lines) x WHERE x->>'section' = 'investing'),
    'financing', (SELECT coalesce(sum((x->>'amount')::numeric), 0) FROM jsonb_array_elements(v_lines) x WHERE x->>'section' = 'financing'),
    'net_change', v_lines_total,
    'ledger_cash_change', round(v_change, 2),
    'opening_cash', round(v_open, 2),
    'closing_cash', round(v_close, 2),
    'reconciliation_difference', round(v_open + v_lines_total - v_close, 2),
    'non_cash', v_noncash,
    'accounts', coalesce(v_accounts, '[]'),
    'line_options', (SELECT jsonb_agg(jsonb_build_object('key', line_key, 'label', label, 'section', section) ORDER BY sort_order)
                       FROM accounting.cash_flow_lines()));
END;
$function$;

CREATE FUNCTION accounting.add_cash_forecast_adjustment(p_tenant uuid, p_on_date date, p_description text, p_amount numeric)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_on_date IS NULL OR coalesce(p_amount, 0) = 0 OR coalesce(trim(p_description), '') = '' THEN
    RAISE EXCEPTION 'Date, description and a non-zero amount are required';
  END IF;
  INSERT INTO accounting.cash_forecast_adjustments (tenant_id, on_date, description, amount, created_by)
  VALUES (p_tenant, p_on_date, trim(p_description), p_amount, auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_cash_forecast_adjustment(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.cash_forecast_adjustments WHERE tenant_id = p_tenant AND id = p_id;
END;
$function$;

CREATE FUNCTION accounting.cash_forecast_13w(p_tenant uuid, p_start date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_start DATE := coalesce(p_start, current_date);
  v_end DATE;
  v_cash NUMERIC;
  v_payroll NUMERIC; v_last_pay DATE;
  v_weeks JSONB; v_low JSONB; v_items JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_end := v_start + 13 * 7 - 1;

  SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, v_start)), 0) INTO v_cash
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;

  -- payroll estimate: average total cost (gross + employer costs) of the last three runs, monthly
  SELECT avg(t.cost), max(t.pay_date) INTO v_payroll, v_last_pay FROM (
    SELECT coalesce(r.gross, 0) + coalesce(r.employer_costs, 0) AS cost, coalesce(r.paid_on, r.pay_date, r.period_end) AS pay_date
      FROM hr.pay_runs r WHERE r.tenant_id = p_tenant AND r.status IN ('approved', 'paid')
     ORDER BY coalesce(r.paid_on, r.pay_date, r.period_end) DESC LIMIT 3) t;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.cf_fc (on_date date, kind text, label text, amount numeric, ref uuid) ON COMMIT DROP;
  DELETE FROM pg_temp.cf_fc;

  INSERT INTO pg_temp.cf_fc
  SELECT greatest(coalesce(o.due_date, v_start), v_start), 'receipts', coalesce(o.doc_number, 'Invoice'), o.base_open, NULL
    FROM accounting.open_items_at(p_tenant, 'receivable', v_start) o WHERE o.base_open > 0;

  INSERT INTO pg_temp.cf_fc
  SELECT greatest(coalesce(o.due_date, v_start), v_start), 'payables', coalesce(o.doc_number, 'Bill'), -o.base_open, NULL
    FROM accounting.open_items_at(p_tenant, 'payable', v_start) o WHERE o.base_open > 0;

  INSERT INTO pg_temp.cf_fc
  SELECT greatest(p.payment_date, v_start), 'leases', ls.name, -p.payment, NULL
    FROM accounting.lease_periods p JOIN accounting.leases ls ON ls.id = p.lease_id
   WHERE p.tenant_id = p_tenant AND p.entry_id IS NULL AND p.payment_date <= v_end
     AND coalesce(ls.status, '') NOT IN ('draft', 'cancelled', 'terminated', 'ended');

  -- recurring invoices: future runs (monthly, quarterly, yearly, weekly) collected after due_days
  INSERT INTO pg_temp.cf_fc
  SELECT x.run_date + coalesce(ri.due_days, 0), 'recurring', ri.name,
         (SELECT coalesce(sum(coalesce((li->>'quantity')::numeric, 1) * coalesce((li->>'unit_price')::numeric, 0)), 0)
            FROM jsonb_array_elements(coalesce(ri.line_items, '[]')) li) * coalesce(ri.exchange_rate, 1), NULL
    FROM accounting.recurring_invoices ri
    CROSS JOIN LATERAL (
      SELECT (ri.start_date + (CASE ri.frequency WHEN 'weekly' THEN interval '1 week' WHEN 'quarterly' THEN interval '3 months'
                                  WHEN 'yearly' THEN interval '1 year' WHEN 'annually' THEN interval '1 year' ELSE interval '1 month' END) * g)::date AS run_date
        FROM generate_series(coalesce(ri.runs_done, 0), coalesce(ri.runs_done, 0) + 60) g) x
   WHERE ri.tenant_id = p_tenant AND ri.is_active
     AND x.run_date >= v_start AND (ri.end_date IS NULL OR x.run_date <= ri.end_date)
     AND x.run_date + coalesce(ri.due_days, 0) <= v_end;

  IF v_payroll IS NOT NULL AND v_payroll > 0 THEN
    INSERT INTO pg_temp.cf_fc
    SELECT d, 'payroll', 'Estimated payroll', -round(v_payroll, 2), NULL
      FROM (SELECT (v_last_pay + interval '1 month' * g)::date d FROM generate_series(1, 6) g) s
     WHERE d BETWEEN v_start AND v_end;
  END IF;

  INSERT INTO pg_temp.cf_fc
  SELECT greatest(a.on_date, v_start), 'manual', a.description, a.amount, a.id
    FROM accounting.cash_forecast_adjustments a
   WHERE a.tenant_id = p_tenant AND a.on_date <= v_end AND a.on_date >= v_start;

  WITH w AS (
    SELECT g AS week_no, v_start + (g - 1) * 7 AS week_start, v_start + g * 7 - 1 AS week_end FROM generate_series(1, 13) g
  ), s AS (
    SELECT w.week_no, w.week_start, w.week_end,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'receipts'), 0) receipts,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'recurring'), 0) recurring,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'payables'), 0) payables,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'leases'), 0) leases,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'payroll'), 0) payroll,
           coalesce(sum(f.amount) FILTER (WHERE f.kind = 'manual'), 0) manual,
           coalesce(sum(f.amount), 0) net
      FROM w LEFT JOIN pg_temp.cf_fc f ON f.on_date BETWEEN w.week_start AND w.week_end
     GROUP BY w.week_no, w.week_start, w.week_end
  ), c AS (
    SELECT s.*, v_cash + sum(net) OVER (ORDER BY week_no) - net AS opening, v_cash + sum(net) OVER (ORDER BY week_no) AS closing FROM s
  )
  SELECT jsonb_agg(jsonb_build_object('week', week_no, 'start', week_start, 'end', week_end,
           'opening', round(opening, 2), 'receipts', round(receipts, 2), 'recurring', round(recurring, 2),
           'payables', round(payables, 2), 'leases', round(leases, 2), 'payroll', round(payroll, 2),
           'manual', round(manual, 2), 'net', round(net, 2), 'closing', round(closing, 2)) ORDER BY week_no),
         (SELECT jsonb_build_object('week', c2.week_no, 'start', c2.week_start, 'closing', round(c2.closing, 2))
            FROM c c2 ORDER BY c2.closing, c2.week_no LIMIT 1)
    INTO v_weeks, v_low FROM c;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'on_date', a.on_date, 'description', a.description, 'amount', a.amount)
           ORDER BY a.on_date), '[]')
    INTO v_items FROM accounting.cash_forecast_adjustments a
   WHERE a.tenant_id = p_tenant AND a.on_date BETWEEN v_start AND v_end;

  RETURN jsonb_build_object('start', v_start, 'end', v_end, 'currency', accounting.base_currency(p_tenant),
    'opening_cash', round(v_cash, 2), 'payroll_estimate', round(coalesce(v_payroll, 0), 2),
    'weeks', v_weeks, 'lowest', v_low, 'adjustments', v_items);
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.cash_flow_lines() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.cash_flow_default_line(text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.save_cash_flow_mapping(uuid, text, text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.cash_flow_statement(uuid, date, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.add_cash_forecast_adjustment(uuid, date, text, numeric) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.delete_cash_forecast_adjustment(uuid, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.cash_forecast_13w(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.cash_flow_lines() TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.cash_flow_default_line(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_cash_flow_mapping(uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.cash_flow_statement(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.add_cash_forecast_adjustment(uuid, date, text, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.delete_cash_forecast_adjustment(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.cash_forecast_13w(uuid, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
