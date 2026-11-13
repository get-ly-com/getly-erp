-- Migration 162: validation - read-only accounting/stock integrity report.
-- Adds core.integrity_report(p_tenant) (owners/admins only). Reads data, never writes.

CREATE OR REPLACE FUNCTION core.integrity_report(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_out jsonb := '[]'::jsonb;
  v_n int;
  v_sample jsonb;
  v_a numeric;
  v_b numeric;
  v_lock date;
  v_lock_set timestamp;
BEGIN
  IF p_tenant IS NULL THEN
    RAISE EXCEPTION 'Pick a company first.';
  END IF;
  -- Signed-in users must be owner/admin of the company. Direct database
  -- sessions (no JWT user, e.g. the service role or a migration) may run it for audits.
  IF v_uid IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                   WHERE m.tenant_id = p_tenant AND m.user_id = v_uid
                     AND m.role IN ('owner','admin')) THEN
      RAISE EXCEPTION 'Only owners and admins can see the health check.';
    END IF;
  ELSIF current_user NOT IN ('postgres','service_role','supabase_admin') THEN
    RAISE EXCEPTION 'Only owners and admins can see the health check.';
  END IF;

  -- 1. Unbalanced journal entries
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('entry_number', e.entry_number, 'date', e.entry_date,
             'debit', sum(coalesce(l.debit,0)), 'credit', sum(coalesce(l.credit,0))) x,
           row_number() OVER (ORDER BY e.entry_date DESC) rn
    FROM accounting.journal_entries e
    JOIN accounting.journal_lines l ON l.entry_id = e.id
    WHERE e.tenant_id = p_tenant
    GROUP BY e.id, e.entry_number, e.entry_date
    HAVING abs(sum(coalesce(l.debit,0)) - sum(coalesce(l.credit,0))) > 0.005) s;
  v_out := v_out || jsonb_build_object('check','unbalanced_entries','severity','critical','count',v_n,'sample',v_sample);

  -- 2. Entries with no lines
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('entry_number', e.entry_number, 'date', e.entry_date) x,
           row_number() OVER (ORDER BY e.entry_date DESC) rn
    FROM accounting.journal_entries e
    WHERE e.tenant_id = p_tenant
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_lines l WHERE l.entry_id = e.id)) s;
  v_out := v_out || jsonb_build_object('check','empty_entries','severity','warning','count',v_n,'sample',v_sample);

  -- 3. Orphan journal lines (missing entry/account, or pointing at another company)
  SELECT count(*) INTO v_n
  FROM accounting.journal_lines l
  LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
  LEFT JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant
    AND (e.id IS NULL OR e.tenant_id <> l.tenant_id OR a.id IS NULL OR a.tenant_id <> l.tenant_id);
  v_out := v_out || jsonb_build_object('check','orphan_lines','severity','critical','count',v_n,'sample','[]'::jsonb);

  -- 4. Invoices whose amount_paid differs from their payments
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('number', i.invoice_number, 'amount_paid', coalesce(i.amount_paid,0), 'payments', coalesce(p.total,0)) x,
           row_number() OVER (ORDER BY i.created_at DESC) rn
    FROM accounting.invoices i
    LEFT JOIN (SELECT invoice_id, sum(amount) total FROM accounting.payments
               WHERE tenant_id = p_tenant AND voided_at IS NULL AND invoice_id IS NOT NULL
               GROUP BY invoice_id) p ON p.invoice_id = i.id
    WHERE i.tenant_id = p_tenant
      AND abs(coalesce(i.amount_paid,0) - coalesce(p.total,0)) > 0.005) s;
  v_out := v_out || jsonb_build_object('check','invoice_paid_mismatch','severity','critical','count',v_n,'sample',v_sample);

  -- 5. Bills whose amount_paid differs from their payments
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('number', b.bill_number, 'amount_paid', coalesce(b.amount_paid,0), 'payments', coalesce(p.total,0)) x,
           row_number() OVER (ORDER BY b.created_at DESC) rn
    FROM accounting.bills b
    LEFT JOIN (SELECT bill_id, sum(amount) total FROM accounting.payments
               WHERE tenant_id = p_tenant AND voided_at IS NULL AND bill_id IS NOT NULL
               GROUP BY bill_id) p ON p.bill_id = b.id
    WHERE b.tenant_id = p_tenant
      AND abs(coalesce(b.amount_paid,0) - coalesce(p.total,0)) > 0.005) s;
  v_out := v_out || jsonb_build_object('check','bill_paid_mismatch','severity','critical','count',v_n,'sample',v_sample);

  -- 6. Receivables control account (1200) vs open invoices (base currency)
  SELECT coalesce(sum(l.debit - l.credit),0) INTO v_a
  FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.tenant_id = p_tenant AND a.code = '1200';
  SELECT coalesce(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, coalesce(i.amount_paid,0) + coalesce(i.amount_credited,0))),0) INTO v_b
  FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft','void');
  v_out := v_out || jsonb_build_object('check','ar_control','severity','warning',
             'count', CASE WHEN abs(v_a - v_b) > 0.01 THEN 1 ELSE 0 END,
             'sample', jsonb_build_array(jsonb_build_object('ledger', round(v_a,2), 'open_invoices', round(v_b,2), 'difference', round(v_a - v_b,2))));

  -- 7. Payables control account (2000) vs open bills (base currency)
  SELECT coalesce(sum(l.credit - l.debit),0) INTO v_a
  FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.tenant_id = p_tenant AND a.code = '2000';
  SELECT coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, coalesce(b.amount_paid,0))),0) INTO v_b
  FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.status NOT IN ('draft','void');
  v_out := v_out || jsonb_build_object('check','ap_control','severity','warning',
             'count', CASE WHEN abs(v_a - v_b) > 0.01 THEN 1 ELSE 0 END,
             'sample', jsonb_build_array(jsonb_build_object('ledger', round(v_a,2), 'open_bills', round(v_b,2), 'difference', round(v_a - v_b,2))));

  -- 8. Item quantity vs sum of stock movements
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('sku', it.sku, 'name', it.name, 'quantity', it.quantity, 'movements', coalesce(m.total,0)) x,
           row_number() OVER (ORDER BY it.name) rn
    FROM inventory.items it
    LEFT JOIN (SELECT item_id, sum(change) total FROM inventory.movements
               WHERE tenant_id = p_tenant AND transfer_id IS NULL GROUP BY item_id) m ON m.item_id = it.id
    WHERE it.tenant_id = p_tenant AND coalesce(it.quantity,0) <> coalesce(m.total,0)) s;
  v_out := v_out || jsonb_build_object('check','stock_vs_movements','severity','warning','count',v_n,'sample',v_sample);

  -- 9. Item quantity vs per-location stock levels (only items that use locations)
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('sku', it.sku, 'name', it.name, 'quantity', it.quantity, 'locations', sl.total) x,
           row_number() OVER (ORDER BY it.name) rn
    FROM inventory.items it
    JOIN (SELECT item_id, sum(quantity) total FROM inventory.stock_levels
          WHERE tenant_id = p_tenant GROUP BY item_id) sl ON sl.item_id = it.id
    WHERE it.tenant_id = p_tenant AND coalesce(it.quantity,0) <> sl.total) s;
  v_out := v_out || jsonb_build_object('check','stock_vs_locations','severity','warning','count',v_n,'sample',v_sample);

  -- 10. Negative stock
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('sku', it.sku, 'name', it.name, 'quantity', it.quantity) x,
           row_number() OVER (ORDER BY it.quantity) rn
    FROM inventory.items it
    WHERE it.tenant_id = p_tenant
      AND (it.quantity < 0 OR EXISTS (SELECT 1 FROM inventory.stock_levels sl
                                      WHERE sl.item_id = it.id AND sl.tenant_id = p_tenant AND sl.quantity < 0))) s;
  v_out := v_out || jsonb_build_object('check','negative_stock','severity','warning','count',v_n,'sample',v_sample);

  -- 11. Duplicate document numbers
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('kind', kind, 'number', num, 'times', c) x, row_number() OVER (ORDER BY c DESC) rn FROM (
      SELECT 'invoice' kind, invoice_number num, count(*) c FROM accounting.invoices
       WHERE tenant_id = p_tenant AND invoice_number IS NOT NULL GROUP BY invoice_number HAVING count(*) > 1
      UNION ALL
      SELECT 'bill', bill_number, count(*) FROM accounting.bills
       WHERE tenant_id = p_tenant AND bill_number IS NOT NULL GROUP BY bill_number HAVING count(*) > 1
      UNION ALL
      SELECT 'journal entry', entry_number::text, count(*) FROM accounting.journal_entries
       WHERE tenant_id = p_tenant AND entry_number IS NOT NULL GROUP BY entry_number HAVING count(*) > 1
    ) d) s;
  v_out := v_out || jsonb_build_object('check','duplicate_numbers','severity','critical','count',v_n,'sample',v_sample);

  -- 12. Entries in closed periods: dated inside a month marked closed but created after it was
  -- closed, or dated on/before the lock date but created after the lock was last set.
  SELECT s.lock_date, s.updated_at INTO v_lock, v_lock_set FROM accounting.settings s WHERE s.tenant_id = p_tenant;
  SELECT count(*), coalesce(jsonb_agg(x) FILTER (WHERE rn <= 5), '[]') INTO v_n, v_sample FROM (
    SELECT jsonb_build_object('entry_number', e.entry_number, 'date', e.entry_date, 'posted', e.created_at, 'source', e.source_type) x,
           row_number() OVER (ORDER BY e.created_at DESC) rn
    FROM accounting.journal_entries e
    WHERE e.tenant_id = p_tenant
      AND ( EXISTS (SELECT 1 FROM accounting.close_periods cp
                    WHERE cp.tenant_id = p_tenant AND cp.status = 'closed'
                      AND date_trunc('month', e.entry_date) = date_trunc('month', cp.period_month)
                      AND cp.closed_at IS NOT NULL AND e.created_at > cp.closed_at)
         OR (v_lock IS NOT NULL AND e.entry_date <= v_lock AND v_lock_set IS NOT NULL AND e.created_at > v_lock_set))) s;
  v_out := v_out || jsonb_build_object('check','closed_period_entries','severity','warning','count',v_n,'sample',v_sample);

  RETURN jsonb_build_object('tenant_id', p_tenant, 'checked_at', now(),
    'problems', (SELECT count(*) FROM jsonb_array_elements(v_out) f WHERE (f->>'count')::int > 0),
    'findings', v_out);
END;
$$;

REVOKE ALL ON FUNCTION core.integrity_report(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.integrity_report(uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
