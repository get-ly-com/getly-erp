-- 861 small links and fixes (round 7)
--
-- 1. accounting.followup_list: invoices on hold (an open or investigating dispute, the rule in
--    accounting.invoice_on_hold, migration 841) are no longer chased. They drop out of the overdue
--    totals, the oldest-days level and the invoice list. Each customer row gets a "disputed" list and
--    the totals a "disputed" count, so the page can say what is held back. A customer whose only
--    overdue invoices are disputed leaves the list. Everything else is the live definition unchanged.
--    The dispute check is written inline (same rule as accounting.invoice_on_hold) because
--    followup_list runs as the caller and invoice_on_hold is not granted to signed-in users;
--    invoice_disputes has the same tenant read policy as invoices.
--
-- 2. Purchase orders get a 'cancelled' status. Every reader of purchase_orders filters by a list of
--    statuses ('pending', 'approved', 'billed' ...), so a cancelled order drops out of open orders,
--    receiving, matching, commitments, budget control, on-order stock and the supplier portal, and no
--    bill is expected. bill_purchase_order, portal_submit_bill and procure.receive only accept
--    'approved' (or 'billed'), so nothing can be billed or received against it.
--
-- 3. inventory.drop_ship_cancel: when the PO was already approved it is now cancelled (it used to
--    stay approved and live). Refused if a bill (not void) or a goods receipt is already on it.
--    The other branches (pending -> reject -> delete, draft/rejected -> delete, billed -> refuse)
--    are unchanged.

-- ============================================================ 1. follow-ups without disputed invoices
CREATE OR REPLACE FUNCTION accounting.followup_list(p_tenant uuid)
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  WITH saved AS (
    SELECT l.days_overdue, l.name, l.message FROM accounting.followup_levels l WHERE l.tenant_id = p_tenant
  ), levels AS (
    SELECT * FROM saved
    UNION ALL
    SELECT d.days_overdue, d.name, d.message FROM accounting.default_followup_levels() d
    WHERE NOT EXISTS (SELECT 1 FROM saved)
  ), all_open AS (
    SELECT i.id, i.customer_id, i.invoice_number, i.invoice_date, i.due_date, i.currency,
      i.amount - i.amount_paid - i.amount_credited AS balance,
      i.base_amount - i.base_settled AS base_balance,
      current_date - coalesce(i.due_date, i.invoice_date) AS days,
      -- On hold: the rule in accounting.invoice_on_hold
      EXISTS (SELECT 1 FROM accounting.invoice_disputes d
        WHERE d.invoice_id = i.id AND d.status IN ('open', 'investigating')) AS disputed
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial')
  ), open_invoices AS (
    SELECT * FROM all_open WHERE NOT disputed
  ), party_totals AS (
    SELECT o.customer_id,
      sum(o.base_balance) FILTER (WHERE o.days > 0) AS overdue_total,
      sum(o.base_balance) AS open_total,
      max(o.days) AS oldest_days,
      count(*) FILTER (WHERE o.days > 0) AS overdue_count
    FROM open_invoices o
    GROUP BY o.customer_id
    HAVING max(o.days) > 0
  ), rows AS (
    SELECT c.id AS customer_id, c.name, c.email, x.overdue_total, x.open_total, x.oldest_days, x.overdue_count,
      lvl.name AS level_name, lvl.days_overdue AS level_days, lvl.message,
      note.created_at AS last_at, note.level_name AS last_level, note.note AS last_note,
      note.created_by_email AS last_by, note.next_date,
      (note.next_date IS NOT NULL AND note.next_date > current_date) AS snoozed,
      coalesce((
        SELECT json_agg(json_build_object(
          'id', o.id, 'invoice_number', o.invoice_number, 'invoice_date', o.invoice_date, 'due_date', o.due_date,
          'currency', o.currency, 'balance', o.balance, 'base_balance', o.base_balance, 'days', o.days
        ) ORDER BY o.days DESC, o.invoice_number)
        FROM open_invoices o WHERE o.customer_id = c.id AND o.days > 0
      ), '[]'::json) AS invoices,
      coalesce((
        SELECT json_agg(json_build_object(
          'id', o.id, 'invoice_number', o.invoice_number, 'due_date', o.due_date,
          'currency', o.currency, 'balance', o.balance, 'days', o.days, 'status', 'Disputed'
        ) ORDER BY o.days DESC, o.invoice_number)
        FROM all_open o WHERE o.customer_id = c.id AND o.disputed AND o.days > 0
      ), '[]'::json) AS disputed
    FROM party_totals x
    JOIN accounting.customers c ON c.id = x.customer_id
    LEFT JOIN LATERAL (
      SELECT * FROM levels l WHERE l.days_overdue <= x.oldest_days ORDER BY l.days_overdue DESC LIMIT 1
    ) lvl ON true
    LEFT JOIN LATERAL (
      SELECT * FROM accounting.followup_notes n
      WHERE n.customer_id = c.id AND n.tenant_id = p_tenant
      ORDER BY n.created_at DESC LIMIT 1
    ) note ON true
  )
  SELECT json_build_object(
    'currency', accounting.base_currency(p_tenant),
    'using_defaults', NOT EXISTS (SELECT 1 FROM saved),
    'levels', coalesce((SELECT json_agg(l ORDER BY l.days_overdue) FROM levels l), '[]'::json),
    'rows', coalesce((SELECT json_agg(r ORDER BY r.snoozed, r.oldest_days DESC, r.name) FROM rows r), '[]'::json),
    'totals', (SELECT json_build_object(
      'customers', count(*),
      'to_chase', count(*) FILTER (WHERE NOT snoozed),
      'overdue', coalesce(sum(overdue_total), 0),
      'disputed', (SELECT count(*) FROM all_open o WHERE o.disputed AND o.days > 0)
    ) FROM rows)
  );
$function$;

-- ============================================================ 2. purchase orders can be cancelled
ALTER TABLE accounting.purchase_orders DROP CONSTRAINT purchase_orders_status_check;
ALTER TABLE accounting.purchase_orders ADD CONSTRAINT purchase_orders_status_check
  CHECK (status = ANY (ARRAY['draft'::text, 'pending'::text, 'approved'::text, 'rejected'::text, 'billed'::text, 'cancelled'::text]));

-- ============================================================ 3. drop ship cancel closes an approved PO
CREATE OR REPLACE FUNCTION inventory.drop_ship_cancel(p_tenant uuid, p_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE d inventory.drop_ships; po accounting.purchase_orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM inventory.drop_ships WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status IN ('shipped', 'delivered') THEN RAISE EXCEPTION 'It has shipped already. Raise a customer return instead.'; END IF;
  IF d.status = 'cancelled' THEN RAISE EXCEPTION 'This drop ship is already cancelled'; END IF;
  IF btrim(coalesce(p_reason, '')) = '' THEN RAISE EXCEPTION 'Say why it is cancelled'; END IF;
  IF char_length(p_reason) > 300 THEN RAISE EXCEPTION 'Keep the reason under 300 characters'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = d.po_id AND tenant_id = p_tenant FOR UPDATE;
  IF FOUND THEN
    IF po.status = 'billed' THEN RAISE EXCEPTION 'The supplier has billed this order. Void the bill first.'; END IF;
    IF po.status = 'pending' THEN
      PERFORM accounting.decide_purchase_order(p_tenant, po.id, false, 'Drop ship cancelled: ' || btrim(p_reason));
    END IF;
    IF po.status IN ('draft', 'pending', 'rejected') THEN
      UPDATE inventory.drop_ships SET po_id = NULL WHERE id = d.id;
      PERFORM accounting.delete_purchase_order(p_tenant, po.id);
    ELSIF po.status = 'approved' THEN
      -- Approved already (and maybe sent to the supplier): keep it for the record, but cancelled,
      -- so it leaves open orders and no bill is expected
      IF EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = po.id AND b.status <> 'void') THEN
        RAISE EXCEPTION 'The supplier has sent a bill for % already. Void the bill first.', po.po_number;
      END IF;
      IF EXISTS (SELECT 1 FROM procure.receipts r WHERE r.po_id = po.id) THEN
        RAISE EXCEPTION 'Goods were received against %, so it can''t be cancelled', po.po_number;
      END IF;
      UPDATE accounting.purchase_orders
        SET status = 'cancelled',
            decision_note = left('Cancelled with drop ship DS-' || lpad(d.number::text, 4, '0') || ': ' || btrim(p_reason), 500)
        WHERE id = po.id AND status = 'approved';
    END IF;
  END IF;
  UPDATE inventory.drop_ships SET status = 'cancelled', cancel_reason = btrim(p_reason), updated_at = now() WHERE id = d.id;
END;
$function$;

NOTIFY pgrst, 'reload schema';
