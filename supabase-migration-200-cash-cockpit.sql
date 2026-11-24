-- 200: Cash cockpit for the Finance command centre.
-- One read for the interactive 13-week chart: the full cash forecast (the same one the Cash shortfall agent
-- uses, with payroll, leases, recurring invoices and your adjustments), plus the levers the page lets you
-- try before committing to anything:
--   receipts   overdue customer invoices the forecast assumes arrive in week one (switch off to see the
--              cash if a customer doesn't pay)
--   bills      open supplier bills due in the 13 weeks with no early-payment discount to lose (each can be
--              pushed to the week after the first shortfall)
--   lines      credit lines and overdrafts with room left to draw
-- Nothing here changes data. The page sends the plan to the Cash shortfall agent for approval.

CREATE OR REPLACE FUNCTION treasury.cash_cockpit(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  fc JSONB;
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  fc := accounting.cash_forecast_13w(p_tenant);
  RETURN jsonb_build_object(
    'forecast', fc,
    'min_cash', coalesce((SELECT s.min_cash FROM treasury.settings s WHERE s.tenant_id = p_tenant), 0),
    'receipts', coalesce((
      SELECT jsonb_agg(x ORDER BY (x->>'amount')::numeric DESC) FROM (
        SELECT jsonb_build_object('customer_id', i.customer_id, 'customer', max(coalesce(c.name, i.customer_name)),
          'amount', round(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 2),
          'invoices', string_agg(i.invoice_number, ', ' ORDER BY i.due_date), 'oldest_due', min(i.due_date),
          'days_late', current_date - min(i.due_date)) AS x
        FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
        WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
          AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0
        GROUP BY i.customer_id
        HAVING sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) > 0) s), '[]'::jsonb),
    'bills', coalesce((
      SELECT jsonb_agg(x ORDER BY x->>'pays_on') FROM (
        SELECT jsonb_build_object('bill_id', b.id, 'bill_number', b.bill_number, 'vendor', v.name,
          'amount', round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2),
          'due_date', coalesce(b.due_date, b.bill_date), 'pays_on', greatest(coalesce(b.due_date, b.bill_date), current_date)) AS x
        FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
        LEFT JOIN accounting.ap_vendor_terms t ON t.vendor_id = b.vendor_id
        WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.amount - coalesce(b.amount_paid, 0) > 0
          AND coalesce(b.due_date, b.bill_date) <= (fc->>'end')::date
          AND NOT (coalesce(t.discount_pct, 0) > 0 AND current_date <= b.bill_date + coalesce(t.discount_days, 0))
          AND NOT EXISTS (SELECT 1 FROM accounting.cash_forecast_adjustments a WHERE a.tenant_id = p_tenant AND a.description LIKE 'Delay ' || b.bill_number || ' %')) s), '[]'::jsonb),
    'lines', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', f.id, 'lender', f.lender, 'kind', f.kind, 'room', round(f.limit_amount - coalesce(f.drawn, 0), 2), 'rate', f.rate, 'rate_type', f.rate_type))
      FROM treasury.facilities f WHERE f.tenant_id = p_tenant AND f.kind IN ('revolver', 'overdraft') AND f.limit_amount - coalesce(f.drawn, 0) > 0), '[]'::jsonb)
  );
END $$;
REVOKE EXECUTE ON FUNCTION treasury.cash_cockpit(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION treasury.cash_cockpit(UUID) TO authenticated;
