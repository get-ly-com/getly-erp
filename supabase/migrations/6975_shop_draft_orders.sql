-- 6975 Draft orders and order editing (Shopify gaps): the owner builds an order for a customer, then sends it.
-- Editing an unpaid, unshipped order opens a draft copy; sending it cancels the old order (the same
-- commerce.cancel_order rules: unpaid, not shipped, invoice voided) and makes the new one, in one transaction.
-- Sending turns the draft into a real online order + invoice + pay link through the same
-- pricing and invoicing steps as shop_checkout, and emails the shopper a "Pay now" link.

CREATE TABLE IF NOT EXISTS commerce.draft_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'cancelled')),
  customer_name text NOT NULL CHECK (char_length(customer_name) BETWEEN 1 AND 120),
  email text NOT NULL CHECK (char_length(email) <= 254),
  phone text CHECK (char_length(phone) <= 40),
  address_line1 text CHECK (char_length(address_line1) <= 200),
  address_line2 text CHECK (char_length(address_line2) <= 200),
  city text CHECK (char_length(city) <= 100),
  postcode text CHECK (char_length(postcode) <= 20),
  country text CHECK (char_length(country) <= 60),
  note text CHECK (char_length(note) <= 500),
  lines jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(lines) = 'array'),
  discount_code text CHECK (char_length(discount_code) <= 32),
  shipping numeric(14,2) CHECK (shipping >= 0),
  payment_method text NOT NULL DEFAULT 'card_online' CHECK (payment_method IN ('card_online', 'bank_transfer', 'pay_on_delivery')),
  order_id uuid REFERENCES commerce.orders(id) ON DELETE SET NULL,
  replaces_order uuid REFERENCES commerce.orders(id) ON DELETE SET NULL,
  send_id bigint,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz
);
CREATE INDEX IF NOT EXISTS draft_orders_tenant_idx ON commerce.draft_orders (tenant_id, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS draft_orders_one_edit ON commerce.draft_orders (replaces_order) WHERE status = 'draft' AND replaces_order IS NOT NULL;
ALTER TABLE commerce.draft_orders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.draft_orders FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers

-- Clean the owner's item list into [{item_id, quantity}] the shop pricer understands
CREATE OR REPLACE FUNCTION commerce.draft_clean_lines(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE l jsonb; v_out jsonb := '[]'; v_item uuid; v_qty int;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one item';
  END IF;
  IF jsonb_array_length(p_lines) > 50 THEN RAISE EXCEPTION 'A draft can have up to 50 items'; END IF;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    v_item := commerce.sf_uuid(l->>'item_id');
    v_qty := CASE WHEN (l->>'quantity') ~ '^[0-9]{1,4}$' THEN (l->>'quantity')::int END;
    IF v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'One of the items is no longer in your catalogue';
    END IF;
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 999 THEN RAISE EXCEPTION 'Each item needs a quantity from 1 to 999'; END IF;
    v_out := v_out || jsonb_build_object('item_id', v_item, 'quantity', v_qty);
  END LOOP;
  RETURN v_out;
END $$;
REVOKE ALL ON FUNCTION commerce.draft_clean_lines(uuid, jsonb) FROM PUBLIC, anon, authenticated;

-- Shop pricing for a draft: same as checkout, with the owner's shipping amount if set
CREATE OR REPLACE FUNCTION commerce.draft_totals(p_tenant uuid, d commerce.draft_orders, p_lock boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v jsonb; v_ship numeric; v_priced jsonb;
BEGIN
  -- Drafts always use today's shop price, so fill in the price the pricer checks against
  SELECT coalesce(jsonb_agg(l || jsonb_build_object('price', commerce.online_price(p_tenant, (l->>'item_id')::uuid))), '[]')
    INTO v_priced FROM jsonb_array_elements(d.lines) l;
  v := commerce.online_totals(p_tenant, v_priced, d.discount_code, d.email, p_lock);
  IF d.shipping IS NOT NULL THEN
    v_ship := round(d.shipping, 2);
    v := v || jsonb_build_object('shipping', v_ship,
      'total', (v->>'subtotal')::numeric - (v->>'discount')::numeric + (v->>'tax')::numeric + v_ship);
  END IF;
  RETURN v;
END $$;
REVOKE ALL ON FUNCTION commerce.draft_totals(uuid, commerce.draft_orders, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.draft_json(d commerce.draft_orders)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_tot jsonb; v_err text; o commerce.orders; v_old int;
BEGIN
  IF d.status = 'draft' THEN
    BEGIN
      v_tot := commerce.draft_totals(d.tenant_id, d, false);
    EXCEPTION WHEN OTHERS THEN v_err := SQLERRM;
    END;
  END IF;
  IF d.order_id IS NOT NULL THEN SELECT * INTO o FROM commerce.orders WHERE id = d.order_id; END IF;
  SELECT number INTO v_old FROM commerce.orders WHERE id = d.replaces_order;
  RETURN jsonb_build_object('id', d.id, 'status', d.status, 'customer_name', d.customer_name, 'email', d.email, 'phone', d.phone,
    'address_line1', d.address_line1, 'address_line2', d.address_line2, 'city', d.city, 'postcode', d.postcode, 'country', d.country,
    'note', d.note, 'discount_code', d.discount_code, 'shipping', d.shipping, 'payment_method', d.payment_method,
    'lines', (SELECT coalesce(jsonb_agg(l || jsonb_build_object('name', i.name, 'sku', i.sku)), '[]')
              FROM jsonb_array_elements(d.lines) l LEFT JOIN inventory.items i ON i.id = (l->>'item_id')::uuid),
    'totals', v_tot, 'problem', v_err,
    'order', CASE WHEN o.id IS NOT NULL THEN jsonb_build_object('id', o.id, 'number', o.number, 'total', o.total, 'paid', o.paid_at IS NOT NULL, 'status', o.status) END,
    'replaces', CASE WHEN d.replaces_order IS NOT NULL THEN jsonb_build_object('id', d.replaces_order, 'number', v_old) END,
    'created_at', d.created_at, 'sent_at', d.sent_at);
END $$;
REVOKE ALL ON FUNCTION commerce.draft_json(commerce.draft_orders) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- owner functions

CREATE OR REPLACE FUNCTION commerce.list_drafts(p_tenant uuid, p_status text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.list_drafts', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  RETURN coalesce((SELECT jsonb_agg(commerce.draft_json(d) ORDER BY d.created_at DESC)
    FROM (SELECT * FROM commerce.draft_orders WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status)
          ORDER BY created_at DESC LIMIT 200) d), '[]');
END $$;

-- Create (p_id null) or change a draft that has not been sent
CREATE OR REPLACE FUNCTION commerce.save_draft(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  d commerce.draft_orders;
  v_email text := lower(commerce.clean(p_data->>'email', 255));
  v_name text := commerce.clean(p_data->>'customer_name', 121);
  v_ship numeric;
  v_method text := coalesce(nullif(p_data->>'payment_method', ''), 'card_online');
  v_code text := nullif(upper(btrim(coalesce(p_data->>'discount_code', ''))), '');
  v_lines jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_draft', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF v_name IS NULL OR char_length(v_name) > 120 THEN RAISE EXCEPTION 'Enter the customer''s name (up to 120 characters)'; END IF;
  IF v_email IS NULL OR char_length(v_email) > 254 OR v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address for the customer';
  END IF;
  IF v_method NOT IN ('card_online', 'bank_transfer', 'pay_on_delivery') THEN RAISE EXCEPTION 'Choose how the customer will pay'; END IF;
  IF nullif(btrim(coalesce(p_data->>'shipping', '')), '') IS NOT NULL THEN
    v_ship := commerce.to_num(p_data->'shipping', 'shipping');
    IF v_ship IS NULL OR v_ship < 0 OR v_ship > 1000000 THEN RAISE EXCEPTION 'Enter a shipping amount of zero or more'; END IF;
  END IF;
  IF char_length(v_code) > 32 THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
  IF char_length(coalesce(p_data->>'note', '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  v_lines := commerce.draft_clean_lines(p_tenant, p_data->'lines');

  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM commerce.draft_orders WHERE tenant_id = p_tenant AND status = 'draft') >= 500 THEN
      RAISE EXCEPTION 'You have 500 open drafts. Send or cancel some first.';
    END IF;
    INSERT INTO commerce.draft_orders (tenant_id, created_by, customer_name, email) VALUES (p_tenant, auth.uid(), v_name, v_email) RETURNING * INTO d;
  ELSE
    SELECT * INTO d FROM commerce.draft_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF d.status <> 'draft' THEN RAISE EXCEPTION 'This draft was already sent or cancelled'; END IF;
  END IF;

  UPDATE commerce.draft_orders SET customer_name = v_name, email = v_email,
    phone = commerce.clean(p_data->>'phone', 41), address_line1 = commerce.clean(p_data->>'address_line1', 201),
    address_line2 = commerce.clean(p_data->>'address_line2', 201), city = commerce.clean(p_data->>'city', 101),
    postcode = commerce.clean(p_data->>'postcode', 21), country = commerce.clean(p_data->>'country', 61),
    note = commerce.clean(p_data->>'note', 501), lines = v_lines, discount_code = v_code, shipping = v_ship,
    payment_method = v_method, updated_at = now()
    WHERE id = d.id RETURNING * INTO d;
  RETURN commerce.draft_json(d);
END $$;

CREATE OR REPLACE FUNCTION commerce.cancel_draft(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d commerce.draft_orders;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.cancel_draft', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  UPDATE commerce.draft_orders SET status = 'cancelled', updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft' RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Only an unsent draft can be cancelled'; END IF;
  RETURN commerce.draft_json(d);
END $$;

-- Turn the draft into a real order, invoice and pay link, then email the customer
CREATE OR REPLACE FUNCTION commerce.send_draft(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  d commerce.draft_orders;
  s commerce.settings;
  v_tot jsonb; v_lines jsonb;
  v_sub numeric; v_disc numeric; v_tax numeric; v_ship numeric; v_total numeric;
  v_customer uuid; v_number int; v_order uuid; v_invoice uuid; inv accounting.invoices; v_token text;
  v_shop text; v_link text; v_btn text; v_body text := ''; v_text text := ''; v_send bigint; x text; v_paras text[];
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.send_draft', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  SELECT * INTO d FROM commerce.draft_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'This draft was already sent or cancelled'; END IF;
  s := commerce.settings_or_default(p_tenant);
  IF d.payment_method = 'card_online' AND NOT (accounting.online_payments_on(p_tenant) AND NOT demo.is_demo_tenant(p_tenant)) THEN
    RAISE EXCEPTION 'Card payments are not set up. Choose bank transfer or pay on delivery, or connect a card gateway first.';
  END IF;

  IF d.replaces_order IS NOT NULL THEN
    PERFORM commerce.cancel_order(p_tenant, d.replaces_order, 'Changed: replaced by an edited order');
  END IF;
  v_tot := commerce.draft_totals(p_tenant, d, true);
  v_lines := v_tot->'lines';
  v_sub := (v_tot->>'subtotal')::numeric; v_disc := (v_tot->>'discount')::numeric; v_tax := (v_tot->>'tax')::numeric;
  v_ship := (v_tot->>'shipping')::numeric; v_total := (v_tot->>'total')::numeric;

  v_customer := commerce.customer_for(p_tenant, d.customer_name, d.email, d.phone,
    concat_ws(', ', d.address_line1, d.address_line2, d.city, d.postcode, d.country));
  v_number := commerce.next_number(p_tenant);
  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone,
      address_line1, address_line2, city, postcode, country, note, currency, subtotal, discount, shipping, tax, total,
      discount_code, discount_code_id, created_by)
    VALUES (p_tenant, v_number, 'online', 'new', d.payment_method, v_customer, d.customer_name, d.email, d.phone,
      d.address_line1, d.address_line2, d.city, d.postcode, d.country, d.note, s.currency, v_sub - v_disc, v_disc, v_ship, v_tax, v_total,
      v_tot->>'code', nullif(v_tot->>'code_id', '')::uuid, auth.uid())
    RETURNING id INTO v_order;
  PERFORM commerce.save_lines(p_tenant, v_order, v_lines);
  IF nullif(v_tot->>'code_id', '') IS NOT NULL THEN
    INSERT INTO commerce.discount_redemptions (tenant_id, code_id, order_id, code, email, customer_id, amount, shipping_saved)
      VALUES (p_tenant, (v_tot->>'code_id')::uuid, v_order, v_tot->>'code', d.email, v_customer, v_disc, coalesce((v_tot->>'shipping_saved')::numeric, 0));
  END IF;

  v_invoice := accounting.issue_invoice_from_lines(p_tenant, v_customer, current_date,
    current_date + CASE WHEN d.payment_method = 'card_online' THEN 0 ELSE 14 END, s.currency, NULL, NULL,
    commerce.invoice_lines(v_lines, v_ship), 'Order #' || v_number, true);
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_invoice;
  IF inv.amount <> v_total THEN RAISE EXCEPTION 'The order total did not add up. Please check the draft and try again.'; END IF;
  UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;

  IF d.payment_method = 'card_online' THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token, created_by)
      VALUES (p_tenant, v_invoice, encode(extensions.gen_random_bytes(32), 'hex'), auth.uid())
      ON CONFLICT (invoice_id) DO NOTHING;
    SELECT token INTO v_token FROM accounting.payment_links WHERE invoice_id = v_invoice;
    v_link := accounting.app_url() || '/pay/' || v_token; v_btn := 'Pay now';
  ELSE
    v_link := accounting.app_url() || '/shop/track/' || commerce.order_track_token(v_order); v_btn := 'View your order';
  END IF;

  v_shop := coalesce(nullif(btrim(s.shop_name), ''), marketing.company_name(p_tenant), 'Our shop');
  v_paras := ARRAY[
    'Hi ' || coalesce(nullif(split_part(btrim(d.customer_name), ' ', 1), ''), 'there') || ',',
    v_shop || ' has prepared order #' || v_number || ' for you. The total is ' || marketing.notice_money(v_total, s.currency) || '.',
    (SELECT string_agg((l->>'quantity') || ' x ' || coalesce(l->>'name', 'Item'), ', ') FROM jsonb_array_elements(v_lines) l),
    CASE WHEN d.payment_method = 'card_online' THEN 'Use the button below to pay securely by card.'
         WHEN d.payment_method = 'bank_transfer' THEN 'Please pay by bank transfer within 14 days. Reply to this email if you need the bank details.'
         ELSE 'You can pay when your order is delivered.' END,
    nullif(btrim(coalesce(d.note, '')), '')];
  FOREACH x IN ARRAY v_paras LOOP
    CONTINUE WHEN x IS NULL;
    v_body := v_body || marketing.notice_para(x);
    v_text := v_text || x || E'\n\n';
  END LOOP;
  v_text := v_text || v_btn || ': ' || v_link || E'\n\n' || v_shop;
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (p_tenant, 'transactional', 'email', d.email, left(d.customer_name, 120),
      left('Your order #' || v_number || ' from ' || v_shop, 200), v_text,
      marketing.notice_email_html(s.brand_color, s.logo_url, 'Your order is ready', v_body, v_btn, v_link,
        marketing.esc(v_shop) || coalesce('<br>' || marketing.esc(nullif(btrim(s.contact_email), '')), '')),
      auth.uid())
    RETURNING id INTO v_send;

  UPDATE commerce.draft_orders SET status = 'sent', order_id = v_order, send_id = v_send, sent_at = now(), updated_at = now()
    WHERE id = d.id RETURNING * INTO d;
  RETURN commerce.draft_json(d) || jsonb_build_object('pay_link', CASE WHEN v_token IS NOT NULL THEN v_link END);
END $$;

-- "Edit order": a draft copy of an unpaid, unshipped order. One open edit per order.
CREATE OR REPLACE FUNCTION commerce.draft_from_order(p_tenant uuid, p_order uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE o commerce.orders; d commerce.draft_orders; v_lines jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.draft_from_order', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status IN ('cancelled', 'refunded', 'shipped') OR o.paid_amount > 0 OR o.paid_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only an unpaid order that has not shipped can be changed. Refund or return it instead.';
  END IF;
  SELECT * INTO d FROM commerce.draft_orders WHERE tenant_id = p_tenant AND replaces_order = o.id AND status = 'draft';
  IF FOUND THEN RETURN commerce.draft_json(d); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', l.item_id, 'quantity', least(l.quantity, 999)) ORDER BY l.position), '[]')
    INTO v_lines FROM commerce.order_lines l WHERE l.order_id = o.id AND l.item_id IS NOT NULL;
  INSERT INTO commerce.draft_orders (tenant_id, created_by, customer_name, email, phone, address_line1, address_line2, city, postcode,
      country, note, lines, discount_code, shipping, payment_method, replaces_order)
    VALUES (p_tenant, auth.uid(), coalesce(nullif(btrim(o.customer_name), ''), 'Customer'),
      coalesce(nullif(lower(btrim(o.email)), ''), ''), o.phone, o.address_line1, o.address_line2, o.city, o.postcode, o.country,
      left(o.note, 500), v_lines, o.discount_code, o.shipping,
      CASE WHEN o.payment_method IN ('card_online', 'bank_transfer', 'pay_on_delivery') THEN o.payment_method ELSE 'bank_transfer' END, o.id)
    RETURNING * INTO d;
  RETURN commerce.draft_json(d);
END $$;

REVOKE ALL ON FUNCTION commerce.draft_from_order(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.draft_from_order(uuid, uuid) TO authenticated;

REVOKE ALL ON FUNCTION commerce.list_drafts(uuid, text), commerce.save_draft(uuid, uuid, jsonb),
  commerce.cancel_draft(uuid, uuid), commerce.send_draft(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.list_drafts(uuid, text), commerce.save_draft(uuid, uuid, jsonb),
  commerce.cancel_draft(uuid, uuid), commerce.send_draft(uuid, uuid) TO authenticated;
