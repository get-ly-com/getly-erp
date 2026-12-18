-- 8683: click-through from statements. One account's ledger for a period, with the opening
-- balance brought forward, a running balance, and for each line the document it came from
-- (invoice or bill, also via payments, credit notes, supplier credits and cost of sales), so a
-- figure on the P&L or balance sheet can be followed down to the source document.
CREATE OR REPLACE FUNCTION accounting.ledger_drill(p_tenant UUID, p_account UUID, p_from DATE DEFAULT NULL, p_to DATE DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_open NUMERIC := 0; v_lines JSONB; v_count INT; v_acc JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT jsonb_build_object('id', id, 'code', code, 'name', name, 'type', type) INTO v_acc
    FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant;
  IF v_acc IS NULL THEN RAISE EXCEPTION 'Account not found'; END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN RAISE EXCEPTION 'The start date must be on or before the end date'; END IF;

  IF p_from IS NOT NULL THEN
    SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_open
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
     WHERE l.tenant_id = p_tenant AND l.account_id = p_account AND e.entry_date < p_from;
  END IF;

  WITH base AS (
    SELECT e.id entry_id, e.entry_number, e.entry_date, e.memo, e.source_type, e.source_id, l.id line_id, l.debit, l.credit
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
     WHERE l.tenant_id = p_tenant AND l.account_id = p_account
       AND (p_from IS NULL OR e.entry_date >= p_from) AND (p_to IS NULL OR e.entry_date <= p_to)
  ), run AS (
    SELECT b.*, v_open + sum(b.debit - b.credit) OVER (ORDER BY b.entry_date, b.entry_number, b.line_id) balance
      FROM base b
  ), docs AS (
    SELECT r.*,
      CASE
        WHEN r.source_type IN ('invoice', 'invoice_cost', 'revenue') THEN r.source_id
        WHEN r.source_type = 'credit_note' THEN (SELECT invoice_id FROM accounting.credit_notes WHERE id = r.source_id AND tenant_id = p_tenant)
        WHEN r.source_type = 'payment' THEN (SELECT invoice_id FROM accounting.payments WHERE id = r.source_id AND tenant_id = p_tenant)
      END invoice_id,
      CASE
        WHEN r.source_type = 'bill' THEN r.source_id
        WHEN r.source_type = 'vendor_credit' THEN (SELECT bill_id FROM accounting.vendor_credits WHERE id = r.source_id AND tenant_id = p_tenant)
        WHEN r.source_type = 'payment' THEN (SELECT bill_id FROM accounting.payments WHERE id = r.source_id AND tenant_id = p_tenant)
      END bill_id
    FROM run r
  ), shown AS (
    SELECT d.*, row_number() OVER (ORDER BY d.entry_date DESC, d.entry_number DESC, d.line_id DESC) rn FROM docs d
  )
  SELECT count(*),
    coalesce(jsonb_agg(jsonb_build_object(
      'entry_id', s.entry_id, 'entry_number', s.entry_number, 'entry_date', s.entry_date, 'memo', s.memo,
      'source_type', s.source_type, 'debit', s.debit, 'credit', s.credit, 'balance', s.balance,
      'invoice_id', s.invoice_id,
      'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = s.invoice_id AND tenant_id = p_tenant),
      'bill_id', s.bill_id,
      'bill_number', (SELECT coalesce(bill_number, vendor_ref) FROM accounting.bills WHERE id = s.bill_id AND tenant_id = p_tenant))
      ORDER BY s.rn) FILTER (WHERE s.rn <= 2000), '[]'::jsonb)
  INTO v_count, v_lines FROM shown s;

  RETURN jsonb_build_object('account', v_acc, 'from', p_from, 'to', p_to, 'opening', v_open,
    'debit', (SELECT coalesce(sum(l.debit), 0) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
              WHERE l.tenant_id = p_tenant AND l.account_id = p_account
                AND (p_from IS NULL OR e.entry_date >= p_from) AND (p_to IS NULL OR e.entry_date <= p_to)),
    'credit', (SELECT coalesce(sum(l.credit), 0) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
              WHERE l.tenant_id = p_tenant AND l.account_id = p_account
                AND (p_from IS NULL OR e.entry_date >= p_from) AND (p_to IS NULL OR e.entry_date <= p_to)),
    'line_count', v_count, 'lines', v_lines);
END $function$;

REVOKE ALL ON FUNCTION accounting.ledger_drill(UUID, UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ledger_drill(UUID, UUID, DATE, DATE) TO authenticated;
