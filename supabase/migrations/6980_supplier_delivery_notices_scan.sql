-- 6980: suppliers tell us what is on the way (delivery notice), goods in opens with it filled in,
-- and one lookup turns a scanned code into an item for goods in, putaway and picking.

CREATE TABLE IF NOT EXISTS procure.delivery_notices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  po_id uuid NOT NULL REFERENCES accounting.purchase_orders(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL,
  number int NOT NULL,
  ship_date date NOT NULL,
  arrive_date date NOT NULL,
  carrier text,
  tracking text,
  note text,
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent', 'received', 'cancelled')),
  sent_by_email text,
  received_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS delivery_notices_po ON procure.delivery_notices (po_id) WHERE status = 'sent';

CREATE TABLE IF NOT EXISTS procure.delivery_notice_lines (
  notice_id uuid NOT NULL REFERENCES procure.delivery_notices(id) ON DELETE CASCADE,
  po_line int NOT NULL,
  quantity numeric NOT NULL CHECK (quantity > 0),
  lot_number text,
  expiry_date date,
  PRIMARY KEY (notice_id, po_line)
);

-- Only reached through the functions below
ALTER TABLE procure.delivery_notices ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.delivery_notice_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON procure.delivery_notices, procure.delivery_notice_lines FROM anon, authenticated;

-- ---------------------------------------------------------------- supplier side (portal)

-- Open orders with what is still to come, and the notices this supplier already sent
CREATE OR REPLACE FUNCTION marketing.portal_supplier_deliveries(p_session text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'orders', coalesce((SELECT json_agg(json_build_object('id', p.id, 'number', p.po_number, 'expected', p.expected_date,
        'promised', p.supplier_promised_date,
        'lines', (SELECT jsonb_agg(jsonb_build_object('po_line', l->'po_line', 'description', l->>'description', 'sku', l->>'sku',
                    'ordered', l->'quantity', 'outstanding', l->'outstanding'))
                  FROM jsonb_array_elements(procure.po_lines_json(p.id)) l WHERE (l->>'outstanding')::numeric > 0))
        ORDER BY p.expected_date NULLS LAST, p.po_number)
      FROM accounting.purchase_orders p
      WHERE p.tenant_id = me.w_tenant AND p.vendor_id = me.w_vendor AND p.status IN ('approved', 'billed')
        AND EXISTS (SELECT 1 FROM jsonb_array_elements(procure.po_lines_json(p.id)) l WHERE (l->>'outstanding')::numeric > 0)), '[]'::json),
    'notices', coalesce((SELECT json_agg(json_build_object('id', n.id, 'number', procure.ref('DN', n.number), 'po', p.po_number,
        'ship_date', n.ship_date, 'arrive_date', n.arrive_date, 'carrier', n.carrier, 'tracking', n.tracking, 'status', n.status,
        'lines', (SELECT json_agg(json_build_object('description', pl->>'description', 'quantity', nl.quantity, 'lot', nl.lot_number, 'expiry', nl.expiry_date) ORDER BY nl.po_line)
                  FROM procure.delivery_notice_lines nl
                  LEFT JOIN LATERAL (SELECT x FROM jsonb_array_elements(procure.po_lines_json(p.id)) x WHERE (x->>'po_line')::int = nl.po_line) q(pl) ON true
                  WHERE nl.notice_id = n.id))
        ORDER BY n.created_at DESC)
      FROM procure.delivery_notices n JOIN accounting.purchase_orders p ON p.id = n.po_id
      WHERE n.tenant_id = me.w_tenant AND n.vendor_id = me.w_vendor AND n.created_at > now() - interval '180 days'), '[]'::json));
END $$;

-- p_data: { ship_date, arrive_date, carrier, tracking, note, lines: [{ po_line, quantity, lot_number, expiry_date }] }
CREATE OR REPLACE FUNCTION marketing.portal_send_delivery(p_session text, p_po uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me RECORD;
  po accounting.purchase_orders;
  v_ship date;
  v_arrive date;
  v_lines jsonb := coalesce(p_data->'lines', '[]'::jsonb);
  v_open jsonb;
  ln jsonb;
  v_line int;
  v_qty numeric;
  v_left numeric;
  v_expiry date;
  v_id uuid;
  v_number int;
  v_count int := 0;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'supplier' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF me.w_preview THEN RAISE EXCEPTION 'This is a preview, so nothing is sent or saved'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = me.w_tenant AND vendor_id = me.w_vendor FOR UPDATE;
  IF po.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF po.status NOT IN ('approved', 'billed') THEN RAISE EXCEPTION 'Only approved orders can be shipped'; END IF;

  BEGIN
    v_ship := (p_data->>'ship_date')::date;
    v_arrive := (p_data->>'arrive_date')::date;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the dispatch and arrival dates';
  END;
  IF v_ship IS NULL OR v_arrive IS NULL THEN RAISE EXCEPTION 'Enter the dispatch and arrival dates'; END IF;
  IF v_ship < current_date - 30 OR v_ship > current_date + 365 THEN RAISE EXCEPTION 'Dispatch date looks wrong'; END IF;
  IF v_arrive < v_ship THEN RAISE EXCEPTION 'Arrival can''t be before dispatch'; END IF;
  IF v_arrive > v_ship + 365 THEN RAISE EXCEPTION 'Arrival date looks wrong'; END IF;
  IF jsonb_typeof(v_lines) <> 'array' OR jsonb_array_length(v_lines) = 0 OR jsonb_array_length(v_lines) > 500 THEN
    RAISE EXCEPTION 'Say how many of each item are on the way';
  END IF;

  v_open := procure.po_lines_json(po.id);
  -- Two suppliers sending at once must not take the same DN number
  PERFORM pg_advisory_xact_lock(hashtext('procure.delivery_notices:' || me.w_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM procure.delivery_notices WHERE tenant_id = me.w_tenant;
  INSERT INTO procure.delivery_notices (tenant_id, po_id, vendor_id, number, ship_date, arrive_date, carrier, tracking, note, sent_by_email)
  VALUES (me.w_tenant, po.id, me.w_vendor, v_number, v_ship, v_arrive,
    nullif(left(btrim(coalesce(p_data->>'carrier', '')), 80), ''), nullif(left(btrim(coalesce(p_data->>'tracking', '')), 80), ''),
    nullif(left(btrim(coalesce(p_data->>'note', '')), 1000), ''), me.w_email)
  RETURNING id INTO v_id;

  FOR ln IN SELECT * FROM jsonb_array_elements(v_lines) LOOP
    IF coalesce(ln->>'quantity', '') !~ '^\d+(\.\d+)?$' OR coalesce(ln->>'po_line', '') !~ '^\d+$' THEN CONTINUE; END IF;
    v_line := (ln->>'po_line')::int;
    v_qty := (ln->>'quantity')::numeric;
    IF v_qty <= 0 THEN CONTINUE; END IF;
    SELECT (x->>'outstanding')::numeric INTO v_left FROM jsonb_array_elements(v_open) x WHERE (x->>'po_line')::int = v_line;
    IF v_left IS NULL THEN RAISE EXCEPTION 'That line is not on order %', po.po_number; END IF;
    IF v_qty > v_left THEN RAISE EXCEPTION 'Line % has only % still to come', v_line, trim_scale(v_left); END IF;
    v_expiry := NULL;
    IF coalesce(ln->>'expiry_date', '') ~ '^\d{4}-\d{2}-\d{2}$' THEN v_expiry := (ln->>'expiry_date')::date; END IF;
    INSERT INTO procure.delivery_notice_lines (notice_id, po_line, quantity, lot_number, expiry_date)
    VALUES (v_id, v_line, v_qty, nullif(left(btrim(coalesce(ln->>'lot_number', '')), 60), ''), v_expiry)
    ON CONFLICT (notice_id, po_line) DO UPDATE SET quantity = procure.delivery_notice_lines.quantity + excluded.quantity;
    v_count := v_count + 1;
  END LOOP;
  IF v_count = 0 THEN RAISE EXCEPTION 'Say how many of each item are on the way'; END IF;

  PERFORM chat.create_ticket(me.w_tenant, jsonb_build_object(
    'subject', left(format('%s: %s is shipping order %s, arriving %s', procure.ref('DN', v_number), me.w_name, po.po_number, to_char(v_arrive, 'DD Mon YYYY')), 200),
    'description', 'Sent in the supplier portal. It is waiting under Goods in, ready to receive.',
    'priority', CASE WHEN po.expected_date IS NOT NULL AND v_arrive > po.expected_date THEN 'high' ELSE 'normal' END,
    'type', 'question', 'channel', 'web', 'customer_name', left(me.w_name, 100), 'customer_email', me.w_email,
    'tags', jsonb_build_array('portal', 'delivery-notice')), NULL);

  RETURN json_build_object('id', v_id, 'number', procure.ref('DN', v_number), 'lines', v_count);
END $$;

-- ---------------------------------------------------------------- staff side

CREATE OR REPLACE FUNCTION procure.delivery_notices_open(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', n.id, 'number', procure.ref('DN', n.number), 'po_id', n.po_id, 'po_number', p.po_number,
      'vendor', v.name, 'ship_date', n.ship_date, 'arrive_date', n.arrive_date, 'carrier', n.carrier, 'tracking', n.tracking, 'note', n.note,
      'lines', (SELECT json_agg(json_build_object('po_line', nl.po_line, 'quantity', nl.quantity, 'lot_number', nl.lot_number, 'expiry_date', nl.expiry_date) ORDER BY nl.po_line)
                FROM procure.delivery_notice_lines nl WHERE nl.notice_id = n.id))
      ORDER BY n.arrive_date, n.number)
    FROM procure.delivery_notices n
    JOIN accounting.purchase_orders p ON p.id = n.po_id
    JOIN accounting.vendors v ON v.id = n.vendor_id
    WHERE n.tenant_id = p_tenant AND n.status = 'sent'), '[]'::json);
END $$;

-- Goods in calls this after a receipt was saved from a notice; p_cancel = staff drop a notice without receiving
CREATE OR REPLACE FUNCTION procure.close_delivery_notice(p_tenant uuid, p_notice uuid, p_cancel boolean DEFAULT false)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  n procure.delivery_notices;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO n FROM procure.delivery_notices WHERE id = p_notice AND tenant_id = p_tenant FOR UPDATE;
  IF n.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF n.status <> 'sent' THEN RETURN json_build_object('status', n.status); END IF;
  UPDATE procure.delivery_notices SET status = CASE WHEN p_cancel THEN 'cancelled' ELSE 'received' END, received_at = now() WHERE id = n.id;
  RETURN json_build_object('status', CASE WHEN p_cancel THEN 'cancelled' ELSE 'received' END);
END $$;

-- One scanned code -> the item: barcode, extra barcodes, then SKU (case-insensitive)
CREATE OR REPLACE FUNCTION procure.scan_lookup(p_tenant uuid, p_code text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_code text := btrim(coalesce(p_code, ''));
  v_item uuid;
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF v_code = '' OR length(v_code) > 120 THEN RETURN NULL; END IF;
  SELECT id INTO v_item FROM inventory.items WHERE tenant_id = p_tenant AND barcode = v_code LIMIT 1;
  IF v_item IS NULL THEN
    SELECT item_id INTO v_item FROM inventory.item_barcodes WHERE tenant_id = p_tenant AND barcode = v_code LIMIT 1;
  END IF;
  IF v_item IS NULL THEN
    SELECT id INTO v_item FROM inventory.items WHERE tenant_id = p_tenant AND lower(sku) = lower(v_code) LIMIT 1;
  END IF;
  IF v_item IS NULL THEN RETURN NULL; END IF;
  RETURN (SELECT json_build_object('item_id', i.id, 'sku', i.sku, 'name', i.name) FROM inventory.items i WHERE i.id = v_item);
END $$;

-- Same as the other portal_* functions: the portal server calls them with the public key and
-- the signed portal session is what proves who the supplier is (checked in portal_who)
REVOKE ALL ON FUNCTION marketing.portal_supplier_deliveries(text), marketing.portal_send_delivery(text, uuid, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.portal_supplier_deliveries(text), marketing.portal_send_delivery(text, uuid, jsonb) TO anon, authenticated;
REVOKE ALL ON FUNCTION procure.delivery_notices_open(uuid), procure.close_delivery_notice(uuid, uuid, boolean), procure.scan_lookup(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.delivery_notices_open(uuid), procure.close_delivery_notice(uuid, uuid, boolean), procure.scan_lookup(uuid, text) TO authenticated;
