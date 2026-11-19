-- 183: Manufacturing industry features (round 2)
--  * Certificates of analysis: test specs per item, results per lot, pass/fail, printable CoA
--  * One-click recall trace: lot genealogy (production inputs -> output lot) and lot sales,
--    traced backward to supplier lots and forward to customers and invoices
--  * Job-work subcontracting: materials issued to a subcontractor, returned, wasted; job-work bill
--  * Price calculator by size and quantity: formula per product, makes a CRM quote
--  * Product configurator: options and rules per product, price add-ons, quote line + BOM variant
-- Additive only. Builds on mfg.boms, inventory.lots (137) and crm.quotes.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mfg.coa_specs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  method TEXT,
  unit TEXT,
  kind TEXT NOT NULL DEFAULT 'range' CHECK (kind IN ('range', 'text')),
  min_value NUMERIC,
  max_value NUMERIC,
  expected TEXT,
  position INTEGER NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS coa_specs_item ON mfg.coa_specs (tenant_id, item_id, position);

CREATE TABLE IF NOT EXISTS mfg.coa_results (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lot_id UUID NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  spec_id UUID NOT NULL REFERENCES mfg.coa_specs(id) ON DELETE CASCADE,
  value NUMERIC,
  text_value TEXT,
  passed BOOLEAN NOT NULL,
  note TEXT,
  tested_by UUID,
  tested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (lot_id, spec_id)
);
CREATE INDEX IF NOT EXISTS coa_results_lot ON mfg.coa_results (tenant_id, lot_id);

CREATE TABLE IF NOT EXISTS mfg.lot_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  output_lot UUID NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  input_lot UUID NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  order_id UUID REFERENCES mfg.orders(id) ON DELETE SET NULL,
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (output_lot <> input_lot)
);
CREATE INDEX IF NOT EXISTS lot_links_out ON mfg.lot_links (output_lot);
CREATE INDEX IF NOT EXISTS lot_links_in ON mfg.lot_links (input_lot);

CREATE TABLE IF NOT EXISTS mfg.lot_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES mfg.orders(id) ON DELETE CASCADE,
  lot_id UUID NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lot_batches_order ON mfg.lot_batches (order_id);
CREATE INDEX IF NOT EXISTS lot_batches_lot ON mfg.lot_batches (lot_id);

CREATE TABLE IF NOT EXISTS mfg.lot_sales (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lot_id UUID NOT NULL REFERENCES inventory.lots(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lot_sales_lot ON mfg.lot_sales (lot_id);
CREATE INDEX IF NOT EXISTS lot_sales_invoice ON mfg.lot_sales (invoice_id);

CREATE TABLE IF NOT EXISTS mfg.jobwork_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id),
  process TEXT NOT NULL,
  output_item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  expected_qty INTEGER NOT NULL DEFAULT 0 CHECK (expected_qty >= 0),
  received_qty INTEGER NOT NULL DEFAULT 0 CHECK (received_qty >= 0),
  rate NUMERIC NOT NULL DEFAULT 0 CHECK (rate >= 0),
  allowed_wastage_pct NUMERIC NOT NULL DEFAULT 0 CHECK (allowed_wastage_pct BETWEEN 0 AND 100),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'returned', 'billed', 'cancelled')),
  issued_on DATE NOT NULL DEFAULT current_date,
  due_date DATE,
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  note TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS mfg.jobwork_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES mfg.jobwork_orders(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id),
  kind TEXT NOT NULL CHECK (kind IN ('issue', 'return', 'wastage')),
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  note TEXT,
  written_off BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jobwork_moves_order ON mfg.jobwork_moves (order_id);

CREATE TABLE IF NOT EXISTS mfg.price_formulas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  size_unit TEXT NOT NULL DEFAULT 'mm' CHECK (size_unit IN ('mm', 'cm', 'in')),
  setup_fee NUMERIC NOT NULL DEFAULT 0 CHECK (setup_fee >= 0),
  materials JSONB NOT NULL DEFAULT '[]'::jsonb,
  colour_price NUMERIC NOT NULL DEFAULT 0 CHECK (colour_price >= 0),
  max_colours INTEGER NOT NULL DEFAULT 4 CHECK (max_colours BETWEEN 0 AND 12),
  qty_breaks JSONB NOT NULL DEFAULT '[]'::jsonb,
  min_charge NUMERIC NOT NULL DEFAULT 0 CHECK (min_charge >= 0),
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS mfg.config_products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  base_price NUMERIC NOT NULL DEFAULT 0 CHECK (base_price >= 0),
  required_groups TEXT[] NOT NULL DEFAULT '{}',
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS mfg.config_options (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES mfg.config_products(id) ON DELETE CASCADE,
  group_name TEXT NOT NULL,
  label TEXT NOT NULL,
  price_add NUMERIC NOT NULL DEFAULT 0,
  bom_add JSONB NOT NULL DEFAULT '[]'::jsonb,
  bom_remove UUID[] NOT NULL DEFAULT '{}',
  position INTEGER NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true
);
CREATE INDEX IF NOT EXISTS config_options_product ON mfg.config_options (product_id, group_name, position);

CREATE TABLE IF NOT EXISTS mfg.config_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES mfg.config_products(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('requires', 'excludes')),
  option_id UUID NOT NULL REFERENCES mfg.config_options(id) ON DELETE CASCADE,
  other_option_id UUID NOT NULL REFERENCES mfg.config_options(id) ON DELETE CASCADE,
  CHECK (option_id <> other_option_id)
);

CREATE TABLE IF NOT EXISTS mfg.config_builds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_id UUID NOT NULL REFERENCES mfg.config_products(id) ON DELETE CASCADE,
  options UUID[] NOT NULL,
  summary TEXT NOT NULL,
  quantity INTEGER NOT NULL,
  unit_price NUMERIC NOT NULL,
  quote_id UUID REFERENCES crm.quotes(id) ON DELETE SET NULL,
  bom_id UUID REFERENCES mfg.boms(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Read access for members; every write goes through the functions below
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['coa_specs','coa_results','lot_links','lot_batches','lot_sales','jobwork_orders','jobwork_moves',
    'price_formulas','config_products','config_options','config_rules','config_builds'] LOOP
    EXECUTE format('ALTER TABLE mfg.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON mfg.%I', t || '_read', t);
    EXECUTE format('CREATE POLICY %I ON mfg.%I FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = %I.tenant_id AND m.user_id = auth.uid()))', t || '_read', t, t);
    EXECUTE format('REVOKE ALL ON mfg.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON mfg.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- Certificates of analysis
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION mfg.save_coa_spec(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_item UUID := mfg.id(p_data->>'item_id', 'item');
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'range');
  v_min NUMERIC; v_max NUMERIC;
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the item this test is for';
  END IF;
  IF v_kind NOT IN ('range', 'text') THEN RAISE EXCEPTION 'Choose a number range or an expected result'; END IF;
  IF v_kind = 'range' THEN
    v_min := CASE WHEN nullif(btrim(p_data->>'min_value'), '') IS NULL THEN NULL ELSE mfg.num(p_data->>'min_value', 'the lowest allowed value', -1e9, 1e9) END;
    v_max := CASE WHEN nullif(btrim(p_data->>'max_value'), '') IS NULL THEN NULL ELSE mfg.num(p_data->>'max_value', 'the highest allowed value', -1e9, 1e9) END;
    IF v_min IS NULL AND v_max IS NULL THEN RAISE EXCEPTION 'Enter the lowest or highest allowed value'; END IF;
    IF v_min > v_max THEN RAISE EXCEPTION 'The lowest allowed value must not be above the highest'; END IF;
  ELSIF mfg.txt(p_data->>'expected', 'the expected result', 200) IS NULL THEN
    RAISE EXCEPTION 'Enter the expected result, for example Clear or Negative';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO mfg.coa_specs (tenant_id, item_id, name, method, unit, kind, min_value, max_value, expected, position)
      VALUES (p_tenant, v_item, mfg.txt(p_data->>'name', 'the test name', 120, true), mfg.txt(p_data->>'method', 'method', 200),
        mfg.txt(p_data->>'unit', 'unit', 20), v_kind, v_min, v_max,
        CASE WHEN v_kind = 'text' THEN mfg.txt(p_data->>'expected', 'the expected result', 200) END,
        coalesce((SELECT max(position) + 1 FROM mfg.coa_specs WHERE item_id = v_item), 0))
      RETURNING id INTO saved;
  ELSE
    UPDATE mfg.coa_specs SET name = mfg.txt(p_data->>'name', 'the test name', 120, true), method = mfg.txt(p_data->>'method', 'method', 200),
      unit = mfg.txt(p_data->>'unit', 'unit', 20), kind = v_kind, min_value = v_min, max_value = v_max,
      expected = CASE WHEN v_kind = 'text' THEN mfg.txt(p_data->>'expected', 'the expected result', 200) END,
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant AND item_id = v_item
    RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Test not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- Record (or correct) results for a lot. Pass/fail is worked out here, never trusted from the browser.
CREATE OR REPLACE FUNCTION mfg.record_coa_results(p_tenant UUID, p_lot UUID, p_results JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  r JSONB;
  sp mfg.coa_specs;
  v NUMERIC; tv TEXT; ok BOOLEAN;
  n INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  IF jsonb_typeof(p_results) <> 'array' THEN RAISE EXCEPTION 'Enter at least one result'; END IF;
  FOR r IN SELECT value FROM jsonb_array_elements(p_results) LOOP
    SELECT * INTO sp FROM mfg.coa_specs WHERE id = mfg.id(r->>'spec_id', 'test') AND tenant_id = p_tenant AND item_id = lot.item_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Test not found for this item'; END IF;
    IF sp.kind = 'range' THEN
      CONTINUE WHEN nullif(btrim(r->>'value'), '') IS NULL;
      v := mfg.num(r->>'value', 'the result for ' || sp.name, -1e12, 1e12);
      tv := NULL;
      ok := (sp.min_value IS NULL OR v >= sp.min_value) AND (sp.max_value IS NULL OR v <= sp.max_value);
    ELSE
      tv := mfg.txt(r->>'text_value', 'the result for ' || sp.name, 200);
      CONTINUE WHEN tv IS NULL;
      v := NULL;
      ok := lower(tv) = lower(btrim(sp.expected));
    END IF;
    INSERT INTO mfg.coa_results (tenant_id, lot_id, spec_id, value, text_value, passed, note, tested_by, tested_at)
      VALUES (p_tenant, lot.id, sp.id, v, tv, ok, mfg.txt(r->>'note', 'note', 500), auth.uid(), now())
      ON CONFLICT (lot_id, spec_id) DO UPDATE SET value = EXCLUDED.value, text_value = EXCLUDED.text_value, passed = EXCLUDED.passed,
        note = EXCLUDED.note, tested_by = EXCLUDED.tested_by, tested_at = EXCLUDED.tested_at;
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('saved', n, 'coa', mfg.lot_coa(p_tenant, p_lot));
END $$;

CREATE OR REPLACE FUNCTION mfg.lot_coa(p_tenant UUID, p_lot UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  tests JSONB;
  total INT; done INT; failed INT;
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('spec_id', s.id, 'name', s.name, 'method', s.method, 'unit', s.unit, 'kind', s.kind,
      'min_value', s.min_value, 'max_value', s.max_value, 'expected', s.expected,
      'value', r.value, 'text_value', r.text_value, 'passed', r.passed, 'note', r.note, 'tested_at', r.tested_at) ORDER BY s.position, s.name), '[]'::jsonb),
    count(*), count(r.id), count(*) FILTER (WHERE r.passed = false)
    INTO tests, total, done, failed
    FROM mfg.coa_specs s LEFT JOIN mfg.coa_results r ON r.spec_id = s.id AND r.lot_id = lot.id
    WHERE s.item_id = lot.item_id AND s.tenant_id = p_tenant AND (s.active OR r.id IS NOT NULL);
  RETURN jsonb_build_object(
    'lot', jsonb_build_object('id', lot.id, 'lot_number', lot.lot_number, 'expiry_date', lot.expiry_date, 'received_on', lot.received_on, 'quantity', lot.quantity),
    'item', (SELECT jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit) FROM inventory.items i WHERE i.id = lot.item_id),
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'made_on', (SELECT min(b.created_at)::date FROM mfg.lot_batches b WHERE b.lot_id = lot.id),
    'tests', tests, 'total', total, 'done', done, 'failed', failed,
    'verdict', CASE WHEN total = 0 THEN 'no_tests' WHEN failed > 0 THEN 'fail' WHEN done < total THEN 'incomplete' ELSE 'pass' END,
    'tested_last', (SELECT max(tested_at) FROM mfg.coa_results WHERE lot_id = lot.id));
END $$;

-- ---------------------------------------------------------------------------
-- Lot genealogy and recall trace
-- ---------------------------------------------------------------------------
-- After making things on an order, put them into a lot and say which input lots went in.
-- Stock itself already moved in mfg.produce; lots are the per-batch breakdown of that stock.
CREATE OR REPLACE FUNCTION mfg.record_batch(p_tenant UUID, p_order UUID, p_lot_number TEXT, p_expiry DATE, p_quantity INTEGER, p_inputs JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o mfg.orders;
  lotted INT;
  out_lot UUID;
  r JSONB;
  inp inventory.lots;
  q INT;
  links INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM mfg.orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Manufacturing order not found'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Enter how many went into this lot'; END IF;
  SELECT coalesce(sum(quantity), 0) INTO lotted FROM mfg.lot_batches WHERE order_id = o.id;
  IF lotted + p_quantity > o.produced THEN
    RAISE EXCEPTION 'Only % made on this order are not in a lot yet. Record what was made first.', greatest(o.produced - lotted, 0);
  END IF;
  out_lot := inventory.receive_into_lot(p_tenant, o.item_id, p_lot_number, p_expiry, p_quantity, o.location_id, NULL, current_date);
  INSERT INTO mfg.lot_batches (tenant_id, order_id, lot_id, quantity, created_by) VALUES (p_tenant, o.id, out_lot, p_quantity, auth.uid());

  FOR r IN SELECT value FROM jsonb_array_elements(coalesce(p_inputs, '[]'::jsonb)) LOOP
    q := mfg.whole(r->>'quantity', 'how many came from the input lot', 1, 100000000, NULL);
    SELECT * INTO inp FROM inventory.lots WHERE id = mfg.id(r->>'lot_id', 'input lot') AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Input lot not found'; END IF;
    IF inp.id = out_lot THEN RAISE EXCEPTION 'A lot cannot be made from itself'; END IF;
    IF NOT EXISTS (SELECT 1 FROM mfg.order_components WHERE order_id = o.id AND item_id = inp.item_id) THEN
      RAISE EXCEPTION 'Lot % is not one of the materials on this order', inp.lot_number;
    END IF;
    IF q > inp.quantity THEN RAISE EXCEPTION 'Only % left in lot %', inp.quantity, inp.lot_number; END IF;
    UPDATE inventory.lots SET quantity = quantity - q WHERE id = inp.id;
    INSERT INTO mfg.lot_links (tenant_id, output_lot, input_lot, order_id, quantity, created_by)
      VALUES (p_tenant, out_lot, inp.id, o.id, q, auth.uid());
    links := links + 1;
  END LOOP;
  RETURN jsonb_build_object('lot_id', out_lot, 'inputs', links, 'left_to_lot', o.produced - lotted - p_quantity);
END $$;

-- Say which lot went out on an invoice (the invoice already took the stock)
CREATE OR REPLACE FUNCTION mfg.record_lot_sale(p_tenant UUID, p_lot UUID, p_invoice UUID, p_quantity INTEGER)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Enter how many from this lot were sold'; END IF;
  IF p_quantity > lot.quantity THEN RAISE EXCEPTION 'Only % left in lot %', lot.quantity, lot.lot_number; END IF;
  UPDATE inventory.lots SET quantity = quantity - p_quantity WHERE id = lot.id;
  INSERT INTO mfg.lot_sales (tenant_id, lot_id, invoice_id, quantity, created_by) VALUES (p_tenant, lot.id, p_invoice, p_quantity, auth.uid())
    RETURNING id INTO saved;
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION mfg.recall_trace(p_tenant UUID, p_lot UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  lot inventory.lots;
  back JSONB; fwd JSONB; sales JSONB; customers JSONB;
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  SELECT * INTO lot FROM inventory.lots WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lot not found'; END IF;

  -- Backward: every lot that went into this one, down to what came from suppliers
  WITH RECURSIVE up AS (
    SELECT l.input_lot AS lot_id, l.output_lot AS into_lot, l.quantity, 1 AS depth, ARRAY[l.output_lot, l.input_lot] AS path
      FROM mfg.lot_links l WHERE l.output_lot = lot.id AND l.tenant_id = p_tenant
    UNION ALL
    SELECT l.input_lot, l.output_lot, l.quantity, up.depth + 1, up.path || l.input_lot
      FROM mfg.lot_links l JOIN up ON l.output_lot = up.lot_id
      WHERE l.tenant_id = p_tenant AND NOT l.input_lot = ANY(up.path) AND up.depth < 20
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('lot_id', x.id, 'lot_number', x.lot_number, 'item', i.name, 'depth', up.depth,
      'quantity', up.quantity, 'into_lot', (SELECT lot_number FROM inventory.lots WHERE id = up.into_lot),
      'received_on', x.received_on, 'receipt', CASE WHEN rc.id IS NOT NULL THEN procure.ref('GR', rc.number) END,
      'po', po.po_number, 'supplier', v.name, 'supplier_email', v.email, 'supplier_phone', v.phone) ORDER BY up.depth, i.name), '[]'::jsonb)
    INTO back
    FROM up JOIN inventory.lots x ON x.id = up.lot_id JOIN inventory.items i ON i.id = x.item_id
    LEFT JOIN procure.receipts rc ON rc.id = x.receipt_id
    LEFT JOIN accounting.purchase_orders po ON po.id = rc.po_id
    LEFT JOIN accounting.vendors v ON v.id = po.vendor_id;

  -- Forward: every lot made from this one, then every invoice that shipped any of them
  WITH RECURSIVE down AS (
    SELECT lot.id AS lot_id, 0 AS depth, ARRAY[lot.id] AS path
    UNION ALL
    SELECT l.output_lot, down.depth + 1, down.path || l.output_lot
      FROM mfg.lot_links l JOIN down ON l.input_lot = down.lot_id
      WHERE l.tenant_id = p_tenant AND NOT l.output_lot = ANY(down.path) AND down.depth < 20
  ), lots AS (SELECT DISTINCT ON (lot_id) lot_id, depth FROM down ORDER BY lot_id, depth),
  shipped AS (
    SELECT s.lot_id, s.invoice_id, s.quantity FROM mfg.lot_sales s JOIN lots USING (lot_id)
    UNION ALL
    SELECT m.lot_id, m.invoice_id, -m.change FROM inventory.movements m JOIN lots USING (lot_id)
      WHERE m.invoice_id IS NOT NULL AND m.change < 0 AND m.tenant_id = p_tenant
  )
  SELECT
    (SELECT coalesce(jsonb_agg(jsonb_build_object('lot_id', x.id, 'lot_number', x.lot_number, 'item', i.name, 'depth', lots.depth, 'on_hand', x.quantity) ORDER BY lots.depth, i.name), '[]'::jsonb)
       FROM lots JOIN inventory.lots x ON x.id = lots.lot_id JOIN inventory.items i ON i.id = x.item_id WHERE lots.depth > 0),
    (SELECT coalesce(jsonb_agg(jsonb_build_object('invoice_id', inv.id, 'invoice_number', inv.invoice_number, 'invoice_date', coalesce(inv.invoice_date, inv.created_at::date),
        'lot_number', x.lot_number, 'item', i.name, 'quantity', sh.quantity,
        'customer', coalesce(c.name, inv.customer_name), 'email', coalesce(c.email, inv.customer_email), 'phone', c.phone) ORDER BY coalesce(c.name, inv.customer_name), inv.invoice_number), '[]'::jsonb)
       FROM shipped sh JOIN accounting.invoices inv ON inv.id = sh.invoice_id AND inv.tenant_id = p_tenant
       JOIN inventory.lots x ON x.id = sh.lot_id JOIN inventory.items i ON i.id = x.item_id
       LEFT JOIN accounting.customers c ON c.id = inv.customer_id)
    INTO fwd, sales;

  SELECT coalesce(jsonb_agg(DISTINCT jsonb_build_object('customer', e->>'customer', 'email', e->>'email', 'phone', e->>'phone')), '[]'::jsonb)
    INTO customers FROM jsonb_array_elements(sales) e;

  RETURN jsonb_build_object(
    'lot', jsonb_build_object('id', lot.id, 'lot_number', lot.lot_number, 'expiry_date', lot.expiry_date, 'on_hand', lot.quantity,
      'item', (SELECT name FROM inventory.items WHERE id = lot.item_id)),
    'made_on', (SELECT jsonb_agg(jsonb_build_object('order', mfg.ref('MO', o.number), 'order_id', o.id, 'quantity', b.quantity, 'date', b.created_at::date))
       FROM mfg.lot_batches b JOIN mfg.orders o ON o.id = b.order_id WHERE b.lot_id = lot.id),
    'backward', back, 'forward_lots', fwd, 'shipments', sales, 'customers', customers,
    'units_shipped', (SELECT coalesce(sum((e->>'quantity')::int), 0) FROM jsonb_array_elements(sales) e));
END $$;

-- ---------------------------------------------------------------------------
-- Job-work subcontracting
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION mfg.save_jobwork(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_vendor UUID := mfg.id(p_data->>'vendor_id', 'subcontractor');
  v_item UUID := mfg.id(p_data->>'output_item_id', 'item');
  saved UUID;
  nxt INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the subcontractor';
  END IF;
  IF v_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 18301));
    SELECT coalesce(max(number), 0) + 1 INTO nxt FROM mfg.jobwork_orders WHERE tenant_id = p_tenant;
    INSERT INTO mfg.jobwork_orders (tenant_id, number, vendor_id, process, output_item_id, expected_qty, rate, allowed_wastage_pct, issued_on, due_date, note, created_by)
      VALUES (p_tenant, nxt, v_vendor, mfg.txt(p_data->>'process', 'the work to be done', 200, true), v_item,
        mfg.whole(p_data->>'expected_qty', 'how many you expect back', 0, 100000000, 0),
        mfg.num(p_data->>'rate', 'the rate', 0, 1e9, 0), mfg.num(p_data->>'allowed_wastage_pct', 'the allowed wastage', 0, 100, 0),
        coalesce(nullif(p_data->>'issued_on', '')::date, current_date), nullif(p_data->>'due_date', '')::date,
        mfg.txt(p_data->>'note', 'note', 1000), auth.uid())
      RETURNING id INTO saved;
  ELSE
    UPDATE mfg.jobwork_orders SET vendor_id = v_vendor, process = mfg.txt(p_data->>'process', 'the work to be done', 200, true),
      output_item_id = v_item, expected_qty = mfg.whole(p_data->>'expected_qty', 'how many you expect back', 0, 100000000, 0),
      rate = mfg.num(p_data->>'rate', 'the rate', 0, 1e9, 0), allowed_wastage_pct = mfg.num(p_data->>'allowed_wastage_pct', 'the allowed wastage', 0, 100, 0),
      due_date = nullif(p_data->>'due_date', '')::date, note = mfg.txt(p_data->>'note', 'note', 1000)
    WHERE id = p_id AND tenant_id = p_tenant AND status IN ('open', 'returned')
    RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Only open job work can be changed'; END IF;
  END IF;
  RETURN saved;
END $$;

-- Material sent out, returned, or wasted; or finished pieces received back (kind 'output')
CREATE OR REPLACE FUNCTION mfg.jobwork_move(p_tenant UUID, p_order UUID, p_kind TEXT, p_item UUID, p_quantity INTEGER, p_note TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o mfg.jobwork_orders;
  issued INT; back INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM mfg.jobwork_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job work not found'; END IF;
  IF o.status NOT IN ('open', 'returned') THEN RAISE EXCEPTION 'This job work is closed'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 100000000 THEN RAISE EXCEPTION 'Enter a quantity above zero'; END IF;
  IF p_kind = 'output' THEN
    UPDATE mfg.jobwork_orders SET received_qty = received_qty + p_quantity WHERE id = o.id;
    RETURN mfg.jobwork_summary(p_tenant, o.id);
  END IF;
  IF p_kind NOT IN ('issue', 'return', 'wastage') THEN RAISE EXCEPTION 'Choose sent, returned or wasted'; END IF;
  IF p_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the material'; END IF;
  IF p_kind <> 'issue' THEN
    SELECT coalesce(sum(quantity) FILTER (WHERE kind = 'issue'), 0), coalesce(sum(quantity) FILTER (WHERE kind <> 'issue'), 0)
      INTO issued, back FROM mfg.jobwork_moves WHERE order_id = o.id AND item_id = p_item;
    IF back + p_quantity > issued THEN
      RAISE EXCEPTION 'Only % of this material is still with the subcontractor', issued - back;
    END IF;
  END IF;
  INSERT INTO mfg.jobwork_moves (tenant_id, order_id, item_id, kind, quantity, note, created_by)
    VALUES (p_tenant, o.id, p_item, p_kind, p_quantity, mfg.txt(p_note, 'note', 300), auth.uid());
  RETURN mfg.jobwork_summary(p_tenant, o.id);
END $$;

CREATE OR REPLACE FUNCTION mfg.jobwork_summary(p_tenant UUID, p_order UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE o mfg.jobwork_orders; lines JSONB;
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  SELECT * INTO o FROM mfg.jobwork_orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job work not found'; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', x.item_id, 'item', i.name, 'unit', i.unit, 'issued', x.issued, 'returned', x.returned,
      'wastage', x.wastage, 'with_subcontractor', x.issued - x.returned - x.wastage, 'unwritten_wastage', x.unwritten,
      'wastage_pct', CASE WHEN x.issued > 0 THEN round(x.wastage * 100.0 / x.issued, 2) ELSE 0 END,
      'over_allowance', x.issued > 0 AND x.wastage * 100.0 / x.issued > o.allowed_wastage_pct) ORDER BY i.name), '[]'::jsonb)
    INTO lines
    FROM (SELECT item_id, coalesce(sum(quantity) FILTER (WHERE kind = 'issue'), 0) AS issued,
            coalesce(sum(quantity) FILTER (WHERE kind = 'return'), 0) AS returned,
            coalesce(sum(quantity) FILTER (WHERE kind = 'wastage'), 0) AS wastage,
            coalesce(sum(quantity) FILTER (WHERE kind = 'wastage' AND NOT written_off), 0) AS unwritten
          FROM mfg.jobwork_moves WHERE order_id = o.id GROUP BY item_id) x
    JOIN inventory.items i ON i.id = x.item_id;
  RETURN jsonb_build_object('order', to_jsonb(o), 'vendor', (SELECT name FROM accounting.vendors WHERE id = o.vendor_id),
    'output_item', (SELECT name FROM inventory.items WHERE id = o.output_item_id),
    'lines', lines, 'bill_amount', round(o.received_qty * o.rate, 2),
    'bill_number', (SELECT bill_number FROM accounting.bills WHERE id = o.bill_id));
END $$;

-- Draft a bill for the work done (pieces received x rate). It waits in Accounting for a person to approve.
CREATE OR REPLACE FUNCTION mfg.bill_jobwork(p_tenant UUID, p_order UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o mfg.jobwork_orders;
  acct UUID;
  amt NUMERIC;
  made UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM mfg.jobwork_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job work not found'; END IF;
  IF o.bill_id IS NOT NULL THEN RAISE EXCEPTION 'This job work already has a bill'; END IF;
  IF o.status = 'cancelled' THEN RAISE EXCEPTION 'This job work was cancelled'; END IF;
  amt := round(o.received_qty * o.rate, 2);
  IF amt <= 0 THEN RAISE EXCEPTION 'Record the finished pieces received and the rate first'; END IF;
  acct := coalesce(accounting.account_by_code(p_tenant, '5000'), accounting.account_by_code(p_tenant, '6000'));
  IF acct IS NULL THEN RAISE EXCEPTION 'Set up a cost of goods sold account (5000) first'; END IF;
  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, line_items, amount, notes)
    VALUES (p_tenant, o.vendor_id, mfg.ref('JW', o.number), current_date,
      jsonb_build_array(jsonb_build_object('description',
        'Job work ' || mfg.ref('JW', o.number) || ': ' || o.process || ', ' || o.received_qty || ' pieces at ' || o.rate,
        'account_id', acct, 'amount', amt)),
      amt, 'From job work ' || mfg.ref('JW', o.number))
    RETURNING id INTO made;
  UPDATE mfg.jobwork_orders SET bill_id = made, status = 'billed' WHERE id = o.id;
  RETURN (SELECT jsonb_build_object('bill_id', b.id, 'bill_number', b.bill_number, 'amount', b.amount, 'status', b.status) FROM accounting.bills b WHERE b.id = made);
END $$;

-- Take wasted material out of stock and book its cost as a stock adjustment
CREATE OR REPLACE FUNCTION mfg.write_off_jobwork_wastage(p_tenant UUID, p_order UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o mfg.jobwork_orders;
  w RECORD;
  moved inventory.movements;
  total NUMERIC := 0;
  n INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM mfg.jobwork_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job work not found'; END IF;
  FOR w IN SELECT item_id, sum(quantity)::int AS qty FROM mfg.jobwork_moves
      WHERE order_id = o.id AND kind = 'wastage' AND NOT written_off GROUP BY item_id ORDER BY item_id LOOP
    moved := inventory.take_stock(p_tenant, w.item_id, w.qty, NULL, mfg.ref('JW', o.number) || ': wastage at subcontractor', NULL, NULL, NULL, NULL);
    IF moved.cost <> 0 THEN
      PERFORM accounting.insert_entry(p_tenant, current_date,
        'Job work wastage ' || mfg.ref('JW', o.number) || ' (' || (SELECT name FROM inventory.items WHERE id = w.item_id) || ')',
        'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '5100', abs(moved.cost)));
    END IF;
    total := total + abs(moved.cost);
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'There is no wastage left to write off'; END IF;
  UPDATE mfg.jobwork_moves SET written_off = true WHERE order_id = o.id AND kind = 'wastage' AND NOT written_off;
  RETURN jsonb_build_object('items', n, 'cost', total);
END $$;

CREATE OR REPLACE FUNCTION mfg.set_jobwork_status(p_tenant UUID, p_order UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('open', 'returned', 'cancelled') THEN RAISE EXCEPTION 'Choose open, returned or cancelled'; END IF;
  UPDATE mfg.jobwork_orders SET status = p_status WHERE id = p_order AND tenant_id = p_tenant AND status <> 'billed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Billed job work cannot be changed'; END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Price calculator by size and quantity
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION mfg.save_price_formula(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_item UUID := mfg.id(p_data->>'item_id', 'item');
  mats JSONB := '[]'::jsonb; breaks JSONB := '[]'::jsonb;
  e JSONB;
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF coalesce(p_data->>'size_unit', 'mm') NOT IN ('mm', 'cm', 'in') THEN RAISE EXCEPTION 'Choose mm, cm or inches'; END IF;
  FOR e IN SELECT value FROM jsonb_array_elements(coalesce(p_data->'materials', '[]'::jsonb)) LOOP
    CONTINUE WHEN nullif(btrim(e->>'name'), '') IS NULL;
    mats := mats || jsonb_build_object('name', mfg.txt(e->>'name', 'the material name', 80, true),
      'per_area', mfg.num(e->>'per_area', 'the price per area for ' || (e->>'name'), 0, 1e9));
  END LOOP;
  IF jsonb_array_length(mats) = 0 THEN RAISE EXCEPTION 'Add at least one material with its price'; END IF;
  FOR e IN SELECT value FROM jsonb_array_elements(coalesce(p_data->'qty_breaks', '[]'::jsonb)) LOOP
    CONTINUE WHEN nullif(btrim(e->>'min_qty'), '') IS NULL;
    breaks := breaks || jsonb_build_object('min_qty', mfg.whole(e->>'min_qty', 'the quantity for a price break', 1, 100000000, NULL),
      'discount_pct', mfg.num(e->>'discount_pct', 'the price break discount', 0, 90));
  END LOOP;
  SELECT coalesce(jsonb_agg(b ORDER BY (b->>'min_qty')::int), '[]'::jsonb) INTO breaks FROM jsonb_array_elements(breaks) b;

  IF p_id IS NULL THEN
    INSERT INTO mfg.price_formulas (tenant_id, name, item_id, size_unit, setup_fee, materials, colour_price, max_colours, qty_breaks, min_charge)
      VALUES (p_tenant, mfg.txt(p_data->>'name', 'a name', 120, true), v_item, coalesce(nullif(p_data->>'size_unit', ''), 'mm'),
        mfg.num(p_data->>'setup_fee', 'the setup fee', 0, 1e9, 0), mats, mfg.num(p_data->>'colour_price', 'the price per colour', 0, 1e9, 0),
        mfg.whole(p_data->>'max_colours', 'the most colours', 0, 12, 4), breaks, mfg.num(p_data->>'min_charge', 'the minimum charge', 0, 1e9, 0))
      RETURNING id INTO saved;
  ELSE
    UPDATE mfg.price_formulas SET name = mfg.txt(p_data->>'name', 'a name', 120, true), item_id = v_item,
      size_unit = coalesce(nullif(p_data->>'size_unit', ''), 'mm'), setup_fee = mfg.num(p_data->>'setup_fee', 'the setup fee', 0, 1e9, 0),
      materials = mats, colour_price = mfg.num(p_data->>'colour_price', 'the price per colour', 0, 1e9, 0),
      max_colours = mfg.whole(p_data->>'max_colours', 'the most colours', 0, 12, 4), qty_breaks = breaks,
      min_charge = mfg.num(p_data->>'min_charge', 'the minimum charge', 0, 1e9, 0), active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Price formula not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- Area is priced per square metre (mm, cm) or per square foot (inches)
CREATE OR REPLACE FUNCTION mfg.calc_price(p_tenant UUID, p_formula UUID, p_width NUMERIC, p_height NUMERIC, p_material TEXT, p_colours INTEGER, p_quantity INTEGER)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  f mfg.price_formulas;
  mat JSONB;
  area NUMERIC; per_piece NUMERIC; disc NUMERIC := 0; run NUMERIC; total NUMERIC;
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  SELECT * INTO f FROM mfg.price_formulas WHERE id = p_formula AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Price formula not found'; END IF;
  IF coalesce(p_width, 0) <= 0 OR coalesce(p_height, 0) <= 0 OR p_width > 1e6 OR p_height > 1e6 THEN RAISE EXCEPTION 'Enter the width and height'; END IF;
  IF coalesce(p_quantity, 0) <= 0 OR p_quantity > 100000000 THEN RAISE EXCEPTION 'Enter how many are needed'; END IF;
  p_colours := coalesce(p_colours, 0);
  IF p_colours < 0 OR p_colours > f.max_colours THEN RAISE EXCEPTION 'Choose between 0 and % colours', f.max_colours; END IF;
  SELECT m INTO mat FROM jsonb_array_elements(f.materials) m WHERE lower(m->>'name') = lower(btrim(p_material)) LIMIT 1;
  IF mat IS NULL THEN RAISE EXCEPTION 'Choose one of the materials on this formula'; END IF;
  area := CASE f.size_unit WHEN 'mm' THEN p_width * p_height / 1000000.0 WHEN 'cm' THEN p_width * p_height / 10000.0 ELSE p_width * p_height / 144.0 END;
  per_piece := area * (mat->>'per_area')::numeric + p_colours * f.colour_price;
  SELECT coalesce(max((b->>'discount_pct')::numeric) FILTER (WHERE (b->>'min_qty')::int <= p_quantity), 0) INTO disc FROM jsonb_array_elements(f.qty_breaks) b;
  run := per_piece * p_quantity * (100 - disc) / 100;
  total := round(greatest(f.setup_fee + run, f.min_charge), 2);
  RETURN jsonb_build_object('formula', f.name, 'area', round(area, 6), 'area_unit', CASE WHEN f.size_unit = 'in' THEN 'sq ft' ELSE 'sq m' END,
    'per_piece', round(per_piece, 4), 'discount_pct', disc, 'setup_fee', f.setup_fee, 'run_cost', round(run, 2),
    'min_charge_applied', f.setup_fee + run < f.min_charge, 'total', total, 'unit_price', round(total / p_quantity, 4),
    'description', f.name || ': ' || trim(to_char(p_width, 'FM999999990.##')) || ' x ' || trim(to_char(p_height, 'FM999999990.##')) || ' ' || f.size_unit
      || ', ' || (mat->>'name') || ', ' || p_colours || CASE WHEN p_colours = 1 THEN ' colour' ELSE ' colours' END,
    'item_id', f.item_id, 'quantity', p_quantity);
END $$;

-- Work the price out on the server and make a draft quote from it
CREATE OR REPLACE FUNCTION mfg.price_to_quote(p_tenant UUID, p_formula UUID, p_width NUMERIC, p_height NUMERIC, p_material TEXT, p_colours INTEGER,
  p_quantity INTEGER, p_contact UUID, p_company UUID, p_valid DATE)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c JSONB;
  q UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  c := mfg.calc_price(p_tenant, p_formula, p_width, p_height, p_material, p_colours, p_quantity);
  -- Quote lines are quantity x unit price; one line at the full total keeps the quote exact to the cent
  q := crm.save_quote(p_tenant, NULL, NULL, p_contact, p_company, current_date, coalesce(p_valid, current_date + 30), 30,
    jsonb_build_array(jsonb_build_object('description', (c->>'description') || ' (' || p_quantity || ' pieces)',
      'quantity', 1, 'unit_price', c->>'total', 'item_id', NULL)), NULL);
  RETURN c || jsonb_build_object('quote_id', q, 'quote_number', (SELECT quote_number FROM crm.quotes WHERE id = q));
END $$;

-- ---------------------------------------------------------------------------
-- Product configurator
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION mfg.save_config_product(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_item UUID := mfg.id(p_data->>'item_id', 'item');
  saved UUID;
  o JSONB; r JSONB; a JSONB;
  keep UUID[] := '{}';
  oid_ UUID;
  adds JSONB;
  labels JSONB := '{}'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_item IS NULL OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the product item'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO mfg.config_products (tenant_id, item_id, name, base_price, required_groups)
      VALUES (p_tenant, v_item, mfg.txt(p_data->>'name', 'a name', 120, true), mfg.num(p_data->>'base_price', 'the base price', 0, 1e9, 0),
        coalesce(ARRAY(SELECT btrim(x) FROM jsonb_array_elements_text(coalesce(p_data->'required_groups', '[]'::jsonb)) x WHERE btrim(x) <> ''), '{}'))
      RETURNING id INTO saved;
  ELSE
    UPDATE mfg.config_products SET item_id = v_item, name = mfg.txt(p_data->>'name', 'a name', 120, true),
      base_price = mfg.num(p_data->>'base_price', 'the base price', 0, 1e9, 0),
      required_groups = coalesce(ARRAY(SELECT btrim(x) FROM jsonb_array_elements_text(coalesce(p_data->'required_groups', '[]'::jsonb)) x WHERE btrim(x) <> ''), '{}'),
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
  END IF;

  -- Options: keep ids that come back, add new ones, retire the rest (kept for past builds)
  FOR o IN SELECT value FROM jsonb_array_elements(coalesce(p_data->'options', '[]'::jsonb)) LOOP
    adds := '[]'::jsonb;
    FOR a IN SELECT value FROM jsonb_array_elements(coalesce(o->'bom_add', '[]'::jsonb)) LOOP
      IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = mfg.id(a->>'item_id', 'part') AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Part not found'; END IF;
      adds := adds || jsonb_build_object('item_id', a->>'item_id', 'quantity', mfg.num(a->>'quantity', 'the part quantity', 0.000001, 1e6));
    END LOOP;
    oid_ := mfg.id(o->>'id', 'option');
    IF oid_ IS NOT NULL AND EXISTS (SELECT 1 FROM mfg.config_options WHERE id = oid_ AND product_id = saved) THEN
      UPDATE mfg.config_options SET group_name = mfg.txt(o->>'group_name', 'the option group', 60, true), label = mfg.txt(o->>'label', 'the option name', 120, true),
        price_add = mfg.num(o->>'price_add', 'the price add-on', -1e9, 1e9, 0), bom_add = adds,
        bom_remove = coalesce(ARRAY(SELECT x::uuid FROM jsonb_array_elements_text(coalesce(o->'bom_remove', '[]'::jsonb)) x), '{}'),
        position = coalesce(nullif(o->>'position', '')::int, 0), active = true
      WHERE id = oid_;
    ELSE
      INSERT INTO mfg.config_options (tenant_id, product_id, group_name, label, price_add, bom_add, bom_remove, position)
        VALUES (p_tenant, saved, mfg.txt(o->>'group_name', 'the option group', 60, true), mfg.txt(o->>'label', 'the option name', 120, true),
          mfg.num(o->>'price_add', 'the price add-on', -1e9, 1e9, 0), adds,
          coalesce(ARRAY(SELECT x::uuid FROM jsonb_array_elements_text(coalesce(o->'bom_remove', '[]'::jsonb)) x), '{}'),
          coalesce(nullif(o->>'position', '')::int, 0))
        RETURNING id INTO oid_;
    END IF;
    keep := keep || oid_;
    labels := labels || jsonb_build_object(lower(btrim(o->>'group_name')) || '/' || lower(btrim(o->>'label')), oid_);
  END LOOP;
  UPDATE mfg.config_options SET active = false WHERE product_id = saved AND NOT id = ANY(keep);

  -- Rules refer to options by "Group/Label" so they can be written before the options have ids
  DELETE FROM mfg.config_rules WHERE product_id = saved;
  FOR r IN SELECT value FROM jsonb_array_elements(coalesce(p_data->'rules', '[]'::jsonb)) LOOP
    IF r->>'kind' NOT IN ('requires', 'excludes') THEN RAISE EXCEPTION 'A rule is either needs or cannot go with'; END IF;
    IF labels->>(lower(r->>'option')) IS NULL OR labels->>(lower(r->>'other')) IS NULL THEN
      RAISE EXCEPTION 'A rule names an option that is not on this product: % / %', r->>'option', r->>'other';
    END IF;
    INSERT INTO mfg.config_rules (tenant_id, product_id, kind, option_id, other_option_id)
      VALUES (p_tenant, saved, r->>'kind', (labels->>(lower(r->>'option')))::uuid, (labels->>(lower(r->>'other')))::uuid);
  END LOOP;
  RETURN saved;
END $$;

-- Check a choice of options, price it, and (when p_make) create a BOM variant and a draft quote
CREATE OR REPLACE FUNCTION mfg.configure(p_tenant UUID, p_product UUID, p_options JSONB, p_quantity INTEGER, p_contact UUID, p_company UUID, p_make BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p mfg.config_products;
  chosen UUID[];
  problems TEXT[] := '{}';
  g TEXT;
  rl RECORD;
  unit NUMERIC;
  summary TEXT;
  base mfg.boms;
  lines JSONB; ops JSONB;
  new_bom UUID; q UUID; build UUID;
BEGIN
  IF coalesce(p_make, false) THEN PERFORM accounting.require_member(p_tenant); ELSE PERFORM mfg.require_reader(p_tenant); END IF;
  SELECT * INTO p FROM mfg.config_products WHERE id = p_product AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF coalesce(p_quantity, 0) <= 0 OR p_quantity > 1000000 THEN RAISE EXCEPTION 'Enter how many are needed'; END IF;
  SELECT coalesce(array_agg(o.id), '{}') INTO chosen FROM mfg.config_options o
    WHERE o.product_id = p.id AND o.active AND o.id IN (SELECT mfg.id(x, 'option') FROM jsonb_array_elements_text(coalesce(p_options, '[]'::jsonb)) x);
  IF cardinality(chosen) <> jsonb_array_length(coalesce(p_options, '[]'::jsonb)) THEN RAISE EXCEPTION 'An option is no longer offered. Reload and choose again.'; END IF;

  FOR g IN SELECT group_name FROM mfg.config_options WHERE id = ANY(chosen) GROUP BY group_name HAVING count(*) > 1 LOOP
    problems := problems || ('Choose only one ' || g);
  END LOOP;
  FOREACH g IN ARRAY p.required_groups LOOP
    IF NOT EXISTS (SELECT 1 FROM mfg.config_options WHERE id = ANY(chosen) AND lower(group_name) = lower(g)) THEN problems := problems || ('Choose a ' || g); END IF;
  END LOOP;
  FOR rl IN SELECT r.kind, a.label AS a_label, b.label AS b_label, b.id AS b_id FROM mfg.config_rules r
      JOIN mfg.config_options a ON a.id = r.option_id JOIN mfg.config_options b ON b.id = r.other_option_id
      WHERE r.product_id = p.id AND r.option_id = ANY(chosen) LOOP
    IF rl.kind = 'requires' AND NOT rl.b_id = ANY(chosen) THEN problems := problems || (rl.a_label || ' needs ' || rl.b_label); END IF;
    IF rl.kind = 'excludes' AND rl.b_id = ANY(chosen) THEN problems := problems || (rl.a_label || ' cannot go with ' || rl.b_label); END IF;
  END LOOP;

  SELECT p.base_price + coalesce(sum(price_add), 0), p.name || coalesce(': ' || string_agg(group_name || ' ' || label, ', ' ORDER BY group_name, position), '')
    INTO unit, summary FROM mfg.config_options WHERE id = ANY(chosen);
  unit := round(greatest(unit, 0), 2);

  IF NOT coalesce(p_make, false) OR cardinality(problems) > 0 THEN
    RETURN jsonb_build_object('ok', cardinality(problems) = 0, 'problems', to_jsonb(problems), 'unit_price', unit, 'total', round(unit * p_quantity, 2), 'summary', summary);
  END IF;

  -- BOM variant: the product's active BOM, minus removed parts, plus added parts. Saved as a new, inactive version.
  SELECT * INTO base FROM mfg.boms WHERE item_id = p.item_id AND tenant_id = p_tenant AND active LIMIT 1;
  WITH parts AS (
    SELECT l.item_id, l.quantity, l.scrap_pct FROM mfg.bom_lines l WHERE base.id IS NOT NULL AND l.bom_id = base.id
      AND NOT l.item_id = ANY(coalesce((SELECT array_agg(x) FROM mfg.config_options o, unnest(o.bom_remove) x WHERE o.id = ANY(chosen)), '{}'))
    UNION ALL
    SELECT (a->>'item_id')::uuid, (a->>'quantity')::numeric, 0 FROM mfg.config_options o, jsonb_array_elements(o.bom_add) a WHERE o.id = ANY(chosen)
  )
  SELECT jsonb_agg(jsonb_build_object('item_id', item_id, 'quantity', qty, 'scrap_pct', sp)) INTO lines
    FROM (SELECT item_id, sum(quantity) AS qty, max(scrap_pct) AS sp FROM parts GROUP BY item_id) x;
  IF lines IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('name', name, 'work_centre_id', work_centre_id, 'minutes_per_unit', minutes_per_unit, 'setup_minutes', setup_minutes) ORDER BY position), '[]'::jsonb)
      INTO ops FROM mfg.bom_operations WHERE base.id IS NOT NULL AND bom_id = base.id;
    new_bom := mfg.write_bom(p_tenant, NULL, p.item_id, jsonb_build_object('kind', coalesce(base.kind, 'normal'), 'output_qty', coalesce(base.output_qty, 1),
      'note', left('Variant: ' || summary, 1000), 'lines', lines, 'operations', ops), false);
  END IF;

  q := crm.save_quote(p_tenant, NULL, NULL, p_contact, p_company, current_date, current_date + 30, 30,
    jsonb_build_array(jsonb_build_object('description', left(summary, 500), 'quantity', p_quantity, 'unit_price', unit, 'item_id', p.item_id)), NULL);
  INSERT INTO mfg.config_builds (tenant_id, product_id, options, summary, quantity, unit_price, quote_id, bom_id, created_by)
    VALUES (p_tenant, p.id, chosen, summary, p_quantity, unit, q, new_bom, auth.uid()) RETURNING id INTO build;
  RETURN jsonb_build_object('ok', true, 'problems', '[]'::jsonb, 'unit_price', unit, 'total', round(unit * p_quantity, 2), 'summary', summary,
    'build_id', build, 'quote_id', q, 'quote_number', (SELECT quote_number FROM crm.quotes WHERE id = q),
    'bom_id', new_bom, 'bom_version', (SELECT version FROM mfg.boms WHERE id = new_bom));
END $$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'mfg.save_coa_spec(uuid, uuid, jsonb)', 'mfg.record_coa_results(uuid, uuid, jsonb)', 'mfg.lot_coa(uuid, uuid)',
    'mfg.record_batch(uuid, uuid, text, date, integer, jsonb)', 'mfg.record_lot_sale(uuid, uuid, uuid, integer)', 'mfg.recall_trace(uuid, uuid)',
    'mfg.save_jobwork(uuid, uuid, jsonb)', 'mfg.jobwork_move(uuid, uuid, text, uuid, integer, text)', 'mfg.jobwork_summary(uuid, uuid)',
    'mfg.bill_jobwork(uuid, uuid)', 'mfg.write_off_jobwork_wastage(uuid, uuid)', 'mfg.set_jobwork_status(uuid, uuid, text)',
    'mfg.save_price_formula(uuid, uuid, jsonb)', 'mfg.calc_price(uuid, uuid, numeric, numeric, text, integer, integer)',
    'mfg.price_to_quote(uuid, uuid, numeric, numeric, text, integer, integer, uuid, uuid, date)',
    'mfg.save_config_product(uuid, uuid, jsonb)', 'mfg.configure(uuid, uuid, jsonb, integer, uuid, uuid, boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
