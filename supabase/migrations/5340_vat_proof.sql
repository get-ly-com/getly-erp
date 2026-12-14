-- 5340 Lender-Ready Pack: VAT proof (wave 5, pain: "the bank wants reports and I panic")
-- The lender pack (1060) already builds P&L, balance sheets, cash flow, aged debts, ratios and a share link. It listed
-- tax returns but never proved VAT was right. This adds, month by month for the last 12 (or 24) months:
--   the VAT the books say is owed, whether the VAT boxes agree with the VAT accounts in the ledger, and whether a filed
--   return covers that month. Built on accounting.vat_return (067), which already reconciles boxes to ledger.
--   accounting.vat_proof(p_tenant, p_months)

CREATE OR REPLACE FUNCTION accounting.vat_proof(p_tenant uuid, p_months int DEFAULT 12)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_months int := least(greatest(coalesce(p_months, 12), 3), 24);
        m date; m_end date; r jsonb; v_rows jsonb := '[]'; v_filed record;
        v_sales numeric; v_purch numeric; v_diff numeric;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members t WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid()
                 AND t.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can see the VAT proof';
  END IF;

  FOR i IN REVERSE v_months..1 LOOP
    m := (date_trunc('month', current_date) - make_interval(months => i))::date;
    m_end := (m + interval '1 month' - interval '1 day')::date;
    r := accounting.vat_return(p_tenant, m, m_end, 'generic', 0, 0);
    v_sales := coalesce((r->'ledger'->>'sales_vat')::numeric, 0);
    v_purch := coalesce((r->'ledger'->>'purchase_vat')::numeric, 0);
    v_diff  := coalesce((r->'ledger'->>'difference')::numeric, 0);
    SELECT tr.id, tr.filed_on, tr.filed_reference, tr.period_from, tr.period_to INTO v_filed
      FROM einvoice.tax_returns tr
      WHERE tr.tenant_id = p_tenant AND tr.status = 'filed' AND tr.period_from <= m AND tr.period_to >= m_end
      ORDER BY tr.filed_on DESC NULLS LAST LIMIT 1;
    v_rows := v_rows || jsonb_build_object(
      'month', m, 'sales_vat', v_sales, 'purchase_vat', v_purch, 'net_vat', v_sales - v_purch,
      'ledger_difference', v_diff, 'ledger_matches', abs(v_diff) < 0.01,
      'active', v_sales <> 0 OR v_purch <> 0,
      'filed', v_filed.id IS NOT NULL, 'filed_on', v_filed.filed_on, 'filed_reference', v_filed.filed_reference,
      'return_period', CASE WHEN v_filed.id IS NOT NULL THEN v_filed.period_from::text || ' to ' || v_filed.period_to::text END);
  END LOOP;

  RETURN jsonb_build_object(
    'months', v_months,
    'currency', accounting.base_currency(p_tenant),
    'active_months', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE (x->>'active')::boolean),
    'filed_months', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE (x->>'active')::boolean AND (x->>'filed')::boolean),
    'unfiled_months', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE (x->>'active')::boolean AND NOT (x->>'filed')::boolean),
    'mismatch_months', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE NOT (x->>'ledger_matches')::boolean),
    'net_vat_total', (SELECT coalesce(sum((x->>'net_vat')::numeric), 0) FROM jsonb_array_elements(v_rows) x),
    'rows', v_rows);
END $$;

REVOKE ALL ON FUNCTION accounting.vat_proof(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.vat_proof(uuid, int) TO authenticated;
