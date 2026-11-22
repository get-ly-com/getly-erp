-- 477: Portal actions.
--   Customers: see their quotes, accept or decline a sent quote.
--   Suppliers: confirm an approved purchase order with the date they promise to deliver.
-- Each action is checked against the portal session (only the customer's / supplier's own records),
-- refused in preview, and raises a ticket so the company's staff see it straight away.
-- Accepting from the portal marks the quote accepted and wins the deal; staff then create the invoice
-- from the quote as usual (the portal never creates invoices by itself).

ALTER TABLE accounting.purchase_orders
  ADD COLUMN IF NOT EXISTS supplier_confirmed_at timestamptz,
  ADD COLUMN IF NOT EXISTS supplier_promised_date date,
  ADD COLUMN IF NOT EXISTS supplier_note text;

-- Quotes belong to the portal customer through the CRM company or contact linked to them
CREATE OR REPLACE FUNCTION marketing.portal_quote_rows(p_tenant uuid, p_customer uuid, p_contact uuid)
 RETURNS SETOF crm.quotes
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT q.* FROM crm.quotes q
  LEFT JOIN crm.companies co ON co.id = q.company_id
  LEFT JOIN crm.contacts ct ON ct.id = q.contact_id
  WHERE q.tenant_id = p_tenant AND q.status IN ('sent', 'accepted', 'declined')
    AND ((p_customer IS NOT NULL AND (co.customer_id = p_customer OR ct.customer_id = p_customer))
         OR (p_contact IS NOT NULL AND q.contact_id = p_contact));
$function$;
REVOKE ALL ON FUNCTION marketing.portal_quote_rows(uuid, uuid, uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.portal_quotes(p_session text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('id', q.id, 'number', q.quote_number, 'date', q.issue_date, 'valid_until', q.valid_until,
      'status', CASE WHEN q.status = 'sent' AND q.valid_until < current_date THEN 'expired' ELSE q.status END,
      'subtotal', q.subtotal, 'tax', q.tax_amount, 'total', q.total, 'currency', accounting.base_currency(me.w_tenant),
      'lines', coalesce(q.line_items, '[]'::jsonb), 'notes', q.notes) ORDER BY q.issue_date DESC, q.quote_number DESC)
    FROM marketing.portal_quote_rows(me.w_tenant, me.w_customer, me.w_contact) q), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.portal_quote_decide(p_session text, p_quote uuid, p_accept boolean, p_note text DEFAULT NULL)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
  q crm.quotes;
  won uuid;
  v_note text := left(btrim(coalesce(p_note, '')), 1000);
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is sent or saved'; END IF;
  SELECT r.* INTO q FROM marketing.portal_quote_rows(me.w_tenant, me.w_customer, me.w_contact) r WHERE r.id = p_quote;
  IF q.id IS NULL THEN RAISE EXCEPTION 'Quote not found'; END IF;
  PERFORM 1 FROM crm.quotes WHERE id = q.id FOR UPDATE;
  IF q.status <> 'sent' THEN RAISE EXCEPTION 'This quote has already been answered'; END IF;
  IF p_accept AND q.valid_until < current_date THEN RAISE EXCEPTION 'This quote has expired. Ask us for a new one.'; END IF;
  IF p_accept AND q.deal_id IS NOT NULL AND EXISTS (SELECT 1 FROM crm.quotes x WHERE x.deal_id = q.deal_id AND x.status = 'accepted') THEN
    RAISE EXCEPTION 'Another quote for this has already been accepted';
  END IF;

  IF p_accept THEN
    UPDATE crm.quotes SET status = 'accepted', accepted_at = now(), updated_at = now() WHERE id = q.id;
    IF q.deal_id IS NOT NULL THEN
      SELECT w.id INTO won FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
        JOIN crm.stages w ON w.pipeline_id = s.pipeline_id AND w.kind = 'won' WHERE d.id = q.deal_id;
      IF won IS NOT NULL THEN UPDATE crm.deals SET stage_id = won, value = q.subtotal WHERE id = q.deal_id; END IF;
    END IF;
  ELSE
    UPDATE crm.quotes SET status = 'declined', updated_at = now() WHERE id = q.id;
  END IF;

  PERFORM chat.create_ticket(me.w_tenant, jsonb_build_object(
    'subject', left(format('Quote %s %s by %s in the portal', q.quote_number, CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END, me.w_name), 200),
    'description', CASE WHEN p_accept THEN 'Create the invoice from the quote in CRM > Quotes.' ELSE 'The customer declined this quote.' END
                   || CASE WHEN v_note <> '' THEN E'\n\nTheir note: ' || v_note ELSE '' END,
    'priority', 'normal', 'type', 'question', 'channel', 'web', 'customer_name', left(me.w_name, 100), 'customer_email', me.w_email,
    'contact_id', me.w_contact, 'tags', jsonb_build_array('portal', 'quote')), NULL);
  RETURN json_build_object('status', CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.portal_po_confirm(p_session text, p_po uuid, p_promised date, p_note text DEFAULT NULL)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me RECORD;
  po accounting.purchase_orders;
  v_note text := left(btrim(coalesce(p_note, '')), 1000);
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is sent or saved'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = me.w_tenant AND vendor_id = me.w_vendor FOR UPDATE;
  IF po.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF po.status <> 'approved' THEN RAISE EXCEPTION 'Only approved orders can be confirmed'; END IF;
  IF po.supplier_confirmed_at IS NOT NULL THEN RAISE EXCEPTION 'You have already confirmed this order'; END IF;
  IF p_promised IS NULL OR p_promised < current_date OR p_promised > current_date + 730 THEN
    RAISE EXCEPTION 'Choose the date you will deliver (today or later)';
  END IF;

  UPDATE accounting.purchase_orders
    SET supplier_confirmed_at = now(), supplier_promised_date = p_promised, supplier_note = nullif(v_note, '')
    WHERE id = po.id;

  PERFORM chat.create_ticket(me.w_tenant, jsonb_build_object(
    'subject', left(format('Order %s confirmed by %s for %s', po.po_number, me.w_name, to_char(p_promised, 'DD Mon YYYY')), 200),
    'description', CASE WHEN po.expected_date IS NOT NULL AND p_promised > po.expected_date
                     THEN format('Later than you expected (%s).', to_char(po.expected_date, 'DD Mon YYYY')) ELSE 'Confirmed in the supplier portal.' END
                   || CASE WHEN v_note <> '' THEN E'\n\nTheir note: ' || v_note ELSE '' END,
    'priority', CASE WHEN po.expected_date IS NOT NULL AND p_promised > po.expected_date THEN 'high' ELSE 'normal' END,
    'type', 'question', 'channel', 'web', 'customer_name', left(me.w_name, 100), 'customer_email', me.w_email,
    'tags', jsonb_build_array('portal', 'purchase-order')), NULL);
  RETURN json_build_object('confirmed', true, 'promised', p_promised);
END;
$function$;

-- Supplier view now also says whether each order was confirmed, and for when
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
        'confirmed_at', p.supplier_confirmed_at, 'promised', p.supplier_promised_date) ORDER BY p.order_date DESC, p.po_number DESC)
      FROM accounting.purchase_orders p WHERE p.tenant_id = me.w_tenant AND p.vendor_id = me.w_vendor AND p.status <> 'draft'), '[]'::json),
    'bills', coalesce((SELECT json_agg(json_build_object('id', b.id, 'number', b.bill_number, 'vendor_ref', b.vendor_ref, 'date', b.bill_date,
        'due', b.due_date, 'status', b.status, 'amount', b.amount, 'paid', b.amount_paid, 'balance', b.amount - b.amount_paid,
        'currency', coalesce(nullif(b.currency, ''), accounting.base_currency(me.w_tenant)),
        'po', (SELECT po_number FROM accounting.purchase_orders WHERE id = b.po_id)) ORDER BY b.bill_date DESC)
      FROM accounting.bills b WHERE b.tenant_id = me.w_tenant AND b.vendor_id = me.w_vendor AND b.status <> 'draft'), '[]'::json));
END;
$function$;

GRANT EXECUTE ON FUNCTION marketing.portal_quotes(text), marketing.portal_quote_decide(text, uuid, boolean, text),
  marketing.portal_po_confirm(text, uuid, date, text) TO anon, authenticated;
