-- Migration 180: Pharmacy, grocery scale/labels and electronics instalments (all in the shop / POS).
--
-- Pharmacy
--   * commerce.pharmacy_drugs: per item, its active ingredient, strength and form, whether it needs a
--     prescription and whether it is a controlled drug. Generic substitutes = other items with the same
--     ingredient, strength and form (shown at the register).
--   * commerce.prescriptions (+ items, dispenses): a prescription belongs to a shop customer
--     (accounting.customers) and is linked to the POS sale (commerce.orders) that filled it.
--   * commerce.cd_register: controlled-drug register with a running balance per drug. Entries are
--     never edited or deleted; corrections are new 'adjusted' entries. commerce.cd_checks holds the
--     owner/admin stock checks (counted vs register balance vs stock).
--   * Prescriptions and the register are health data: only owners/admins and members with an explicit
--     pharmacy grant can see them, and every read is logged in commerce.pharmacy_access_log.
-- Grocery
--   * commerce.scale_settings: how the shop's scale labels are laid out (EAN-13 with price or weight inside).
--   * commerce.grocery_items: weighed items (price per kg, stock counted in weigh steps) and net content
--     for unit prices on shelf labels.
-- Electronics
--   * commerce.instalment_plans / instalment_lines: a sale (from the register or an existing invoice)
--     paid in instalments. The whole sale is one invoice in receivables; the down payment and every
--     instalment received are ordinary payments on that invoice (accounting.record_payment).
--     accounting.sale_plans (migration 175) is tied to property units, so it is not reused here.
-- Additive only. RLS on with no policies: tables are reached only through these functions.

-- ================================================================ tables
CREATE TABLE IF NOT EXISTS commerce.pharmacy_staff (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  can_write boolean NOT NULL DEFAULT true,
  granted_by uuid,
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS commerce.pharmacy_drugs (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  ingredient text CHECK (length(ingredient) <= 200),
  strength text CHECK (length(strength) <= 60),
  form text CHECK (length(form) <= 60),
  is_generic boolean NOT NULL DEFAULT false,
  needs_rx boolean NOT NULL DEFAULT false,
  controlled boolean NOT NULL DEFAULT false,
  schedule text CHECK (length(schedule) <= 40),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, item_id)
);
CREATE INDEX IF NOT EXISTS pharmacy_drugs_ingredient_idx ON commerce.pharmacy_drugs (tenant_id, lower(ingredient));

CREATE TABLE IF NOT EXISTS commerce.prescriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE RESTRICT,
  prescriber text NOT NULL CHECK (length(btrim(prescriber)) BETWEEN 1 AND 200),
  prescriber_reg text CHECK (length(prescriber_reg) <= 80),
  issued_on date NOT NULL DEFAULT current_date,
  expires_on date,
  note text CHECK (length(note) <= 1000),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'dispensed', 'cancelled')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS prescriptions_customer_idx ON commerce.prescriptions (tenant_id, customer_id);

CREATE TABLE IF NOT EXISTS commerce.prescription_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prescription_id uuid NOT NULL REFERENCES commerce.prescriptions(id) ON DELETE CASCADE,
  item_id uuid REFERENCES inventory.items(id) ON DELETE SET NULL,
  drug text NOT NULL CHECK (length(btrim(drug)) BETWEEN 1 AND 200),
  dose text CHECK (length(dose) <= 300),
  quantity int NOT NULL CHECK (quantity BETWEEN 1 AND 100000),
  repeats int NOT NULL DEFAULT 0 CHECK (repeats BETWEEN 0 AND 24),
  dispensed int NOT NULL DEFAULT 0 CHECK (dispensed >= 0)
);
CREATE INDEX IF NOT EXISTS prescription_items_rx_idx ON commerce.prescription_items (prescription_id);

CREATE TABLE IF NOT EXISTS commerce.prescription_dispenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prescription_id uuid NOT NULL REFERENCES commerce.prescriptions(id) ON DELETE CASCADE,
  order_id uuid NOT NULL REFERENCES commerce.orders(id) ON DELETE RESTRICT,
  dispensed_by uuid,
  dispensed_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (order_id)
);

CREATE TABLE IF NOT EXISTS commerce.cd_register (
  id bigserial PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE RESTRICT,
  kind text NOT NULL CHECK (kind IN ('opening', 'received', 'sold', 'returned', 'destroyed', 'adjusted')),
  quantity int NOT NULL,
  balance int NOT NULL,
  order_id uuid REFERENCES commerce.orders(id) ON DELETE RESTRICT,
  prescription_id uuid REFERENCES commerce.prescriptions(id) ON DELETE RESTRICT,
  customer_name text,
  prescriber text,
  reference text CHECK (length(reference) <= 200),
  note text CHECK (length(note) <= 500),
  witness text CHECK (length(witness) <= 120),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cd_register_item_idx ON commerce.cd_register (tenant_id, item_id, id DESC);
CREATE UNIQUE INDEX IF NOT EXISTS cd_register_one_sale ON commerce.cd_register (order_id, item_id) WHERE kind = 'sold';

CREATE TABLE IF NOT EXISTS commerce.cd_checks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  register_balance int NOT NULL,
  stock_quantity int NOT NULL,
  counted int NOT NULL CHECK (counted >= 0),
  note text CHECK (length(note) <= 500),
  checked_by uuid,
  checked_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.pharmacy_access_log (
  id bigserial PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid,
  action text NOT NULL,
  prescription_id uuid,
  detail text,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS pharmacy_access_log_idx ON commerce.pharmacy_access_log (tenant_id, at DESC);

CREATE TABLE IF NOT EXISTS commerce.scale_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  prefixes text NOT NULL DEFAULT '20,21,22,23,24,25,26,27,28,29' CHECK (prefixes ~ '^[0-9]{1,3}(,[0-9]{1,3})*$'),
  code_digits int NOT NULL DEFAULT 5 CHECK (code_digits BETWEEN 3 AND 6),
  value_check boolean NOT NULL DEFAULT false,
  value_kind text NOT NULL DEFAULT 'price' CHECK (value_kind IN ('price', 'weight')),
  value_decimals int NOT NULL DEFAULT 2 CHECK (value_decimals BETWEEN 0 AND 3),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.grocery_items (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  by_weight boolean NOT NULL DEFAULT false,
  plu text CHECK (plu ~ '^[0-9]{1,6}$'),
  price_per_kg numeric CHECK (price_per_kg > 0),
  step_grams int NOT NULL DEFAULT 10 CHECK (step_grams IN (1, 5, 10, 20, 50, 100)),
  content_qty numeric CHECK (content_qty > 0),
  content_unit text CHECK (content_unit IN ('g', 'kg', 'ml', 'l', 'each')),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, item_id),
  CHECK (NOT by_weight OR (plu IS NOT NULL AND price_per_kg IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS grocery_items_plu ON commerce.grocery_items (tenant_id, plu) WHERE plu IS NOT NULL;

CREATE TABLE IF NOT EXISTS commerce.instalment_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id uuid NOT NULL REFERENCES accounting.invoices(id) ON DELETE RESTRICT,
  order_id uuid REFERENCES commerce.orders(id) ON DELETE RESTRICT,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE RESTRICT,
  total numeric NOT NULL CHECK (total > 0),
  down_payment numeric NOT NULL DEFAULT 0 CHECK (down_payment >= 0),
  frequency text NOT NULL DEFAULT 'month' CHECK (frequency IN ('week', 'fortnight', 'month')),
  count int NOT NULL CHECK (count BETWEEN 1 AND 60),
  first_due date NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed')),
  note text CHECK (length(note) <= 500),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS instalment_plans_one_per_invoice ON commerce.instalment_plans (invoice_id);
CREATE INDEX IF NOT EXISTS instalment_plans_tenant_idx ON commerce.instalment_plans (tenant_id, status);

CREATE TABLE IF NOT EXISTS commerce.instalment_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES commerce.instalment_plans(id) ON DELETE CASCADE,
  position int NOT NULL CHECK (position >= 0), -- 0 = down payment
  due_date date NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  UNIQUE (plan_id, position)
);

CREATE TABLE IF NOT EXISTS commerce.instalment_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES commerce.instalment_plans(id) ON DELETE CASCADE,
  amount numeric NOT NULL CHECK (amount > 0),
  method text NOT NULL CHECK (method IN ('cash', 'card', 'bank')),
  payment_id uuid,
  reference text CHECK (length(reference) <= 200),
  received_by uuid,
  received_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pharmacy_staff','pharmacy_drugs','prescriptions','prescription_items','prescription_dispenses',
    'cd_register','cd_checks','pharmacy_access_log','scale_settings','grocery_items','instalment_plans','instalment_lines','instalment_receipts'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
REVOKE ALL ON SEQUENCE commerce.cd_register_id_seq, commerce.pharmacy_access_log_id_seq FROM PUBLIC, anon, authenticated;

-- ================================================================ pharmacy access
-- 'manage' = owner/admin, 'write' = granted member, 'read' = granted read-only or viewer, NULL = none
CREATE OR REPLACE FUNCTION commerce.ph_level(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text; g commerce.pharmacy_staff;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RETURN NULL; END IF;
  IF r IN ('owner', 'admin') THEN RETURN 'manage'; END IF;
  SELECT * INTO g FROM commerce.pharmacy_staff WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF g.user_id IS NULL THEN RETURN NULL; END IF;
  IF g.can_write AND r <> 'viewer' THEN RETURN 'write'; END IF;
  RETURN 'read';
END $$;

CREATE OR REPLACE FUNCTION commerce.ph_require(p_tenant uuid, p_need text)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l text := commerce.ph_level(p_tenant);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF l IS NULL THEN RAISE EXCEPTION 'Prescriptions and the controlled-drug register are private. Ask an owner or admin to give you pharmacy access.'; END IF;
  IF p_need = 'write' AND l = 'read' THEN RAISE EXCEPTION 'You can read pharmacy records but not change them'; END IF;
  IF p_need = 'manage' AND l <> 'manage' THEN RAISE EXCEPTION 'Only owners and admins can do that'; END IF;
  RETURN l;
END $$;

CREATE OR REPLACE FUNCTION commerce.ph_log(p_tenant uuid, p_action text, p_rx uuid DEFAULT NULL, p_detail text DEFAULT NULL)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO commerce.pharmacy_access_log (tenant_id, user_id, action, prescription_id, detail)
  VALUES (p_tenant, auth.uid(), p_action, p_rx, left(p_detail, 300));
$$;

CREATE OR REPLACE FUNCTION commerce.ph_balance(p_tenant uuid, p_item uuid)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT balance FROM commerce.cd_register WHERE tenant_id = p_tenant AND item_id = p_item ORDER BY id DESC LIMIT 1;
$$;

-- Writes one register line with the running balance. Serialised per drug.
CREATE OR REPLACE FUNCTION commerce.ph_cd_write(p_tenant uuid, p_item uuid, p_kind text, p_qty int, p_order uuid, p_rx uuid,
  p_customer text, p_prescriber text, p_reference text, p_note text, p_witness text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_bal int; v_id bigint;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('cd:' || p_item::text, 0));
  v_bal := coalesce(commerce.ph_balance(p_tenant, p_item), 0) + p_qty;
  IF v_bal < 0 THEN
    RAISE EXCEPTION 'The register balance for % would go below zero (%). Record the stock received first.',
      (SELECT name FROM inventory.items WHERE id = p_item), v_bal;
  END IF;
  INSERT INTO commerce.cd_register (tenant_id, item_id, kind, quantity, balance, order_id, prescription_id, customer_name, prescriber,
    reference, note, witness, created_by)
  VALUES (p_tenant, p_item, p_kind, p_qty, v_bal, p_order, p_rx, left(p_customer, 120), left(p_prescriber, 200),
    nullif(left(btrim(coalesce(p_reference, '')), 200), ''), nullif(left(btrim(coalesce(p_note, '')), 500), ''),
    nullif(left(btrim(coalesce(p_witness, '')), 120), ''), auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- ================================================================ pharmacy: drug list (not health data, any member reads)
-- Used by the register for prescription flags and generic substitutes
CREATE OR REPLACE FUNCTION commerce.pharmacy_catalog(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'level', commerce.ph_level(p_tenant),
    'drugs', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', d.item_id, 'name', i.name, 'price', round(coalesce(i.price, 0), 2),
        'quantity', i.quantity, 'ingredient', d.ingredient, 'strength', d.strength, 'form', d.form, 'is_generic', d.is_generic,
        'needs_rx', d.needs_rx, 'controlled', d.controlled, 'schedule', d.schedule) ORDER BY i.name)
      FROM commerce.pharmacy_drugs d JOIN inventory.items i ON i.id = d.item_id AND i.tenant_id = d.tenant_id
      WHERE d.tenant_id = p_tenant), '[]'));
END $$;

-- p_data: ingredient, strength, form, is_generic, needs_rx, controlled, schedule.
-- Turning 'controlled' on for the first time opens the register at the current stock.
CREATE OR REPLACE FUNCTION commerce.pharmacy_save_drug(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE it inventory.items; v_ctrl boolean := coalesce((p_data ->> 'controlled')::boolean, false);
BEGIN
  IF v_ctrl OR EXISTS (SELECT 1 FROM commerce.pharmacy_drugs WHERE tenant_id = p_tenant AND item_id = p_item AND controlled) THEN
    PERFORM commerce.ph_require(p_tenant, 'manage');
  ELSE
    PERFORM accounting.require_manager(p_tenant);
  END IF;
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF it.id IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  INSERT INTO commerce.pharmacy_drugs (tenant_id, item_id, ingredient, strength, form, is_generic, needs_rx, controlled, schedule, updated_at)
  VALUES (p_tenant, p_item,
    nullif(left(btrim(coalesce(p_data ->> 'ingredient', '')), 200), ''), nullif(left(btrim(coalesce(p_data ->> 'strength', '')), 60), ''),
    nullif(left(btrim(coalesce(p_data ->> 'form', '')), 60), ''), coalesce((p_data ->> 'is_generic')::boolean, false),
    coalesce((p_data ->> 'needs_rx')::boolean, false) OR v_ctrl, v_ctrl, nullif(left(btrim(coalesce(p_data ->> 'schedule', '')), 40), ''), now())
  ON CONFLICT (tenant_id, item_id) DO UPDATE SET ingredient = EXCLUDED.ingredient, strength = EXCLUDED.strength, form = EXCLUDED.form,
    is_generic = EXCLUDED.is_generic, needs_rx = EXCLUDED.needs_rx, controlled = EXCLUDED.controlled, schedule = EXCLUDED.schedule, updated_at = now();
  IF v_ctrl AND NOT EXISTS (SELECT 1 FROM commerce.cd_register WHERE tenant_id = p_tenant AND item_id = p_item) THEN
    PERFORM commerce.ph_cd_write(p_tenant, p_item, 'opening', greatest(it.quantity, 0), NULL, NULL, NULL, NULL, 'Opening balance from stock', NULL, NULL);
  END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- ================================================================ pharmacy: prescriptions
CREATE OR REPLACE FUNCTION commerce.ph_rx_json(p_rx uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', r.id, 'number', r.number, 'customer_id', r.customer_id, 'customer', c.name, 'customer_phone', c.phone,
    'prescriber', r.prescriber, 'prescriber_reg', r.prescriber_reg, 'issued_on', r.issued_on, 'expires_on', r.expires_on,
    'note', r.note, 'status', r.status, 'created_at', r.created_at,
    'expired', r.expires_on IS NOT NULL AND r.expires_on < current_date,
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'item_id', x.item_id, 'drug', x.drug, 'dose', x.dose,
        'quantity', x.quantity, 'repeats', x.repeats, 'dispensed', x.dispensed, 'allowed', x.quantity * (1 + x.repeats)) ORDER BY x.drug)
      FROM commerce.prescription_items x WHERE x.prescription_id = r.id), '[]'),
    'sales', coalesce((SELECT jsonb_agg(jsonb_build_object('order_id', o.id, 'number', o.number, 'total', o.total, 'at', d.dispensed_at,
        'by', coalesce(u.raw_user_meta_data ->> 'full_name', u.email)) ORDER BY d.dispensed_at)
      FROM commerce.prescription_dispenses d JOIN commerce.orders o ON o.id = d.order_id LEFT JOIN auth.users u ON u.id = d.dispensed_by
      WHERE d.prescription_id = r.id), '[]'))
  FROM commerce.prescriptions r JOIN accounting.customers c ON c.id = r.customer_id WHERE r.id = p_rx;
$$;

-- p_customer: one customer's prescriptions (used at the register); p_search: name, phone or number
CREATE OR REPLACE FUNCTION commerce.pharmacy_prescriptions(p_tenant uuid, p_customer uuid DEFAULT NULL, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_q text := nullif(left(btrim(coalesce(p_search, '')), 100), '');
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'read');
  PERFORM commerce.ph_log(p_tenant, 'list', NULL, CASE WHEN p_customer IS NOT NULL THEN 'customer ' || p_customer::text ELSE v_q END);
  RETURN coalesce((SELECT jsonb_agg(commerce.ph_rx_json(r.id) ORDER BY r.created_at DESC) FROM (
    SELECT r.id, r.created_at FROM commerce.prescriptions r JOIN accounting.customers c ON c.id = r.customer_id
    WHERE r.tenant_id = p_tenant AND (p_customer IS NULL OR r.customer_id = p_customer)
      AND (v_q IS NULL OR c.name ILIKE '%' || v_q || '%' OR c.phone ILIKE '%' || v_q || '%' OR r.number::text = v_q OR r.prescriber ILIKE '%' || v_q || '%')
    ORDER BY r.created_at DESC LIMIT 200) r), '[]');
END $$;

-- p_data: customer_id, prescriber, prescriber_reg, issued_on, expires_on, note, items[{item_id?, drug, dose, quantity, repeats}]
CREATE OR REPLACE FUNCTION commerce.pharmacy_save_prescription(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_cust uuid := nullif(p_data ->> 'customer_id', '')::uuid; x jsonb; v_item uuid; v_drug text; v_qty int;
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'write');
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_cust AND tenant_id = p_tenant AND is_active AND name <> 'Walk-in customer') THEN
    RAISE EXCEPTION 'Choose the customer the prescription is for';
  END IF;
  IF coalesce(btrim(p_data ->> 'prescriber'), '') = '' THEN RAISE EXCEPTION 'Enter the prescriber'; END IF;
  IF jsonb_typeof(p_data -> 'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data -> 'items') = 0 THEN RAISE EXCEPTION 'Add at least one medicine'; END IF;
  IF jsonb_array_length(p_data -> 'items') > 30 THEN RAISE EXCEPTION 'A prescription can have up to 30 medicines'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('rx:' || p_tenant::text, 0));
  INSERT INTO commerce.prescriptions (tenant_id, number, customer_id, prescriber, prescriber_reg, issued_on, expires_on, note, created_by)
  VALUES (p_tenant, coalesce((SELECT max(number) FROM commerce.prescriptions WHERE tenant_id = p_tenant), 0) + 1, v_cust,
    left(btrim(p_data ->> 'prescriber'), 200), nullif(left(btrim(coalesce(p_data ->> 'prescriber_reg', '')), 80), ''),
    coalesce(nullif(p_data ->> 'issued_on', '')::date, current_date), nullif(p_data ->> 'expires_on', '')::date,
    nullif(left(btrim(coalesce(p_data ->> 'note', '')), 1000), ''), auth.uid())
  RETURNING id INTO v_id;
  FOR x IN SELECT * FROM jsonb_array_elements(p_data -> 'items') LOOP
    v_item := nullif(x ->> 'item_id', '')::uuid;
    IF v_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
    v_drug := coalesce(nullif(btrim(x ->> 'drug'), ''), (SELECT name FROM inventory.items WHERE id = v_item));
    IF v_drug IS NULL THEN RAISE EXCEPTION 'Name every medicine'; END IF;
    v_qty := nullif(x ->> 'quantity', '')::int;
    IF v_qty IS NULL OR v_qty < 1 THEN RAISE EXCEPTION 'Enter the quantity for %', v_drug; END IF;
    INSERT INTO commerce.prescription_items (tenant_id, prescription_id, item_id, drug, dose, quantity, repeats)
    VALUES (p_tenant, v_id, v_item, left(v_drug, 200), nullif(left(btrim(coalesce(x ->> 'dose', '')), 300), ''), v_qty,
      coalesce(nullif(x ->> 'repeats', '')::int, 0));
  END LOOP;
  PERFORM commerce.ph_log(p_tenant, 'create', v_id, NULL);
  RETURN commerce.ph_rx_json(v_id);
END $$;

CREATE OR REPLACE FUNCTION commerce.pharmacy_cancel_prescription(p_tenant uuid, p_rx uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'write');
  UPDATE commerce.prescriptions SET status = 'cancelled', note = left(concat_ws(E'\n', note, 'Cancelled: ' || nullif(btrim(p_reason), '')), 1000)
    WHERE id = p_rx AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only open prescriptions can be cancelled'; END IF;
  PERFORM commerce.ph_log(p_tenant, 'cancel', p_rx, p_reason);
  RETURN commerce.ph_rx_json(p_rx);
END $$;

-- After a register sale: links the sale to the prescription, counts what was dispensed and writes the
-- controlled-drug register. Safe to call again for the same sale.
CREATE OR REPLACE FUNCTION commerce.pharmacy_record_sale(p_tenant uuid, p_order uuid, p_prescription uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.orders; rx commerce.prescriptions; l record; v_left int; v_take int; x record; v_written int := 0; v_rx_needed boolean;
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'write');
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Sale not found'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This sale was cancelled or refunded'; END IF;
  SELECT bool_or(d.needs_rx) INTO v_rx_needed FROM commerce.order_lines ol
    JOIN commerce.pharmacy_drugs d ON d.tenant_id = ol.tenant_id AND d.item_id = ol.item_id WHERE ol.order_id = o.id;
  IF p_prescription IS NOT NULL THEN
    SELECT * INTO rx FROM commerce.prescriptions WHERE id = p_prescription AND tenant_id = p_tenant FOR UPDATE;
    IF rx.id IS NULL THEN RAISE EXCEPTION 'Prescription not found'; END IF;
    IF rx.customer_id IS DISTINCT FROM o.customer_id THEN RAISE EXCEPTION 'The prescription is for a different customer than the sale'; END IF;
    IF rx.status = 'cancelled' THEN RAISE EXCEPTION 'That prescription was cancelled'; END IF;
    IF rx.expires_on IS NOT NULL AND rx.expires_on < o.created_at::date THEN RAISE EXCEPTION 'That prescription expired on %', rx.expires_on; END IF;
  ELSIF coalesce(v_rx_needed, false) THEN
    RAISE EXCEPTION 'This sale has prescription medicines. Choose the prescription.';
  END IF;

  IF rx.id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.prescription_dispenses WHERE order_id = o.id) THEN
    INSERT INTO commerce.prescription_dispenses (tenant_id, prescription_id, order_id, dispensed_by) VALUES (p_tenant, rx.id, o.id, auth.uid());
    FOR l IN SELECT ol.item_id, sum(ol.quantity)::int AS qty FROM commerce.order_lines ol WHERE ol.order_id = o.id GROUP BY 1 LOOP
      v_left := l.qty;
      FOR x IN SELECT * FROM commerce.prescription_items WHERE prescription_id = rx.id AND item_id = l.item_id ORDER BY id FOR UPDATE LOOP
        v_take := least(v_left, x.quantity * (1 + x.repeats) - x.dispensed);
        IF v_take > 0 THEN
          UPDATE commerce.prescription_items SET dispensed = dispensed + v_take WHERE id = x.id;
          v_left := v_left - v_take;
        END IF;
      END LOOP;
      IF v_left > 0 AND EXISTS (SELECT 1 FROM commerce.pharmacy_drugs WHERE tenant_id = p_tenant AND item_id = l.item_id AND needs_rx) THEN
        RAISE EXCEPTION '% is more than prescription #% allows', (SELECT name FROM inventory.items WHERE id = l.item_id), rx.number;
      END IF;
    END LOOP;
    UPDATE commerce.prescriptions SET status = 'dispensed' WHERE id = rx.id
      AND NOT EXISTS (SELECT 1 FROM commerce.prescription_items WHERE prescription_id = rx.id AND dispensed < quantity * (1 + repeats));
    PERFORM commerce.ph_log(p_tenant, 'dispense', rx.id, 'Sale #' || o.number);
  END IF;

  FOR l IN SELECT ol.item_id, sum(ol.quantity)::int AS qty FROM commerce.order_lines ol
      JOIN commerce.pharmacy_drugs d ON d.tenant_id = ol.tenant_id AND d.item_id = ol.item_id AND d.controlled
      WHERE ol.order_id = o.id GROUP BY 1 LOOP
    IF EXISTS (SELECT 1 FROM commerce.cd_register WHERE order_id = o.id AND item_id = l.item_id AND kind = 'sold') THEN CONTINUE; END IF;
    PERFORM commerce.ph_cd_write(p_tenant, l.item_id, 'sold', -l.qty, o.id, rx.id, o.customer_name, rx.prescriber,
      CASE WHEN rx.id IS NOT NULL THEN 'Rx #' || rx.number || ' · sale #' || o.number ELSE 'Sale #' || o.number END, NULL, NULL);
    v_written := v_written + 1;
  END LOOP;
  RETURN jsonb_build_object('success', true, 'register_lines', v_written, 'prescription', CASE WHEN rx.id IS NOT NULL THEN rx.number END);
END $$;

-- ================================================================ pharmacy: controlled-drug register
CREATE OR REPLACE FUNCTION commerce.cd_overview(p_tenant uuid, p_item uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_level text;
BEGIN
  v_level := commerce.ph_require(p_tenant, 'read');
  PERFORM commerce.ph_log(p_tenant, 'register', NULL, coalesce(p_item::text, 'overview'));
  RETURN jsonb_build_object('level', v_level,
    'drugs', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', d.item_id, 'name', i.name, 'schedule', d.schedule, 'strength', d.strength,
        'form', d.form, 'balance', coalesce(commerce.ph_balance(p_tenant, d.item_id), 0), 'stock', i.quantity,
        'last_check', (SELECT jsonb_build_object('at', c.checked_at, 'counted', c.counted, 'register_balance', c.register_balance)
          FROM commerce.cd_checks c WHERE c.tenant_id = p_tenant AND c.item_id = d.item_id ORDER BY c.checked_at DESC LIMIT 1)) ORDER BY i.name)
      FROM commerce.pharmacy_drugs d JOIN inventory.items i ON i.id = d.item_id WHERE d.tenant_id = p_tenant AND d.controlled), '[]'),
    'entries', coalesce((SELECT jsonb_agg(e ORDER BY (e ->> 'id')::bigint DESC) FROM (
      SELECT jsonb_build_object('id', r.id, 'item_id', r.item_id, 'name', i.name, 'kind', r.kind, 'quantity', r.quantity, 'balance', r.balance,
        'order_id', r.order_id, 'order_number', o.number, 'prescription_id', r.prescription_id, 'prescription_number', rx.number,
        'customer', r.customer_name, 'prescriber', r.prescriber, 'reference', r.reference, 'note', r.note, 'witness', r.witness,
        'by', coalesce(u.raw_user_meta_data ->> 'full_name', u.email), 'at', r.created_at) AS e
      FROM commerce.cd_register r JOIN inventory.items i ON i.id = r.item_id
      LEFT JOIN commerce.orders o ON o.id = r.order_id LEFT JOIN commerce.prescriptions rx ON rx.id = r.prescription_id
      LEFT JOIN auth.users u ON u.id = r.created_by
      WHERE r.tenant_id = p_tenant AND (p_item IS NULL OR r.item_id = p_item)
      ORDER BY r.id DESC LIMIT 300) s), '[]'),
    -- Register sales of controlled drugs that have no register line yet
    'unrecorded', coalesce((SELECT jsonb_agg(jsonb_build_object('order_id', o.id, 'number', o.number, 'customer', o.customer_name,
        'at', o.created_at, 'item', i.name, 'quantity', ol.quantity) ORDER BY o.created_at DESC)
      FROM commerce.order_lines ol JOIN commerce.orders o ON o.id = ol.order_id
      JOIN commerce.pharmacy_drugs d ON d.tenant_id = ol.tenant_id AND d.item_id = ol.item_id AND d.controlled
      JOIN inventory.items i ON i.id = ol.item_id
      WHERE ol.tenant_id = p_tenant AND o.status NOT IN ('cancelled', 'refunded')
        AND o.created_at >= (SELECT min(created_at) FROM commerce.cd_register WHERE tenant_id = p_tenant AND item_id = ol.item_id)
        AND NOT EXISTS (SELECT 1 FROM commerce.cd_register r WHERE r.order_id = o.id AND r.item_id = ol.item_id AND r.kind = 'sold')), '[]'),
    'checks', CASE WHEN v_level = 'manage' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', i.name, 'register_balance', c.register_balance,
        'stock', c.stock_quantity, 'counted', c.counted, 'difference', c.counted - c.register_balance, 'note', c.note,
        'by', coalesce(u.raw_user_meta_data ->> 'full_name', u.email), 'at', c.checked_at) ORDER BY c.checked_at DESC)
      FROM (SELECT * FROM commerce.cd_checks WHERE tenant_id = p_tenant ORDER BY checked_at DESC LIMIT 100) c
      JOIN inventory.items i ON i.id = c.item_id LEFT JOIN auth.users u ON u.id = c.checked_by), '[]') END);
END $$;

-- Stock in or out of the register by hand: received, returned (by a patient), destroyed, adjusted (+/-)
CREATE OR REPLACE FUNCTION commerce.cd_record(p_tenant uuid, p_item uuid, p_kind text, p_quantity int, p_reference text, p_note text, p_witness text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_qty int;
BEGIN
  PERFORM commerce.ph_require(p_tenant, CASE WHEN p_kind IN ('adjusted', 'destroyed') THEN 'manage' ELSE 'write' END);
  IF NOT EXISTS (SELECT 1 FROM commerce.pharmacy_drugs WHERE tenant_id = p_tenant AND item_id = p_item AND controlled) THEN
    RAISE EXCEPTION 'That item is not a controlled drug';
  END IF;
  IF p_kind NOT IN ('received', 'returned', 'destroyed', 'adjusted') THEN RAISE EXCEPTION 'Choose what happened to the stock'; END IF;
  IF coalesce(p_quantity, 0) = 0 THEN RAISE EXCEPTION 'Enter the quantity'; END IF;
  IF p_kind <> 'adjusted' AND p_quantity < 0 THEN RAISE EXCEPTION 'Enter the quantity as a positive number'; END IF;
  IF p_kind IN ('adjusted', 'destroyed') AND coalesce(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'Add a reason, so the register explains itself'; END IF;
  IF p_kind = 'destroyed' AND coalesce(btrim(p_witness), '') = '' THEN RAISE EXCEPTION 'Name the witness to the destruction'; END IF;
  IF p_kind = 'received' AND coalesce(btrim(p_reference), '') = '' THEN RAISE EXCEPTION 'Enter the supplier and invoice or delivery note'; END IF;
  v_qty := CASE WHEN p_kind = 'destroyed' THEN -p_quantity ELSE p_quantity END;
  PERFORM commerce.ph_cd_write(p_tenant, p_item, p_kind, v_qty, NULL, NULL, NULL, NULL, p_reference, p_note, p_witness);
  RETURN jsonb_build_object('success', true, 'balance', commerce.ph_balance(p_tenant, p_item));
END $$;

-- Owner/admin stock check: counted vs register balance vs stock on hand
CREATE OR REPLACE FUNCTION commerce.cd_check(p_tenant uuid, p_item uuid, p_counted int, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_bal int; v_stock int;
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'manage');
  IF NOT EXISTS (SELECT 1 FROM commerce.pharmacy_drugs WHERE tenant_id = p_tenant AND item_id = p_item AND controlled) THEN
    RAISE EXCEPTION 'That item is not a controlled drug';
  END IF;
  IF p_counted IS NULL OR p_counted < 0 THEN RAISE EXCEPTION 'Enter what you counted'; END IF;
  v_bal := coalesce(commerce.ph_balance(p_tenant, p_item), 0);
  SELECT quantity INTO v_stock FROM inventory.items WHERE id = p_item;
  IF p_counted <> v_bal AND coalesce(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'The count is different from the register. Add a note.'; END IF;
  INSERT INTO commerce.cd_checks (tenant_id, item_id, register_balance, stock_quantity, counted, note, checked_by)
  VALUES (p_tenant, p_item, v_bal, coalesce(v_stock, 0), p_counted, nullif(left(btrim(coalesce(p_note, '')), 500), ''), auth.uid());
  PERFORM commerce.ph_log(p_tenant, 'check', NULL, p_item::text || ' counted ' || p_counted || ' register ' || v_bal);
  RETURN jsonb_build_object('register_balance', v_bal, 'stock', v_stock, 'counted', p_counted, 'difference', p_counted - v_bal);
END $$;

CREATE OR REPLACE FUNCTION commerce.pharmacy_access(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'manage');
  RETURN jsonb_build_object(
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'role', m.role,
        'name', coalesce(u.raw_user_meta_data ->> 'full_name', u.email), 'email', u.email,
        'granted', s.user_id IS NOT NULL, 'can_write', coalesce(s.can_write, false)) ORDER BY u.email)
      FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id
      LEFT JOIN commerce.pharmacy_staff s ON s.tenant_id = m.tenant_id AND s.user_id = m.user_id
      WHERE m.tenant_id = p_tenant), '[]'),
    'log', coalesce((SELECT jsonb_agg(jsonb_build_object('at', l.at, 'action', l.action, 'detail', l.detail, 'prescription', rx.number,
        'who', coalesce(u.raw_user_meta_data ->> 'full_name', u.email)) ORDER BY l.at DESC)
      FROM (SELECT * FROM commerce.pharmacy_access_log WHERE tenant_id = p_tenant ORDER BY at DESC LIMIT 200) l
      LEFT JOIN auth.users u ON u.id = l.user_id LEFT JOIN commerce.prescriptions rx ON rx.id = l.prescription_id), '[]'));
END $$;

CREATE OR REPLACE FUNCTION commerce.pharmacy_grant(p_tenant uuid, p_user uuid, p_on boolean, p_can_write boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'manage');
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_on THEN
    INSERT INTO commerce.pharmacy_staff (tenant_id, user_id, can_write, granted_by) VALUES (p_tenant, p_user, coalesce(p_can_write, true), auth.uid())
    ON CONFLICT (tenant_id, user_id) DO UPDATE SET can_write = EXCLUDED.can_write, granted_by = EXCLUDED.granted_by, granted_at = now();
  ELSE
    DELETE FROM commerce.pharmacy_staff WHERE tenant_id = p_tenant AND user_id = p_user;
  END IF;
  PERFORM commerce.ph_log(p_tenant, CASE WHEN p_on THEN 'grant' ELSE 'revoke' END, NULL,
    p_user::text || CASE WHEN p_on AND p_can_write THEN ' read and write' WHEN p_on THEN ' read only' ELSE '' END);
  RETURN jsonb_build_object('success', true);
END $$;

-- ================================================================ grocery: scale labels and shelf labels
CREATE OR REPLACE FUNCTION commerce.grocery_data(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE st commerce.scale_settings; cfg commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  cfg := commerce.settings_or_default(p_tenant);
  SELECT * INTO st FROM commerce.scale_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'currency', cfg.currency, 'shop_name', cfg.shop_name,
    'scale', jsonb_build_object('prefixes', coalesce(st.prefixes, '20,21,22,23,24,25,26,27,28,29'), 'code_digits', coalesce(st.code_digits, 5),
      'value_check', coalesce(st.value_check, false), 'value_kind', coalesce(st.value_kind, 'price'), 'value_decimals', coalesce(st.value_decimals, 2),
      'saved', st.tenant_id IS NOT NULL),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', g.item_id, 'by_weight', g.by_weight, 'plu', g.plu,
        'price_per_kg', g.price_per_kg, 'step_grams', g.step_grams, 'content_qty', g.content_qty, 'content_unit', g.content_unit))
      FROM commerce.grocery_items g WHERE g.tenant_id = p_tenant), '[]'));
END $$;

CREATE OR REPLACE FUNCTION commerce.save_scale_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_pre text := regexp_replace(coalesce(p_data ->> 'prefixes', ''), '[[:space:]]', '', 'g');
  v_code int := coalesce(nullif(p_data ->> 'code_digits', '')::int, 5);
  v_check boolean := coalesce((p_data ->> 'value_check')::boolean, false); p text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_pre !~ '^[0-9]{1,3}(,[0-9]{1,3})*$' THEN RAISE EXCEPTION 'Enter the label prefixes as numbers separated by commas, like 20,21,22'; END IF;
  FOREACH p IN ARRAY string_to_array(v_pre, ',') LOOP
    IF 12 - length(p) - v_code - v_check::int < 4 THEN
      RAISE EXCEPTION 'With prefix % and a % digit item code there is no room left for the price or weight', p, v_code;
    END IF;
  END LOOP;
  INSERT INTO commerce.scale_settings (tenant_id, prefixes, code_digits, value_check, value_kind, value_decimals, updated_at)
  VALUES (p_tenant, v_pre, v_code, v_check, coalesce(nullif(p_data ->> 'value_kind', ''), 'price'), coalesce(nullif(p_data ->> 'value_decimals', '')::int, 2), now())
  ON CONFLICT (tenant_id) DO UPDATE SET prefixes = EXCLUDED.prefixes, code_digits = EXCLUDED.code_digits, value_check = EXCLUDED.value_check,
    value_kind = EXCLUDED.value_kind, value_decimals = EXCLUDED.value_decimals, updated_at = now();
  RETURN jsonb_build_object('success', true);
END $$;

-- p_data: by_weight, plu, price_per_kg, step_grams, content_qty, content_unit.
-- A weighed item counts its stock in steps of step_grams, and its till price becomes the price of one step
-- (rounded up to the cent; the register takes off the difference so the customer pays the label price).
CREATE OR REPLACE FUNCTION commerce.save_grocery_item(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_w boolean := coalesce((p_data ->> 'by_weight')::boolean, false); v_plu text := nullif(btrim(coalesce(p_data ->> 'plu', '')), '');
  v_kg numeric := round(nullif(p_data ->> 'price_per_kg', '')::numeric, 2); v_step int := coalesce(nullif(p_data ->> 'step_grams', '')::int, 10);
  v_cq numeric := nullif(p_data ->> 'content_qty', '')::numeric; v_cu text := nullif(p_data ->> 'content_unit', ''); v_step_price numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_plu IS NOT NULL AND v_plu !~ '^[0-9]{1,6}$' THEN RAISE EXCEPTION 'The scale code is the number the scale prints, up to 6 digits'; END IF;
  IF v_w AND (v_plu IS NULL OR v_kg IS NULL OR v_kg <= 0) THEN RAISE EXCEPTION 'A weighed item needs its scale code and price per kg'; END IF;
  IF v_plu IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.grocery_items WHERE tenant_id = p_tenant AND ltrim(plu, '0') = ltrim(v_plu, '0') AND item_id <> p_item) THEN
    RAISE EXCEPTION 'Scale code % is already used by another item', v_plu;
  END IF;
  INSERT INTO commerce.grocery_items (tenant_id, item_id, by_weight, plu, price_per_kg, step_grams, content_qty, content_unit, updated_at)
  VALUES (p_tenant, p_item, v_w, v_plu, v_kg, v_step, v_cq, v_cu, now())
  ON CONFLICT (tenant_id, item_id) DO UPDATE SET by_weight = EXCLUDED.by_weight, plu = EXCLUDED.plu, price_per_kg = EXCLUDED.price_per_kg,
    step_grams = EXCLUDED.step_grams, content_qty = EXCLUDED.content_qty, content_unit = EXCLUDED.content_unit, updated_at = now();
  IF v_w THEN
    v_step_price := round(ceil(v_kg * v_step / 1000 * 100) / 100, 2);
    UPDATE inventory.items SET price = v_step_price, unit = v_step || ' g' WHERE id = p_item AND tenant_id = p_tenant;
  END IF;
  RETURN jsonb_build_object('success', true, 'step_price', v_step_price);
END $$;

-- ================================================================ electronics: instalment plans
CREATE OR REPLACE FUNCTION commerce.inst_paid(p_plan uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(least(i.amount, coalesce(i.amount_paid, 0) + coalesce(i.amount_credited, 0)), 0)
  FROM commerce.instalment_plans p JOIN accounting.invoices i ON i.id = p.invoice_id WHERE p.id = p_plan;
$$;

CREATE OR REPLACE FUNCTION commerce.inst_last_due(p_count int, p_freq text, p_first date)
RETURNS date LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_freq WHEN 'week' THEN p_first + (p_count - 1) * 7 WHEN 'fortnight' THEN p_first + (p_count - 1) * 14
    ELSE (p_first + make_interval(months => p_count - 1))::date END;
$$;

-- Builds the schedule: line 0 = down payment (today), then count equal instalments; rounding lands on the last one
CREATE OR REPLACE FUNCTION commerce.inst_write_lines(p_tenant uuid, p_plan uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl commerce.instalment_plans; v_each numeric; v_rest numeric; n int;
BEGIN
  SELECT * INTO pl FROM commerce.instalment_plans WHERE id = p_plan;
  IF pl.down_payment > 0 THEN
    INSERT INTO commerce.instalment_lines (tenant_id, plan_id, position, due_date, amount) VALUES (p_tenant, pl.id, 0, current_date, round(pl.down_payment, 2));
  END IF;
  v_rest := round(pl.total - pl.down_payment, 2);
  v_each := trunc(v_rest / pl.count, 2);
  FOR n IN 1..pl.count LOOP
    INSERT INTO commerce.instalment_lines (tenant_id, plan_id, position, due_date, amount)
    VALUES (p_tenant, pl.id, n, commerce.inst_last_due(n, pl.frequency, pl.first_due),
      CASE WHEN n = pl.count THEN v_rest - v_each * (pl.count - 1) ELSE v_each END);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION commerce.inst_check_terms(p_total numeric, p_down numeric, p_count int, p_freq text, p_first date)
RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  IF p_down < 0 OR p_down >= p_total THEN RAISE EXCEPTION 'The down payment must be less than the total'; END IF;
  IF p_count IS NULL OR p_count < 1 OR p_count > 60 THEN RAISE EXCEPTION 'Choose 1 to 60 instalments'; END IF;
  IF p_freq NOT IN ('week', 'fortnight', 'month') THEN RAISE EXCEPTION 'Instalments are weekly, every two weeks or monthly'; END IF;
  IF p_first IS NULL OR p_first < current_date THEN RAISE EXCEPTION 'The first instalment cannot be in the past'; END IF;
  IF (p_total - p_down) / p_count < 0.01 THEN RAISE EXCEPTION 'Each instalment must be at least one cent'; END IF;
END $$;

-- Records money against the plan's invoice and keeps the order and plan in step
CREATE OR REPLACE FUNCTION commerce.inst_take(p_tenant uuid, p_plan uuid, p_amount numeric, p_method text, p_reference text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pl commerce.instalment_plans; inv accounting.invoices; v_pay uuid; v_shift uuid; v_left numeric; o commerce.orders; v_amt numeric := round(p_amount, 2);
BEGIN
  SELECT * INTO pl FROM commerce.instalment_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  SELECT * INTO inv FROM accounting.invoices WHERE id = pl.invoice_id FOR UPDATE;
  IF inv.status = 'void' THEN RAISE EXCEPTION 'The invoice for this plan was voided'; END IF;
  v_left := inv.amount - coalesce(inv.amount_paid, 0) - coalesce(inv.amount_credited, 0);
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter the amount received'; END IF;
  IF v_amt > round(v_left, 2) THEN RAISE EXCEPTION 'Only % is still owed on this plan', to_char(v_left, 'FM999999990.00'); END IF;
  IF p_method NOT IN ('cash', 'card', 'bank') THEN RAISE EXCEPTION 'Payments can be cash, card or bank'; END IF;
  SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
  IF p_method = 'cash' AND pl.order_id IS NOT NULL AND v_shift IS NULL THEN RAISE EXCEPTION 'Open the till before you take cash'; END IF;
  v_pay := accounting.record_payment(p_tenant, inv.id, NULL, commerce.account_for(p_tenant, p_method), current_date, v_amt,
    left(coalesce(nullif(btrim(p_reference), ''), 'Instalment') || ' · ' || inv.invoice_number, 200), commerce.pay_rate(p_tenant, inv));
  INSERT INTO commerce.instalment_receipts (tenant_id, plan_id, amount, method, payment_id, reference, received_by)
  VALUES (p_tenant, pl.id, v_amt, p_method, v_pay, nullif(left(btrim(coalesce(p_reference, '')), 200), ''), auth.uid());
  IF pl.order_id IS NOT NULL THEN
    INSERT INTO commerce.order_payments (tenant_id, order_id, shift_id, method, amount, tendered, payment_id, reference, created_by)
    VALUES (p_tenant, pl.order_id, CASE WHEN p_method = 'cash' THEN v_shift END, p_method, v_amt,
      CASE WHEN p_method = 'cash' THEN v_amt END, v_pay, 'Instalment', auth.uid());
    UPDATE commerce.orders SET paid_amount = paid_amount + v_amt WHERE id = pl.order_id RETURNING * INTO o;
    IF o.paid_amount >= o.total THEN UPDATE commerce.orders SET status = 'paid', paid_at = now() WHERE id = o.id AND status = 'new'; END IF;
  END IF;
  IF commerce.inst_paid(pl.id) >= pl.total THEN UPDATE commerce.instalment_plans SET status = 'completed' WHERE id = pl.id; END IF;
  RETURN v_pay;
END $$;

-- Sell from the register on instalments. p_data: customer_id, lines (as the register), down_payment, down_method,
-- count, frequency, first_due, note. Needs an owner/admin (it is credit). The till must be open for a cash down payment.
CREATE OR REPLACE FUNCTION commerce.instalment_sale(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings := commerce.settings_or_default(p_tenant); c accounting.customers; v_lines jsonb; v_sub numeric; v_disc numeric; v_tax numeric;
  v_total numeric; v_down numeric := round(coalesce(nullif(p_data ->> 'down_payment', '')::numeric, 0), 2); v_count int := nullif(p_data ->> 'count', '')::int;
  v_freq text := coalesce(nullif(p_data ->> 'frequency', ''), 'month'); v_first date := nullif(p_data ->> 'first_due', '')::date;
  v_method text := coalesce(nullif(p_data ->> 'down_method', ''), 'cash'); v_number int; v_order uuid; v_inv uuid; inv accounting.invoices; v_plan uuid; v_shift uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.customers WHERE id = nullif(p_data ->> 'customer_id', '')::uuid AND tenant_id = p_tenant AND is_active;
  IF c.id IS NULL OR c.name = 'Walk-in customer' THEN RAISE EXCEPTION 'Choose the customer who will pay the instalments'; END IF;
  SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
  IF v_down > 0 AND v_method = 'cash' AND v_shift IS NULL THEN RAISE EXCEPTION 'Open the till before you take a cash down payment'; END IF;
  v_lines := commerce.price_lines(p_tenant, p_data -> 'lines', false);
  SELECT sum((l ->> 'net')::numeric), sum((l ->> 'discount')::numeric), sum((l ->> 'tax')::numeric) INTO v_sub, v_disc, v_tax FROM jsonb_array_elements(v_lines) l;
  v_total := v_sub + v_tax;
  PERFORM commerce.inst_check_terms(v_total, v_down, v_count, v_freq, v_first);
  v_number := commerce.next_number(p_tenant);
  INSERT INTO commerce.orders (tenant_id, number, channel, status, payment_method, customer_id, customer_name, email, phone, note,
      currency, subtotal, discount, shipping, tax, total, points_redeemed, points_value, paid_amount, shift_id, created_by)
  VALUES (p_tenant, v_number, 'pos', 'new', 'register', c.id, c.name, c.email, c.phone,
    left(concat_ws(' · ', 'On instalments', nullif(btrim(coalesce(p_data ->> 'note', '')), '')), 500),
    s.currency, v_sub, v_disc, 0, v_tax, v_total, 0, 0, 0, v_shift, auth.uid())
  RETURNING id INTO v_order;
  PERFORM commerce.save_lines(p_tenant, v_order, v_lines);
  v_inv := accounting.issue_invoice_from_lines(p_tenant, c.id, current_date, commerce.inst_last_due(v_count, v_freq, v_first), s.currency, NULL, NULL,
    commerce.invoice_lines(v_lines, 0), 'Instalment sale #' || v_number, true);
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_inv;
  IF inv.amount <> v_total THEN RAISE EXCEPTION 'The sale total did not add up. Please try again.'; END IF;
  UPDATE commerce.orders SET invoice_id = v_inv WHERE id = v_order;
  INSERT INTO commerce.instalment_plans (tenant_id, invoice_id, order_id, customer_id, total, down_payment, frequency, count, first_due, note, created_by)
  VALUES (p_tenant, v_inv, v_order, c.id, v_total, v_down, v_freq, v_count, v_first, nullif(left(btrim(coalesce(p_data ->> 'note', '')), 500), ''), auth.uid())
  RETURNING id INTO v_plan;
  PERFORM commerce.inst_write_lines(p_tenant, v_plan);
  IF v_down > 0 THEN PERFORM commerce.inst_take(p_tenant, v_plan, v_down, v_method, 'Down payment'); END IF;
  RETURN jsonb_build_object('plan_id', v_plan, 'order_id', v_order, 'number', v_number, 'invoice_number', inv.invoice_number, 'total', v_total);
END $$;

-- Puts the balance of an existing open invoice on an instalment plan (invoice sales)
CREATE OR REPLACE FUNCTION commerce.instalment_from_invoice(p_tenant uuid, p_invoice uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE inv accounting.invoices; v_paid numeric; v_count int := nullif(p_data ->> 'count', '')::int; v_freq text := coalesce(nullif(p_data ->> 'frequency', ''), 'month');
  v_first date := nullif(p_data ->> 'first_due', '')::date; v_plan uuid; v_down numeric := round(coalesce(nullif(p_data ->> 'down_payment', '')::numeric, 0), 2);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant FOR UPDATE;
  IF inv.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status IN ('void', 'draft', 'paid') THEN RAISE EXCEPTION 'Only sent invoices with money still owed can go on a plan'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.instalment_plans WHERE invoice_id = inv.id) THEN RAISE EXCEPTION 'That invoice already has an instalment plan'; END IF;
  v_paid := coalesce(inv.amount_paid, 0) + coalesce(inv.amount_credited, 0);
  IF inv.amount - v_paid <= 0 THEN RAISE EXCEPTION 'Nothing is owed on that invoice'; END IF;
  -- What was already paid counts toward the down payment; more can be taken now
  PERFORM commerce.inst_check_terms(inv.amount, v_paid + v_down, v_count, v_freq, v_first);
  INSERT INTO commerce.instalment_plans (tenant_id, invoice_id, order_id, customer_id, total, down_payment, frequency, count, first_due, note, created_by)
  VALUES (p_tenant, inv.id, (SELECT id FROM commerce.orders WHERE invoice_id = inv.id AND tenant_id = p_tenant LIMIT 1), inv.customer_id, inv.amount,
    v_paid + v_down, v_freq, v_count, v_first, nullif(left(btrim(coalesce(p_data ->> 'note', '')), 500), ''), auth.uid())
  RETURNING id INTO v_plan;
  PERFORM commerce.inst_write_lines(p_tenant, v_plan);
  UPDATE accounting.invoices SET due_date = greatest(due_date, commerce.inst_last_due(v_count, v_freq, v_first)) WHERE id = inv.id;
  IF v_down > 0 THEN PERFORM commerce.inst_take(p_tenant, v_plan, v_down, coalesce(nullif(p_data ->> 'down_method', ''), 'bank'), 'Down payment'); END IF;
  RETURN jsonb_build_object('plan_id', v_plan);
END $$;

CREATE OR REPLACE FUNCTION commerce.instalment_receive(p_tenant uuid, p_plan uuid, p_amount numeric, p_method text, p_reference text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.instalment_plans WHERE id = p_plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Plan not found'; END IF;
  PERFORM commerce.inst_take(p_tenant, p_plan, p_amount, p_method, p_reference);
  RETURN jsonb_build_object('success', true, 'paid', commerce.inst_paid(p_plan));
END $$;

CREATE OR REPLACE FUNCTION commerce.instalments_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  -- Payments can also arrive through Accounting; keep plan status in step
  FOR r IN SELECT id, total FROM commerce.instalment_plans WHERE tenant_id = p_tenant AND status = 'active' LOOP
    IF commerce.inst_paid(r.id) >= r.total THEN UPDATE commerce.instalment_plans SET status = 'completed' WHERE id = r.id; END IF;
  END LOOP;
  RETURN jsonb_build_object('today', current_date, 'currency', (commerce.settings_or_default(p_tenant)).currency,
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'plans', coalesce((SELECT jsonb_agg(x ORDER BY x ->> 'status', x ->> 'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', p.id, 'status', p.status, 'customer_id', p.customer_id, 'customer', c.name, 'phone', c.phone, 'email', c.email,
        'total', p.total, 'down_payment', p.down_payment, 'frequency', p.frequency, 'count', p.count, 'first_due', p.first_due, 'note', p.note,
        'created_at', p.created_at, 'invoice_id', i.id, 'invoice_number', i.invoice_number, 'order_number', o.number, 'paid', commerce.inst_paid(p.id),
        'lines', (SELECT jsonb_agg(jsonb_build_object('position', l.position, 'due_date', l.due_date, 'amount', l.amount,
            'paid', greatest(0, least(l.amount, commerce.inst_paid(p.id) - coalesce((SELECT sum(b.amount) FROM commerce.instalment_lines b
              WHERE b.plan_id = p.id AND b.position < l.position), 0)))) ORDER BY l.position)
          FROM commerce.instalment_lines l WHERE l.plan_id = p.id),
        'receipts', coalesce((SELECT jsonb_agg(jsonb_build_object('amount', rc.amount, 'method', rc.method, 'reference', rc.reference,
            'at', rc.received_at, 'by', coalesce(u.raw_user_meta_data ->> 'full_name', u.email)) ORDER BY rc.received_at)
          FROM commerce.instalment_receipts rc LEFT JOIN auth.users u ON u.id = rc.received_by WHERE rc.plan_id = p.id), '[]')) AS x
      FROM commerce.instalment_plans p JOIN accounting.invoices i ON i.id = p.invoice_id
      JOIN accounting.customers c ON c.id = p.customer_id LEFT JOIN commerce.orders o ON o.id = p.order_id
      WHERE p.tenant_id = p_tenant ORDER BY p.created_at DESC LIMIT 500) s), '[]'),
    'open_invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', c.name, 'amount', i.amount,
        'owed', i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 'date', i.invoice_date) ORDER BY i.invoice_date DESC)
      FROM (SELECT * FROM accounting.invoices iv WHERE iv.tenant_id = p_tenant AND iv.status NOT IN ('void', 'draft', 'paid')
        AND iv.amount - coalesce(iv.amount_paid, 0) - coalesce(iv.amount_credited, 0) > 0
        AND NOT EXISTS (SELECT 1 FROM commerce.instalment_plans ip WHERE ip.invoice_id = iv.id)
        ORDER BY iv.invoice_date DESC LIMIT 200) i JOIN accounting.customers c ON c.id = i.customer_id), '[]'));
END $$;

-- ================================================================ grants
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'commerce.ph_level(uuid)','commerce.ph_require(uuid,text)','commerce.ph_log(uuid,text,uuid,text)','commerce.ph_balance(uuid,uuid)',
    'commerce.ph_cd_write(uuid,uuid,text,integer,uuid,uuid,text,text,text,text,text)','commerce.ph_rx_json(uuid)',
    'commerce.inst_paid(uuid)','commerce.inst_write_lines(uuid,uuid)','commerce.inst_check_terms(numeric,numeric,integer,text,date)',
    'commerce.inst_last_due(integer,text,date)','commerce.inst_take(uuid,uuid,numeric,text,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'commerce.pharmacy_catalog(uuid)','commerce.pharmacy_save_drug(uuid,uuid,jsonb)','commerce.pharmacy_prescriptions(uuid,uuid,text)',
    'commerce.pharmacy_save_prescription(uuid,jsonb)','commerce.pharmacy_cancel_prescription(uuid,uuid,text)',
    'commerce.pharmacy_record_sale(uuid,uuid,uuid)','commerce.cd_overview(uuid,uuid)','commerce.cd_record(uuid,uuid,text,integer,text,text,text)',
    'commerce.cd_check(uuid,uuid,integer,text)','commerce.pharmacy_access(uuid)','commerce.pharmacy_grant(uuid,uuid,boolean,boolean)',
    'commerce.grocery_data(uuid)','commerce.save_scale_settings(uuid,jsonb)','commerce.save_grocery_item(uuid,uuid,jsonb)',
    'commerce.instalment_sale(uuid,jsonb)','commerce.instalment_from_invoice(uuid,uuid,jsonb)','commerce.instalment_receive(uuid,uuid,numeric,text,text)',
    'commerce.instalments_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
