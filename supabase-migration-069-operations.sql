-- Run after supabase-migration-062a (and the other 06x migrations).
-- Operations inside Inventory: procurement, warehousing and supply chain planning. Everything new
-- lives in the procure schema; the existing purchase orders, bills, invoices, stock moves and
-- counts are reused, never rewritten.
--
-- Procurement
-- * Purchase requests from staff, checked against the month's accounting budget for each account
--   (spent so far + committed on open orders and other requests + this request).
-- * Approval rules by amount: a request at or above a limit needs a manager or the owner; below the
--   lowest limit it is approved on its own. No rules at all means a manager approves everything.
-- * Requests for quotes (RFQs) to several suppliers, quotes entered and compared side by side, and an
--   award that makes the usual accounting purchase order. An order made from an approved request,
--   at or under the approved amount (plus the price tolerance), is approved already.
-- * Goods receipts against approved orders, partial and repeated, with rejected units for quality.
--   Received stock goes on the shelf straight away, valued at the order price, against a new
--   "2150 Goods Received Not Billed" account (Dr 1400 Inventory, Cr 2150). When the bill posts and
--   brings the same stock in again (the existing bill flow, unchanged), the received-not-billed
--   stock is taken back out at the value it came in at (Dr 2150, Cr 1400). So stock always equals
--   max(received, billed) for each order line, the Inventory account still equals stock value, and
--   any price difference ends up in the stock's average cost, as it always has.
--   Orders nobody receives against keep working exactly as before.
-- * Three-way match (order vs receipt vs bill) with price and quantity tolerances. Once a company
--   records its first goods receipt, a draft bill on an order that doesn't match is put on hold:
--   approving it is refused until an owner or admin releases it with a reason. Changing the bill's
--   lines after a release puts it back on hold.
-- * Supplier scorecard: on-time deliveries, price variance on bills, quality returns, quotes won.
--
-- Warehousing
-- * Bins inside each warehouse and a home bin per item, so pick lists walk the shelves in order.
-- * Pick lists from sent invoices with stock lines (the invoice has already taken the stock, so a
--   pick only posts a move between places when someone picks from a different place than the
--   invoice took it from). Source types are an adapter: add a branch to procure.pickable and
--   procure.source_lines and a value to pick_lists_source_check when a shop order table appears.
-- * Wave picking across several lists, packing into cartons with weights, a packing slip, and
--   shipping with carrier, tracking number and date. Carrier label APIs are not connected.
-- * Cycle counts: items are ranked A, B or C by a year's usage value and fall due every 30, 90 or
--   180 days. Starting one makes an ordinary stock count for just those items.
--
-- Supply chain
-- * Monthly demand per item from sent invoices plus imported past sales (for months before Get-ly).
-- * Forecast: a seasonal moving average. With two years of sales, a seasonal index per calendar
--   month = that month's average / the overall monthly average. Level = average of the last three
--   months with the season taken out. Forecast for a month = level x that month's index. With less
--   than two years, the index is 1 (a plain three-month moving average).
-- * Safety stock = z x sigma x sqrt(lead days / 30), where sigma is the standard deviation of the
--   last 12 months of demand with the season taken out and z comes from the chosen service level.
-- * Reorder point = daily demand x lead days + safety stock. Order either up to the reorder point
--   plus the review period's demand, or the economic order quantity sqrt(2 x annual demand x order
--   cost / (unit cost x holding rate)).
-- * Lead time per item: item setting, else the supplier's setting, else what receipts show, else
--   the company default. The plan turns suggestions into purchase requests, one per supplier.

GRANT USAGE ON SCHEMA procure TO authenticated;

-- ================================================================ tables

CREATE TABLE procure.settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  price_tolerance_pct NUMERIC(6,2) NOT NULL DEFAULT 2 CHECK (price_tolerance_pct BETWEEN 0 AND 100),
  qty_tolerance_pct NUMERIC(6,2) NOT NULL DEFAULT 0 CHECK (qty_tolerance_pct BETWEEN 0 AND 100),
  hold_bills BOOLEAN NOT NULL DEFAULT true,
  service_level NUMERIC(5,2) NOT NULL DEFAULT 95 CHECK (service_level IN (80, 85, 90, 95, 97.5, 98, 99, 99.5)),
  order_cost NUMERIC(12,2) NOT NULL DEFAULT 25 CHECK (order_cost >= 0),
  holding_rate_pct NUMERIC(6,2) NOT NULL DEFAULT 20 CHECK (holding_rate_pct > 0 AND holding_rate_pct <= 100),
  default_lead_days INT NOT NULL DEFAULT 14 CHECK (default_lead_days BETWEEN 1 AND 365),
  review_days INT NOT NULL DEFAULT 7 CHECK (review_days BETWEEN 1 AND 90),
  pick_days INT NOT NULL DEFAULT 30 CHECK (pick_days BETWEEN 1 AND 365),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE procure.approval_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_amount NUMERIC(14,2) NOT NULL CHECK (min_amount >= 0),
  approver TEXT NOT NULL CHECK (approver IN ('manager', 'owner')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, min_amount)
);

CREATE TABLE procure.requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  title TEXT NOT NULL CHECK (btrim(title) <> '' AND length(title) <= 120),
  needed_by DATE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 1000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'pending', 'approved', 'rejected', 'ordered', 'cancelled')),
  source TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'replenishment')),
  total NUMERIC(14,2) NOT NULL DEFAULT 0,
  needs TEXT CHECK (needs IN ('manager', 'owner')),
  requested_by UUID,
  submitted_at TIMESTAMPTZ,
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  decision_note TEXT,
  po_id UUID REFERENCES accounting.purchase_orders(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_requests_tenant ON procure.requests (tenant_id, status, created_at DESC);

CREATE TABLE procure.request_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  request_id UUID NOT NULL REFERENCES procure.requests(id) ON DELETE CASCADE,
  line_no INT NOT NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  description TEXT NOT NULL CHECK (btrim(description) <> '' AND length(description) <= 200),
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  quantity NUMERIC(14,2) NOT NULL CHECK (quantity > 0),
  est_price NUMERIC(14,4) NOT NULL CHECK (est_price >= 0),
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL
);
CREATE INDEX idx_request_lines_request ON procure.request_lines (request_id, line_no);

CREATE TABLE procure.rfqs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  request_id UUID REFERENCES procure.requests(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (btrim(title) <> '' AND length(title) <= 120),
  due_date DATE,
  notes TEXT CHECK (length(notes) <= 1000),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'awarded', 'cancelled')),
  awarded_quote_id UUID,
  po_id UUID REFERENCES accounting.purchase_orders(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE procure.rfq_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rfq_id UUID NOT NULL REFERENCES procure.rfqs(id) ON DELETE CASCADE,
  line_no INT NOT NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  description TEXT NOT NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  quantity NUMERIC(14,2) NOT NULL CHECK (quantity > 0)
);

CREATE TABLE procure.rfq_vendors (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rfq_id UUID NOT NULL REFERENCES procure.rfqs(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  invited_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (rfq_id, vendor_id)
);

CREATE TABLE procure.quotes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rfq_id UUID NOT NULL REFERENCES procure.rfqs(id) ON DELETE CASCADE,
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  quote_ref TEXT CHECK (length(quote_ref) <= 60),
  received_on DATE NOT NULL DEFAULT current_date,
  valid_until DATE,
  lead_days INT CHECK (lead_days BETWEEN 0 AND 365),
  notes TEXT CHECK (length(notes) <= 1000),
  total NUMERIC(14,2) NOT NULL DEFAULT 0,
  complete BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (rfq_id, vendor_id)
);

CREATE TABLE procure.quote_lines (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  quote_id UUID NOT NULL REFERENCES procure.quotes(id) ON DELETE CASCADE,
  rfq_line_id UUID NOT NULL REFERENCES procure.rfq_lines(id) ON DELETE CASCADE,
  unit_price NUMERIC(14,4) NOT NULL CHECK (unit_price >= 0),
  PRIMARY KEY (quote_id, rfq_line_id)
);

CREATE TABLE procure.bins (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  location_id UUID NOT NULL REFERENCES inventory.locations(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[A-Za-z0-9][A-Za-z0-9 ._/-]{0,29}$'),
  zone TEXT CHECK (length(zone) <= 40),
  sort_order INT NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX bins_code_key ON procure.bins (location_id, lower(code));

CREATE TABLE procure.item_bins (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id UUID NOT NULL REFERENCES inventory.locations(id) ON DELETE CASCADE,
  bin_id UUID NOT NULL REFERENCES procure.bins(id) ON DELETE CASCADE,
  PRIMARY KEY (item_id, location_id)
);

CREATE TABLE procure.receipts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  po_id UUID NOT NULL REFERENCES accounting.purchase_orders(id) ON DELETE CASCADE,
  location_id UUID REFERENCES inventory.locations(id),
  received_on DATE NOT NULL DEFAULT current_date,
  delivery_ref TEXT CHECK (length(delivery_ref) <= 60),
  notes TEXT CHECK (length(notes) <= 500),
  received_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_receipts_po ON procure.receipts (po_id);

CREATE TABLE procure.receipt_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  receipt_id UUID NOT NULL REFERENCES procure.receipts(id) ON DELETE CASCADE,
  po_line INT NOT NULL CHECK (po_line > 0),
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  description TEXT,
  quantity NUMERIC(14,2) NOT NULL CHECK (quantity >= 0),
  rejected NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (rejected >= 0 AND rejected <= quantity),
  reject_reason TEXT CHECK (length(reject_reason) <= 200),
  bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL
);
CREATE INDEX idx_receipt_lines_receipt ON procure.receipt_lines (receipt_id);

-- Received-not-billed stock per order and item: what went on the shelf on receipt (+) and what came
-- back off when the bill brought it in (-). The sum is what is on the shelf but not yet billed.
CREATE TABLE procure.grni_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  po_id UUID NOT NULL REFERENCES accounting.purchase_orders(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  quantity INT NOT NULL,
  cost NUMERIC(14,2) NOT NULL,
  receipt_id UUID REFERENCES procure.receipts(id) ON DELETE SET NULL,
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  movement_id UUID,
  entry_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_grni_po_item ON procure.grni_moves (po_id, item_id);

CREATE TABLE procure.bill_holds (
  bill_id UUID PRIMARY KEY REFERENCES accounting.bills(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lines_hash TEXT NOT NULL,
  note TEXT NOT NULL CHECK (btrim(note) <> '' AND length(note) <= 500),
  released_by UUID,
  released_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE procure.vendor_terms (
  vendor_id UUID PRIMARY KEY REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lead_days INT CHECK (lead_days BETWEEN 1 AND 365),
  notes TEXT CHECK (length(notes) <= 500),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE procure.waves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'cancelled')),
  note TEXT CHECK (length(note) <= 200),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE procure.pick_lists (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  source_type TEXT NOT NULL CONSTRAINT pick_lists_source_check CHECK (source_type IN ('invoice')),
  source_id UUID NOT NULL,
  source_ref TEXT NOT NULL,
  customer TEXT,
  ship_to TEXT CHECK (length(ship_to) <= 500),
  wave_id UUID REFERENCES procure.waves(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'picked', 'packed', 'shipped', 'cancelled')),
  carrier TEXT CHECK (length(carrier) <= 80),
  service TEXT CHECK (length(service) <= 80),
  tracking_number TEXT CHECK (length(tracking_number) <= 100),
  shipped_on DATE,
  shipped_by UUID,
  notes TEXT CHECK (length(notes) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  picked_at TIMESTAMPTZ,
  packed_at TIMESTAMPTZ,
  shipped_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE UNIQUE INDEX pick_lists_one_active ON procure.pick_lists (source_type, source_id) WHERE status <> 'cancelled';
CREATE INDEX idx_pick_lists_tenant ON procure.pick_lists (tenant_id, status, created_at DESC);

CREATE TABLE procure.pick_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pick_list_id UUID NOT NULL REFERENCES procure.pick_lists(id) ON DELETE CASCADE,
  line_no INT NOT NULL,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  description TEXT NOT NULL,
  quantity INT NOT NULL CHECK (quantity > 0),
  location_id UUID NOT NULL REFERENCES inventory.locations(id),
  bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  picked INT NOT NULL DEFAULT 0 CHECK (picked >= 0 AND picked <= quantity),
  picked_location_id UUID REFERENCES inventory.locations(id),
  moved BOOLEAN NOT NULL DEFAULT false
);
CREATE INDEX idx_pick_lines_list ON procure.pick_lines (pick_list_id, line_no);

CREATE TABLE procure.cartons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pick_list_id UUID NOT NULL REFERENCES procure.pick_lists(id) ON DELETE CASCADE,
  number INT NOT NULL CHECK (number > 0),
  weight_kg NUMERIC(10,3) NOT NULL CHECK (weight_kg > 0 AND weight_kg <= 2000),
  length_cm NUMERIC(8,1) CHECK (length_cm > 0),
  width_cm NUMERIC(8,1) CHECK (width_cm > 0),
  height_cm NUMERIC(8,1) CHECK (height_cm > 0),
  contents JSONB NOT NULL DEFAULT '[]'::jsonb,
  UNIQUE (pick_list_id, number)
);

CREATE TABLE procure.count_links (
  count_id UUID PRIMARY KEY REFERENCES inventory.counts(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  location_id UUID REFERENCES inventory.locations(id) ON DELETE CASCADE,
  bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  items INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Units sold per month before the company used Get-ly, so forecasts have history to learn from
CREATE TABLE procure.sales_history (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  -- The 1st of the month. Not enforced, because the demo reset moves every date by whole days.
  month DATE NOT NULL,
  quantity NUMERIC(14,2) NOT NULL CHECK (quantity >= 0),
  PRIMARY KEY (item_id, month)
);

CREATE TABLE procure.item_plans (
  item_id UUID PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  service_level NUMERIC(5,2) CHECK (service_level IN (80, 85, 90, 95, 97.5, 98, 99, 99.5)),
  lead_days INT CHECK (lead_days BETWEEN 1 AND 365),
  order_method TEXT NOT NULL DEFAULT 'cover' CHECK (order_method IN ('cover', 'eoq')),
  min_order_qty INT CHECK (min_order_qty > 0),
  pack_size INT CHECK (pack_size > 0),
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['settings', 'approval_rules', 'requests', 'request_lines', 'rfqs', 'rfq_lines', 'rfq_vendors', 'quotes',
    'quote_lines', 'bins', 'item_bins', 'receipts', 'receipt_lines', 'grni_moves', 'bill_holds', 'vendor_terms', 'waves',
    'pick_lists', 'pick_lines', 'cartons', 'count_links', 'sales_history', 'item_plans']
  LOOP
    EXECUTE format('ALTER TABLE procure.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON procure.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON procure.%I TO authenticated', t);
  END LOOP;
END $$;

-- ================================================================ helpers

CREATE FUNCTION procure.is_uuid(p TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT coalesce(p, '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' $$;

CREATE FUNCTION procure.ref(p_prefix TEXT, p_number INT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT p_prefix || '-' || lpad(p_number::text, 4, '0') $$;

CREATE FUNCTION procure.num(p NUMERIC)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT coalesce(trim_scale(round(p, 4))::text, '0') $$;

CREATE FUNCTION procure.my_role(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() $$;

CREATE FUNCTION procure.require_read(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r TEXT := procure.my_role(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END;
$$;

CREATE FUNCTION procure.user_name(p_user UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email)
  FROM auth.users u WHERE u.id = p_user
$$;

-- The company's settings, or the defaults when it has never saved any
CREATE FUNCTION procure.cfg(p_tenant UUID)
RETURNS procure.settings LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT s FROM procure.settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, 2, 0, true, 95, 25, 20, 14, 7, 30, now())::procure.settings)
$$;

-- z for a one-sided service level
CREATE FUNCTION procure.z(p_level NUMERIC)
RETURNS NUMERIC LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_level WHEN 80 THEN 0.8416 WHEN 85 THEN 1.0364 WHEN 90 THEN 1.2816 WHEN 95 THEN 1.6449
    WHEN 97.5 THEN 1.9600 WHEN 98 THEN 2.0537 WHEN 99 THEN 2.3263 WHEN 99.5 THEN 2.5758 ELSE 1.6449 END
$$;

-- Account an order line can use: an expense or asset account that isn't cash, receivables or depreciation
CREATE FUNCTION procure.buy_account_ok(p_tenant UUID, p_account UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = p_account AND a.tenant_id = p_tenant
    AND a.type IN ('expense', 'asset') AND a.code NOT IN ('1200', '1590') AND NOT a.is_cash AND a.is_active)
$$;

CREATE FUNCTION procure.ensure_grni_account(p_tenant UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
    VALUES (p_tenant, '2150', 'Goods Received Not Billed', 'liability', true, false)
    ON CONFLICT (tenant_id, code) DO NOTHING;
  RETURN accounting.account_by_code(p_tenant, '2150');
END;
$$;

CREATE FUNCTION procure.receiving_on(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT EXISTS (SELECT 1 FROM procure.receipts WHERE tenant_id = p_tenant) $$;

-- ================================================================ settings and approval rules

CREATE FUNCTION procure.save_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cur procure.settings := procure.cfg(p_tenant);
  v_price NUMERIC := coalesce(nullif(p_data->>'price_tolerance_pct', '')::numeric, cur.price_tolerance_pct);
  v_qty NUMERIC := coalesce(nullif(p_data->>'qty_tolerance_pct', '')::numeric, cur.qty_tolerance_pct);
  v_level NUMERIC := coalesce(nullif(p_data->>'service_level', '')::numeric, cur.service_level);
  v_cost NUMERIC := coalesce(nullif(p_data->>'order_cost', '')::numeric, cur.order_cost);
  v_hold NUMERIC := coalesce(nullif(p_data->>'holding_rate_pct', '')::numeric, cur.holding_rate_pct);
  v_lead INT := coalesce(nullif(p_data->>'default_lead_days', '')::int, cur.default_lead_days);
  v_review INT := coalesce(nullif(p_data->>'review_days', '')::int, cur.review_days);
  v_pick INT := coalesce(nullif(p_data->>'pick_days', '')::int, cur.pick_days);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_price NOT BETWEEN 0 AND 100 OR v_qty NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Tolerances are between 0 and 100 percent'; END IF;
  IF v_level NOT IN (80, 85, 90, 95, 97.5, 98, 99, 99.5) THEN RAISE EXCEPTION 'Choose a service level from the list'; END IF;
  IF v_cost < 0 THEN RAISE EXCEPTION 'The cost of placing an order can''t be negative'; END IF;
  IF v_hold <= 0 OR v_hold > 100 THEN RAISE EXCEPTION 'The holding cost is a yearly percentage between 0 and 100'; END IF;
  IF v_lead NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Lead time is between 1 and 365 days'; END IF;
  IF v_review NOT BETWEEN 1 AND 90 THEN RAISE EXCEPTION 'Review every 1 to 90 days'; END IF;
  IF v_pick NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Show invoices from the last 1 to 365 days'; END IF;
  INSERT INTO procure.settings (tenant_id, price_tolerance_pct, qty_tolerance_pct, hold_bills, service_level, order_cost,
    holding_rate_pct, default_lead_days, review_days, pick_days)
  VALUES (p_tenant, v_price, v_qty, coalesce((p_data->>'hold_bills')::boolean, cur.hold_bills), v_level, v_cost, v_hold, v_lead, v_review, v_pick)
  ON CONFLICT (tenant_id) DO UPDATE SET price_tolerance_pct = excluded.price_tolerance_pct, qty_tolerance_pct = excluded.qty_tolerance_pct,
    hold_bills = excluded.hold_bills, service_level = excluded.service_level, order_cost = excluded.order_cost,
    holding_rate_pct = excluded.holding_rate_pct, default_lead_days = excluded.default_lead_days,
    review_days = excluded.review_days, pick_days = excluded.pick_days, updated_at = now();
END;
$$;

-- Replaces the company's approval rules: [{min_amount, approver: manager|owner}]
CREATE FUNCTION procure.save_approval_rules(p_tenant UUID, p_rules JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rules) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rules) > 10 THEN
    RAISE EXCEPTION 'Add up to 10 approval rules';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rules) r
    WHERE coalesce(r->>'min_amount', '') !~ '^\d{1,12}(\.\d{1,2})?$' OR coalesce(r->>'approver', '') NOT IN ('manager', 'owner')) THEN
    RAISE EXCEPTION 'Each rule needs an amount of zero or more and who approves';
  END IF;
  IF (SELECT count(*) <> count(DISTINCT (r->>'min_amount')::numeric) FROM jsonb_array_elements(p_rules) r) THEN
    RAISE EXCEPTION 'Use each amount once';
  END IF;
  DELETE FROM procure.approval_rules WHERE tenant_id = p_tenant;
  INSERT INTO procure.approval_rules (tenant_id, min_amount, approver)
    SELECT p_tenant, (r->>'min_amount')::numeric, r->>'approver' FROM jsonb_array_elements(p_rules) r;
END;
$$;

-- ================================================================ purchase requests

-- What a set of lines does to this month's budget, account by account.
-- p_lines: [{item_id, account_id, quantity, est_price}]. p_exclude leaves a request out of "committed".
CREATE FUNCTION procure.budget_check(p_tenant UUID, p_lines JSONB, p_month DATE, p_exclude UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  m DATE := date_trunc('month', coalesce(p_month, current_date))::date;
  stock_account UUID := accounting.account_by_code(p_tenant, '1400');
  v_budget UUID;
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' THEN RETURN '[]'::json; END IF;
  SELECT b.id INTO v_budget FROM accounting.budgets b
    WHERE b.tenant_id = p_tenant AND b.fiscal_year = extract(year FROM m)::int
    ORDER BY b.created_at DESC LIMIT 1;

  WITH lines AS (
    SELECT CASE WHEN procure.is_uuid(l->>'item_id') THEN stock_account
        WHEN procure.is_uuid(l->>'account_id') THEN (l->>'account_id')::uuid END AS account_id,
      round(coalesce(CASE WHEN coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$' THEN (l->>'quantity')::numeric END, 0)
        * coalesce(CASE WHEN coalesce(l->>'est_price', '') ~ '^\d+(\.\d+)?$' THEN (l->>'est_price')::numeric END, 0), 2) AS amount
    FROM jsonb_array_elements(p_lines) l
  ), mine AS (
    SELECT account_id, sum(amount) AS amount FROM lines WHERE account_id IS NOT NULL GROUP BY 1
  ), bud AS (
    SELECT bl.account_id, sum(bl.amount) AS amount FROM accounting.budget_lines bl
    WHERE bl.budget_id = v_budget AND bl.month = extract(month FROM m)::int GROUP BY 1
  ), spent AS (
    SELECT jl.account_id, sum(jl.debit - jl.credit) AS amount
    FROM accounting.journal_lines jl JOIN accounting.journal_entries e ON e.id = jl.entry_id
    WHERE e.tenant_id = p_tenant AND e.entry_date >= m AND e.entry_date < (m + interval '1 month')::date
      AND jl.account_id IN (SELECT account_id FROM mine)
    GROUP BY 1
  ), on_orders AS (
    SELECT (l->>'account_id')::uuid AS account_id,
      sum(round((l->>'quantity')::numeric * (l->>'unit_price')::numeric * p.exchange_rate, 2)) AS amount
    FROM accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'pending', 'approved')
      AND p.order_date >= m AND p.order_date < (m + interval '1 month')::date AND procure.is_uuid(l->>'account_id')
    GROUP BY 1
  ), on_requests AS (
    SELECT rl.account_id, sum(round(rl.quantity * rl.est_price, 2)) AS amount
    FROM procure.requests r JOIN procure.request_lines rl ON rl.request_id = r.id
    WHERE r.tenant_id = p_tenant AND r.status IN ('pending', 'approved') AND r.id IS DISTINCT FROM p_exclude
      AND date_trunc('month', coalesce(r.needed_by, r.created_at::date)) = m
    GROUP BY 1
  )
  SELECT coalesce(json_agg(json_build_object(
      'account_id', mine.account_id, 'account', a.code || ' ' || a.name, 'month', m,
      'has_budget', bud.amount IS NOT NULL, 'budget', bud.amount,
      'spent', coalesce(spent.amount, 0), 'committed', coalesce(o.amount, 0) + coalesce(q.amount, 0),
      'this_request', mine.amount,
      'left', bud.amount - coalesce(spent.amount, 0) - coalesce(o.amount, 0) - coalesce(q.amount, 0) - mine.amount,
      'over', bud.amount IS NOT NULL AND bud.amount - coalesce(spent.amount, 0) - coalesce(o.amount, 0) - coalesce(q.amount, 0) - mine.amount < 0
    ) ORDER BY a.code), '[]'::json)
  INTO result
  FROM mine JOIN accounting.accounts a ON a.id = mine.account_id
  LEFT JOIN bud ON bud.account_id = mine.account_id
  LEFT JOIN spent ON spent.account_id = mine.account_id
  LEFT JOIN on_orders o ON o.account_id = mine.account_id
  LEFT JOIN on_requests q ON q.account_id = mine.account_id;
  RETURN result;
END;
$$;

CREATE FUNCTION procure.request_lines_json(p_request UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'sku', i.sku, 'unit', i.unit,
      'description', l.description, 'account_id', l.account_id, 'account', a.code || ' ' || a.name,
      'quantity', l.quantity, 'est_price', l.est_price, 'amount', round(l.quantity * l.est_price, 2),
      'vendor_id', l.vendor_id, 'vendor', v.name) ORDER BY l.line_no), '[]'::jsonb)
  FROM procure.request_lines l
  JOIN accounting.accounts a ON a.id = l.account_id
  LEFT JOIN inventory.items i ON i.id = l.item_id
  LEFT JOIN accounting.vendors v ON v.id = l.vendor_id
  WHERE l.request_id = p_request
$$;

-- Saves a draft request. p_data: {title, needed_by, cost_center_id, notes, source,
-- lines: [{item_id, description, account_id, quantity, est_price, vendor_id}]}
CREATE FUNCTION procure.save_request(p_tenant UUID, p_request UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_needed DATE;
  v_cc UUID;
  v_notes TEXT := nullif(btrim(coalesce(p_data->>'notes', '')), '');
  v_lines JSONB := p_data->'lines';
  v_source TEXT := coalesce(nullif(p_data->>'source', ''), 'manual');
  stock_account UUID := accounting.account_by_code(p_tenant, '1400');
  saved UUID := p_request;
  next_number INT;
  bad TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_title = '' THEN RAISE EXCEPTION 'Give the request a short title'; END IF;
  IF length(v_title) > 120 THEN RAISE EXCEPTION 'Keep the title under 120 characters'; END IF;
  IF length(v_notes) > 1000 THEN RAISE EXCEPTION 'Keep the notes under 1,000 characters'; END IF;
  IF v_source NOT IN ('manual', 'replenishment') THEN v_source := 'manual'; END IF;
  IF coalesce(p_data->>'needed_by', '') <> '' THEN
    IF p_data->>'needed_by' !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'Enter the date it''s needed by'; END IF;
    v_needed := (p_data->>'needed_by')::date;
  END IF;
  IF coalesce(p_data->>'cost_center_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'cost_center_id') OR NOT EXISTS (
      SELECT 1 FROM accounting.cost_centers WHERE id = (p_data->>'cost_center_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Cost centre not found';
    END IF;
    v_cc := (p_data->>'cost_center_id')::uuid;
  END IF;

  IF jsonb_typeof(v_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(v_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one line';
  END IF;
  IF jsonb_array_length(v_lines) > 200 THEN RAISE EXCEPTION 'Add up to 200 lines'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'item_id', '') <> '' AND (NOT procure.is_uuid(l->>'item_id')
      OR NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = (l->>'item_id')::uuid AND i.tenant_id = p_tenant))) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'quantity', '') !~ '^\d{1,9}(\.\d{1,2})?$' OR (l->>'quantity')::numeric <= 0) THEN
    RAISE EXCEPTION 'Each line needs a quantity above zero';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE procure.is_uuid(l->>'item_id') AND (l->>'quantity')::numeric <> trunc((l->>'quantity')::numeric)) THEN
    RAISE EXCEPTION 'Stock items need whole quantities';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'est_price', '0') !~ '^\d{1,10}(\.\d{1,4})?$') THEN
    RAISE EXCEPTION 'Each line needs an estimated price of zero or more';
  END IF;
  SELECT coalesce(nullif(btrim(l->>'description'), ''), 'line') INTO bad FROM jsonb_array_elements(v_lines) l
    WHERE NOT procure.is_uuid(l->>'item_id') AND (NOT procure.is_uuid(l->>'account_id')
      OR NOT procure.buy_account_ok(p_tenant, (l->>'account_id')::uuid) OR (l->>'account_id')::uuid = stock_account)
    LIMIT 1;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Choose an expense or asset account for "%", or pick a stock item', bad;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE NOT procure.is_uuid(l->>'item_id') AND btrim(coalesce(l->>'description', '')) = '') THEN
    RAISE EXCEPTION 'Describe each line that isn''t a stock item';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'vendor_id', '') <> '' AND (NOT procure.is_uuid(l->>'vendor_id')
      OR NOT EXISTS (SELECT 1 FROM accounting.vendors v WHERE v.id = (l->>'vendor_id')::uuid AND v.tenant_id = p_tenant))) THEN
    RAISE EXCEPTION 'Supplier not found';
  END IF;

  IF saved IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6901));
    SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.requests WHERE tenant_id = p_tenant;
    INSERT INTO procure.requests (tenant_id, number, title, needed_by, cost_center_id, notes, source, requested_by)
      VALUES (p_tenant, next_number, v_title, v_needed, v_cc, v_notes, v_source, auth.uid())
      RETURNING id INTO saved;
  ELSE
    UPDATE procure.requests SET title = v_title, needed_by = v_needed, cost_center_id = v_cc, notes = v_notes,
        status = 'draft', needs = NULL, submitted_at = NULL, decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
      WHERE id = saved AND tenant_id = p_tenant AND status IN ('draft', 'rejected');
    IF NOT FOUND THEN RAISE EXCEPTION 'Only draft or rejected requests can be changed'; END IF;
    DELETE FROM procure.request_lines WHERE request_id = saved;
  END IF;

  INSERT INTO procure.request_lines (tenant_id, request_id, line_no, item_id, description, account_id, quantity, est_price, vendor_id)
    SELECT p_tenant, saved, n::int,
      CASE WHEN procure.is_uuid(l->>'item_id') THEN (l->>'item_id')::uuid END,
      left(coalesce(nullif(btrim(l->>'description'), ''), i.name || ' (' || i.sku || ')'), 200),
      CASE WHEN procure.is_uuid(l->>'item_id') THEN stock_account ELSE (l->>'account_id')::uuid END,
      (l->>'quantity')::numeric, coalesce(nullif(l->>'est_price', '')::numeric, 0),
      CASE WHEN procure.is_uuid(l->>'vendor_id') THEN (l->>'vendor_id')::uuid END
    FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n)
    LEFT JOIN inventory.items i ON procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid;

  UPDATE procure.requests SET total = (SELECT coalesce(sum(round(quantity * est_price, 2)), 0) FROM procure.request_lines WHERE request_id = saved)
    WHERE id = saved;
  RETURN saved;
END;
$$;

-- Sends a request for approval. Under the lowest limit it is approved on the spot.
CREATE FUNCTION procure.submit_request(p_tenant UUID, p_request UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r procure.requests;
  v_needs TEXT;
  limit_amount NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM procure.requests WHERE id = p_request AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status NOT IN ('draft', 'rejected') THEN RAISE EXCEPTION 'Only draft requests can be sent for approval'; END IF;

  IF NOT EXISTS (SELECT 1 FROM procure.approval_rules WHERE tenant_id = p_tenant) THEN
    v_needs := 'manager';
  ELSE
    SELECT approver, min_amount INTO v_needs, limit_amount FROM procure.approval_rules
      WHERE tenant_id = p_tenant AND min_amount <= r.total ORDER BY min_amount DESC LIMIT 1;
  END IF;

  IF v_needs IS NULL THEN
    UPDATE procure.requests SET status = 'approved', needs = NULL, submitted_at = now(), decided_by = NULL, decided_at = now(),
        decision_note = 'Approved on its own: under the lowest approval limit', updated_at = now()
      WHERE id = r.id;
    RETURN json_build_object('status', 'approved', 'needs', NULL);
  END IF;
  UPDATE procure.requests SET status = 'pending', needs = v_needs, submitted_at = now(), decided_by = NULL, decided_at = NULL,
      decision_note = NULL, updated_at = now()
    WHERE id = r.id;
  RETURN json_build_object('status', 'pending', 'needs', v_needs);
END;
$$;

CREATE FUNCTION procure.decide_request(p_tenant UUID, p_request UUID, p_approve BOOLEAN, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r procure.requests;
  my TEXT := procure.require_read(p_tenant);
  roles TEXT[];
BEGIN
  SELECT * INTO r FROM procure.requests WHERE id = p_request AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'Only requests waiting for approval can be decided'; END IF;
  roles := CASE r.needs WHEN 'owner' THEN ARRAY['owner'] ELSE ARRAY['owner', 'admin'] END;
  IF NOT my = ANY(roles) THEN
    RAISE EXCEPTION '%', CASE r.needs WHEN 'owner' THEN 'Requests of this size need the owner to approve them'
      ELSE 'Requests of this size need an owner or admin to approve them' END;
  END IF;
  IF p_approve AND r.requested_by = auth.uid() AND EXISTS (
    SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND role = ANY(roles) AND user_id <> auth.uid()) THEN
    RAISE EXCEPTION 'Someone else must approve your own request';
  END IF;
  IF NOT p_approve AND btrim(coalesce(p_note, '')) = '' THEN
    RAISE EXCEPTION 'Say why, so whoever asked knows what to change';
  END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  UPDATE procure.requests SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), ''), updated_at = now()
    WHERE id = r.id;
END;
$$;

CREATE FUNCTION procure.cancel_request(p_tenant UUID, p_request UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE procure.requests SET status = 'cancelled', updated_at = now()
    WHERE id = p_request AND tenant_id = p_tenant AND status IN ('draft', 'pending', 'approved', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only requests that haven''t been ordered can be cancelled'; END IF;
  UPDATE procure.rfqs SET status = 'cancelled' WHERE request_id = p_request AND status = 'open';
END;
$$;

CREATE FUNCTION procure.delete_request(p_tenant UUID, p_request UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM procure.requests WHERE id = p_request AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only draft requests can be deleted. Cancel it instead.'; END IF;
END;
$$;

-- Marks a purchase order approved because the request behind it was approved
CREATE FUNCTION procure.approve_order_from(p_order UUID, p_request procure.requests)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE accounting.purchase_orders SET status = 'approved', decided_by = coalesce(p_request.decided_by, auth.uid()), decided_at = now(),
    decision_note = 'Approved on ' || procure.ref('PR', p_request.number)
  WHERE id = p_order AND status IN ('draft', 'pending');
$$;

-- Orders an approved request straight from one supplier, at the estimated prices
CREATE FUNCTION procure.order_request(p_tenant UUID, p_request UUID, p_vendor UUID, p_expected DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r procure.requests;
  order_lines JSONB;
  po UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM procure.requests WHERE id = p_request AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Only approved requests can be ordered'; END IF;
  IF EXISTS (SELECT 1 FROM procure.rfqs WHERE request_id = r.id AND status = 'open') THEN
    RAISE EXCEPTION 'This request has quotes open. Award one of them, or cancel the request for quotes first.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a supplier';
  END IF;
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', l.description, 'account_id', l.account_id,
      'quantity', CASE WHEN l.item_id IS NOT NULL THEN to_jsonb(l.quantity::bigint) ELSE to_jsonb(l.quantity) END,
      'unit_price', l.est_price, 'item_id', l.item_id, 'cost_center_id', r.cost_center_id)) ORDER BY l.line_no)
    INTO order_lines FROM procure.request_lines l WHERE l.request_id = r.id;
  po := accounting.save_purchase_order(p_tenant, NULL, p_vendor, current_date, coalesce(p_expected, r.needed_by), NULL, NULL,
    order_lines, 'From ' || procure.ref('PR', r.number) || ': ' || r.title);
  PERFORM procure.approve_order_from(po, r);
  UPDATE procure.requests SET status = 'ordered', po_id = po, updated_at = now() WHERE id = r.id;
  RETURN json_build_object('po_id', po, 'po_number', (SELECT po_number FROM accounting.purchase_orders WHERE id = po), 'status', 'approved');
END;
$$;

CREATE FUNCTION procure.request_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  my TEXT := procure.require_read(p_tenant);
  result JSON;
BEGIN
  SELECT json_build_object(
    'role', my, 'me', auth.uid(),
    'settings', (SELECT row_to_json(s) FROM procure.cfg(p_tenant) s),
    'rules', coalesce((SELECT json_agg(json_build_object('min_amount', min_amount, 'approver', approver) ORDER BY min_amount)
      FROM procure.approval_rules WHERE tenant_id = p_tenant), '[]'::json),
    'requests', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT r.id, procure.ref('PR', r.number) AS number, r.title, r.status, r.needs, r.total, r.needed_by, r.notes, r.source,
        r.cost_center_id, cc.code || ' ' || cc.name AS cost_center, r.requested_by, procure.user_name(r.requested_by) AS requested_by_name,
        r.created_at, r.submitted_at, r.decided_at, procure.user_name(r.decided_by) AS decided_by_name, r.decision_note,
        r.po_id, p.po_number, p.status AS po_status,
        (SELECT json_build_object('id', q.id, 'number', procure.ref('RFQ', q.number), 'status', q.status,
            'quotes', (SELECT count(*) FROM procure.quotes qq WHERE qq.rfq_id = q.id))
          FROM procure.rfqs q WHERE q.request_id = r.id AND q.status <> 'cancelled' ORDER BY q.created_at DESC LIMIT 1) AS rfq,
        procure.request_lines_json(r.id) AS lines,
        CASE WHEN r.status IN ('draft', 'pending', 'rejected', 'approved') THEN
          (SELECT bool_or((b->>'over')::boolean) FROM json_array_elements(procure.budget_check(p_tenant,
            (SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id, 'quantity', l.quantity, 'est_price', l.est_price))
              FROM procure.request_lines l WHERE l.request_id = r.id), coalesce(r.needed_by, r.created_at::date), r.id)) b)
        END AS over_budget
      FROM procure.requests r
      LEFT JOIN accounting.cost_centers cc ON cc.id = r.cost_center_id
      LEFT JOIN accounting.purchase_orders p ON p.id = r.po_id
      WHERE r.tenant_id = p_tenant
      ORDER BY r.created_at DESC LIMIT 300) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ================================================================ requests for quotes

-- p_data: {request_id, title, due_date, notes, vendors: [uuid], lines: [{item_id, description, account_id, quantity}]}
-- From a request, its lines are copied and lines in p_data are ignored.
CREATE FUNCTION procure.create_rfq(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r procure.requests;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_due DATE;
  v_vendors JSONB := p_data->'vendors';
  v_lines JSONB := p_data->'lines';
  stock_account UUID := accounting.account_by_code(p_tenant, '1400');
  next_number INT;
  saved UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF procure.is_uuid(p_data->>'request_id') THEN
    SELECT * INTO r FROM procure.requests WHERE id = (p_data->>'request_id')::uuid AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF r.status <> 'approved' THEN RAISE EXCEPTION 'Ask for quotes once the request is approved'; END IF;
    IF EXISTS (SELECT 1 FROM procure.rfqs WHERE request_id = r.id AND status = 'open') THEN
      RAISE EXCEPTION 'This request already has a request for quotes open';
    END IF;
    IF v_title = '' THEN v_title := r.title; END IF;
  END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the request for quotes a title'; END IF;
  IF length(v_title) > 120 THEN RAISE EXCEPTION 'Keep the title under 120 characters'; END IF;
  IF coalesce(p_data->>'due_date', '') <> '' THEN
    IF p_data->>'due_date' !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'Enter when quotes are due'; END IF;
    v_due := (p_data->>'due_date')::date;
  END IF;
  IF jsonb_typeof(v_vendors) IS DISTINCT FROM 'array' OR jsonb_array_length(v_vendors) = 0 THEN
    RAISE EXCEPTION 'Choose at least one supplier to ask';
  END IF;
  IF jsonb_array_length(v_vendors) > 20 THEN RAISE EXCEPTION 'Ask up to 20 suppliers at a time'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_vendors) v WHERE NOT procure.is_uuid(v)
      OR NOT EXISTS (SELECT 1 FROM accounting.vendors x WHERE x.id = v::uuid AND x.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Supplier not found';
  END IF;
  IF r.id IS NULL THEN
    IF jsonb_typeof(v_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Add at least one line'; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'quantity', '') !~ '^\d{1,9}(\.\d{1,2})?$' OR (l->>'quantity')::numeric <= 0) THEN
      RAISE EXCEPTION 'Each line needs a quantity above zero';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE (procure.is_uuid(l->>'item_id')
        AND NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = (l->>'item_id')::uuid AND i.tenant_id = p_tenant))
        OR (NOT procure.is_uuid(l->>'item_id') AND (NOT procure.is_uuid(l->>'account_id') OR NOT procure.buy_account_ok(p_tenant, (l->>'account_id')::uuid)
          OR (l->>'account_id')::uuid = stock_account OR btrim(coalesce(l->>'description', '')) = ''))) THEN
      RAISE EXCEPTION 'Each line needs a stock item, or a description and an expense or asset account';
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6902));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.rfqs WHERE tenant_id = p_tenant;
  INSERT INTO procure.rfqs (tenant_id, number, request_id, title, due_date, notes, created_by)
    VALUES (p_tenant, next_number, r.id, v_title, v_due, nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO saved;

  IF r.id IS NOT NULL THEN
    INSERT INTO procure.rfq_lines (tenant_id, rfq_id, line_no, item_id, description, account_id, quantity)
      SELECT p_tenant, saved, line_no, item_id, description, account_id, quantity FROM procure.request_lines WHERE request_id = r.id;
  ELSE
    INSERT INTO procure.rfq_lines (tenant_id, rfq_id, line_no, item_id, description, account_id, quantity)
      SELECT p_tenant, saved, n::int, CASE WHEN procure.is_uuid(l->>'item_id') THEN (l->>'item_id')::uuid END,
        left(coalesce(nullif(btrim(l->>'description'), ''), i.name || ' (' || i.sku || ')'), 200),
        CASE WHEN procure.is_uuid(l->>'item_id') THEN stock_account ELSE (l->>'account_id')::uuid END, (l->>'quantity')::numeric
      FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n)
      LEFT JOIN inventory.items i ON procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid;
    IF EXISTS (SELECT 1 FROM procure.rfq_lines WHERE rfq_id = saved AND item_id IS NOT NULL AND quantity <> trunc(quantity)) THEN
      RAISE EXCEPTION 'Stock items need whole quantities';
    END IF;
  END IF;
  INSERT INTO procure.rfq_vendors (tenant_id, rfq_id, vendor_id)
    SELECT DISTINCT p_tenant, saved, v::uuid FROM jsonb_array_elements_text(v_vendors) v;
  RETURN saved;
END;
$$;

-- Enters or replaces a supplier's quote. p_data: {quote_ref, received_on, valid_until, lead_days, notes,
-- prices: [{rfq_line_id, unit_price}]}. A line left out wasn't quoted.
CREATE FUNCTION procure.save_quote(p_tenant UUID, p_rfq UUID, p_vendor UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q procure.rfqs;
  saved UUID;
  v_received DATE := coalesce(nullif(p_data->>'received_on', '')::date, current_date);
  v_valid DATE := nullif(p_data->>'valid_until', '')::date;
  v_lead INT := nullif(p_data->>'lead_days', '')::int;
  v_prices JSONB := p_data->'prices';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM procure.rfqs WHERE id = p_rfq AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF q.status <> 'open' THEN RAISE EXCEPTION 'This request for quotes is closed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF v_received > current_date THEN RAISE EXCEPTION 'The date received can''t be in the future'; END IF;
  IF v_valid IS NOT NULL AND v_valid < v_received THEN RAISE EXCEPTION 'A quote can''t expire before it arrived'; END IF;
  IF v_lead IS NOT NULL AND v_lead NOT BETWEEN 0 AND 365 THEN RAISE EXCEPTION 'Delivery time is between 0 and 365 days'; END IF;
  IF length(p_data->>'quote_ref') > 60 THEN RAISE EXCEPTION 'Keep the quote reference under 60 characters'; END IF;
  IF jsonb_typeof(v_prices) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Enter at least one price'; END IF;
  v_prices := (SELECT coalesce(jsonb_agg(p), '[]'::jsonb) FROM jsonb_array_elements(v_prices) p WHERE coalesce(p->>'unit_price', '') <> '');
  IF jsonb_array_length(v_prices) = 0 THEN RAISE EXCEPTION 'Enter at least one price'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_prices) p WHERE p->>'unit_price' !~ '^\d{1,10}(\.\d{1,4})?$'
      OR NOT procure.is_uuid(p->>'rfq_line_id')
      OR NOT EXISTS (SELECT 1 FROM procure.rfq_lines l WHERE l.id = (p->>'rfq_line_id')::uuid AND l.rfq_id = q.id)) THEN
    RAISE EXCEPTION 'Each price is zero or more, for a line on this request';
  END IF;

  INSERT INTO procure.quotes (tenant_id, rfq_id, vendor_id, quote_ref, received_on, valid_until, lead_days, notes)
    VALUES (p_tenant, q.id, p_vendor, nullif(btrim(coalesce(p_data->>'quote_ref', '')), ''), v_received, v_valid, v_lead,
      nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    ON CONFLICT (rfq_id, vendor_id) DO UPDATE SET quote_ref = excluded.quote_ref, received_on = excluded.received_on,
      valid_until = excluded.valid_until, lead_days = excluded.lead_days, notes = excluded.notes
    RETURNING id INTO saved;
  DELETE FROM procure.quote_lines WHERE quote_id = saved;
  INSERT INTO procure.quote_lines (tenant_id, quote_id, rfq_line_id, unit_price)
    SELECT DISTINCT ON ((p->>'rfq_line_id')::uuid) p_tenant, saved, (p->>'rfq_line_id')::uuid, (p->>'unit_price')::numeric
    FROM jsonb_array_elements(v_prices) p;
  UPDATE procure.quotes SET
      total = (SELECT coalesce(sum(round(l.quantity * ql.unit_price, 2)), 0) FROM procure.quote_lines ql JOIN procure.rfq_lines l ON l.id = ql.rfq_line_id WHERE ql.quote_id = saved),
      complete = NOT EXISTS (SELECT 1 FROM procure.rfq_lines l WHERE l.rfq_id = q.id
        AND NOT EXISTS (SELECT 1 FROM procure.quote_lines ql WHERE ql.quote_id = saved AND ql.rfq_line_id = l.id))
    WHERE id = saved;
  INSERT INTO procure.rfq_vendors (tenant_id, rfq_id, vendor_id) VALUES (p_tenant, q.id, p_vendor) ON CONFLICT DO NOTHING;
  RETURN saved;
END;
$$;

CREATE FUNCTION procure.delete_quote(p_tenant UUID, p_quote UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM procure.quotes q USING procure.rfqs r
    WHERE q.id = p_quote AND q.tenant_id = p_tenant AND r.id = q.rfq_id AND r.status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only quotes on an open request can be removed'; END IF;
END;
$$;

-- Awards a quote: makes the purchase order at the quoted prices
CREATE FUNCTION procure.award_rfq(p_tenant UUID, p_rfq UUID, p_quote UUID, p_expected DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q procure.rfqs;
  qt procure.quotes;
  r procure.requests;
  order_lines JSONB;
  po UUID;
  v_status TEXT;
  tol NUMERIC := (procure.cfg(p_tenant)).price_tolerance_pct;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM procure.rfqs WHERE id = p_rfq AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF q.status <> 'open' THEN RAISE EXCEPTION 'This request for quotes is already closed'; END IF;
  SELECT * INTO qt FROM procure.quotes WHERE id = p_quote AND rfq_id = q.id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF NOT qt.complete THEN
    RAISE EXCEPTION 'This quote doesn''t price every line. Ask the supplier for a full quote, or award another one.';
  END IF;
  IF qt.valid_until IS NOT NULL AND qt.valid_until < current_date THEN
    RAISE EXCEPTION 'This quote expired on %. Ask the supplier to confirm the prices first.', to_char(qt.valid_until, 'FMDD Mon YYYY');
  END IF;
  IF q.request_id IS NOT NULL THEN
    SELECT * INTO r FROM procure.requests WHERE id = q.request_id FOR UPDATE;
  END IF;

  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', l.description, 'account_id', l.account_id,
      'quantity', CASE WHEN l.item_id IS NOT NULL THEN to_jsonb(l.quantity::bigint) ELSE to_jsonb(l.quantity) END,
      'unit_price', ql.unit_price, 'item_id', l.item_id, 'cost_center_id', r.cost_center_id)) ORDER BY l.line_no)
    INTO order_lines
    FROM procure.rfq_lines l JOIN procure.quote_lines ql ON ql.rfq_line_id = l.id AND ql.quote_id = qt.id
    WHERE l.rfq_id = q.id;
  po := accounting.save_purchase_order(p_tenant, NULL, qt.vendor_id, current_date,
    coalesce(p_expected, current_date + coalesce(qt.lead_days, 0), r.needed_by), NULL, NULL, order_lines,
    'From ' || procure.ref('RFQ', q.number) || coalesce(', quote ' || qt.quote_ref, '') || ': ' || q.title);

  IF r.id IS NOT NULL AND r.status = 'approved' AND qt.total <= round(r.total * (1 + tol / 100), 2) THEN
    PERFORM procure.approve_order_from(po, r);
    v_status := 'approved';
  ELSE
    PERFORM accounting.submit_purchase_order(p_tenant, po);
    v_status := 'pending';
  END IF;
  UPDATE procure.rfqs SET status = 'awarded', awarded_quote_id = qt.id, po_id = po WHERE id = q.id;
  IF r.id IS NOT NULL THEN
    UPDATE procure.requests SET status = 'ordered', po_id = po, updated_at = now() WHERE id = r.id;
  END IF;
  RETURN json_build_object('po_id', po, 'po_number', (SELECT po_number FROM accounting.purchase_orders WHERE id = po), 'status', v_status);
END;
$$;

CREATE FUNCTION procure.cancel_rfq(p_tenant UUID, p_rfq UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE procure.rfqs SET status = 'cancelled' WHERE id = p_rfq AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only open requests for quotes can be cancelled'; END IF;
END;
$$;

CREATE FUNCTION procure.rfq_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT coalesce(json_agg(x ORDER BY x.status = 'open' DESC, x.created_at DESC), '[]'::json) INTO result FROM (
    SELECT q.id, procure.ref('RFQ', q.number) AS number, q.title, q.status, q.due_date, q.notes, q.created_at,
      q.request_id, (SELECT procure.ref('PR', r.number) FROM procure.requests r WHERE r.id = q.request_id) AS request_number,
      (SELECT r.total FROM procure.requests r WHERE r.id = q.request_id) AS request_total,
      q.awarded_quote_id, q.po_id, p.po_number,
      (SELECT coalesce(json_agg(json_build_object('id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'sku', i.sku, 'unit', i.unit,
          'description', l.description, 'quantity', l.quantity) ORDER BY l.line_no), '[]'::json)
        FROM procure.rfq_lines l LEFT JOIN inventory.items i ON i.id = l.item_id WHERE l.rfq_id = q.id) AS lines,
      (SELECT coalesce(json_agg(json_build_object('vendor_id', v.id, 'vendor', v.name, 'email', v.email,
          'quote', (SELECT json_build_object('id', qt.id, 'quote_ref', qt.quote_ref, 'received_on', qt.received_on, 'valid_until', qt.valid_until,
              'lead_days', qt.lead_days, 'notes', qt.notes, 'total', qt.total, 'complete', qt.complete,
              'expired', qt.valid_until IS NOT NULL AND qt.valid_until < current_date,
              'prices', (SELECT coalesce(json_object_agg(ql.rfq_line_id, ql.unit_price), '{}'::json) FROM procure.quote_lines ql WHERE ql.quote_id = qt.id))
            FROM procure.quotes qt WHERE qt.rfq_id = q.id AND qt.vendor_id = v.id)
        ) ORDER BY v.name), '[]'::json)
        FROM procure.rfq_vendors rv JOIN accounting.vendors v ON v.id = rv.vendor_id WHERE rv.rfq_id = q.id) AS vendors,
      (SELECT qt.id FROM procure.quotes qt WHERE qt.rfq_id = q.id AND qt.complete
          AND (qt.valid_until IS NULL OR qt.valid_until >= current_date) ORDER BY qt.total, qt.lead_days NULLS LAST LIMIT 1) AS best_quote_id
    FROM procure.rfqs q LEFT JOIN accounting.purchase_orders p ON p.id = q.po_id
    WHERE q.tenant_id = p_tenant
    ORDER BY q.created_at DESC LIMIT 200
  ) x;
  RETURN result;
END;
$$;

-- ================================================================ goods receipts and received-not-billed stock

-- Keeps received-not-billed stock for one order line item at max(accepted - billed, 0).
-- Up: on the shelf at the order price (Dr 1400, Cr 2150). Down: off at the value it came in at (Dr 2150, Cr 1400).
CREATE FUNCTION procure.sync_grni(p_tenant UUID, p_po UUID, p_item UUID, p_location UUID, p_receipt UUID, p_bill UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  po accounting.purchase_orders;
  accepted NUMERIC;
  billed NUMERIC;
  held INT;
  held_value NUMERIC;
  target INT;
  qty INT;
  unit NUMERIC;
  amount NUMERIC;
  place UUID;
  moved inventory.movements;
  entry UUID;
  item_name TEXT;
  label TEXT;
BEGIN
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN; END IF;
  SELECT coalesce(sum(rl.quantity - rl.rejected), 0) INTO accepted
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
    WHERE rc.po_id = p_po AND rl.item_id = p_item;
  SELECT coalesce(sum((l->>'quantity')::numeric), 0) INTO billed
    FROM accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.po_id = p_po AND b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid') AND l->>'item_id' = p_item::text;
  SELECT coalesce(sum(quantity), 0), coalesce(sum(cost), 0) INTO held, held_value
    FROM procure.grni_moves WHERE po_id = p_po AND item_id = p_item;
  target := greatest(accepted - billed, 0)::int;
  IF target = held THEN RETURN; END IF;

  PERFORM procure.ensure_grni_account(p_tenant);
  SELECT name INTO item_name FROM inventory.items WHERE id = p_item;
  place := coalesce(p_location, (
    SELECT rc.location_id FROM procure.receipts rc JOIN procure.receipt_lines rl ON rl.receipt_id = rc.id
    WHERE rc.po_id = p_po AND rl.item_id = p_item ORDER BY rc.created_at DESC LIMIT 1));

  IF target > held THEN
    qty := target - held;
    SELECT sum((l->>'quantity')::numeric * (l->>'unit_price')::numeric) / nullif(sum((l->>'quantity')::numeric), 0) INTO unit
      FROM jsonb_array_elements(po.line_items) l WHERE l->>'item_id' = p_item::text;
    amount := round(qty * coalesce(unit, 0) * po.exchange_rate, 2);
    label := 'Received on ' || coalesce((SELECT procure.ref('GR', number) FROM procure.receipts WHERE id = p_receipt), po.po_number)
      || ' (' || po.po_number || ')';
    moved := inventory.move_stock_at(p_tenant, p_item, place, qty, amount, label, NULL, NULL, NULL);
    IF amount <> 0 THEN
      entry := accounting.insert_entry(p_tenant, current_date, 'Goods received not billed: ' || item_name || ', ' || po.po_number,
        'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '1400', '2150', amount));
    END IF;
    INSERT INTO procure.grni_moves (tenant_id, po_id, item_id, quantity, cost, receipt_id, bill_id, movement_id, entry_id)
      VALUES (p_tenant, p_po, p_item, qty, amount, p_receipt, p_bill, moved.id, entry);
  ELSE
    qty := held - target;
    amount := CASE WHEN target = 0 THEN held_value ELSE round(held_value * qty / held, 2) END;
    label := CASE WHEN p_bill IS NOT NULL THEN 'Billed on ' || coalesce((SELECT bill_number FROM accounting.bills WHERE id = p_bill), 'a bill')
      ELSE 'Receipt corrected' END || ' (' || po.po_number || ')';
    moved := inventory.take_stock(p_tenant, p_item, qty, -amount, label, NULL, NULL, place, NULL);
    IF amount <> 0 THEN
      entry := accounting.insert_entry(p_tenant, current_date, 'Billed, no longer received not billed: ' || item_name || ', ' || po.po_number,
        'stock_adjustment', moved.id, NULL, accounting.transfer_lines(p_tenant, '2150', '1400', amount));
    END IF;
    INSERT INTO procure.grni_moves (tenant_id, po_id, item_id, quantity, cost, receipt_id, bill_id, movement_id, entry_id)
      VALUES (p_tenant, p_po, p_item, -qty, -amount, p_receipt, p_bill, moved.id, entry);
  END IF;
END;
$$;

-- Bills on an order that has receipts: after the bill's own stock moves, settle received-not-billed stock
CREATE FUNCTION procure.on_bill_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  it RECORD;
BEGIN
  IF NEW.po_id IS NULL THEN RETURN NULL; END IF;
  IF TG_OP = 'UPDATE' AND NEW.status IS NOT DISTINCT FROM OLD.status AND NEW.line_items = OLD.line_items THEN RETURN NULL; END IF;
  IF NOT EXISTS (SELECT 1 FROM procure.receipts WHERE po_id = NEW.po_id) THEN RETURN NULL; END IF;
  FOR it IN
    SELECT DISTINCT rl.item_id FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
    WHERE rc.po_id = NEW.po_id AND rl.item_id IS NOT NULL ORDER BY 1
  LOOP
    PERFORM procure.sync_grni(NEW.tenant_id, NEW.po_id, it.item_id, NULL, NULL, NEW.id);
  END LOOP;
  RETURN NULL;
END;
$$;
CREATE TRIGGER zz_procure_grni AFTER INSERT OR UPDATE ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION procure.on_bill_change();

-- One order's lines with what was received and billed. p_bill and p_lines add a draft bill's lines
-- (in place of what's stored for it) so it can be checked before it posts.
CREATE FUNCTION procure.match_rows(p_tenant UUID, p_po UUID, p_bill UUID, p_lines JSONB)
RETURNS TABLE (match_key TEXT, item_id UUID, description TEXT, stock BOOLEAN, ordered NUMERIC, po_amount NUMERIC, po_price NUMERIC,
  received NUMERIC, rejected NUMERIC, billed NUMERIC, billed_amount NUMERIC, bill_price NUMERIC, on_this_bill BOOLEAN,
  over_received BOOLEAN, over_ordered BOOLEAN, price_over BOOLEAN, price_diff_pct NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH s AS (SELECT * FROM procure.cfg(p_tenant)),
  po AS (SELECT * FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant),
  pol AS (
    SELECT coalesce(nullif(l->>'item_id', ''), 'line:' || lower(btrim(coalesce(l->>'description', '')))) AS k,
      nullif(l->>'item_id', '')::uuid AS item_id, l->>'description' AS description, n,
      (l->>'quantity')::numeric AS q, round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2) AS amt
    FROM po, jsonb_array_elements(po.line_items) WITH ORDINALITY x(l, n)
  ),
  ord AS (
    SELECT k, (array_agg(item_id ORDER BY n))[1] AS item_id, (array_agg(description ORDER BY n))[1] AS description, min(n) AS n,
      sum(q) AS q, sum(amt) AS amt
    FROM pol GROUP BY k
  ),
  rec AS (
    SELECT coalesce(rl.item_id::text, 'line:' || lower(btrim(coalesce(rl.description, '')))) AS k, sum(rl.quantity) AS q, sum(rl.rejected) AS rej
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
    WHERE rc.po_id = p_po GROUP BY 1
  ),
  bl AS (
    SELECT false AS mine, l FROM accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.po_id = p_po AND b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid') AND b.id IS DISTINCT FROM p_bill
    UNION ALL
    SELECT true, l FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_lines) = 'array' THEN p_lines ELSE '[]'::jsonb END) l
  ),
  bil AS (
    SELECT coalesce(nullif(l->>'item_id', ''), 'line:' || lower(btrim(coalesce(l->>'description', '')))) AS k,
      sum(CASE WHEN coalesce(l->>'item_id', '') <> '' THEN (l->>'quantity')::numeric END) AS q,
      sum(round((l->>'amount')::numeric, 2)) AS amt, bool_or(mine) AS mine
    FROM bl GROUP BY 1
  )
  SELECT o.k, o.item_id, o.description, o.item_id IS NOT NULL, o.q, o.amt, round(o.amt / nullif(o.q, 0), 4),
    coalesce(r.q, 0) - coalesce(r.rej, 0), coalesce(r.rej, 0), coalesce(b.q, 0), coalesce(b.amt, 0), round(b.amt / nullif(b.q, 0), 4),
    coalesce(b.mine, false),
    o.item_id IS NOT NULL AND coalesce(b.q, 0) > (coalesce(r.q, 0) - coalesce(r.rej, 0)) * (1 + s.qty_tolerance_pct / 100),
    o.item_id IS NOT NULL AND coalesce(b.q, 0) > o.q * (1 + s.qty_tolerance_pct / 100),
    CASE WHEN o.item_id IS NOT NULL THEN coalesce(b.q, 0) > 0 AND b.amt / b.q > (o.amt / nullif(o.q, 0)) * (1 + s.price_tolerance_pct / 100) + 0.00005
      ELSE coalesce(b.amt, 0) > o.amt * (1 + s.price_tolerance_pct / 100) + 0.005 END,
    CASE WHEN o.item_id IS NOT NULL AND coalesce(b.q, 0) > 0 AND o.amt > 0 THEN round(((b.amt / b.q) / (o.amt / o.q) - 1) * 100, 2)
      WHEN o.item_id IS NULL AND o.amt > 0 AND b.amt IS NOT NULL THEN round((b.amt / o.amt - 1) * 100, 2) END
  FROM ord o CROSS JOIN s
  LEFT JOIN rec r ON r.k = o.k
  LEFT JOIN bil b ON b.k = o.k
  ORDER BY o.n
$$;

-- Why a bill doesn't match its order and receipts, in plain words. Empty when it matches.
CREATE FUNCTION procure.bill_exceptions(p_tenant UUID, p_bill UUID, p_lines JSONB DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b accounting.bills;
  po accounting.purchase_orders;
  listed JSONB;
  extra JSONB;
BEGIN
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND OR b.po_id IS NULL THEN RETURN '[]'::jsonb; END IF;
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = b.po_id;
  SELECT coalesce(jsonb_agg(e ORDER BY e->>'kind'), '[]'::jsonb) INTO listed FROM (
    SELECT jsonb_build_object('kind', 'received', 'item', m.description, 'message',
      m.description || ': billed for ' || procure.num(m.billed) || CASE WHEN m.received = 0 THEN ' but nothing has been received yet'
        ELSE ' but only ' || procure.num(m.received) || ' received' END) AS e
    FROM procure.match_rows(p_tenant, b.po_id, b.id, coalesce(p_lines, b.line_items)) m WHERE m.on_this_bill AND m.over_received
    UNION ALL
    SELECT jsonb_build_object('kind', 'ordered', 'item', m.description, 'message',
      m.description || ': billed for ' || procure.num(m.billed) || ' but ' || procure.num(m.ordered) || ' ordered')
    FROM procure.match_rows(p_tenant, b.po_id, b.id, coalesce(p_lines, b.line_items)) m WHERE m.on_this_bill AND m.over_ordered AND NOT m.over_received
    UNION ALL
    SELECT jsonb_build_object('kind', 'price', 'item', m.description, 'message',
      m.description || CASE WHEN m.stock THEN ': billed at ' || procure.num(m.bill_price) || ' each, ' || procure.num(m.price_diff_pct)
          || '% over the order price of ' || procure.num(m.po_price)
        ELSE ': billed ' || procure.num(m.billed_amount) || ', ' || procure.num(m.price_diff_pct) || '% over the ' || procure.num(m.po_amount) || ' ordered' END)
    FROM procure.match_rows(p_tenant, b.po_id, b.id, coalesce(p_lines, b.line_items)) m WHERE m.on_this_bill AND m.price_over
  ) x;
  -- Lines on the bill that aren't on the order at all
  SELECT coalesce(jsonb_agg(jsonb_build_object('kind', 'extra', 'item', l->>'description', 'message',
      coalesce(nullif(l->>'description', ''), 'A line') || ': not on ' || po.po_number)), '[]'::jsonb)
    INTO extra
    FROM jsonb_array_elements(coalesce(p_lines, b.line_items)) l
    WHERE NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements(po.line_items) o
      WHERE (coalesce(l->>'item_id', '') <> '' AND o->>'item_id' = l->>'item_id')
        OR (coalesce(l->>'item_id', '') = '' AND coalesce(o->>'item_id', '') = ''
          AND lower(btrim(coalesce(o->>'description', ''))) = lower(btrim(coalesce(l->>'description', '')))));
  RETURN listed || extra;
END;
$$;

-- A draft bill on an order that doesn't match can't be approved until a manager releases it
CREATE FUNCTION procure.check_bill_hold()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  problems JSONB;
BEGIN
  IF OLD.status <> 'draft' OR NEW.status IN ('draft', 'void') OR NEW.po_id IS NULL THEN RETURN NEW; END IF;
  IF NOT (procure.cfg(NEW.tenant_id)).hold_bills OR NOT procure.receiving_on(NEW.tenant_id) THEN RETURN NEW; END IF;
  IF EXISTS (SELECT 1 FROM procure.bill_holds h WHERE h.bill_id = NEW.id AND h.lines_hash = md5(NEW.line_items::text)) THEN RETURN NEW; END IF;
  problems := procure.bill_exceptions(NEW.tenant_id, NEW.id, NEW.line_items);
  IF jsonb_array_length(problems) > 0 THEN
    RAISE EXCEPTION '% is on hold because it doesn''t match % and what was received (%). An owner or admin can release it under Inventory, Three-way match.',
      NEW.bill_number, (SELECT po_number FROM accounting.purchase_orders WHERE id = NEW.po_id), problems->0->>'message';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER zz_procure_hold BEFORE UPDATE ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION procure.check_bill_hold();

CREATE FUNCTION procure.release_bill(p_tenant UUID, p_bill UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b accounting.bills;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status <> 'draft' THEN RAISE EXCEPTION 'Only draft bills are held'; END IF;
  IF btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Say why it''s fine to pay this bill as it is'; END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  INSERT INTO procure.bill_holds (bill_id, tenant_id, lines_hash, note, released_by)
    VALUES (b.id, p_tenant, md5(b.line_items::text), btrim(p_note), auth.uid())
    ON CONFLICT (bill_id) DO UPDATE SET lines_hash = excluded.lines_hash, note = excluded.note, released_by = excluded.released_by, released_at = now();
END;
$$;

CREATE FUNCTION procure.po_lines_json(p_po UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('po_line', n, 'item_id', nullif(l->>'item_id', ''), 'sku', i.sku, 'unit', i.unit,
      'description', l->>'description', 'quantity', (l->>'quantity')::numeric, 'unit_price', (l->>'unit_price')::numeric,
      'received', coalesce(r.q, 0), 'rejected', coalesce(r.rej, 0),
      'outstanding', greatest((l->>'quantity')::numeric - coalesce(r.q, 0) + coalesce(r.rej, 0), 0),
      'home_bin', (SELECT ib.bin_id FROM procure.item_bins ib WHERE ib.item_id = i.id AND ib.location_id = (SELECT ml.id FROM inventory.locations ml WHERE ml.tenant_id = p.tenant_id AND ml.is_main)))
    ORDER BY n), '[]'::jsonb)
  FROM accounting.purchase_orders p
  CROSS JOIN LATERAL jsonb_array_elements(p.line_items) WITH ORDINALITY x(l, n)
  LEFT JOIN inventory.items i ON procure.is_uuid(l->>'item_id') AND i.id = (l->>'item_id')::uuid
  LEFT JOIN LATERAL (
    SELECT sum(rl.quantity) AS q, sum(rl.rejected) AS rej FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
    WHERE rc.po_id = p.id AND rl.po_line = n
  ) r ON true
  WHERE p.id = p_po
$$;

-- Records a delivery. p_data: {location_id, received_on, delivery_ref, notes,
-- lines: [{po_line, quantity, rejected, reject_reason, bin_id}]}
CREATE FUNCTION procure.receive(p_tenant UUID, p_po UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  po accounting.purchase_orders;
  place inventory.locations;
  v_date DATE := coalesce(nullif(p_data->>'received_on', '')::date, current_date);
  v_lines JSONB := p_data->'lines';
  tol NUMERIC := (procure.cfg(p_tenant)).qty_tolerance_pct;
  next_number INT;
  saved UUID;
  over RECORD;
  it RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO po FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF po.status NOT IN ('approved', 'billed') THEN RAISE EXCEPTION 'Only approved orders can be received'; END IF;
  SELECT * INTO place FROM inventory.locations
    WHERE id = CASE WHEN procure.is_uuid(p_data->>'location_id') THEN (p_data->>'location_id')::uuid ELSE inventory.main_location(p_tenant) END
      AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the goods arrived'; END IF;
  IF NOT place.active THEN RAISE EXCEPTION '% is archived', place.name; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The receipt date can''t be in the future'; END IF;
  IF v_date < po.order_date THEN RAISE EXCEPTION 'Goods can''t arrive before the order date'; END IF;
  IF length(p_data->>'delivery_ref') > 60 THEN RAISE EXCEPTION 'Keep the delivery note number under 60 characters'; END IF;
  IF length(p_data->>'notes') > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;
  IF jsonb_typeof(v_lines) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Enter what arrived'; END IF;
  v_lines := (SELECT coalesce(jsonb_agg(l), '[]'::jsonb) FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(nullif(l->>'quantity', ''), '0') <> '0' OR coalesce(nullif(l->>'rejected', ''), '0') <> '0');
  IF jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Enter how many arrived on at least one line'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(l->>'po_line', '') !~ '^\d{1,4}$' OR (l->>'po_line')::int NOT BETWEEN 1 AND jsonb_array_length(po.line_items)) THEN
    RAISE EXCEPTION 'That line isn''t on %', po.po_number;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(nullif(l->>'quantity', ''), '0') !~ '^\d{1,9}(\.\d{1,2})?$' OR coalesce(nullif(l->>'rejected', ''), '0') !~ '^\d{1,9}(\.\d{1,2})?$'
      OR coalesce(nullif(l->>'rejected', ''), '0')::numeric > coalesce(nullif(l->>'quantity', ''), '0')::numeric) THEN
    RAISE EXCEPTION 'Quantities are zero or more, and you can''t reject more than arrived';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE procure.is_uuid(po.line_items->((l->>'po_line')::int - 1)->>'item_id')
      AND (coalesce(nullif(l->>'quantity', ''), '0')::numeric <> trunc(coalesce(nullif(l->>'quantity', ''), '0')::numeric)
        OR coalesce(nullif(l->>'rejected', ''), '0')::numeric <> trunc(coalesce(nullif(l->>'rejected', ''), '0')::numeric))) THEN
    RAISE EXCEPTION 'Stock items need whole quantities';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE coalesce(l->>'bin_id', '') <> ''
    AND (NOT procure.is_uuid(l->>'bin_id') OR NOT EXISTS (SELECT 1 FROM procure.bins b WHERE b.id = (l->>'bin_id')::uuid AND b.location_id = place.id))) THEN
    RAISE EXCEPTION 'That bin isn''t in %', place.name;
  END IF;

  -- Not more than ordered (plus the quantity tolerance)
  SELECT o.l->>'description' AS description, (o.l->>'quantity')::numeric AS ordered, coalesce(done.q, 0) AS prior, sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric - coalesce(nullif(x->>'rejected', ''), '0')::numeric) AS adding
    INTO over
    FROM jsonb_array_elements(v_lines) x
    JOIN LATERAL (SELECT po.line_items->((x->>'po_line')::int - 1) AS l) o ON true
    LEFT JOIN LATERAL (SELECT sum(rl.quantity - rl.rejected) AS q FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
      WHERE rc.po_id = po.id AND rl.po_line = (x->>'po_line')::int) done ON true
    GROUP BY (x->>'po_line')::int, o.l, done.q
    HAVING coalesce(done.q, 0) + sum(coalesce(nullif(x->>'quantity', ''), '0')::numeric - coalesce(nullif(x->>'rejected', ''), '0')::numeric)
      > (o.l->>'quantity')::numeric * (1 + tol / 100)
    LIMIT 1;
  IF over.description IS NOT NULL THEN
    RAISE EXCEPTION '%: that would be % received, but % ordered on %', over.description, procure.num(over.prior + over.adding),
      procure.num(over.ordered), po.po_number;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6903));
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.receipts WHERE tenant_id = p_tenant;
  INSERT INTO procure.receipts (tenant_id, number, po_id, location_id, received_on, delivery_ref, notes, received_by)
    VALUES (p_tenant, next_number, po.id, place.id, v_date, nullif(btrim(coalesce(p_data->>'delivery_ref', '')), ''),
      nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING id INTO saved;
  INSERT INTO procure.receipt_lines (tenant_id, receipt_id, po_line, item_id, description, quantity, rejected, reject_reason, bin_id)
    SELECT p_tenant, saved, (x->>'po_line')::int,
      CASE WHEN procure.is_uuid(o->>'item_id') THEN (o->>'item_id')::uuid END, o->>'description',
      coalesce(nullif(x->>'quantity', ''), '0')::numeric, coalesce(nullif(x->>'rejected', ''), '0')::numeric,
      nullif(btrim(coalesce(x->>'reject_reason', '')), ''),
      CASE WHEN procure.is_uuid(x->>'bin_id') THEN (x->>'bin_id')::uuid END
    FROM jsonb_array_elements(v_lines) x, LATERAL (SELECT po.line_items->((x->>'po_line')::int - 1) AS o) ol;

  -- A bin given on receipt becomes the item's home bin there if it has none
  INSERT INTO procure.item_bins (tenant_id, item_id, location_id, bin_id)
    SELECT DISTINCT ON (rl.item_id) p_tenant, rl.item_id, place.id, rl.bin_id FROM procure.receipt_lines rl
    WHERE rl.receipt_id = saved AND rl.item_id IS NOT NULL AND rl.bin_id IS NOT NULL
    ON CONFLICT (item_id, location_id) DO NOTHING;

  FOR it IN SELECT DISTINCT item_id FROM procure.receipt_lines WHERE receipt_id = saved AND item_id IS NOT NULL ORDER BY 1 LOOP
    PERFORM procure.sync_grni(p_tenant, po.id, it.item_id, place.id, saved, NULL);
  END LOOP;
  RETURN json_build_object('id', saved, 'number', procure.ref('GR', next_number), 'po_number', po.po_number);
END;
$$;

CREATE FUNCTION procure.receiving_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'settings', (SELECT row_to_json(s) FROM procure.cfg(p_tenant) s),
    'grni', (SELECT coalesce(sum(cost), 0) FROM procure.grni_moves WHERE tenant_id = p_tenant),
    'orders', coalesce((SELECT json_agg(x ORDER BY x.expected_date NULLS LAST, x.po_number) FROM (
      SELECT p.id, p.po_number, p.status, p.order_date, p.expected_date, p.currency, p.amount, v.name AS vendor,
        p.expected_date IS NOT NULL AND p.expected_date < current_date AS late, procure.po_lines_json(p.id) AS lines,
        EXISTS (SELECT 1 FROM procure.receipts rc WHERE rc.po_id = p.id) AS partly
      FROM accounting.purchase_orders p JOIN accounting.vendors v ON v.id = p.vendor_id
      WHERE p.tenant_id = p_tenant AND p.status IN ('approved', 'billed')
        AND EXISTS (SELECT 1 FROM jsonb_array_elements(procure.po_lines_json(p.id)) l WHERE (l->>'outstanding')::numeric > 0)
        -- Old orders billed before receiving was used are done
        AND NOT (p.status = 'billed' AND NOT EXISTS (SELECT 1 FROM procure.receipts rc WHERE rc.po_id = p.id)
          AND EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = p.id AND b.status IN ('open', 'partial', 'paid')))
    ) x), '[]'::json),
    'receipts', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT rc.id, procure.ref('GR', rc.number) AS number, rc.received_on, rc.delivery_ref, rc.notes, rc.created_at,
        p.po_number, v.name AS vendor, l.name AS location, procure.user_name(rc.received_by) AS received_by,
        (SELECT json_agg(json_build_object('description', rl.description, 'quantity', rl.quantity, 'rejected', rl.rejected,
            'reason', rl.reject_reason, 'bin', b.code) ORDER BY rl.po_line)
          FROM procure.receipt_lines rl LEFT JOIN procure.bins b ON b.id = rl.bin_id WHERE rl.receipt_id = rc.id) AS lines
      FROM procure.receipts rc JOIN accounting.purchase_orders p ON p.id = rc.po_id JOIN accounting.vendors v ON v.id = p.vendor_id
      LEFT JOIN inventory.locations l ON l.id = rc.location_id
      WHERE rc.tenant_id = p_tenant ORDER BY rc.created_at DESC LIMIT 100) x), '[]'::json),
    'bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code, 'location_id', b.location_id) ORDER BY b.sort_order, b.code)
      FROM procure.bins b WHERE b.tenant_id = p_tenant AND b.active), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION procure.match_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  my TEXT := procure.require_read(p_tenant);
  result JSON;
BEGIN
  SELECT json_build_object(
    'role', my,
    'settings', (SELECT row_to_json(s) FROM procure.cfg(p_tenant) s),
    'receiving_on', procure.receiving_on(p_tenant),
    'orders', coalesce((SELECT json_agg(x ORDER BY x.held DESC, x.order_date DESC) FROM (
      SELECT p.id, p.po_number, p.status, p.order_date, p.expected_date, p.currency, v.name AS vendor,
        (SELECT json_agg(row_to_json(m)) FROM procure.match_rows(p_tenant, p.id, NULL, NULL) m) AS lines,
        (SELECT coalesce(json_agg(json_build_object('number', procure.ref('GR', rc.number), 'received_on', rc.received_on) ORDER BY rc.number), '[]'::json)
          FROM procure.receipts rc WHERE rc.po_id = p.id) AS receipts,
        (SELECT coalesce(json_agg(json_build_object('id', b.id, 'number', b.bill_number, 'status', b.status, 'amount', b.amount, 'bill_date', b.bill_date,
            'problems', CASE WHEN b.status = 'draft' THEN procure.bill_exceptions(p_tenant, b.id) ELSE '[]'::jsonb END,
            'released', h.bill_id IS NOT NULL AND h.lines_hash = md5(b.line_items::text), 'release_note', h.note,
            'released_by', procure.user_name(h.released_by)) ORDER BY b.created_at), '[]'::json)
          FROM accounting.bills b LEFT JOIN procure.bill_holds h ON h.bill_id = b.id
          WHERE b.po_id = p.id AND b.status <> 'void') AS bills,
        EXISTS (SELECT 1 FROM accounting.bills b LEFT JOIN procure.bill_holds h ON h.bill_id = b.id AND h.lines_hash = md5(b.line_items::text)
          WHERE b.po_id = p.id AND b.status = 'draft' AND h.bill_id IS NULL AND jsonb_array_length(procure.bill_exceptions(p_tenant, b.id)) > 0) AS held
      FROM accounting.purchase_orders p JOIN accounting.vendors v ON v.id = p.vendor_id
      WHERE p.tenant_id = p_tenant AND p.status IN ('approved', 'billed')
        AND (EXISTS (SELECT 1 FROM procure.receipts rc WHERE rc.po_id = p.id)
          OR EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = p.id AND b.status = 'draft'))
      ORDER BY p.order_date DESC LIMIT 100) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ================================================================ suppliers

CREATE FUNCTION procure.save_vendor_terms(p_tenant UUID, p_vendor UUID, p_lead_days INT, p_notes TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF p_lead_days IS NOT NULL AND p_lead_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Lead time is between 1 and 365 days'; END IF;
  IF length(p_notes) > 500 THEN RAISE EXCEPTION 'Keep the notes under 500 characters'; END IF;
  INSERT INTO procure.vendor_terms (vendor_id, tenant_id, lead_days, notes)
    VALUES (p_vendor, p_tenant, p_lead_days, nullif(btrim(coalesce(p_notes, '')), ''))
    ON CONFLICT (vendor_id) DO UPDATE SET lead_days = excluded.lead_days, notes = excluded.notes, updated_at = now();
END;
$$;

-- Days from order to first delivery, on average over the last year, per supplier
CREATE FUNCTION procure.observed_lead_days(p_tenant UUID)
RETURNS TABLE (vendor_id UUID, lead_days NUMERIC, deliveries INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT p.vendor_id, round(avg(f.first_on - p.order_date), 1), count(*)::int
  FROM accounting.purchase_orders p
  JOIN LATERAL (SELECT min(rc.received_on) AS first_on FROM procure.receipts rc WHERE rc.po_id = p.id) f ON f.first_on IS NOT NULL
  WHERE p.tenant_id = p_tenant AND p.order_date > current_date - 365
  GROUP BY p.vendor_id
$$;

CREATE FUNCTION procure.supplier_scorecard(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
  dflt INT := (procure.cfg(p_tenant)).default_lead_days;
BEGIN
  PERFORM procure.require_read(p_tenant);
  WITH deliveries AS (
    SELECT p.vendor_id, rc.received_on <= coalesce(p.expected_date, p.order_date + coalesce(t.lead_days, dflt)) AS on_time
    FROM procure.receipts rc JOIN accounting.purchase_orders p ON p.id = rc.po_id
    LEFT JOIN procure.vendor_terms t ON t.vendor_id = p.vendor_id
    WHERE rc.tenant_id = p_tenant AND rc.received_on > current_date - 365
  ), quality AS (
    SELECT p.vendor_id, sum(rl.quantity) AS received, sum(rl.rejected) AS rejected
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id JOIN accounting.purchase_orders p ON p.id = rc.po_id
    WHERE rc.tenant_id = p_tenant AND rc.received_on > current_date - 365
    GROUP BY 1
  ), prices AS (
    SELECT p.vendor_id, sum(m.billed_amount) AS billed, sum(m.billed * m.po_price) AS at_order_price
    FROM accounting.purchase_orders p
    CROSS JOIN LATERAL procure.match_rows(p_tenant, p.id, NULL, NULL) m
    WHERE p.tenant_id = p_tenant AND m.stock AND m.billed > 0 AND p.order_date > current_date - 365
    GROUP BY 1
  ), orders AS (
    SELECT vendor_id, count(*) AS orders, sum(amount * exchange_rate) AS spend FROM accounting.purchase_orders
    WHERE tenant_id = p_tenant AND status IN ('approved', 'billed') AND order_date > current_date - 365 GROUP BY 1
  ), quoting AS (
    SELECT qt.vendor_id, count(*) AS quotes, count(*) FILTER (WHERE r.awarded_quote_id = qt.id) AS won
    FROM procure.quotes qt JOIN procure.rfqs r ON r.id = qt.rfq_id WHERE qt.tenant_id = p_tenant GROUP BY 1
  ), scored AS (
    SELECT v.id AS vendor_id, v.name, v.email, t.lead_days, t.notes, o.lead_days AS observed_lead_days,
      coalesce(od.orders, 0) AS orders, coalesce(od.spend, 0) AS spend,
      (SELECT count(*) FROM deliveries d WHERE d.vendor_id = v.id) AS deliveries,
      (SELECT round(100.0 * count(*) FILTER (WHERE d.on_time) / nullif(count(*), 0), 1) FROM deliveries d WHERE d.vendor_id = v.id) AS on_time_pct,
      q.received, q.rejected, round(100.0 * q.rejected / nullif(q.received, 0), 1) AS return_pct,
      round(100.0 * (pr.billed / nullif(pr.at_order_price, 0) - 1), 2) AS price_variance_pct,
      coalesce(qu.quotes, 0) AS quotes, coalesce(qu.won, 0) AS quotes_won
    FROM accounting.vendors v
    LEFT JOIN procure.vendor_terms t ON t.vendor_id = v.id
    LEFT JOIN procure.observed_lead_days(p_tenant) o ON o.vendor_id = v.id
    LEFT JOIN orders od ON od.vendor_id = v.id
    LEFT JOIN quality q ON q.vendor_id = v.id
    LEFT JOIN prices pr ON pr.vendor_id = v.id
    LEFT JOIN quoting qu ON qu.vendor_id = v.id
    WHERE v.tenant_id = p_tenant AND v.is_active
  )
  SELECT coalesce(json_agg(json_build_object(
      'vendor_id', vendor_id, 'name', name, 'email', email, 'lead_days', lead_days, 'notes', notes, 'observed_lead_days', observed_lead_days,
      'orders', orders, 'spend', spend, 'deliveries', deliveries, 'on_time_pct', on_time_pct,
      'received', received, 'rejected', rejected, 'return_pct', return_pct, 'price_variance_pct', price_variance_pct,
      'quotes', quotes, 'quotes_won', quotes_won,
      -- Half on-time, 30% quality, 20% price: each part 0-100, missing parts left out
      'score', CASE WHEN on_time_pct IS NULL AND return_pct IS NULL AND price_variance_pct IS NULL THEN NULL ELSE round(
        (coalesce(on_time_pct * 0.5, 0) + coalesce((100 - least(100, return_pct * 5)) * 0.3, 0)
          + CASE WHEN price_variance_pct IS NULL THEN 0 ELSE (100 - least(100, greatest(price_variance_pct, 0) * 10)) * 0.2 END)
        / ((CASE WHEN on_time_pct IS NULL THEN 0 ELSE 0.5 END) + (CASE WHEN return_pct IS NULL THEN 0 ELSE 0.3 END)
          + (CASE WHEN price_variance_pct IS NULL THEN 0 ELSE 0.2 END))) END
    ) ORDER BY orders DESC, name), '[]'::json)
  INTO result FROM scored;
  RETURN result;
END;
$$;

-- ================================================================ bins and cycle counts

-- Adds bins to a place. p_codes is a list separated by commas or new lines, for example "A-01, A-02".
CREATE FUNCTION procure.add_bins(p_tenant UUID, p_location UUID, p_codes TEXT, p_zone TEXT)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  codes TEXT[];
  bad TEXT;
  start_at INT;
  added INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant AND active) THEN
    RAISE EXCEPTION 'Choose a warehouse';
  END IF;
  IF length(p_zone) > 40 THEN RAISE EXCEPTION 'Keep the zone under 40 characters'; END IF;
  SELECT array_agg(DISTINCT btrim(c)) INTO codes FROM regexp_split_to_table(coalesce(p_codes, ''), '[,\n\r;]+') c WHERE btrim(c) <> '';
  IF codes IS NULL THEN RAISE EXCEPTION 'Enter at least one bin code'; END IF;
  IF cardinality(codes) > 500 THEN RAISE EXCEPTION 'Add up to 500 bins at a time'; END IF;
  SELECT c INTO bad FROM unnest(codes) c WHERE c !~ '^[A-Za-z0-9][A-Za-z0-9 ._/-]{0,29}$' LIMIT 1;
  IF bad IS NOT NULL THEN RAISE EXCEPTION '"%" isn''t a bin code. Use letters, numbers, dashes and dots, up to 30 characters.', bad; END IF;
  SELECT coalesce(max(sort_order), 0) INTO start_at FROM procure.bins WHERE location_id = p_location;
  INSERT INTO procure.bins (tenant_id, location_id, code, zone, sort_order)
    SELECT p_tenant, p_location, c, nullif(btrim(coalesce(p_zone, '')), ''), start_at + row_number() OVER (ORDER BY c)
    FROM unnest(codes) c
    WHERE NOT EXISTS (SELECT 1 FROM procure.bins b WHERE b.location_id = p_location AND lower(b.code) = lower(c));
  GET DIAGNOSTICS added = ROW_COUNT;
  RETURN added;
END;
$$;

CREATE FUNCTION procure.save_bin(p_tenant UUID, p_bin UUID, p_code TEXT, p_zone TEXT, p_active BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF btrim(coalesce(p_code, '')) !~ '^[A-Za-z0-9][A-Za-z0-9 ._/-]{0,29}$' THEN
    RAISE EXCEPTION 'Use letters, numbers, dashes and dots for the bin code, up to 30 characters';
  END IF;
  IF length(p_zone) > 40 THEN RAISE EXCEPTION 'Keep the zone under 40 characters'; END IF;
  UPDATE procure.bins SET code = btrim(p_code), zone = nullif(btrim(coalesce(p_zone, '')), ''), active = coalesce(p_active, true)
    WHERE id = p_bin AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT coalesce(p_active, true) THEN DELETE FROM procure.item_bins WHERE bin_id = p_bin; END IF;
END;
$$;

CREATE FUNCTION procure.set_item_bin(p_tenant UUID, p_item UUID, p_location UUID, p_bin UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF p_bin IS NULL THEN
    DELETE FROM procure.item_bins WHERE item_id = p_item AND location_id = p_location;
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM procure.bins WHERE id = p_bin AND location_id = p_location AND active) THEN
    RAISE EXCEPTION 'That bin isn''t in this warehouse';
  END IF;
  INSERT INTO procure.item_bins (tenant_id, item_id, location_id, bin_id) VALUES (p_tenant, p_item, p_location, p_bin)
    ON CONFLICT (item_id, location_id) DO UPDATE SET bin_id = excluded.bin_id;
END;
$$;

-- Which items are due a count at each place: A, B or C by a year's usage value (80% / 15% / 5%),
-- counted every 30, 90 or 180 days. Items never counted are due now.
CREATE FUNCTION procure.cycle_plan(p_tenant UUID)
RETURNS TABLE (item_id UUID, sku TEXT, name TEXT, location_id UUID, location TEXT, bin_id UUID, bin TEXT, quantity INT,
  class TEXT, every_days INT, last_counted TIMESTAMP, due_on DATE, overdue BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH usage AS (
    SELECT i.id, i.sku, i.name, coalesce(sum(-m.change) FILTER (WHERE m.invoice_id IS NOT NULL), 0) * i.avg_cost AS value
    FROM inventory.items i
    LEFT JOIN inventory.movements m ON m.item_id = i.id AND m.created_at > now() - interval '365 days'
    WHERE i.tenant_id = p_tenant GROUP BY i.id
  ), ranked AS (
    SELECT u.*, (sum(value) OVER (ORDER BY value DESC, u.name ROWS UNBOUNDED PRECEDING) - value) / nullif(sum(value) OVER (), 0) AS share FROM usage u
  ), classed AS (
    SELECT r.id, r.sku, r.name, CASE WHEN r.share IS NULL OR r.value = 0 THEN 'C' WHEN r.share < 0.8 THEN 'A' WHEN r.share < 0.95 THEN 'B' ELSE 'C' END AS class
    FROM ranked r
  ), spots AS (
    SELECT s.item_id, s.location_id, s.quantity FROM inventory.stock_levels s WHERE s.tenant_id = p_tenant AND s.quantity > 0
    UNION
    SELECT ib.item_id, ib.location_id, coalesce((SELECT quantity FROM inventory.stock_levels x WHERE x.item_id = ib.item_id AND x.location_id = ib.location_id), 0)
    FROM procure.item_bins ib WHERE ib.tenant_id = p_tenant
  )
  SELECT c.id, c.sku, c.name, sp.location_id, l.name, ib.bin_id, b.code, sp.quantity, c.class,
    CASE c.class WHEN 'A' THEN 30 WHEN 'B' THEN 90 ELSE 180 END,
    lc.counted_at,
    coalesce((lc.counted_at + make_interval(days => CASE c.class WHEN 'A' THEN 30 WHEN 'B' THEN 90 ELSE 180 END))::date, current_date),
    coalesce((lc.counted_at + make_interval(days => CASE c.class WHEN 'A' THEN 30 WHEN 'B' THEN 90 ELSE 180 END))::date, current_date) <= current_date
  FROM spots sp
  JOIN classed c ON c.id = sp.item_id
  JOIN inventory.locations l ON l.id = sp.location_id AND l.active
  LEFT JOIN procure.item_bins ib ON ib.item_id = sp.item_id AND ib.location_id = sp.location_id
  LEFT JOIN procure.bins b ON b.id = ib.bin_id
  LEFT JOIN LATERAL (
    SELECT max(ct.applied_at) AS counted_at FROM inventory.counts ct JOIN inventory.count_lines cl ON cl.count_id = ct.id
    WHERE ct.location_id = sp.location_id AND cl.item_id = sp.item_id AND ct.status = 'applied' AND cl.counted IS NOT NULL
  ) lc ON true
$$;

-- Starts an ordinary stock count for just some items: the ones given, else the bin's, else those due
CREATE FUNCTION procure.start_cycle_count(p_tenant UUID, p_location UUID, p_bin UUID, p_items UUID[])
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  chosen UUID[];
  sheet UUID;
  bin_code TEXT;
  kept INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_bin IS NOT NULL THEN
    SELECT code INTO bin_code FROM procure.bins WHERE id = p_bin AND location_id = p_location AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That bin isn''t in this warehouse'; END IF;
  END IF;
  chosen := CASE
    WHEN cardinality(p_items) > 0 THEN p_items
    WHEN p_bin IS NOT NULL THEN ARRAY(SELECT item_id FROM procure.item_bins WHERE bin_id = p_bin)
    ELSE ARRAY(SELECT c.item_id FROM procure.cycle_plan(p_tenant) c WHERE c.location_id = p_location AND c.overdue)
  END;
  IF cardinality(chosen) IS NULL OR cardinality(chosen) = 0 THEN RAISE EXCEPTION 'Nothing is due a count here'; END IF;
  sheet := inventory.start_count(p_tenant, p_location, NULL,
    'Cycle count' || coalesce(', bin ' || bin_code, '') || ' (' || cardinality(chosen) || ' items)');
  DELETE FROM inventory.count_lines WHERE count_id = sheet AND NOT (item_id = ANY(chosen));
  SELECT count(*) INTO kept FROM inventory.count_lines WHERE count_id = sheet;
  IF kept = 0 THEN RAISE EXCEPTION 'Those items aren''t in this company'; END IF;
  INSERT INTO procure.count_links (count_id, tenant_id, location_id, bin_id, items) VALUES (sheet, p_tenant, p_location, p_bin, kept);
  RETURN sheet;
END;
$$;

CREATE FUNCTION procure.bins_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main,
        'bins', (SELECT coalesce(json_agg(json_build_object('id', b.id, 'code', b.code, 'zone', b.zone, 'active', b.active,
            'items', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'sku', i.sku, 'name', i.name,
                'quantity', coalesce((SELECT quantity FROM inventory.stock_levels s WHERE s.item_id = i.id AND s.location_id = l.id), 0)) ORDER BY i.name), '[]'::json)
              FROM procure.item_bins ib JOIN inventory.items i ON i.id = ib.item_id WHERE ib.bin_id = b.id)
          ) ORDER BY b.sort_order, b.code), '[]'::json) FROM procure.bins b WHERE b.location_id = l.id)
      ) ORDER BY l.is_main DESC, l.name) FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'sku', i.sku, 'name', i.name, 'unit', i.unit,
        'bins', (SELECT coalesce(json_object_agg(ib.location_id, ib.bin_id), '{}'::json) FROM procure.item_bins ib WHERE ib.item_id = i.id),
        'levels', (SELECT coalesce(json_object_agg(s.location_id, s.quantity), '{}'::json) FROM inventory.stock_levels s WHERE s.item_id = i.id))
      ORDER BY i.name) FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json),
    'cycle', coalesce((SELECT json_agg(row_to_json(c) ORDER BY c.overdue DESC, c.due_on, c.class, c.name) FROM procure.cycle_plan(p_tenant) c), '[]'::json),
    'recent', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT ct.id, ct.number, ct.status, ct.created_at, ct.applied_at, l.name AS location, b.code AS bin, k.items
      FROM procure.count_links k JOIN inventory.counts ct ON ct.id = k.count_id
      LEFT JOIN inventory.locations l ON l.id = k.location_id LEFT JOIN procure.bins b ON b.id = k.bin_id
      WHERE k.tenant_id = p_tenant ORDER BY k.created_at DESC LIMIT 20) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ================================================================ pick, pack and ship

-- Orders that can be picked. Today: sent invoices with stock lines. A shop order adapter adds a
-- UNION ALL branch here (and in source_lines) with its own source_type.
CREATE FUNCTION procure.pickable(p_tenant UUID, p_days INT)
RETURNS TABLE (source_type TEXT, source_id UUID, source_ref TEXT, customer TEXT, ship_to TEXT, order_date DATE, units BIGINT, lines BIGINT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT 'invoice', i.id, i.invoice_number, coalesce(c.name, i.customer_name),
    nullif(btrim(concat_ws(E'\n', coalesce(c.name, i.customer_name), c.address)), ''),
    i.invoice_date, -sum(m.change), count(DISTINCT m.item_id)
  FROM accounting.invoices i
  JOIN inventory.movements m ON m.invoice_id = i.id
  LEFT JOIN accounting.customers c ON c.id = i.customer_id
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= current_date - p_days
  GROUP BY i.id, c.name, c.address
  HAVING -sum(m.change) > 0
$$;

-- What a source needs picked, where its stock was taken from. stock_posted says the source has
-- already taken the stock (invoices do), so shipping only corrects the place if picked elsewhere.
CREATE FUNCTION procure.source_lines(p_tenant UUID, p_type TEXT, p_id UUID)
RETURNS TABLE (item_id UUID, location_id UUID, quantity INT, stock_posted BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT m.item_id, m.location_id, (-sum(m.change))::int, true
  FROM inventory.movements m
  WHERE p_type = 'invoice' AND m.invoice_id = p_id AND m.tenant_id = p_tenant AND m.location_id IS NOT NULL
  GROUP BY m.item_id, m.location_id
  HAVING -sum(m.change) > 0
$$;

CREATE FUNCTION procure.pick_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  days INT := (procure.cfg(p_tenant)).pick_days;
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'days', days,
    'carrier_labels', json_build_object('connected', false, 'message', 'Carrier labels: not connected'),
    'ready', coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.order_date, x.source_ref) FROM procure.pickable(p_tenant, days) x
      WHERE NOT EXISTS (SELECT 1 FROM procure.pick_lists pl WHERE pl.source_type = x.source_type AND pl.source_id = x.source_id AND pl.status <> 'cancelled')), '[]'::json),
    'lists', coalesce((SELECT json_agg(x ORDER BY x.status = 'shipped', x.created_at DESC) FROM (
      SELECT pl.id, procure.ref('PK', pl.number) AS number, pl.source_type, pl.source_id, pl.source_ref, pl.customer, pl.status,
        pl.wave_id, (SELECT procure.ref('W', w.number) FROM procure.waves w WHERE w.id = pl.wave_id) AS wave,
        pl.carrier, pl.tracking_number, pl.shipped_on, pl.created_at,
        (SELECT sum(quantity) FROM procure.pick_lines WHERE pick_list_id = pl.id) AS units,
        (SELECT sum(picked) FROM procure.pick_lines WHERE pick_list_id = pl.id) AS picked,
        (SELECT count(*) FROM procure.cartons WHERE pick_list_id = pl.id) AS cartons,
        (SELECT sum(weight_kg) FROM procure.cartons WHERE pick_list_id = pl.id) AS weight_kg
      FROM procure.pick_lists pl
      WHERE pl.tenant_id = p_tenant AND (pl.status NOT IN ('shipped', 'cancelled') OR pl.created_at > now() - interval '60 days')
      ORDER BY pl.created_at DESC LIMIT 200) x), '[]'::json),
    'waves', coalesce((SELECT json_agg(json_build_object('id', w.id, 'number', procure.ref('W', w.number), 'status', w.status, 'note', w.note,
        'created_at', w.created_at,
        'lists', (SELECT count(*) FROM procure.pick_lists pl WHERE pl.wave_id = w.id AND pl.status <> 'cancelled'),
        'open', (SELECT count(*) FROM procure.pick_lists pl WHERE pl.wave_id = w.id AND pl.status = 'open')) ORDER BY w.created_at DESC)
      FROM procure.waves w WHERE w.tenant_id = p_tenant AND (w.status = 'open' OR w.created_at > now() - interval '14 days')), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- Makes a pick list for each source, optionally grouped into one wave. p_sources: [{type, id}]
CREATE FUNCTION procure.create_pick_lists(p_tenant UUID, p_sources JSONB, p_wave BOOLEAN, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  src RECORD;
  wave UUID;
  wave_number INT;
  next_number INT;
  list_id UUID;
  made JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_sources) IS DISTINCT FROM 'array' OR jsonb_array_length(p_sources) = 0 THEN RAISE EXCEPTION 'Choose at least one order to pick'; END IF;
  IF jsonb_array_length(p_sources) > 100 THEN RAISE EXCEPTION 'Pick up to 100 orders at a time'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_sources) s WHERE coalesce(s->>'type', '') <> 'invoice' OR NOT procure.is_uuid(s->>'id')) THEN
    RAISE EXCEPTION 'That order can''t be picked';
  END IF;
  IF length(p_note) > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 6904));

  IF p_wave AND jsonb_array_length(p_sources) > 1 THEN
    SELECT coalesce(max(number), 0) + 1 INTO wave_number FROM procure.waves WHERE tenant_id = p_tenant;
    INSERT INTO procure.waves (tenant_id, number, note, created_by) VALUES (p_tenant, wave_number, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
      RETURNING id INTO wave;
  END IF;

  FOR src IN
    SELECT DISTINCT ON (x.source_id) x.* FROM jsonb_array_elements(p_sources) s
    JOIN procure.pickable(p_tenant, 3650) x ON x.source_type = s->>'type' AND x.source_id = (s->>'id')::uuid
  LOOP
    IF EXISTS (SELECT 1 FROM procure.pick_lists WHERE source_type = src.source_type AND source_id = src.source_id AND status <> 'cancelled') THEN
      RAISE EXCEPTION '% is already on a pick list', src.source_ref;
    END IF;
    SELECT coalesce(max(number), 0) + 1 INTO next_number FROM procure.pick_lists WHERE tenant_id = p_tenant;
    INSERT INTO procure.pick_lists (tenant_id, number, source_type, source_id, source_ref, customer, ship_to, wave_id, created_by)
      VALUES (p_tenant, next_number, src.source_type, src.source_id, src.source_ref, src.customer, src.ship_to, wave, auth.uid())
      RETURNING id INTO list_id;
    INSERT INTO procure.pick_lines (tenant_id, pick_list_id, line_no, item_id, description, quantity, location_id, bin_id)
      SELECT p_tenant, list_id, row_number() OVER (ORDER BY l.name, b.sort_order NULLS LAST, b.code, i.name), s.item_id,
        i.name, s.quantity, s.location_id, ib.bin_id
      FROM procure.source_lines(p_tenant, src.source_type, src.source_id) s
      JOIN inventory.items i ON i.id = s.item_id
      JOIN inventory.locations l ON l.id = s.location_id
      LEFT JOIN procure.item_bins ib ON ib.item_id = s.item_id AND ib.location_id = s.location_id
      LEFT JOIN procure.bins b ON b.id = ib.bin_id;
    made := made || jsonb_build_object('id', list_id, 'number', procure.ref('PK', next_number), 'source_ref', src.source_ref);
  END LOOP;
  IF jsonb_array_length(made) = 0 THEN RAISE EXCEPTION 'Those orders have no stock to pick'; END IF;
  IF jsonb_array_length(made) < jsonb_array_length(p_sources) THEN
    RAISE EXCEPTION 'Some of those orders have no stock to pick, or can''t be picked';
  END IF;
  RETURN json_build_object('lists', made, 'wave', CASE WHEN wave IS NOT NULL THEN json_build_object('id', wave, 'number', procure.ref('W', wave_number)) END);
END;
$$;

CREATE FUNCTION procure.pick_list(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'id', pl.id, 'number', procure.ref('PK', pl.number), 'status', pl.status, 'source_type', pl.source_type, 'source_id', pl.source_id,
    'source_ref', pl.source_ref, 'customer', pl.customer, 'ship_to', pl.ship_to, 'notes', pl.notes,
    'wave', (SELECT json_build_object('id', w.id, 'number', procure.ref('W', w.number)) FROM procure.waves w WHERE w.id = pl.wave_id),
    'carrier', pl.carrier, 'service', pl.service, 'tracking_number', pl.tracking_number, 'shipped_on', pl.shipped_on,
    'shipped_by', procure.user_name(pl.shipped_by), 'created_at', pl.created_at, 'picked_at', pl.picked_at, 'packed_at', pl.packed_at,
    'company', (SELECT name FROM public.tenants WHERE id = pl.tenant_id),
    'invoice_date', (SELECT invoice_date FROM accounting.invoices WHERE id = pl.source_id),
    'carrier_labels', json_build_object('connected', false, 'message', 'Carrier labels: not connected'),
    'lines', (SELECT coalesce(json_agg(json_build_object('id', ln.id, 'line_no', ln.line_no, 'item_id', ln.item_id, 'sku', i.sku, 'barcode', i.barcode,
        'unit', i.unit, 'description', ln.description, 'quantity', ln.quantity, 'location_id', ln.location_id, 'location', l.name,
        'bin_id', ln.bin_id, 'bin', b.code, 'picked', ln.picked, 'picked_location_id', coalesce(ln.picked_location_id, ln.location_id),
        'here', coalesce((SELECT quantity FROM inventory.stock_levels s WHERE s.item_id = ln.item_id AND s.location_id = ln.location_id), 0),
        'moved', ln.moved) ORDER BY ln.line_no), '[]'::json)
      FROM procure.pick_lines ln JOIN inventory.items i ON i.id = ln.item_id JOIN inventory.locations l ON l.id = ln.location_id
      LEFT JOIN procure.bins b ON b.id = ln.bin_id WHERE ln.pick_list_id = pl.id),
    'cartons', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'number', c.number, 'weight_kg', c.weight_kg, 'length_cm', c.length_cm,
        'width_cm', c.width_cm, 'height_cm', c.height_cm, 'contents', c.contents) ORDER BY c.number), '[]'::json)
      FROM procure.cartons c WHERE c.pick_list_id = pl.id),
    'places', (SELECT json_agg(json_build_object('id', l.id, 'name', l.name) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = pl.tenant_id AND l.active)
  ) INTO result
  FROM procure.pick_lists pl WHERE pl.id = p_id AND pl.tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN result;
END;
$$;

-- p_lines: [{id, picked, picked_location_id}]
CREATE FUNCTION procure.save_picks(p_tenant UUID, p_id UUID, p_lines JSONB)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pl procure.pick_lists;
  short RECORD;
  done BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pl FROM procure.pick_lists WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pl.status NOT IN ('open', 'picked') THEN RAISE EXCEPTION 'This list is already %', pl.status; END IF;
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Enter what you picked'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) x WHERE NOT procure.is_uuid(x->>'id') OR coalesce(x->>'picked', '') !~ '^\d{1,9}$'
      OR NOT EXISTS (SELECT 1 FROM procure.pick_lines ln WHERE ln.id = (x->>'id')::uuid AND ln.pick_list_id = pl.id AND (x->>'picked')::int <= ln.quantity)) THEN
    RAISE EXCEPTION 'You can pick up to the quantity on each line';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) x WHERE coalesce(x->>'picked_location_id', '') <> ''
      AND (NOT procure.is_uuid(x->>'picked_location_id') OR NOT EXISTS (
        SELECT 1 FROM inventory.locations l WHERE l.id = (x->>'picked_location_id')::uuid AND l.tenant_id = p_tenant AND l.active))) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  UPDATE procure.pick_lines ln SET picked = (x->>'picked')::int,
      picked_location_id = CASE WHEN procure.is_uuid(x->>'picked_location_id') AND (x->>'picked_location_id')::uuid <> ln.location_id
        THEN (x->>'picked_location_id')::uuid END
    FROM jsonb_array_elements(p_lines) x WHERE ln.id = (x->>'id')::uuid AND ln.pick_list_id = pl.id;

  -- Picked from somewhere else: that place must have it
  SELECT i.name, l.name AS place, coalesce(s.quantity, 0) AS here, ln.picked INTO short
    FROM procure.pick_lines ln JOIN inventory.items i ON i.id = ln.item_id JOIN inventory.locations l ON l.id = ln.picked_location_id
    LEFT JOIN inventory.stock_levels s ON s.item_id = ln.item_id AND s.location_id = ln.picked_location_id
    WHERE ln.pick_list_id = pl.id AND ln.picked_location_id IS NOT NULL AND coalesce(s.quantity, 0) < ln.picked LIMIT 1;
  IF short.name IS NOT NULL THEN RAISE EXCEPTION 'Only % of % at %', short.here, short.name, short.place; END IF;

  done := NOT EXISTS (SELECT 1 FROM procure.pick_lines WHERE pick_list_id = pl.id AND picked < quantity);
  UPDATE procure.pick_lists SET status = CASE WHEN done THEN 'picked' ELSE 'open' END,
      picked_at = CASE WHEN done THEN coalesce(picked_at, now()) END
    WHERE id = pl.id;
  IF NOT done THEN DELETE FROM procure.cartons WHERE pick_list_id = pl.id; END IF;
  RETURN CASE WHEN done THEN 'picked' ELSE 'open' END;
END;
$$;

-- Replaces the cartons. p_cartons: [{weight_kg, length_cm, width_cm, height_cm, contents: [{line_id, quantity}]}].
-- p_done marks the list packed, which needs every picked unit in a carton.
CREATE FUNCTION procure.save_cartons(p_tenant UUID, p_id UUID, p_cartons JSONB, p_done BOOLEAN)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pl procure.pick_lists;
  gap RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pl FROM procure.pick_lists WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pl.status NOT IN ('picked', 'packed') THEN RAISE EXCEPTION 'Pick everything before you pack'; END IF;
  IF jsonb_typeof(p_cartons) IS DISTINCT FROM 'array' OR jsonb_array_length(p_cartons) = 0 THEN RAISE EXCEPTION 'Add at least one carton'; END IF;
  IF jsonb_array_length(p_cartons) > 200 THEN RAISE EXCEPTION 'Use up to 200 cartons'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_cartons) c WHERE coalesce(c->>'weight_kg', '') !~ '^\d{1,4}(\.\d{1,3})?$'
      OR (c->>'weight_kg')::numeric <= 0 OR (c->>'weight_kg')::numeric > 2000) THEN
    RAISE EXCEPTION 'Weigh each carton: more than 0 and up to 2,000 kg';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_cartons) c, unnest(ARRAY['length_cm', 'width_cm', 'height_cm']) d
      WHERE coalesce(c->>d, '') <> '' AND (c->>d !~ '^\d{1,4}(\.\d)?$' OR (c->>d)::numeric <= 0)) THEN
    RAISE EXCEPTION 'Sizes are in centimetres, more than 0';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_cartons) c, jsonb_array_elements(coalesce(c->'contents', '[]'::jsonb)) x
      WHERE NOT procure.is_uuid(x->>'line_id') OR coalesce(x->>'quantity', '') !~ '^\d{1,9}$' OR (x->>'quantity')::int <= 0
        OR NOT EXISTS (SELECT 1 FROM procure.pick_lines ln WHERE ln.id = (x->>'line_id')::uuid AND ln.pick_list_id = pl.id)) THEN
    RAISE EXCEPTION 'Each carton holds whole units of lines on this list';
  END IF;
  SELECT ln.description, ln.picked, coalesce(sum((x->>'quantity')::int), 0) AS packed INTO gap
    FROM procure.pick_lines ln
    LEFT JOIN (SELECT x FROM jsonb_array_elements(p_cartons) c, jsonb_array_elements(coalesce(c->'contents', '[]'::jsonb)) x) y
      ON (y.x->>'line_id')::uuid = ln.id
    WHERE ln.pick_list_id = pl.id
    GROUP BY ln.id
    HAVING coalesce(sum((x->>'quantity')::int), 0) > ln.picked OR (p_done AND coalesce(sum((x->>'quantity')::int), 0) < ln.picked)
    LIMIT 1;
  IF gap.description IS NOT NULL THEN
    RAISE EXCEPTION '%: % picked, % in cartons', gap.description, gap.picked, gap.packed;
  END IF;
  DELETE FROM procure.cartons WHERE pick_list_id = pl.id;
  INSERT INTO procure.cartons (tenant_id, pick_list_id, number, weight_kg, length_cm, width_cm, height_cm, contents)
    SELECT p_tenant, pl.id, n::int, (c->>'weight_kg')::numeric, nullif(c->>'length_cm', '')::numeric, nullif(c->>'width_cm', '')::numeric,
      nullif(c->>'height_cm', '')::numeric,
      coalesce((SELECT jsonb_agg(jsonb_build_object('line_id', x->>'line_id', 'quantity', (x->>'quantity')::int)) FROM jsonb_array_elements(c->'contents') x), '[]'::jsonb)
    FROM jsonb_array_elements(p_cartons) WITH ORDINALITY y(c, n);
  UPDATE procure.pick_lists SET status = CASE WHEN p_done THEN 'packed' ELSE 'picked' END,
      packed_at = CASE WHEN p_done THEN now() END
    WHERE id = pl.id;
  RETURN CASE WHEN p_done THEN 'packed' ELSE 'picked' END;
END;
$$;

-- Ships a packed list. p_data: {carrier, service, tracking_number, shipped_on}.
-- Where something was picked from another place than the invoice took it from, the stock is moved
-- between the two places so the levels match the shelves.
CREATE FUNCTION procure.ship_pick_list(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pl procure.pick_lists;
  v_carrier TEXT := btrim(coalesce(p_data->>'carrier', ''));
  v_date DATE := coalesce(nullif(p_data->>'shipped_on', '')::date, current_date);
  mv RECORD;
  moves INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pl FROM procure.pick_lists WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pl.status <> 'packed' THEN RAISE EXCEPTION 'Pack the order before you ship it'; END IF;
  IF v_carrier = '' THEN RAISE EXCEPTION 'Enter the carrier, or "Own van" or "Collected"'; END IF;
  IF length(v_carrier) > 80 OR length(p_data->>'service') > 80 THEN RAISE EXCEPTION 'Keep the carrier and service under 80 characters'; END IF;
  IF length(p_data->>'tracking_number') > 100 THEN RAISE EXCEPTION 'Keep the tracking number under 100 characters'; END IF;
  IF v_date > current_date + 30 OR v_date < pl.created_at::date - 1 THEN RAISE EXCEPTION 'Choose the day it went out'; END IF;

  FOR mv IN
    SELECT ln.id, ln.item_id, ln.picked, ln.picked_location_id, ln.location_id
    FROM procure.pick_lines ln WHERE ln.pick_list_id = pl.id AND ln.picked_location_id IS NOT NULL AND NOT ln.moved AND ln.picked > 0
    ORDER BY ln.line_no
  LOOP
    PERFORM inventory.transfer_stock(p_tenant, mv.picked_location_id, mv.location_id,
      jsonb_build_array(jsonb_build_object('item_id', mv.item_id, 'quantity', mv.picked)),
      'Picked for ' || pl.source_ref || ' on ' || procure.ref('PK', pl.number));
    UPDATE procure.pick_lines SET moved = true WHERE id = mv.id;
    moves := moves + 1;
  END LOOP;

  UPDATE procure.pick_lists SET status = 'shipped', carrier = v_carrier, service = nullif(btrim(coalesce(p_data->>'service', '')), ''),
      tracking_number = nullif(btrim(coalesce(p_data->>'tracking_number', '')), ''), shipped_on = v_date, shipped_by = auth.uid(), shipped_at = now()
    WHERE id = pl.id;
  UPDATE procure.waves w SET status = 'done' WHERE w.id = pl.wave_id AND w.status = 'open'
    AND NOT EXISTS (SELECT 1 FROM procure.pick_lists x WHERE x.wave_id = w.id AND x.status NOT IN ('shipped', 'cancelled'));
  RETURN json_build_object('status', 'shipped', 'moves', moves);
END;
$$;

CREATE FUNCTION procure.cancel_pick_list(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  w UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE procure.pick_lists SET status = 'cancelled' WHERE id = p_id AND tenant_id = p_tenant AND status IN ('open', 'picked', 'packed')
    RETURNING wave_id INTO w;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipped lists can''t be cancelled'; END IF;
  DELETE FROM procure.cartons WHERE pick_list_id = p_id;
  UPDATE procure.waves x SET status = CASE WHEN EXISTS (SELECT 1 FROM procure.pick_lists pl WHERE pl.wave_id = x.id AND pl.status = 'shipped') THEN 'done' ELSE 'cancelled' END
    WHERE x.id = w AND x.status = 'open' AND NOT EXISTS (SELECT 1 FROM procure.pick_lists pl WHERE pl.wave_id = x.id AND pl.status NOT IN ('shipped', 'cancelled'));
END;
$$;

CREATE FUNCTION procure.save_ship_to(p_tenant UUID, p_id UUID, p_ship_to TEXT, p_notes TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(p_ship_to) > 500 OR length(p_notes) > 500 THEN RAISE EXCEPTION 'Keep the address and notes under 500 characters'; END IF;
  UPDATE procure.pick_lists SET ship_to = nullif(btrim(coalesce(p_ship_to, '')), ''), notes = nullif(btrim(coalesce(p_notes, '')), '')
    WHERE id = p_id AND tenant_id = p_tenant AND status <> 'cancelled';
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- One walk through the shelves for every list in a wave: by place, then bin, then item
CREATE FUNCTION procure.wave_sheet(p_tenant UUID, p_wave UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object('id', w.id, 'number', procure.ref('W', w.number), 'status', w.status, 'note', w.note, 'created_at', w.created_at,
    'lists', (SELECT coalesce(json_agg(json_build_object('id', pl.id, 'number', procure.ref('PK', pl.number), 'source_ref', pl.source_ref,
        'customer', pl.customer, 'status', pl.status) ORDER BY pl.number), '[]'::json)
      FROM procure.pick_lists pl WHERE pl.wave_id = w.id AND pl.status <> 'cancelled'),
    'stops', (SELECT coalesce(json_agg(s ORDER BY s.place_order, s.place, s.bin_order NULLS LAST, s.bin, s.name), '[]'::json) FROM (
      SELECT l.name AS place, CASE WHEN l.is_main THEN 0 ELSE 1 END AS place_order, b.code AS bin, b.sort_order AS bin_order,
        i.name, i.sku, i.unit, sum(ln.quantity) AS quantity, sum(ln.picked) AS picked,
        json_agg(json_build_object('list', procure.ref('PK', pl.number), 'source_ref', pl.source_ref, 'quantity', ln.quantity) ORDER BY pl.number) AS picks
      FROM procure.pick_lines ln JOIN procure.pick_lists pl ON pl.id = ln.pick_list_id
      JOIN inventory.items i ON i.id = ln.item_id JOIN inventory.locations l ON l.id = ln.location_id
      LEFT JOIN procure.bins b ON b.id = ln.bin_id
      WHERE pl.wave_id = w.id AND pl.status <> 'cancelled'
      GROUP BY l.name, l.is_main, b.code, b.sort_order, i.name, i.sku, i.unit) s)
  ) INTO result
  FROM procure.waves w WHERE w.id = p_wave AND w.tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN result;
END;
$$;

-- Everything in the wave was picked as listed
CREATE FUNCTION procure.confirm_wave(p_tenant UUID, p_wave UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM procure.waves WHERE id = p_wave AND tenant_id = p_tenant AND status = 'open') THEN
    RAISE EXCEPTION 'Only open waves can be confirmed';
  END IF;
  UPDATE procure.pick_lines ln SET picked = ln.quantity, picked_location_id = NULL
    FROM procure.pick_lists pl WHERE pl.id = ln.pick_list_id AND pl.wave_id = p_wave AND pl.status = 'open';
  UPDATE procure.pick_lists SET status = 'picked', picked_at = now() WHERE wave_id = p_wave AND status = 'open';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- ================================================================ demand forecast and replenishment

-- Units sold each month: sent invoices plus imported past sales
CREATE FUNCTION procure.monthly_demand(p_tenant UUID, p_item UUID, p_from DATE, p_to DATE)
RETURNS TABLE (month DATE, quantity NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH months AS (SELECT generate_series(p_from, p_to, interval '1 month')::date AS m),
  inv AS (
    SELECT date_trunc('month', i.invoice_date)::date AS m, sum((l->>'quantity')::numeric) AS q
    FROM accounting.invoices i, jsonb_array_elements(i.line_items) l
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND l->>'item_id' = p_item::text
      AND i.invoice_date >= p_from AND i.invoice_date < (p_to + interval '1 month')::date
    GROUP BY 1
  ),
  -- Imported months are stored as the 1st; the demo reset moves dates by whole days, so round to the nearest month
  hist AS (
    SELECT date_trunc('month', h.month + 15)::date AS m, sum(h.quantity) AS q
    FROM procure.sales_history h WHERE h.item_id = p_item AND h.tenant_id = p_tenant
    GROUP BY 1
  )
  SELECT months.m, coalesce(inv.q, 0) + coalesce(hist.q, 0)
  FROM months LEFT JOIN inv ON inv.m = months.m LEFT JOIN hist ON hist.m = months.m
  ORDER BY 1
$$;

-- Outstanding on purchase orders per item: ordered less what came in (received or billed, whichever is more)
CREATE FUNCTION procure.on_order(p_tenant UUID)
RETURNS TABLE (item_id UUID, quantity NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH pol AS (
    SELECT p.id AS po, (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS q
    FROM accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'pending', 'approved', 'billed') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  ), rec AS (
    SELECT rc.po_id AS po, rl.item_id, sum(rl.quantity - rl.rejected) AS q
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id WHERE rc.tenant_id = p_tenant GROUP BY 1, 2
  ), bil AS (
    SELECT b.po_id AS po, (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric) AS q
    FROM accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.tenant_id = p_tenant AND b.po_id IS NOT NULL AND b.status IN ('open', 'partial', 'paid') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  )
  SELECT pol.item_id, sum(greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0))
  FROM pol LEFT JOIN rec ON rec.po = pol.po AND rec.item_id = pol.item_id LEFT JOIN bil ON bil.po = pol.po AND bil.item_id = pol.item_id
  GROUP BY 1
$$;

-- The full plan for one item: history, seasonal indices, forecast, safety stock, reorder point and suggestion
CREATE FUNCTION procure.item_plan(p_tenant UUID, p_item UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s procure.settings := procure.cfg(p_tenant);
  it inventory.items;
  plan procure.item_plans;
  last_full DATE := (date_trunc('month', current_date) - interval '1 month')::date;
  first_month DATE := (date_trunc('month', current_date) - interval '24 months')::date;
  months DATE[];
  qty NUMERIC[];
  start_at INT;
  n INT;
  seasonal BOOLEAN;
  idx NUMERIC[] := array_fill(1::numeric, ARRAY[12]);
  overall NUMERIC;
  deseason NUMERIC[] := '{}';
  recent NUMERIC[];
  level NUMERIC := 0;
  sigma NUMERIC := 0;
  forecast JSONB := '[]'::jsonb;
  f1 NUMERIC := 0;
  k INT;
  m INT;
  vendor UUID;
  lead INT;
  lead_source TEXT;
  service NUMERIC;
  zv NUMERIC;
  safety INT := 0;
  daily NUMERIC := 0;
  lead_demand NUMERIC := 0;
  rop INT := 0;
  unit_cost NUMERIC;
  annual NUMERIC := 0;
  eoq INT;
  on_hand INT;
  on_order NUMERIC := 0;
  requested NUMERIC := 0;
  v_position NUMERIC;
  order_up_to INT;
  suggested INT := 0;
  method TEXT;
BEGIN
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO plan FROM procure.item_plans WHERE item_id = p_item;
  method := coalesce(plan.order_method, 'cover');

  SELECT array_agg(d.month ORDER BY d.month), array_agg(d.quantity ORDER BY d.month) INTO months, qty
    FROM procure.monthly_demand(p_tenant, p_item, first_month, last_full) d;
  SELECT min(i) INTO start_at FROM generate_subscripts(qty, 1) i WHERE qty[i] > 0;
  n := CASE WHEN start_at IS NULL THEN 0 ELSE 24 - start_at + 1 END;
  seasonal := n >= 24;

  IF n > 0 THEN
    IF seasonal THEN
      SELECT avg(q) INTO overall FROM unnest(qty) q;
      FOR m IN 1..12 LOOP
        idx[m] := (SELECT CASE WHEN overall > 0 THEN round(avg(qty[i]) / overall, 4) ELSE 1 END
          FROM generate_subscripts(qty, 1) i WHERE extract(month FROM months[i])::int = m);
      END LOOP;
    END IF;
    FOR k IN start_at..24 LOOP
      m := extract(month FROM months[k])::int;
      deseason := array_append(deseason, CASE WHEN idx[m] > 0 THEN qty[k] / idx[m] ELSE NULL::numeric END);
    END LOOP;
    -- Level: last three months with the season taken out
    SELECT avg(x) INTO level FROM (SELECT x FROM unnest(deseason) WITH ORDINALITY u(x, o) WHERE x IS NOT NULL ORDER BY o DESC LIMIT 3) t;
    -- Variability: last twelve months with the season taken out
    SELECT coalesce(stddev_samp(x), 0) INTO sigma FROM (SELECT x FROM unnest(deseason) WITH ORDINALITY u(x, o) WHERE x IS NOT NULL ORDER BY o DESC LIMIT 12) t;
    level := coalesce(level, 0);
    FOR k IN 0..5 LOOP
      m := extract(month FROM (date_trunc('month', current_date) + make_interval(months => k)))::int;
      forecast := forecast || jsonb_build_object('month', (date_trunc('month', current_date) + make_interval(months => k))::date,
        'quantity', round(level * idx[m], 1), 'index', idx[m]);
    END LOOP;
    f1 := (forecast->0->>'quantity')::numeric;
  END IF;

  vendor := coalesce(plan.vendor_id, it.vendor_id);
  IF plan.lead_days IS NOT NULL THEN lead := plan.lead_days; lead_source := 'item';
  ELSIF (SELECT t.lead_days FROM procure.vendor_terms t WHERE t.vendor_id = vendor) IS NOT NULL THEN
    lead := (SELECT t.lead_days FROM procure.vendor_terms t WHERE t.vendor_id = vendor); lead_source := 'supplier';
  ELSIF (SELECT o.lead_days FROM procure.observed_lead_days(p_tenant) o WHERE o.vendor_id = vendor) IS NOT NULL THEN
    lead := greatest(1, ceil((SELECT o.lead_days FROM procure.observed_lead_days(p_tenant) o WHERE o.vendor_id = vendor)))::int; lead_source := 'observed';
  ELSE lead := s.default_lead_days; lead_source := 'default';
  END IF;

  service := coalesce(plan.service_level, s.service_level);
  zv := procure.z(service);
  daily := round(f1 / 30, 4);
  IF n > 0 THEN
    safety := ceil(round(zv * sigma * sqrt(lead / 30.0), 4))::int;
    lead_demand := round(daily * lead, 2);
    rop := ceil(lead_demand + safety)::int;
  END IF;

  SELECT round(cost / change, 4) INTO unit_cost FROM inventory.movements
    WHERE item_id = p_item AND bill_id IS NOT NULL AND change > 0 ORDER BY created_at DESC LIMIT 1;
  unit_cost := coalesce(unit_cost, nullif(it.avg_cost, 0), 0);
  annual := round(level * 12, 1);
  IF unit_cost > 0 AND annual > 0 THEN
    eoq := ceil(sqrt(2 * annual * s.order_cost / (unit_cost * s.holding_rate_pct / 100)))::int;
  END IF;

  on_hand := it.quantity;
  SELECT coalesce(o.quantity, 0) INTO on_order FROM procure.on_order(p_tenant) o WHERE o.item_id = p_item;
  on_order := coalesce(on_order, 0);
  SELECT coalesce(sum(rl.quantity), 0) INTO requested FROM procure.request_lines rl JOIN procure.requests r ON r.id = rl.request_id
    WHERE r.tenant_id = p_tenant AND rl.item_id = p_item AND r.status IN ('draft', 'pending', 'approved');
  v_position := on_hand + on_order + requested;
  order_up_to := rop + ceil(daily * s.review_days)::int;

  IF n > 0 AND v_position <= rop THEN
    suggested := CASE WHEN method = 'eoq' AND eoq IS NOT NULL THEN greatest(eoq, rop + 1 - v_position::int) ELSE order_up_to - v_position::int END;
    IF plan.min_order_qty IS NOT NULL THEN suggested := greatest(suggested, plan.min_order_qty); END IF;
    IF plan.pack_size IS NOT NULL THEN suggested := (ceil(suggested::numeric / plan.pack_size) * plan.pack_size)::int; END IF;
    suggested := greatest(suggested, 0);
  END IF;

  RETURN jsonb_build_object(
    'item_id', it.id, 'sku', it.sku, 'name', it.name, 'unit', it.unit, 'unit_cost', unit_cost,
    'history', (SELECT coalesce(jsonb_agg(jsonb_build_object('month', months[i], 'quantity', qty[i]) ORDER BY i), '[]'::jsonb) FROM generate_subscripts(months, 1) i),
    'months_of_history', n, 'seasonal', seasonal, 'indices', to_jsonb(idx),
    'level', round(level, 2), 'sigma', round(sigma, 2), 'forecast', forecast, 'next_month', f1, 'next_three', round(
      coalesce((forecast->0->>'quantity')::numeric, 0) + coalesce((forecast->1->>'quantity')::numeric, 0) + coalesce((forecast->2->>'quantity')::numeric, 0), 1),
    'annual_demand', annual, 'daily_demand', daily,
    'vendor_id', vendor, 'vendor', (SELECT name FROM accounting.vendors WHERE id = vendor),
    'lead_days', lead, 'lead_source', lead_source, 'service_level', service, 'z', zv,
    'safety_stock', safety, 'lead_time_demand', lead_demand, 'reorder_point', rop, 'order_up_to', order_up_to, 'eoq', eoq,
    'order_method', method, 'min_order_qty', plan.min_order_qty, 'pack_size', plan.pack_size, 'plan_service_level', plan.service_level,
    'plan_lead_days', plan.lead_days, 'plan_vendor_id', plan.vendor_id,
    'on_hand', on_hand, 'on_order', on_order, 'requested', requested, 'position', v_position,
    'suggested', suggested, 'order_value', round(suggested * unit_cost, 2),
    'status', CASE WHEN n = 0 THEN 'no_history' WHEN suggested > 0 THEN 'order' WHEN on_hand <= safety THEN 'low' ELSE 'ok' END
  );
END;
$$;

CREATE FUNCTION procure.planning_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT json_build_object(
    'settings', (SELECT row_to_json(s) FROM procure.cfg(p_tenant) s),
    'imported_months', (SELECT count(DISTINCT month) FROM procure.sales_history WHERE tenant_id = p_tenant),
    'items', coalesce((SELECT json_agg(procure.item_plan(p_tenant, i.id) ORDER BY i.name) FROM inventory.items i WHERE i.tenant_id = p_tenant), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- p_data: {service_level, lead_days, order_method, min_order_qty, pack_size, vendor_id}; blanks use the defaults
CREATE FUNCTION procure.save_item_plan(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_level NUMERIC := nullif(p_data->>'service_level', '')::numeric;
  v_lead INT := nullif(p_data->>'lead_days', '')::int;
  v_method TEXT := coalesce(nullif(p_data->>'order_method', ''), 'cover');
  v_min INT := nullif(p_data->>'min_order_qty', '')::int;
  v_pack INT := nullif(p_data->>'pack_size', '')::int;
  v_vendor UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_level IS NOT NULL AND v_level NOT IN (80, 85, 90, 95, 97.5, 98, 99, 99.5) THEN RAISE EXCEPTION 'Choose a service level from the list'; END IF;
  IF v_lead IS NOT NULL AND v_lead NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Lead time is between 1 and 365 days'; END IF;
  IF v_method NOT IN ('cover', 'eoq') THEN RAISE EXCEPTION 'Choose how much to order'; END IF;
  IF (v_min IS NOT NULL AND v_min <= 0) OR (v_pack IS NOT NULL AND v_pack <= 0) THEN RAISE EXCEPTION 'Minimum order and pack size are above zero'; END IF;
  IF coalesce(p_data->>'vendor_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'vendor_id') OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = (p_data->>'vendor_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Supplier not found';
    END IF;
    v_vendor := (p_data->>'vendor_id')::uuid;
  END IF;
  INSERT INTO procure.item_plans (item_id, tenant_id, service_level, lead_days, order_method, min_order_qty, pack_size, vendor_id)
    VALUES (p_item, p_tenant, v_level, v_lead, v_method, v_min, v_pack, v_vendor)
    ON CONFLICT (item_id) DO UPDATE SET service_level = excluded.service_level, lead_days = excluded.lead_days, order_method = excluded.order_method,
      min_order_qty = excluded.min_order_qty, pack_size = excluded.pack_size, vendor_id = excluded.vendor_id, updated_at = now();
END;
$$;

-- Past monthly sales. p_rows: [{sku, month: "YYYY-MM", quantity}]. Same item and month replaces what was there.
CREATE FUNCTION procure.import_sales_history(p_tenant UUID, p_rows JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  saved INT;
  unknown TEXT[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'Paste at least one row'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Import up to 5,000 rows at a time'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) r WHERE coalesce(r->>'month', '') !~ '^\d{4}-(0[1-9]|1[0-2])$') THEN
    RAISE EXCEPTION 'Write months as YYYY-MM, for example 2025-03';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) r WHERE (r->>'month' || '-01')::date >= date_trunc('month', current_date)) THEN
    RAISE EXCEPTION 'Import months before this one. This month''s sales come from your invoices.';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) r WHERE coalesce(r->>'quantity', '') !~ '^\d{1,9}(\.\d{1,2})?$') THEN
    RAISE EXCEPTION 'Quantities are numbers of zero or more';
  END IF;
  SELECT array_agg(DISTINCT r->>'sku') INTO unknown FROM jsonb_array_elements(p_rows) r
    WHERE NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.tenant_id = p_tenant AND lower(i.sku) = lower(btrim(r->>'sku')));
  INSERT INTO procure.sales_history (tenant_id, item_id, month, quantity)
    SELECT DISTINCT ON (i.id, (r->>'month' || '-01')::date) p_tenant, i.id, (r->>'month' || '-01')::date, (r->>'quantity')::numeric
    FROM jsonb_array_elements(p_rows) r JOIN inventory.items i ON i.tenant_id = p_tenant AND lower(i.sku) = lower(btrim(r->>'sku'))
    ON CONFLICT (item_id, month) DO UPDATE SET quantity = excluded.quantity;
  GET DIAGNOSTICS saved = ROW_COUNT;
  RETURN json_build_object('saved', saved, 'unknown', coalesce(to_json(unknown), '[]'::json));
END;
$$;

CREATE FUNCTION procure.clear_sales_history(p_tenant UUID, p_item UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM procure.sales_history WHERE tenant_id = p_tenant AND (p_item IS NULL OR item_id = p_item);
END;
$$;

-- Turns plan suggestions into purchase requests, one per supplier, and sends each for approval.
-- p_lines: [{item_id, quantity, vendor_id, est_price}]
CREATE FUNCTION procure.requests_from_plan(p_tenant UUID, p_lines JSONB, p_needed_by DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  grp RECORD;
  req UUID;
  outcome JSON;
  made JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Choose at least one item'; END IF;
  FOR grp IN
    SELECT CASE WHEN procure.is_uuid(l->>'vendor_id') THEN (l->>'vendor_id')::uuid END AS vendor_id,
      jsonb_agg(jsonb_build_object('item_id', l->>'item_id', 'quantity', l->>'quantity', 'est_price', coalesce(nullif(l->>'est_price', ''), '0'),
        'vendor_id', l->>'vendor_id')) AS lines
    FROM jsonb_array_elements(p_lines) l GROUP BY 1 ORDER BY 1 NULLS LAST
  LOOP
    req := procure.save_request(p_tenant, NULL, jsonb_build_object(
      'title', 'Restock from plan' || coalesce(': ' || (SELECT name FROM accounting.vendors WHERE id = grp.vendor_id), ''),
      'needed_by', p_needed_by, 'source', 'replenishment', 'lines', grp.lines,
      'notes', 'Made from the replenishment plan on ' || to_char(current_date, 'FMDD Mon YYYY')));
    outcome := procure.submit_request(p_tenant, req);
    made := made || jsonb_build_object('id', req, 'number', (SELECT procure.ref('PR', number) FROM procure.requests WHERE id = req),
      'vendor', (SELECT name FROM accounting.vendors WHERE id = grp.vendor_id), 'status', outcome->>'status');
  END LOOP;
  RETURN made::json;
END;
$$;

-- ================================================================ access

DO $$
DECLARE
  f RECORD;
  api TEXT[] := ARRAY['save_settings', 'save_approval_rules', 'budget_check', 'save_request', 'submit_request', 'decide_request',
    'cancel_request', 'delete_request', 'order_request', 'request_overview', 'create_rfq', 'save_quote', 'delete_quote', 'award_rfq',
    'cancel_rfq', 'rfq_overview', 'receive', 'receiving_overview', 'match_overview', 'release_bill', 'save_vendor_terms',
    'supplier_scorecard', 'add_bins', 'save_bin', 'set_item_bin', 'start_cycle_count', 'bins_overview', 'pick_overview',
    'create_pick_lists', 'pick_list', 'save_picks', 'save_cartons', 'ship_pick_list', 'cancel_pick_list', 'save_ship_to',
    'wave_sheet', 'confirm_wave', 'planning_overview', 'save_item_plan', 'import_sales_history', 'clear_sales_history',
    'requests_from_plan'];
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'procure' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM public, anon, authenticated', f.sig);
    IF f.proname = ANY(api) THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
