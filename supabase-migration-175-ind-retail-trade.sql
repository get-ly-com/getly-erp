-- 175: Retail and trade industry features
--   1. Serial and IMEI tracking per unit, warranty end dates and a client asset register
--   2. Landed cost spread across a receipt's items (by value, quantity or weight)
--   3. Van sales with van stock (a van is a stock location)
--   4. Staff commissions (rules, calculation per period, payable statements)
--   5. Schemes and free goods (buy X get Y free) on van sales orders
-- Additive only.

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION inventory.rt_read(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END $$;

CREATE OR REPLACE FUNCTION inventory.rt_is_manager(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner','admin'));
$$;

CREATE OR REPLACE FUNCTION inventory.rt_user_name(p_user uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name', '')), '') FROM auth.users u WHERE u.id = p_user),
    (SELECT split_part(u.email, '@', 1) FROM auth.users u WHERE u.id = p_user),
    'Someone');
$$;

-- ---------------------------------------------------------------- 1. serials
CREATE TABLE IF NOT EXISTS inventory.serial_items (
  item_id uuid PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  warranty_months integer NOT NULL DEFAULT 12 CHECK (warranty_months BETWEEN 0 AND 240),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory.serials (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  serial text NOT NULL CHECK (length(serial) BETWEEN 1 AND 80),
  status text NOT NULL DEFAULT 'in_stock' CHECK (status IN ('in_stock','sold','returned','written_off')),
  location_id uuid REFERENCES inventory.locations(id),
  received_on date NOT NULL DEFAULT current_date,
  receipt_id uuid,
  invoice_id uuid REFERENCES accounting.invoices(id),
  customer_id uuid REFERENCES accounting.customers(id),
  sold_on date,
  warranty_end date,
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS serials_unique ON inventory.serials (tenant_id, item_id, upper(serial));
CREATE INDEX IF NOT EXISTS serials_lookup ON inventory.serials (tenant_id, upper(serial));
CREATE INDEX IF NOT EXISTS serials_customer ON inventory.serials (tenant_id, customer_id);

CREATE TABLE IF NOT EXISTS inventory.serial_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  serial_id uuid NOT NULL REFERENCES inventory.serials(id) ON DELETE CASCADE,
  event text NOT NULL,
  detail text,
  invoice_id uuid,
  location_id uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS serial_events_serial ON inventory.serial_events (serial_id, created_at);

CREATE OR REPLACE FUNCTION inventory.set_serial_tracking(p_tenant uuid, p_item uuid, p_on boolean, p_warranty_months integer DEFAULT 12)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF p_on THEN
    IF p_warranty_months IS NULL OR p_warranty_months < 0 OR p_warranty_months > 240 THEN
      RAISE EXCEPTION 'Warranty must be between 0 and 240 months';
    END IF;
    INSERT INTO inventory.serial_items (item_id, tenant_id, warranty_months) VALUES (p_item, p_tenant, p_warranty_months)
      ON CONFLICT (item_id) DO UPDATE SET warranty_months = EXCLUDED.warranty_months;
  ELSE
    IF EXISTS (SELECT 1 FROM inventory.serials WHERE item_id = p_item AND status = 'in_stock') THEN
      RAISE EXCEPTION 'This item still has serial numbers in stock';
    END IF;
    DELETE FROM inventory.serial_items WHERE item_id = p_item AND tenant_id = p_tenant;
  END IF;
  RETURN json_build_object('item_id', p_item, 'on', p_on);
END $$;

-- Record serial numbers for units already in stock at a location (after goods in or an adjustment).
-- You can never record more serials than there are units on the shelf.
CREATE OR REPLACE FUNCTION inventory.receive_serials(p_tenant uuid, p_item uuid, p_location uuid, p_serials text, p_receipt uuid DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  stock inventory.items;
  place uuid := coalesce(p_location, inventory.main_location(p_tenant));
  here int;
  tagged int;
  codes text[];
  dupes text;
  code text;
  new_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO stock FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.serial_items WHERE item_id = p_item) THEN
    RAISE EXCEPTION 'Turn on serial tracking for % first', stock.name;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = place AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  SELECT array_agg(DISTINCT c) INTO codes FROM (
    SELECT btrim(x) c FROM regexp_split_to_table(coalesce(p_serials, ''), '[\s,;]+') x WHERE btrim(x) <> ''
  ) s;
  IF codes IS NULL THEN RAISE EXCEPTION 'Enter at least one serial number'; END IF;
  IF array_length(codes, 1) > 1000 THEN RAISE EXCEPTION 'Add up to 1,000 serials at a time'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(codes) c WHERE length(c) > 80) THEN RAISE EXCEPTION 'Serial numbers can be up to 80 characters'; END IF;
  SELECT string_agg(s.serial, ', ') INTO dupes FROM inventory.serials s
    WHERE s.tenant_id = p_tenant AND s.item_id = p_item AND upper(s.serial) IN (SELECT upper(c) FROM unnest(codes) c);
  IF dupes IS NOT NULL THEN RAISE EXCEPTION 'Already recorded: %', left(dupes, 200); END IF;

  SELECT coalesce(quantity, 0) INTO here FROM inventory.stock_levels WHERE item_id = p_item AND location_id = place;
  SELECT count(*) INTO tagged FROM inventory.serials WHERE item_id = p_item AND location_id = place AND status = 'in_stock';
  IF coalesce(tagged, 0) + array_length(codes, 1) > coalesce(here, 0) THEN
    RAISE EXCEPTION 'Only % of % here without a serial yet. Receive the stock first.', greatest(coalesce(here, 0) - coalesce(tagged, 0), 0), stock.name;
  END IF;

  FOREACH code IN ARRAY codes LOOP
    INSERT INTO inventory.serials (tenant_id, item_id, serial, location_id, receipt_id)
      VALUES (p_tenant, p_item, code, place, p_receipt) RETURNING id INTO new_id;
    INSERT INTO inventory.serial_events (tenant_id, serial_id, event, detail, location_id)
      VALUES (p_tenant, new_id, 'received', 'Received into ' || (SELECT name FROM inventory.locations WHERE id = place), place);
  END LOOP;
  RETURN json_build_object('added', array_length(codes, 1));
END $$;

-- Marks serials as sold on an invoice and sets their warranty end date
CREATE OR REPLACE FUNCTION inventory.rt_mark_sold(p_tenant uuid, p_invoice uuid, p_serials uuid[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE inv accounting.invoices;
BEGIN
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  UPDATE inventory.serials s SET status = 'sold', invoice_id = inv.id, customer_id = inv.customer_id,
      sold_on = coalesce(inv.invoice_date, current_date),
      warranty_end = coalesce(inv.invoice_date, current_date) + make_interval(months => coalesce(si.warranty_months, 0)),
      location_id = NULL
    FROM inventory.serial_items si
    WHERE si.item_id = s.item_id AND s.id = ANY(p_serials) AND s.tenant_id = p_tenant;
  INSERT INTO inventory.serial_events (tenant_id, serial_id, event, detail, invoice_id)
    SELECT p_tenant, s.id, 'sold', 'Sold to ' || coalesce(inv.customer_name, 'a customer') || ' on ' || inv.invoice_number, inv.id
    FROM inventory.serials s WHERE s.id = ANY(p_serials);
END $$;

-- Pick serials and sell them in one go: makes the invoice (stock comes from the serials' location)
CREATE OR REPLACE FUNCTION inventory.sell_serials(p_tenant uuid, p_customer uuid, p_serials uuid[], p_prices jsonb DEFAULT '{}'::jsonb, p_send boolean DEFAULT true)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  n int;
  places int;
  lines jsonb;
  inv_id uuid;
  inv_no text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_serials IS NULL OR cardinality(p_serials) = 0 THEN RAISE EXCEPTION 'Pick at least one serial number'; END IF;
  PERFORM 1 FROM inventory.serials WHERE id = ANY(p_serials) AND tenant_id = p_tenant ORDER BY id FOR UPDATE;
  SELECT count(*), count(DISTINCT location_id) INTO n, places FROM inventory.serials
    WHERE id = ANY(p_serials) AND tenant_id = p_tenant AND status = 'in_stock';
  IF n <> cardinality(p_serials) THEN RAISE EXCEPTION 'Some of those serials are not in stock any more'; END IF;
  IF places > 1 THEN RAISE EXCEPTION 'Sell serials from one location at a time'; END IF;

  SELECT jsonb_agg(jsonb_build_object(
      'item_id', i.id,
      'description', i.name || ' (S/N ' || g.codes || ')',
      'quantity', g.qty,
      'unit_price', coalesce(CASE WHEN (p_prices->>i.id::text) ~ '^\d+(\.\d+)?$' THEN (p_prices->>i.id::text)::numeric END, i.price, 0),
      'location_id', g.location_id,
      'tax_rate_id', CASE WHEN coalesce(cp.no_tax, false) THEN NULL ELSE cp.tax_rate_id END
    ) ORDER BY i.name)
  INTO lines
  FROM (SELECT item_id, location_id, count(*) qty, string_agg(serial, ', ' ORDER BY serial) codes
        FROM inventory.serials WHERE id = ANY(p_serials) GROUP BY 1, 2) g
  JOIN inventory.items i ON i.id = g.item_id
  LEFT JOIN commerce.products cp ON cp.item_id = i.id;

  inv_id := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date + 14, NULL, NULL, NULL, lines, 'Serial-numbered sale', p_send);
  PERFORM inventory.rt_mark_sold(p_tenant, inv_id, p_serials);
  SELECT invoice_number INTO inv_no FROM accounting.invoices WHERE id = inv_id;
  RETURN json_build_object('invoice_id', inv_id, 'invoice_number', inv_no, 'units', n);
END $$;

-- Tie serials to an invoice made somewhere else (Accounting, POS)
CREATE OR REPLACE FUNCTION inventory.attach_serials(p_tenant uuid, p_invoice uuid, p_serials uuid[])
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE inv accounting.invoices; bad text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('sent','partial','paid') THEN RAISE EXCEPTION 'Send the invoice before tying serials to it'; END IF;
  PERFORM 1 FROM inventory.serials WHERE id = ANY(p_serials) AND tenant_id = p_tenant ORDER BY id FOR UPDATE;
  IF (SELECT count(*) FROM inventory.serials WHERE id = ANY(p_serials) AND tenant_id = p_tenant AND status = 'in_stock') <> cardinality(p_serials) THEN
    RAISE EXCEPTION 'Some of those serials are not in stock any more';
  END IF;
  -- The invoice must have sold at least as many units of each item as serials tied to it
  SELECT string_agg(i.name, ', ') INTO bad FROM (
    SELECT s.item_id, count(*) + coalesce((SELECT count(*) FROM inventory.serials o WHERE o.invoice_id = inv.id AND o.item_id = s.item_id), 0) wanted
    FROM inventory.serials s WHERE s.id = ANY(p_serials) GROUP BY 1
  ) w JOIN inventory.items i ON i.id = w.item_id
  WHERE w.wanted > coalesce((SELECT sum((l->>'quantity')::numeric) FROM jsonb_array_elements(inv.line_items) l WHERE l->>'item_id' = w.item_id::text), 0);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'The invoice does not sell that many of %', bad; END IF;
  PERFORM inventory.rt_mark_sold(p_tenant, inv.id, p_serials);
  RETURN json_build_object('attached', cardinality(p_serials));
END $$;

-- A unit came back to the shelf (after a credit note or swap)
CREATE OR REPLACE FUNCTION inventory.return_serial(p_tenant uuid, p_serial uuid, p_location uuid, p_note text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s inventory.serials; place uuid := coalesce(p_location, inventory.main_location(p_tenant));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM inventory.serials WHERE id = p_serial AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Serial not found'; END IF;
  IF s.status <> 'sold' THEN RAISE EXCEPTION 'Only a sold unit can come back'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = place AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Location not found'; END IF;
  UPDATE inventory.serials SET status = 'returned', location_id = place WHERE id = s.id;
  INSERT INTO inventory.serial_events (tenant_id, serial_id, event, detail, invoice_id, location_id)
    VALUES (p_tenant, s.id, 'returned', left(coalesce(nullif(btrim(p_note), ''), 'Came back from the customer'), 300), s.invoice_id, place);
  RETURN json_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION inventory.serials_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'quantity', i.quantity,
        'tracked', si.item_id IS NOT NULL, 'warranty_months', si.warranty_months,
        'in_stock', (SELECT count(*) FROM inventory.serials s WHERE s.item_id = i.id AND s.status = 'in_stock'),
        'sold', (SELECT count(*) FROM inventory.serials s WHERE s.item_id = i.id AND s.status = 'sold'),
        'levels', (SELECT json_agg(json_build_object('location_id', l.id, 'name', l.name, 'quantity', coalesce(sl.quantity, 0),
                     'tagged', (SELECT count(*) FROM inventory.serials s WHERE s.item_id = i.id AND s.location_id = l.id AND s.status = 'in_stock')) ORDER BY l.is_main DESC, l.name)
                   FROM inventory.locations l LEFT JOIN inventory.stock_levels sl ON sl.location_id = l.id AND sl.item_id = i.id
                   WHERE l.tenant_id = p_tenant AND l.active)
      ) ORDER BY si.item_id IS NULL, i.name)
      FROM inventory.items i LEFT JOIN inventory.serial_items si ON si.item_id = i.id WHERE i.tenant_id = p_tenant), '[]'),
    'available', coalesce((SELECT json_agg(json_build_object('id', s.id, 'serial', s.serial, 'item_id', s.item_id, 'item', i.name,
        'location_id', s.location_id, 'location', l.name, 'price', i.price) ORDER BY i.name, s.serial)
      FROM inventory.serials s JOIN inventory.items i ON i.id = s.item_id LEFT JOIN inventory.locations l ON l.id = s.location_id
      WHERE s.tenant_id = p_tenant AND s.status IN ('in_stock')), '[]'),
    'locations', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY is_main DESC, name) FROM inventory.locations WHERE tenant_id = p_tenant AND active), '[]'),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]')
  );
END $$;

CREATE OR REPLACE FUNCTION inventory.serial_lookup(p_tenant uuid, p_query text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE q text := upper(btrim(coalesce(p_query, '')));
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  IF length(q) < 2 THEN RETURN '[]'::json; END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('id', s.id, 'serial', s.serial, 'status', s.status, 'item', i.name, 'sku', i.sku,
      'location', l.name, 'customer', c.name, 'customer_id', s.customer_id, 'invoice_id', s.invoice_id, 'invoice_number', inv.invoice_number,
      'sold_on', s.sold_on, 'warranty_end', s.warranty_end, 'under_warranty', s.warranty_end >= current_date, 'received_on', s.received_on,
      'history', (SELECT json_agg(json_build_object('event', e.event, 'detail', e.detail, 'at', e.created_at, 'by', inventory.rt_user_name(e.created_by)) ORDER BY e.created_at)
                  FROM inventory.serial_events e WHERE e.serial_id = s.id)) ORDER BY s.serial = q DESC, s.serial)
    FROM (SELECT * FROM inventory.serials WHERE tenant_id = p_tenant AND upper(serial) LIKE '%' || replace(replace(q, '%', ''), '_', '\_') || '%' LIMIT 25) s
    JOIN inventory.items i ON i.id = s.item_id
    LEFT JOIN inventory.locations l ON l.id = s.location_id
    LEFT JOIN accounting.customers c ON c.id = s.customer_id
    LEFT JOIN accounting.invoices inv ON inv.id = s.invoice_id), '[]'::json);
END $$;

-- Client asset register: every serial-numbered unit each customer owns
CREATE OR REPLACE FUNCTION inventory.client_assets(p_tenant uuid, p_customer uuid DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('customer_id', c.id, 'customer', c.name,
      'units', (SELECT json_agg(json_build_object('id', s.id, 'serial', s.serial, 'item', i.name, 'sold_on', s.sold_on,
                  'warranty_end', s.warranty_end, 'under_warranty', s.warranty_end >= current_date,
                  'invoice_id', s.invoice_id, 'invoice_number', inv.invoice_number) ORDER BY s.sold_on DESC, s.serial)
                FROM inventory.serials s JOIN inventory.items i ON i.id = s.item_id LEFT JOIN accounting.invoices inv ON inv.id = s.invoice_id
                WHERE s.customer_id = c.id AND s.status = 'sold'),
      'under_warranty', (SELECT count(*) FROM inventory.serials s WHERE s.customer_id = c.id AND s.status = 'sold' AND s.warranty_end >= current_date)
    ) ORDER BY c.name)
    FROM accounting.customers c
    WHERE c.tenant_id = p_tenant AND (p_customer IS NULL OR c.id = p_customer)
      AND EXISTS (SELECT 1 FROM inventory.serials s WHERE s.customer_id = c.id AND s.status = 'sold')), '[]'::json);
END $$;

-- ---------------------------------------------------------------- 2. landed cost
ALTER TABLE inventory.items ADD COLUMN IF NOT EXISTS weight_kg numeric CHECK (weight_kg IS NULL OR weight_kg >= 0);

CREATE TABLE IF NOT EXISTS inventory.landed_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number integer NOT NULL,
  receipt_id uuid NOT NULL REFERENCES procure.receipts(id),
  method text NOT NULL CHECK (method IN ('value','quantity','weight')),
  total numeric NOT NULL,
  to_stock numeric NOT NULL,
  to_cost_of_sales numeric NOT NULL,
  entry_id uuid,
  entry_date date NOT NULL,
  note text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS inventory.landed_cost_charges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  landed_cost_id uuid NOT NULL REFERENCES inventory.landed_costs(id) ON DELETE CASCADE,
  bill_id uuid NOT NULL REFERENCES accounting.bills(id),
  line_no integer NOT NULL,
  account_id uuid NOT NULL,
  description text,
  amount numeric NOT NULL,
  UNIQUE (tenant_id, bill_id, line_no)
);
CREATE TABLE IF NOT EXISTS inventory.landed_cost_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  landed_cost_id uuid NOT NULL REFERENCES inventory.landed_costs(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id),
  quantity numeric NOT NULL,
  basis numeric NOT NULL,
  share numeric NOT NULL,
  to_stock numeric NOT NULL,
  to_cost_of_sales numeric NOT NULL,
  cost_before numeric,
  cost_after numeric
);

-- What a receipt holds and which bill charges could be spread over it
CREATE OR REPLACE FUNCTION inventory.landed_cost_sources(p_tenant uuid, p_receipt uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r procure.receipts; po accounting.purchase_orders;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  SELECT * INTO r FROM procure.receipts WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = r.po_id;
  RETURN json_build_object(
    'receipt', json_build_object('id', r.id, 'number', r.number, 'received_on', r.received_on, 'po_number', po.po_number,
      'vendor_id', po.vendor_id, 'vendor', (SELECT name FROM accounting.vendors WHERE id = po.vendor_id)),
    'lines', coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
        'quantity', x.qty, 'value', x.value, 'weight_kg', i.weight_kg, 'on_hand', i.quantity, 'avg_cost', i.avg_cost) ORDER BY i.name)
      FROM (SELECT rl.item_id, sum(rl.quantity - coalesce(rl.rejected, 0)) qty,
              round(sum((rl.quantity - coalesce(rl.rejected, 0)) * coalesce(
                (SELECT (l->>'unit_price')::numeric FROM jsonb_array_elements(po.line_items) WITH ORDINALITY x(l, n) WHERE n = rl.po_line), 0)
                * coalesce(po.exchange_rate, 1)), 2) value
            FROM procure.receipt_lines rl WHERE rl.receipt_id = r.id AND rl.item_id IS NOT NULL
            GROUP BY 1 HAVING sum(rl.quantity - coalesce(rl.rejected, 0)) > 0) x
      JOIN inventory.items i ON i.id = x.item_id), '[]'),
    'charges', coalesce((SELECT json_agg(c ORDER BY c.same_vendor DESC, c.bill_date DESC) FROM (
        SELECT b.id bill_id, b.bill_number, b.bill_date, v.name vendor, n::int line_no, l->>'description' description,
          round((l->>'amount')::numeric * coalesce(b.exchange_rate, 1), 2) amount, a.name account, (b.vendor_id = po.vendor_id) same_vendor
        FROM accounting.bills b
        CROSS JOIN LATERAL jsonb_array_elements(b.line_items) WITH ORDINALITY x(l, n)
        LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
        LEFT JOIN accounting.accounts a ON a.tenant_id = b.tenant_id AND a.id::text = l->>'account_id'
        WHERE b.tenant_id = p_tenant AND b.status IN ('open','partial','paid')
          AND coalesce(l->>'item_id', '') = '' AND coalesce(l->>'account_id', '') <> ''
          AND coalesce((l->>'amount')::numeric, 0) > 0
          AND b.bill_date >= r.received_on - 120
          AND NOT EXISTS (SELECT 1 FROM inventory.landed_cost_charges lc WHERE lc.bill_id = b.id AND lc.line_no = n)
        LIMIT 200) c), '[]'),
    'history', coalesce((SELECT json_agg(json_build_object('id', lc.id, 'number', lc.number, 'method', lc.method, 'total', lc.total,
        'to_stock', lc.to_stock, 'to_cost_of_sales', lc.to_cost_of_sales, 'date', lc.entry_date) ORDER BY lc.number)
      FROM inventory.landed_costs lc WHERE lc.receipt_id = r.id), '[]')
  );
END $$;

-- Spread bill charges (freight, duty, insurance) over a receipt's items.
-- The share for units still on hand raises their stock value and average cost;
-- the share for units already sold goes to cost of sales. One balanced journal entry.
CREATE OR REPLACE FUNCTION inventory.allocate_landed_cost(p_tenant uuid, p_receipt uuid, p_method text, p_charges jsonb, p_weights jsonb DEFAULT '{}'::jsonb, p_date date DEFAULT current_date, p_note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r procure.receipts;
  po accounting.purchase_orders;
  total numeric := 0;
  basis_total numeric;
  lc_id uuid;
  next_no int;
  line record;
  given numeric := 0;
  share numeric;
  onhand numeric;
  stock_part numeric;
  sold_part numeric;
  sum_stock numeric := 0;
  sum_sold numeric := 0;
  stock inventory.items;
  n_lines int;
  i int := 0;
  entry jsonb := '[]'::jsonb;
  je_id uuid;
  ch record;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_method NOT IN ('value','quantity','weight') THEN RAISE EXCEPTION 'Spread by value, quantity or weight'; END IF;
  SELECT * INTO r FROM procure.receipts WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = r.po_id;
  IF jsonb_typeof(p_charges) IS DISTINCT FROM 'array' OR jsonb_array_length(p_charges) = 0 THEN
    RAISE EXCEPTION 'Pick at least one bill charge';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 17501));

  CREATE TEMP TABLE IF NOT EXISTS rt_charges (bill_id uuid, line_no int, account_id uuid, description text, amount numeric) ON COMMIT DROP;
  TRUNCATE pg_temp.rt_charges;
  INSERT INTO pg_temp.rt_charges
    SELECT b.id, n::int, (l->>'account_id')::uuid, l->>'description', round((l->>'amount')::numeric * coalesce(b.exchange_rate, 1), 2)
    FROM jsonb_array_elements(p_charges) c
    JOIN accounting.bills b ON b.id::text = c->>'bill_id' AND b.tenant_id = p_tenant AND b.status IN ('open','partial','paid')
    CROSS JOIN LATERAL jsonb_array_elements(b.line_items) WITH ORDINALITY x(l, n)
    WHERE n::text = c->>'line_no' AND coalesce(l->>'item_id', '') = '' AND coalesce(l->>'account_id', '') <> '';
  IF (SELECT count(*) FROM pg_temp.rt_charges) <> jsonb_array_length(p_charges) THEN
    RAISE EXCEPTION 'Some of those charges were not found on a posted bill';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_temp.rt_charges c JOIN inventory.landed_cost_charges lc ON lc.bill_id = c.bill_id AND lc.line_no = c.line_no) THEN
    RAISE EXCEPTION 'One of those charges has already been spread';
  END IF;
  SELECT sum(amount) INTO total FROM pg_temp.rt_charges;
  IF coalesce(total, 0) <= 0 THEN RAISE EXCEPTION 'The charges add up to nothing'; END IF;

  CREATE TEMP TABLE IF NOT EXISTS rt_lines (item_id uuid, qty numeric, value numeric, basis numeric) ON COMMIT DROP;
  TRUNCATE pg_temp.rt_lines;
  INSERT INTO pg_temp.rt_lines
    SELECT rl.item_id, sum(rl.quantity - coalesce(rl.rejected, 0)),
      round(sum((rl.quantity - coalesce(rl.rejected, 0)) * coalesce(
        (SELECT (l->>'unit_price')::numeric FROM jsonb_array_elements(po.line_items) WITH ORDINALITY x(l, n) WHERE n = rl.po_line), 0)
        * coalesce(po.exchange_rate, 1)), 2), 0
    FROM procure.receipt_lines rl WHERE rl.receipt_id = r.id AND rl.item_id IS NOT NULL
    GROUP BY 1 HAVING sum(rl.quantity - coalesce(rl.rejected, 0)) > 0;
  IF NOT EXISTS (SELECT 1 FROM pg_temp.rt_lines) THEN RAISE EXCEPTION 'This receipt has no stock items to spread over'; END IF;

  -- Weights typed in are saved on the item for next time
  IF p_method = 'weight' THEN
    UPDATE inventory.items it SET weight_kg = (p_weights->>it.id::text)::numeric
      FROM pg_temp.rt_lines l WHERE it.id = l.item_id AND (p_weights->>it.id::text) ~ '^\d+(\.\d+)?$';
  END IF;
  UPDATE pg_temp.rt_lines l SET basis = CASE p_method WHEN 'value' THEN l.value WHEN 'quantity' THEN l.qty
    ELSE l.qty * coalesce((SELECT weight_kg FROM inventory.items WHERE id = l.item_id), 0) END;
  SELECT sum(basis) INTO basis_total FROM pg_temp.rt_lines;
  IF coalesce(basis_total, 0) <= 0 THEN
    RAISE EXCEPTION '%', CASE p_method WHEN 'value' THEN 'The order has no prices to spread by. Try quantity.'
      WHEN 'weight' THEN 'Enter a weight for the items first' ELSE 'Nothing to spread over' END;
  END IF;

  SELECT coalesce(max(number), 0) + 1 INTO next_no FROM inventory.landed_costs WHERE tenant_id = p_tenant;
  INSERT INTO inventory.landed_costs (tenant_id, number, receipt_id, method, total, to_stock, to_cost_of_sales, entry_date, note)
    VALUES (p_tenant, next_no, r.id, p_method, total, 0, 0, coalesce(p_date, current_date), left(nullif(btrim(p_note), ''), 500))
    RETURNING id INTO lc_id;
  INSERT INTO inventory.landed_cost_charges (tenant_id, landed_cost_id, bill_id, line_no, account_id, description, amount)
    SELECT p_tenant, lc_id, bill_id, line_no, account_id, description, amount FROM pg_temp.rt_charges;

  SELECT count(*) INTO n_lines FROM pg_temp.rt_lines WHERE basis > 0;
  FOR line IN SELECT * FROM pg_temp.rt_lines WHERE basis > 0 ORDER BY item_id LOOP
    i := i + 1;
    share := CASE WHEN i = n_lines THEN total - given ELSE round(total * line.basis / basis_total, 2) END;
    given := given + share;
    SELECT * INTO stock FROM inventory.items WHERE id = line.item_id FOR UPDATE;
    onhand := least(greatest(stock.quantity, 0), line.qty);
    stock_part := CASE WHEN onhand = line.qty THEN share ELSE round(share * onhand / line.qty, 2) END;
    sold_part := share - stock_part;
    IF stock_part <> 0 THEN
      UPDATE inventory.items SET stock_value = stock_value + stock_part,
          avg_cost = CASE WHEN quantity > 0 THEN round((stock_value + stock_part) / quantity, 4) ELSE avg_cost END,
          updated_at = now()
        WHERE id = stock.id;
      INSERT INTO inventory.movements (tenant_id, item_id, change, cost, reason)
        VALUES (p_tenant, stock.id, 0, stock_part, 'Landed cost ' || next_no || ' (receipt ' || r.number || ')');
    END IF;
    INSERT INTO inventory.landed_cost_lines (tenant_id, landed_cost_id, item_id, quantity, basis, share, to_stock, to_cost_of_sales, cost_before, cost_after)
      VALUES (p_tenant, lc_id, stock.id, line.qty, line.basis, share, stock_part, sold_part, stock.avg_cost,
        (SELECT avg_cost FROM inventory.items WHERE id = stock.id));
    sum_stock := sum_stock + stock_part;
    sum_sold := sum_sold + sold_part;
  END LOOP;

  IF sum_stock > 0 THEN
    entry := entry || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1400'), 'debit', sum_stock);
  END IF;
  IF sum_sold > 0 THEN
    entry := entry || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '5000'), 'debit', sum_sold);
  END IF;
  FOR ch IN SELECT account_id, sum(amount) amount FROM pg_temp.rt_charges GROUP BY 1 LOOP
    entry := entry || jsonb_build_object('account_id', ch.account_id, 'credit', ch.amount);
  END LOOP;
  je_id := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'Landed cost ' || next_no || ' spread over receipt ' || r.number,
    'stock_adjustment', lc_id, NULL, entry);
  UPDATE inventory.landed_costs SET to_stock = sum_stock, to_cost_of_sales = sum_sold, entry_id = je_id WHERE id = lc_id;

  RETURN json_build_object('id', lc_id, 'number', next_no, 'total', total, 'to_stock', sum_stock, 'to_cost_of_sales', sum_sold,
    'lines', (SELECT json_agg(json_build_object('item', it.name, 'share', l.share, 'cost_before', l.cost_before, 'cost_after', l.cost_after))
              FROM inventory.landed_cost_lines l JOIN inventory.items it ON it.id = l.item_id WHERE l.landed_cost_id = lc_id));
END $$;

CREATE OR REPLACE FUNCTION inventory.landed_cost_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'receipts', coalesce((SELECT json_agg(json_build_object('id', r.id, 'number', r.number, 'received_on', r.received_on,
        'po_number', po.po_number, 'vendor', v.name,
        'spread', (SELECT coalesce(sum(total), 0) FROM inventory.landed_costs lc WHERE lc.receipt_id = r.id)) ORDER BY r.received_on DESC, r.number DESC)
      FROM (SELECT * FROM procure.receipts WHERE tenant_id = p_tenant ORDER BY received_on DESC, number DESC LIMIT 100) r
      LEFT JOIN accounting.purchase_orders po ON po.id = r.po_id LEFT JOIN accounting.vendors v ON v.id = po.vendor_id), '[]'),
    'recent', coalesce((SELECT json_agg(json_build_object('id', lc.id, 'number', lc.number, 'receipt_id', lc.receipt_id, 'receipt_number', r.number,
        'method', lc.method, 'total', lc.total, 'to_stock', lc.to_stock, 'to_cost_of_sales', lc.to_cost_of_sales, 'date', lc.entry_date) ORDER BY lc.number DESC)
      FROM (SELECT * FROM inventory.landed_costs WHERE tenant_id = p_tenant ORDER BY number DESC LIMIT 20) lc JOIN procure.receipts r ON r.id = lc.receipt_id), '[]'),
    'can_post', inventory.rt_is_manager(p_tenant)
  );
END $$;

-- ---------------------------------------------------------------- 5. schemes (used by van sales)
CREATE TABLE IF NOT EXISTS inventory.schemes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  buy_item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  buy_qty integer NOT NULL CHECK (buy_qty > 0),
  free_item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  free_qty integer NOT NULL CHECK (free_qty > 0),
  valid_from date,
  valid_to date,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION inventory.save_scheme(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE out_id uuid; v_buy uuid; v_free uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v_buy := nullif(p_data->>'buy_item_id', '')::uuid;
  v_free := coalesce(nullif(p_data->>'free_item_id', '')::uuid, v_buy);
  IF (SELECT count(*) FROM inventory.items WHERE tenant_id = p_tenant AND id IN (v_buy, v_free)) <> cardinality(ARRAY(SELECT DISTINCT x FROM unnest(ARRAY[v_buy, v_free]) x WHERE x IS NOT NULL)) OR v_buy IS NULL THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF coalesce(p_data->>'buy_qty', '') !~ '^\d{1,6}$' OR (p_data->>'buy_qty')::int <= 0
     OR coalesce(p_data->>'free_qty', '') !~ '^\d{1,6}$' OR (p_data->>'free_qty')::int <= 0 THEN
    RAISE EXCEPTION 'Enter whole quantities above zero';
  END IF;
  IF nullif(p_data->>'valid_to', '')::date < nullif(p_data->>'valid_from', '')::date THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO inventory.schemes (tenant_id, name, buy_item_id, buy_qty, free_item_id, free_qty, valid_from, valid_to, active)
      VALUES (p_tenant, btrim(p_data->>'name'), v_buy, (p_data->>'buy_qty')::int, v_free, (p_data->>'free_qty')::int,
        nullif(p_data->>'valid_from', '')::date, nullif(p_data->>'valid_to', '')::date, coalesce((p_data->>'active')::boolean, true))
      RETURNING id INTO out_id;
  ELSE
    UPDATE inventory.schemes SET name = btrim(p_data->>'name'), buy_item_id = v_buy, buy_qty = (p_data->>'buy_qty')::int,
        free_item_id = v_free, free_qty = (p_data->>'free_qty')::int, valid_from = nullif(p_data->>'valid_from', '')::date,
        valid_to = nullif(p_data->>'valid_to', '')::date, active = coalesce((p_data->>'active')::boolean, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  END IF;
  RETURN out_id;
END $$;

-- Free lines a list of sale lines earns: [{item_id, quantity}] -> [{item_id, quantity, scheme}]
CREATE OR REPLACE FUNCTION inventory.scheme_free_lines(p_tenant uuid, p_lines jsonb, p_on date DEFAULT current_date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', s.free_item_id, 'item', i.name, 'quantity', (floor(b.qty / s.buy_qty) * s.free_qty)::int,
      'scheme_id', s.id, 'scheme', s.name) ORDER BY s.name), '[]'::jsonb)
  FROM (SELECT (l->>'item_id')::uuid item_id, sum((l->>'quantity')::numeric) qty FROM jsonb_array_elements(coalesce(p_lines, '[]')) l
        WHERE coalesce(l->>'item_id', '') <> '' AND coalesce((l->>'free')::boolean, false) = false GROUP BY 1) b
  JOIN inventory.schemes s ON s.buy_item_id = b.item_id AND s.tenant_id = p_tenant AND s.active
    AND (s.valid_from IS NULL OR s.valid_from <= p_on) AND (s.valid_to IS NULL OR s.valid_to >= p_on)
  JOIN inventory.items i ON i.id = s.free_item_id
  WHERE floor(b.qty / s.buy_qty) >= 1;
$$;

CREATE OR REPLACE FUNCTION inventory.preview_schemes(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN inventory.scheme_free_lines(p_tenant, p_lines, current_date);
END $$;

-- ---------------------------------------------------------------- 3. vans
CREATE TABLE IF NOT EXISTS inventory.vans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  location_id uuid NOT NULL UNIQUE REFERENCES inventory.locations(id),
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  plate text,
  rep_user_id uuid,
  home_location_id uuid REFERENCES inventory.locations(id),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS inventory.van_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  van_id uuid NOT NULL REFERENCES inventory.vans(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('load','unload')),
  transfer_id uuid,
  units integer NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS inventory.van_sales (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number integer NOT NULL,
  van_id uuid NOT NULL REFERENCES inventory.vans(id),
  invoice_id uuid NOT NULL REFERENCES accounting.invoices(id),
  rep_user_id uuid,
  free_units integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE OR REPLACE FUNCTION inventory.save_van(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE loc uuid; out_id uuid; nm text := btrim(coalesce(p_data->>'name', '')); rep uuid := nullif(p_data->>'rep_user_id', '')::uuid;
  home uuid := nullif(p_data->>'home_location_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF nm = '' OR length(nm) > 80 THEN RAISE EXCEPTION 'Give the van a name'; END IF;
  IF rep IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = rep) THEN
    RAISE EXCEPTION 'That person is not on the team';
  END IF;
  IF home IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = home AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO inventory.locations (tenant_id, name, is_main, active) VALUES (p_tenant, 'Van: ' || nm, false, true) RETURNING id INTO loc;
    INSERT INTO inventory.vans (tenant_id, location_id, name, plate, rep_user_id, home_location_id)
      VALUES (p_tenant, loc, nm, nullif(btrim(p_data->>'plate'), ''), rep, home) RETURNING id INTO out_id;
  ELSE
    UPDATE inventory.vans SET name = nm, plate = nullif(btrim(p_data->>'plate'), ''), rep_user_id = rep, home_location_id = home,
        active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id, location_id INTO out_id, loc;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Van not found'; END IF;
    UPDATE inventory.locations SET name = 'Van: ' || nm WHERE id = loc;
  END IF;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION inventory.rt_van(p_tenant uuid, p_van uuid)
RETURNS inventory.vans LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v inventory.vans;
BEGIN
  SELECT * INTO v FROM inventory.vans WHERE id = p_van AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Van not found'; END IF;
  -- A rep works their own van; owners and admins can work any
  IF v.rep_user_id IS NOT NULL AND v.rep_user_id <> auth.uid() AND NOT inventory.rt_is_manager(p_tenant) THEN
    RAISE EXCEPTION 'This van belongs to another rep';
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION inventory.load_van(p_tenant uuid, p_van uuid, p_from uuid, p_lines jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v inventory.vans; t json;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := inventory.rt_van(p_tenant, p_van);
  IF NOT v.active THEN RAISE EXCEPTION 'This van is retired'; END IF;
  t := inventory.transfer_stock(p_tenant, coalesce(p_from, v.home_location_id, inventory.main_location(p_tenant)), v.location_id, p_lines, 'Load ' || v.name);
  INSERT INTO inventory.van_moves (tenant_id, van_id, kind, transfer_id, units)
    VALUES (p_tenant, v.id, 'load', (t->>'id')::uuid, (SELECT sum((l->>'quantity')::int) FROM jsonb_array_elements(p_lines) l));
  RETURN t;
END $$;

-- Unload: given lines, or everything left on the van when p_lines is null
CREATE OR REPLACE FUNCTION inventory.unload_van(p_tenant uuid, p_van uuid, p_to uuid, p_lines jsonb DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v inventory.vans; t json; lines jsonb := p_lines;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := inventory.rt_van(p_tenant, p_van);
  IF lines IS NULL THEN
    SELECT jsonb_agg(jsonb_build_object('item_id', item_id, 'quantity', quantity)) INTO lines
      FROM inventory.stock_levels WHERE location_id = v.location_id AND quantity > 0;
    IF lines IS NULL THEN RAISE EXCEPTION 'The van is already empty'; END IF;
  END IF;
  t := inventory.transfer_stock(p_tenant, v.location_id, coalesce(p_to, v.home_location_id, inventory.main_location(p_tenant)), lines, 'Unload ' || v.name);
  INSERT INTO inventory.van_moves (tenant_id, van_id, kind, transfer_id, units)
    VALUES (p_tenant, v.id, 'unload', (t->>'id')::uuid, (SELECT sum((l->>'quantity')::int) FROM jsonb_array_elements(lines) l));
  RETURN t;
END $$;

-- Sell from the van: one order, one invoice, stock straight off the van, schemes added as free lines
CREATE OR REPLACE FUNCTION inventory.van_sale(p_tenant uuid, p_van uuid, p_customer uuid, p_lines jsonb, p_send boolean DEFAULT true)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v inventory.vans;
  paid_lines jsonb;
  v_free jsonb;
  all_lines jsonb;
  inv_id uuid;
  inv_no text;
  next_no int;
  free_units int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := inventory.rt_van(p_tenant, p_van);
  IF NOT v.active THEN RAISE EXCEPTION 'This van is retired'; END IF;
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) l
             WHERE NOT procure.is_uuid(l->>'item_id') OR coalesce(l->>'quantity', '') !~ '^\d{1,7}$' OR (l->>'quantity')::int <= 0
               OR (l ? 'unit_price' AND coalesce(l->>'unit_price', '') !~ '^\d+(\.\d+)?$')) THEN
    RAISE EXCEPTION 'Each line needs an item, a whole quantity and a price';
  END IF;
  IF (SELECT count(*) FROM inventory.items WHERE tenant_id = p_tenant AND id IN (SELECT (l->>'item_id')::uuid FROM jsonb_array_elements(p_lines) l))
     <> (SELECT count(DISTINCT l->>'item_id') FROM jsonb_array_elements(p_lines) l) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;

  SELECT jsonb_agg(jsonb_build_object('item_id', i.id, 'description', i.name, 'quantity', (l->>'quantity')::int,
      'unit_price', coalesce((l->>'unit_price')::numeric, i.price, 0), 'location_id', v.location_id,
      'tax_rate_id', CASE WHEN coalesce(cp.no_tax, false) THEN NULL ELSE cp.tax_rate_id END) ORDER BY n)
    INTO paid_lines
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n)
    JOIN inventory.items i ON i.id = (l->>'item_id')::uuid
    LEFT JOIN commerce.products cp ON cp.item_id = i.id;

  v_free := inventory.scheme_free_lines(p_tenant, p_lines, current_date);
  SELECT coalesce(sum((f->>'quantity')::int), 0) INTO free_units FROM jsonb_array_elements(v_free) f;
  SELECT paid_lines || coalesce(jsonb_agg(jsonb_build_object('item_id', f->>'item_id', 'description', 'Free: ' || (f->>'item') || ' (' || (f->>'scheme') || ')',
      'quantity', (f->>'quantity')::int, 'unit_price', 0, 'location_id', v.location_id)), '[]'::jsonb)
    INTO all_lines FROM jsonb_array_elements(v_free) f;

  -- Stock comes off the van when the invoice is sent; this checks there is enough first, with a clear message
  PERFORM 1 FROM (
    SELECT (l->>'item_id')::uuid item_id, sum((l->>'quantity')::int) q FROM jsonb_array_elements(all_lines) l GROUP BY 1
  ) w LEFT JOIN inventory.stock_levels s ON s.item_id = w.item_id AND s.location_id = v.location_id
  WHERE coalesce(s.quantity, 0) < w.q
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'Not enough on the van: %', (SELECT string_agg(i.name || ' (' || coalesce(s.quantity, 0) || ' on board, ' || w.q || ' needed)', ', ')
      FROM (SELECT (l->>'item_id')::uuid item_id, sum((l->>'quantity')::int) q FROM jsonb_array_elements(all_lines) l GROUP BY 1) w
      JOIN inventory.items i ON i.id = w.item_id
      LEFT JOIN inventory.stock_levels s ON s.item_id = w.item_id AND s.location_id = v.location_id WHERE coalesce(s.quantity, 0) < w.q);
  END IF;

  inv_id := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date + 14, NULL, NULL, NULL, all_lines,
    'Van sale from ' || v.name, coalesce(p_send, true));
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 17503));
  SELECT coalesce(max(number), 0) + 1 INTO next_no FROM inventory.van_sales WHERE tenant_id = p_tenant;
  INSERT INTO inventory.van_sales (tenant_id, number, van_id, invoice_id, rep_user_id, free_units)
    VALUES (p_tenant, next_no, v.id, inv_id, coalesce(v.rep_user_id, auth.uid()), free_units);
  SELECT invoice_number INTO inv_no FROM accounting.invoices WHERE id = inv_id;
  RETURN json_build_object('number', next_no, 'invoice_id', inv_id, 'invoice_number', inv_no, 'free', v_free);
END $$;

CREATE OR REPLACE FUNCTION inventory.vans_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  RETURN json_build_object(
    'vans', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'plate', v.plate, 'active', v.active,
        'location_id', v.location_id, 'home_location_id', v.home_location_id, 'rep_user_id', v.rep_user_id,
        'rep', CASE WHEN v.rep_user_id IS NOT NULL THEN inventory.rt_user_name(v.rep_user_id) END,
        'mine', v.rep_user_id IS NULL OR v.rep_user_id = auth.uid() OR inventory.rt_is_manager(p_tenant),
        'stock', coalesce((SELECT json_agg(json_build_object('item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'quantity', s.quantity,
                   'price', i.price, 'value', round(s.quantity * i.avg_cost, 2)) ORDER BY i.name)
                 FROM inventory.stock_levels s JOIN inventory.items i ON i.id = s.item_id WHERE s.location_id = v.location_id AND s.quantity > 0), '[]'),
        'units', (SELECT coalesce(sum(s.quantity), 0) FROM inventory.stock_levels s WHERE s.location_id = v.location_id),
        'value', (SELECT coalesce(round(sum(s.quantity * i.avg_cost), 2), 0) FROM inventory.stock_levels s JOIN inventory.items i ON i.id = s.item_id WHERE s.location_id = v.location_id),
        'sales_today', (SELECT coalesce(sum(inv.amount), 0) FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
                        WHERE vs.van_id = v.id AND vs.created_at::date = current_date AND inv.status <> 'void'),
        'recent', coalesce((SELECT json_agg(x ORDER BY x.at DESC) FROM (
            SELECT 'sale' kind, vs.created_at at, inv.invoice_number ref, inv.customer_name who, inv.amount amount, vs.invoice_id invoice_id
              FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id WHERE vs.van_id = v.id
            UNION ALL
            SELECT vm.kind, vm.created_at, 'Transfer ' || t.number, NULL, vm.units, NULL
              FROM inventory.van_moves vm LEFT JOIN inventory.transfers t ON t.id = vm.transfer_id WHERE vm.van_id = v.id
            ORDER BY 2 DESC LIMIT 12) x), '[]')
      ) ORDER BY v.active DESC, v.name) FROM inventory.vans v WHERE v.tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'sku', sku, 'unit', unit, 'price', price, 'quantity', quantity) ORDER BY name)
      FROM inventory.items WHERE tenant_id = p_tenant), '[]'),
    'levels', coalesce((SELECT json_agg(json_build_object('item_id', item_id, 'location_id', location_id, 'quantity', quantity))
      FROM inventory.stock_levels WHERE tenant_id = p_tenant AND quantity > 0), '[]'),
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active AND NOT EXISTS (SELECT 1 FROM inventory.vans v WHERE v.location_id = l.id)), '[]'),
    'customers', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'),
    'team', coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'name', inventory.rt_user_name(m.user_id)) ORDER BY inventory.rt_user_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role <> 'viewer'), '[]'),
    'schemes', coalesce((SELECT json_agg(json_build_object('id', s.id, 'name', s.name, 'buy_item_id', s.buy_item_id, 'buy_item', bi.name, 'buy_qty', s.buy_qty,
        'free_item_id', s.free_item_id, 'free_item', fi.name, 'free_qty', s.free_qty, 'valid_from', s.valid_from, 'valid_to', s.valid_to, 'active', s.active,
        'live', s.active AND (s.valid_from IS NULL OR s.valid_from <= current_date) AND (s.valid_to IS NULL OR s.valid_to >= current_date)) ORDER BY s.active DESC, s.name)
      FROM inventory.schemes s JOIN inventory.items bi ON bi.id = s.buy_item_id JOIN inventory.items fi ON fi.id = s.free_item_id WHERE s.tenant_id = p_tenant), '[]'),
    'is_manager', inventory.rt_is_manager(p_tenant)
  );
END $$;

-- ---------------------------------------------------------------- 4. commissions
CREATE TABLE IF NOT EXISTS hr.commission_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid,
  applies_to text NOT NULL CHECK (applies_to IN ('all','products','services','item','service')),
  item_id uuid REFERENCES inventory.items(id) ON DELETE CASCADE,
  service_id uuid REFERENCES scheduler.services(id) ON DELETE CASCADE,
  rate_pct numeric NOT NULL CHECK (rate_pct >= 0 AND rate_pct <= 100),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS hr.commission_statements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  period_from date NOT NULL,
  period_to date NOT NULL,
  sales numeric NOT NULL,
  amount numeric NOT NULL,
  lines jsonb NOT NULL DEFAULT '[]',
  status text NOT NULL DEFAULT 'payable' CHECK (status IN ('payable','paid')),
  approved_by uuid DEFAULT auth.uid(),
  approved_at timestamptz NOT NULL DEFAULT now(),
  paid_on date,
  paid_by uuid,
  UNIQUE (tenant_id, user_id, period_from, period_to)
);

CREATE OR REPLACE FUNCTION hr.save_commission_rule(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE out_id uuid; who uuid := nullif(p_data->>'user_id', '')::uuid; kind text := p_data->>'applies_to';
  itm uuid := nullif(p_data->>'item_id', '')::uuid; svc uuid := nullif(p_data->>'service_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF kind NOT IN ('all','products','services','item','service') THEN RAISE EXCEPTION 'Choose what the rule covers'; END IF;
  IF coalesce(p_data->>'rate_pct', '') !~ '^\d+(\.\d+)?$' OR (p_data->>'rate_pct')::numeric > 100 THEN RAISE EXCEPTION 'Enter a rate from 0 to 100%%'; END IF;
  IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'That person is not on the team'; END IF;
  IF kind = 'item' AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = itm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a product'; END IF;
  IF kind = 'service' AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = svc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a service'; END IF;
  IF kind <> 'item' THEN itm := NULL; END IF;
  IF kind <> 'service' THEN svc := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.commission_rules (tenant_id, user_id, applies_to, item_id, service_id, rate_pct, active)
      VALUES (p_tenant, who, kind, itm, svc, (p_data->>'rate_pct')::numeric, coalesce((p_data->>'active')::boolean, true)) RETURNING id INTO out_id;
  ELSE
    UPDATE hr.commission_rules SET user_id = who, applies_to = kind, item_id = itm, service_id = svc, rate_pct = (p_data->>'rate_pct')::numeric,
        active = coalesce((p_data->>'active')::boolean, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN out_id;
END $$;

-- Every commissionable sale line in a period, with the rule that pays it.
-- Sources: shop and POS orders (the person who rang it up), van sales (the van's rep), bookings (the staff member).
-- The most specific rule wins: this person + this product/service, then this person + kind, then this person + all,
-- then the same for everyone.
CREATE OR REPLACE FUNCTION hr.commission_lines(p_tenant uuid, p_from date, p_to date)
RETURNS TABLE (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH sales AS (
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0)
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.id = b.staff_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
  )
  SELECT s.uid, s.src, s.ref, s.d, s.label, s.kind, s.value, r.rate_pct, round(s.value * coalesce(r.rate_pct, 0) / 100, 2)
  FROM sales s
  LEFT JOIN LATERAL (
    SELECT cr.rate_pct FROM hr.commission_rules cr
    WHERE cr.tenant_id = p_tenant AND cr.active AND (cr.user_id IS NULL OR cr.user_id = s.uid)
      AND (cr.applies_to = 'all' OR cr.applies_to = s.kind
           OR (cr.applies_to = 'item' AND cr.item_id = s.item_id) OR (cr.applies_to = 'service' AND cr.service_id = s.service_id))
    ORDER BY (cr.user_id IS NOT NULL) DESC, CASE WHEN cr.applies_to IN ('item','service') THEN 0 WHEN cr.applies_to = 'all' THEN 2 ELSE 1 END, cr.created_at
    LIMIT 1
  ) r ON true
  WHERE s.value <> 0;
$$;

CREATE OR REPLACE FUNCTION hr.commission_report(p_tenant uuid, p_from date, p_to date)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE boss boolean;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  IF p_to - p_from > 370 THEN RAISE EXCEPTION 'Pick a period of a year or less'; END IF;
  boss := inventory.rt_is_manager(p_tenant);
  RETURN json_build_object(
    'is_manager', boss,
    'staff', coalesce((SELECT json_agg(json_build_object('user_id', x.user_id, 'name', inventory.rt_user_name(x.user_id),
        'sales', x.sales, 'commission', x.commission, 'lines', x.lines,
        'statement', (SELECT json_build_object('id', cs.id, 'status', cs.status, 'amount', cs.amount, 'paid_on', cs.paid_on)
                      FROM hr.commission_statements cs WHERE cs.tenant_id = p_tenant AND cs.user_id = x.user_id AND cs.period_from = p_from AND cs.period_to = p_to))
        ORDER BY x.commission DESC)
      FROM (SELECT l.user_id, sum(l.sale) sales, sum(l.commission) commission,
              json_agg(json_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission) ORDER BY l.happened_on, l.ref) lines
            FROM hr.commission_lines(p_tenant, p_from, p_to) l
            WHERE boss OR l.user_id = auth.uid()
            GROUP BY 1) x), '[]'),
    'rules', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', r.id, 'user_id', r.user_id,
        'who', CASE WHEN r.user_id IS NULL THEN 'Everyone' ELSE inventory.rt_user_name(r.user_id) END,
        'applies_to', r.applies_to, 'item_id', r.item_id, 'service_id', r.service_id,
        'target', coalesce(i.name, sv.name), 'rate_pct', r.rate_pct, 'active', r.active) ORDER BY r.active DESC, r.user_id NULLS LAST, r.created_at)
      FROM hr.commission_rules r LEFT JOIN inventory.items i ON i.id = r.item_id LEFT JOIN scheduler.services sv ON sv.id = r.service_id
      WHERE r.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'team', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'name', inventory.rt_user_name(m.user_id)))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'items', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.items WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'services', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM scheduler.services WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'statements', coalesce((SELECT json_agg(json_build_object('id', cs.id, 'user_id', cs.user_id, 'name', inventory.rt_user_name(cs.user_id),
        'period_from', cs.period_from, 'period_to', cs.period_to, 'amount', cs.amount, 'status', cs.status, 'paid_on', cs.paid_on) ORDER BY cs.period_to DESC, cs.amount DESC)
      FROM (SELECT * FROM hr.commission_statements WHERE tenant_id = p_tenant AND (boss OR user_id = auth.uid()) ORDER BY period_to DESC LIMIT 100) cs), '[]')
  );
END $$;

-- Lock in what each person is owed for the period (a payable statement). Owners and admins only.
CREATE OR REPLACE FUNCTION hr.approve_commissions(p_tenant uuid, p_from date, p_to date, p_users uuid[])
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE made int := 0; rec record;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  FOR rec IN
    SELECT l.user_id, sum(l.sale) sales, sum(l.commission) amount,
      jsonb_agg(jsonb_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission)) lines
    FROM hr.commission_lines(p_tenant, p_from, p_to) l
    WHERE p_users IS NULL OR l.user_id = ANY(p_users)
    GROUP BY 1 HAVING sum(l.commission) > 0
  LOOP
    IF EXISTS (SELECT 1 FROM hr.commission_statements WHERE tenant_id = p_tenant AND user_id = rec.user_id AND period_from = p_from AND period_to = p_to AND status = 'paid') THEN
      CONTINUE;
    END IF;
    INSERT INTO hr.commission_statements (tenant_id, user_id, period_from, period_to, sales, amount, lines)
      VALUES (p_tenant, rec.user_id, p_from, p_to, rec.sales, rec.amount, rec.lines)
      ON CONFLICT (tenant_id, user_id, period_from, period_to) DO UPDATE
        SET sales = EXCLUDED.sales, amount = EXCLUDED.amount, lines = EXCLUDED.lines, approved_by = auth.uid(), approved_at = now();
    made := made + 1;
  END LOOP;
  RETURN json_build_object('statements', made);
END $$;

CREATE OR REPLACE FUNCTION hr.mark_commission_paid(p_tenant uuid, p_statement uuid, p_paid_on date)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE hr.commission_statements SET status = 'paid', paid_on = coalesce(p_paid_on, current_date), paid_by = auth.uid()
    WHERE id = p_statement AND tenant_id = p_tenant AND status = 'payable';
  IF NOT FOUND THEN RAISE EXCEPTION 'That statement is not waiting to be paid'; END IF;
  RETURN json_build_object('ok', true);
END $$;

-- ---------------------------------------------------------------- security
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['inventory.serial_items','inventory.serials','inventory.serial_events','inventory.landed_costs',
    'inventory.landed_cost_charges','inventory.landed_cost_lines','inventory.schemes','inventory.vans','inventory.van_moves',
    'inventory.van_sales','hr.commission_rules','hr.commission_statements'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON %s TO authenticated', t);
  END LOOP;
END $$;

DROP POLICY IF EXISTS tenant_read ON inventory.serial_items;
CREATE POLICY tenant_read ON inventory.serial_items FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.serials;
CREATE POLICY tenant_read ON inventory.serials FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.serial_events;
CREATE POLICY tenant_read ON inventory.serial_events FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.landed_costs;
CREATE POLICY tenant_read ON inventory.landed_costs FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.landed_cost_charges;
CREATE POLICY tenant_read ON inventory.landed_cost_charges FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.landed_cost_lines;
CREATE POLICY tenant_read ON inventory.landed_cost_lines FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.schemes;
CREATE POLICY tenant_read ON inventory.schemes FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.vans;
CREATE POLICY tenant_read ON inventory.vans FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.van_moves;
CREATE POLICY tenant_read ON inventory.van_moves FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_read ON inventory.van_sales;
CREATE POLICY tenant_read ON inventory.van_sales FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
-- Commission rules and pay: owners/admins see all, everyone else only their own
DROP POLICY IF EXISTS own_or_manager ON hr.commission_rules;
CREATE POLICY own_or_manager ON hr.commission_rules FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid()) AND role IN ('owner','admin')) OR user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS own_or_manager ON hr.commission_statements;
CREATE POLICY own_or_manager ON hr.commission_statements FOR SELECT USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid()) AND role IN ('owner','admin')) OR user_id = (SELECT auth.uid()));

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'inventory.rt_read(uuid)','inventory.rt_is_manager(uuid)','inventory.rt_user_name(uuid)','inventory.rt_mark_sold(uuid,uuid,uuid[])',
    'inventory.rt_van(uuid,uuid)','inventory.scheme_free_lines(uuid,jsonb,date)','hr.commission_lines(uuid,date,date)',
    'inventory.set_serial_tracking(uuid,uuid,boolean,integer)','inventory.receive_serials(uuid,uuid,uuid,text,uuid)',
    'inventory.sell_serials(uuid,uuid,uuid[],jsonb,boolean)','inventory.attach_serials(uuid,uuid,uuid[])','inventory.return_serial(uuid,uuid,uuid,text)',
    'inventory.serials_overview(uuid)','inventory.serial_lookup(uuid,text)','inventory.client_assets(uuid,uuid)',
    'inventory.landed_cost_sources(uuid,uuid)','inventory.allocate_landed_cost(uuid,uuid,text,jsonb,jsonb,date,text)','inventory.landed_cost_overview(uuid)',
    'inventory.save_scheme(uuid,uuid,jsonb)','inventory.preview_schemes(uuid,jsonb)',
    'inventory.save_van(uuid,uuid,jsonb)','inventory.load_van(uuid,uuid,uuid,jsonb)','inventory.unload_van(uuid,uuid,uuid,jsonb)',
    'inventory.van_sale(uuid,uuid,uuid,jsonb,boolean)','inventory.vans_overview(uuid)',
    'hr.save_commission_rule(uuid,uuid,jsonb)','hr.commission_report(uuid,date,date)','hr.approve_commissions(uuid,date,date,uuid[])',
    'hr.mark_commission_paid(uuid,uuid,date)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
  END LOOP;
  -- Internal helpers stay closed; only the page-facing functions are callable
  FOREACH f IN ARRAY ARRAY[
    'inventory.set_serial_tracking(uuid,uuid,boolean,integer)','inventory.receive_serials(uuid,uuid,uuid,text,uuid)',
    'inventory.sell_serials(uuid,uuid,uuid[],jsonb,boolean)','inventory.attach_serials(uuid,uuid,uuid[])','inventory.return_serial(uuid,uuid,uuid,text)',
    'inventory.serials_overview(uuid)','inventory.serial_lookup(uuid,text)','inventory.client_assets(uuid,uuid)',
    'inventory.landed_cost_sources(uuid,uuid)','inventory.allocate_landed_cost(uuid,uuid,text,jsonb,jsonb,date,text)','inventory.landed_cost_overview(uuid)',
    'inventory.save_scheme(uuid,uuid,jsonb)','inventory.preview_schemes(uuid,jsonb)',
    'inventory.save_van(uuid,uuid,jsonb)','inventory.load_van(uuid,uuid,uuid,jsonb)','inventory.unload_van(uuid,uuid,uuid,jsonb)',
    'inventory.van_sale(uuid,uuid,uuid,jsonb,boolean)','inventory.vans_overview(uuid)',
    'hr.save_commission_rule(uuid,uuid,jsonb)','hr.commission_report(uuid,date,date)','hr.approve_commissions(uuid,date,date,uuid[])',
    'hr.mark_commission_paid(uuid,uuid,date)'] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
