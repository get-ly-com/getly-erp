-- 481: Supplier portal, the rest of it.
--   Requests for quotes: the supplier sees every request sent to them and opens the existing quote form.
--   Bills: the supplier sends their invoice against an approved order. It lands as a DRAFT bill, copied
--   from the order's lines, for staff to check and post (3-way match and bill holds still apply on posting).
--   One portal bill per order; a second invoice for the same order goes through a support request.
-- Every action is checked against the portal session (own orders and requests only) and refused in preview.

ALTER TABLE accounting.bills ADD COLUMN IF NOT EXISTS from_portal boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION marketing.portal_rfqs(p_session text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object(
      'number', r.number, 'title', r.title, 'due', r.due_date, 'open', r.status = 'open',
      'status', CASE WHEN r.status = 'open' THEN 'open' WHEN r.awarded_quote_id = q.id AND q.id IS NOT NULL THEN 'won' ELSE 'closed' END,
      'quoted', q.id IS NOT NULL, 'total', q.total,
      'link', '/supplier/' || rv.portal_token) ORDER BY (r.status = 'open') DESC, r.due_date NULLS LAST, r.number DESC)
    FROM procure.rfq_vendors rv
    JOIN procure.rfqs r ON r.id = rv.rfq_id AND r.tenant_id = me.w_tenant
    LEFT JOIN procure.quotes q ON q.rfq_id = r.id AND q.vendor_id = rv.vendor_id
    WHERE rv.vendor_id = me.w_vendor AND rv.tenant_id = me.w_tenant AND rv.portal_token IS NOT NULL), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.portal_submit_bill(p_session text, p_po uuid, p_vendor_ref text, p_bill_date date, p_note text DEFAULT NULL)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
  po accounting.purchase_orders;
  b accounting.bills;
  v_ref text := btrim(coalesce(p_vendor_ref, ''));
  v_note text := left(btrim(coalesce(p_note, '')), 1000);
  v_lines jsonb;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is sent or saved'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = me.w_tenant AND vendor_id = me.w_vendor FOR UPDATE;
  IF po.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF po.status <> 'approved' THEN RAISE EXCEPTION 'You can send a bill once the order is approved and not yet billed'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.bills WHERE po_id = po.id AND status <> 'void') THEN
    RAISE EXCEPTION 'This order already has a bill. For another invoice on it, send us a message.';
  END IF;
  IF length(v_ref) NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Enter your invoice number (up to 60 characters)'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.bills WHERE tenant_id = me.w_tenant AND vendor_id = me.w_vendor AND lower(vendor_ref) = lower(v_ref) AND status <> 'void') THEN
    RAISE EXCEPTION 'You have already sent invoice %', v_ref;
  END IF;
  IF p_bill_date IS NULL OR p_bill_date > current_date OR p_bill_date < current_date - 365 THEN
    RAISE EXCEPTION 'The invoice date must be in the last year and not in the future';
  END IF;
  -- orders kept as an amount only get one line for the whole order; staff pick the account when they post it
  -- order lines carry quantity and unit price; a bill line also needs its amount
  v_lines := CASE WHEN jsonb_typeof(po.line_items) = 'array' AND jsonb_array_length(po.line_items) > 0 THEN
      (SELECT jsonb_agg(CASE WHEN l ? 'amount' THEN l
                ELSE l || jsonb_build_object('amount', round(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0), 2)) END ORDER BY n)
         FROM jsonb_array_elements(po.line_items) WITH ORDINALITY x(l, n))
    ELSE jsonb_build_array(jsonb_build_object('description', left('Order ' || po.po_number || coalesce(': ' || po.notes, ''), 200), 'quantity', 1, 'amount', po.amount,
      -- the account last used on this supplier's bills, else General Expenses (6000); staff can change it before posting
      'account_id', coalesce(
        (SELECT l ->> 'account_id' FROM accounting.bills x CROSS JOIN LATERAL jsonb_array_elements(x.line_items) l
          WHERE x.tenant_id = me.w_tenant AND x.vendor_id = me.w_vendor AND jsonb_typeof(x.line_items) = 'array' AND l ->> 'account_id' IS NOT NULL
          ORDER BY x.created_at DESC LIMIT 1),
        accounting.account_by_code(me.w_tenant, '6000')::text))) END;

  INSERT INTO accounting.bills (tenant_id, vendor_id, bill_number, vendor_ref, bill_date, status, line_items, amount, currency, exchange_rate, po_id, notes, from_portal)
  VALUES (me.w_tenant, me.w_vendor, '', v_ref, p_bill_date, 'draft', v_lines, po.amount,
          coalesce(nullif(po.currency, ''), accounting.base_currency(me.w_tenant)), coalesce(po.exchange_rate, 1), po.id,
          'Sent by the supplier in the portal' || CASE WHEN v_note <> '' THEN ': ' || v_note ELSE '' END, true)
  RETURNING * INTO b;

  PERFORM chat.create_ticket(me.w_tenant, jsonb_build_object(
    'subject', left(format('Bill %s from %s for order %s: check and post', v_ref, me.w_name, po.po_number), 200),
    'description', format('Saved as draft %s for %s. Check it against what was received, then post it in Accounting > Bills.', b.bill_number, b.amount)
                   || CASE WHEN v_note <> '' THEN E'\n\nTheir note: ' || v_note ELSE '' END,
    'priority', 'normal', 'type', 'question', 'channel', 'web', 'customer_name', left(me.w_name, 100), 'customer_email', me.w_email,
    'tags', jsonb_build_array('portal', 'bill')), NULL);
  RETURN json_build_object('number', b.bill_number, 'amount', b.amount);
END;
$function$;

-- Supplier view: drafts they sent show as "being checked"; each order says whether it can be billed
CREATE OR REPLACE FUNCTION marketing.portal_supplier(p_session text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
  v accounting.vendors;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO v FROM accounting.vendors WHERE id = me.w_vendor AND tenant_id = me.w_tenant;
  RETURN json_build_object(
    'vendor', json_build_object('name', v.name, 'email', v.email, 'phone', v.phone, 'address', v.address),
    'orders', coalesce((SELECT json_agg(json_build_object('id', p.id, 'number', p.po_number, 'date', p.order_date, 'expected', p.expected_date,
        'status', p.status, 'amount', p.amount, 'currency', coalesce(nullif(p.currency, ''), accounting.base_currency(me.w_tenant)),
        'lines', coalesce(p.line_items, '[]'::jsonb), 'notes', p.notes,
        'confirmed_at', p.supplier_confirmed_at, 'promised', p.supplier_promised_date,
        'billable', p.status = 'approved' AND NOT EXISTS (SELECT 1 FROM accounting.bills x WHERE x.po_id = p.id AND x.status <> 'void'))
        ORDER BY p.order_date DESC, p.po_number DESC)
      FROM accounting.purchase_orders p WHERE p.tenant_id = me.w_tenant AND p.vendor_id = me.w_vendor AND p.status <> 'draft'), '[]'::json),
    'bills', coalesce((SELECT json_agg(json_build_object('id', b.id, 'number', b.bill_number, 'vendor_ref', b.vendor_ref, 'date', b.bill_date,
        'due', b.due_date, 'status', CASE WHEN b.status = 'draft' THEN 'checking' ELSE b.status END, 'amount', b.amount, 'paid', b.amount_paid,
        'balance', b.amount - b.amount_paid,
        'currency', coalesce(nullif(b.currency, ''), accounting.base_currency(me.w_tenant)),
        'po', (SELECT po_number FROM accounting.purchase_orders WHERE id = b.po_id)) ORDER BY b.bill_date DESC)
      FROM accounting.bills b WHERE b.tenant_id = me.w_tenant AND b.vendor_id = me.w_vendor
        AND b.status <> 'void' AND (b.status <> 'draft' OR b.from_portal)), '[]'::json));
END;
$function$;

GRANT EXECUTE ON FUNCTION marketing.portal_rfqs(text), marketing.portal_submit_bill(text, uuid, text, date, text) TO anon, authenticated;
