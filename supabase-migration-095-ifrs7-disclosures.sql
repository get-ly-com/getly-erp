-- 095: IFRS 7 financial instrument disclosures.
-- Builds the notes from what the ledger already holds: categories of financial instruments,
-- credit risk (ECL matrix and allowance movement), liquidity risk (contractual maturities),
-- currency risk (exposures and a sensitivity), hedging, plus editable narrative notes.

CREATE TABLE accounting.disclosure_texts (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  note_key TEXT NOT NULL CHECK (note_key IN ('policies', 'credit_risk', 'liquidity_risk', 'market_risk', 'capital', 'fair_value')),
  body TEXT NOT NULL CHECK (length(body) <= 8000),
  updated_by UUID,
  updated_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (tenant_id, note_key)
);
ALTER TABLE accounting.disclosure_texts ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.disclosure_texts FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.disclosure_texts TO authenticated;

CREATE FUNCTION accounting.save_disclosure_text(p_tenant uuid, p_key text, p_body text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_body), '') = '' THEN
    DELETE FROM accounting.disclosure_texts WHERE tenant_id = p_tenant AND note_key = p_key;
    RETURN;
  END IF;
  INSERT INTO accounting.disclosure_texts (tenant_id, note_key, body, updated_by)
  VALUES (p_tenant, p_key, trim(p_body), auth.uid())
  ON CONFLICT (tenant_id, note_key) DO UPDATE SET body = excluded.body, updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

CREATE FUNCTION accounting.ifrs7_disclosures(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  home TEXT;
  v_cash NUMERIC;
  v_ar NUMERIC; v_allow NUMERIC; v_group_ar NUMERIC; v_deriv_a NUMERIC;
  v_ap NUMERIC; v_group_ap NUMERIC; v_payroll NUMERIC; v_wages NUMERIC; v_divs NUMERIC; v_lease NUMERIC; v_deriv_l NUMERIC;
  v_year_start DATE := date_trunc('year', p_as_of)::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  home := accounting.base_currency(p_tenant);

  SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, p_as_of)), 0) INTO v_cash
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;
  v_ar       := accounting.account_balance_at(p_tenant, '1200', p_as_of);
  v_allow    := -accounting.account_balance_at(p_tenant, '1290', p_as_of);
  v_group_ar := accounting.account_balance_at(p_tenant, '1300', p_as_of);
  v_deriv_a  := accounting.account_balance_at(p_tenant, '1950', p_as_of);
  v_ap       := -accounting.account_balance_at(p_tenant, '2000', p_as_of);
  v_group_ap := -accounting.account_balance_at(p_tenant, '2300', p_as_of);
  v_payroll  := -accounting.account_balance_at(p_tenant, '2400', p_as_of);
  v_wages    := -accounting.account_balance_at(p_tenant, '2500', p_as_of);
  v_divs     := -accounting.account_balance_at(p_tenant, '2800', p_as_of);
  v_lease    := -accounting.account_balance_at(p_tenant, '2600', p_as_of);
  v_deriv_l  := -accounting.account_balance_at(p_tenant, '2950', p_as_of);

  RETURN jsonb_build_object(
    'as_of', p_as_of,
    'currency', home,
    'categories', jsonb_build_object(
      'assets', jsonb_build_array(
        jsonb_build_object('category', 'Amortised cost', 'line', 'Cash and cash equivalents', 'amount', v_cash),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Trade receivables (net of loss allowance)', 'amount', v_ar - v_allow),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Due from group companies', 'amount', v_group_ar),
        jsonb_build_object('category', 'Fair value (derivatives)', 'line', 'Derivative assets', 'amount', v_deriv_a)),
      'liabilities', jsonb_build_array(
        jsonb_build_object('category', 'Amortised cost', 'line', 'Trade payables', 'amount', v_ap),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Due to group companies', 'amount', v_group_ap),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Payroll and wages payable', 'amount', v_payroll + v_wages),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Dividends payable', 'amount', v_divs),
        jsonb_build_object('category', 'Lease liabilities (IFRS 16)', 'line', 'Lease liabilities', 'amount', v_lease),
        jsonb_build_object('category', 'Fair value (derivatives)', 'line', 'Derivative liabilities', 'amount', v_deriv_l))),
    'credit_risk', jsonb_build_object(
      'gross_receivables', v_ar,
      'allowance', v_allow,
      'max_exposure', v_cash + v_ar - v_allow + v_group_ar + v_deriv_a,
      'matrix', coalesce((SELECT jsonb_agg(jsonb_build_object('label', e.label, 'rate', e.rate, 'exposure', e.exposure,
          'allowance', e.allowance) ORDER BY e.min_days) FROM accounting.ecl_preview(p_tenant, p_as_of) e), '[]'),
      'movement', jsonb_build_object(
        'opening', -accounting.account_balance_at(p_tenant, '1290', v_year_start - 1),
        'charged', coalesce((SELECT sum(r.required_allowance - r.previous_allowance) FROM accounting.ecl_runs r
          WHERE r.tenant_id = p_tenant AND r.as_of BETWEEN v_year_start AND p_as_of), 0),
        'closing', v_allow)),
    'liquidity_risk', jsonb_build_object(
      'payables', (SELECT jsonb_build_object(
          'overdue', coalesce(sum(o.base_open) FILTER (WHERE o.due_date < p_as_of), 0),
          'within_30', coalesce(sum(o.base_open) FILTER (WHERE o.due_date >= p_as_of AND o.due_date <= p_as_of + 30), 0),
          'days_31_90', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 30 AND o.due_date <= p_as_of + 90), 0),
          'days_91_365', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 90 AND o.due_date <= p_as_of + 365), 0),
          'over_1_year', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 365), 0),
          'total', coalesce(sum(o.base_open), 0))
        FROM accounting.open_items_at(p_tenant, 'payable', p_as_of) o WHERE o.base_open > 0),
      'leases', (SELECT jsonb_build_object(
          'within_1_year', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date <= (p_as_of + interval '1 year')::date), 0),
          'years_1_5', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date > (p_as_of + interval '1 year')::date
            AND lp.payment_date <= (p_as_of + interval '5 years')::date), 0),
          'over_5_years', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date > (p_as_of + interval '5 years')::date), 0),
          'undiscounted', coalesce(sum(lp.payment), 0),
          'carrying', v_lease)
        FROM accounting.lease_periods lp JOIN accounting.leases l ON l.id = lp.lease_id
        WHERE lp.tenant_id = p_tenant AND l.status = 'active' AND lp.payment_date > p_as_of)),
    'currency_risk', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', x.currency,
        'receivable', x.rec, 'payable', x.pay, 'receivable_base', x.rec_base, 'payable_base', x.pay_base,
        'net_base', x.rec_base - x.pay_base, 'sensitivity_10pct', round((x.rec_base - x.pay_base) * 0.10, 2)) ORDER BY x.currency)
      FROM (SELECT o.currency,
              coalesce(sum(o.foreign_open) FILTER (WHERE o.kind = 'receivable'), 0) rec,
              coalesce(sum(o.foreign_open) FILTER (WHERE o.kind = 'payable'), 0) pay,
              coalesce(sum(o.base_open) FILTER (WHERE o.kind = 'receivable'), 0) rec_base,
              coalesce(sum(o.base_open) FILTER (WHERE o.kind = 'payable'), 0) pay_base
            FROM (SELECT 'receivable' kind, r.* FROM accounting.open_items_at(p_tenant, 'receivable', p_as_of) r
                  UNION ALL SELECT 'payable', q.* FROM accounting.open_items_at(p_tenant, 'payable', p_as_of) q) o
            WHERE o.base_open > 0 AND o.currency IS DISTINCT FROM home
            GROUP BY o.currency) x), '[]'),
    'hedging', jsonb_build_object(
      'cash_flow', (SELECT count(*) FROM accounting.hedge_relationships h WHERE h.tenant_id = p_tenant AND h.status = 'active'
        AND h.hedge_type = 'cash_flow' AND h.designation_date <= p_as_of),
      'fair_value', (SELECT count(*) FROM accounting.hedge_relationships h WHERE h.tenant_id = p_tenant AND h.status = 'active'
        AND h.hedge_type = 'fair_value' AND h.designation_date <= p_as_of),
      'reserve', -accounting.account_balance_at(p_tenant, '3350', p_as_of),
      'derivative_assets', v_deriv_a,
      'derivative_liabilities', v_deriv_l),
    'texts', coalesce((SELECT jsonb_object_agg(t.note_key, t.body) FROM accounting.disclosure_texts t WHERE t.tenant_id = p_tenant), '{}'));
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.save_disclosure_text(uuid, text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.ifrs7_disclosures(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.save_disclosure_text(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.ifrs7_disclosures(uuid, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
