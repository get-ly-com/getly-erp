-- 895: Field service price book and customer equipment at site.
--
-- Price book (/saas/field/price-book)
--   Flat-rate services: a code, a name, a description the customer reads, a category, a fixed price, the labour hours
--   included and the materials included (inventory items and quantities). Services can be grouped into a family with
--   Good, Better and Best tiers (for example "Boiler replacement" in three versions) so an estimate can be filled with
--   all three options in one go.
--   Materials: inventory items with a markup. The sell price is the item's average cost plus the markup; an item with no
--   cost yet sells at its list price.
--   Choice on the CRM price books (revenue.price_books / price_book_entries): not reused. They are per-item sell prices
--   per customer group with floor prices for quote approval, and have no place for labour hours, included materials or
--   tiers. Field materials use inventory items directly, like job parts already do.
--   Estimates keep their lines in field.estimates.options; a line picked from the price book also keeps service_id or
--   item_id (clean_options now passes them through). Typing a line by hand still works.
--   Jobs get extra charge lines (field.job_lines): a flat-rate service, or a line typed by hand. Adding a service can take
--   its included materials off stock as job parts at no charge (they are in the fixed price). A material from the price
--   book is added as a normal job part at its marked-up price. draft_invoice bills the lines and skips the included parts.
--
-- Customer equipment (/saas/field/equipment)
--   One row per unit at a customer site: customer and site, type, make, model, serial number, install date, warranty end,
--   location note, service interval, last and next service, photos (field-photos bucket, <tenant>/equipment/<unit>/<file>)
--   and custom fields (a flat JSON object). Jobs link to one or more units (field.job_equipment), which gives each unit a
--   service history. When a linked job is completed the unit's last service date is set and, with an interval, the next.
--   A daily job sends bell alerts to owners and admins when a warranty ends within the lead days (default 30), at 7 days,
--   and when it has ended; and when a service is due within 14 days or is overdue. Each workspace can switch them off.
--
-- Gates: members read, editors (not viewers) change equipment and job lines, owners and admins (or Access managers) set
-- up the price book and delete equipment. Tables have RLS on with a member read policy; writes only through functions.

-- Tables ---------------------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS field.pb_services (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL CHECK (length(code) BETWEEN 1 AND 40),
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
  customer_description text CHECK (customer_description IS NULL OR length(customer_description) <= 2000),
  category text CHECK (category IS NULL OR length(category) <= 80),
  family text CHECK (family IS NULL OR length(family) <= 120),
  tier text CHECK (tier IS NULL OR tier IN ('good', 'better', 'best')),
  price numeric(14, 2) NOT NULL DEFAULT 0 CHECK (price BETWEEN 0 AND 100000000),
  labour_hours numeric(8, 2) NOT NULL DEFAULT 0 CHECK (labour_hours BETWEEN 0 AND 1000),
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS pb_services_code ON field.pb_services (tenant_id, lower(code));
CREATE UNIQUE INDEX IF NOT EXISTS pb_services_family_tier ON field.pb_services (tenant_id, lower(family), tier)
  WHERE family IS NOT NULL AND tier IS NOT NULL;

CREATE TABLE IF NOT EXISTS field.pb_service_materials (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  service_id uuid NOT NULL REFERENCES field.pb_services(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  quantity numeric(12, 3) NOT NULL CHECK (quantity > 0 AND quantity <= 100000),
  UNIQUE (service_id, item_id)
);
CREATE INDEX IF NOT EXISTS pb_service_materials_item ON field.pb_service_materials (item_id);
CREATE INDEX IF NOT EXISTS pb_service_materials_tenant ON field.pb_service_materials (tenant_id);

CREATE TABLE IF NOT EXISTS field.pb_materials (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  markup_pct numeric(7, 2) NOT NULL DEFAULT 0 CHECK (markup_pct BETWEEN 0 AND 1000),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, item_id)
);
CREATE INDEX IF NOT EXISTS pb_materials_item ON field.pb_materials (item_id);

CREATE TABLE IF NOT EXISTS field.job_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  service_id uuid REFERENCES field.pb_services(id) ON DELETE SET NULL,
  code text CHECK (code IS NULL OR length(code) <= 40),
  description text NOT NULL CHECK (length(description) BETWEEN 1 AND 500),
  quantity numeric(12, 2) NOT NULL DEFAULT 1 CHECK (quantity > 0 AND quantity <= 100000),
  unit_price numeric(14, 2) NOT NULL DEFAULT 0 CHECK (unit_price BETWEEN 0 AND 100000000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS job_lines_job ON field.job_lines (job_id);
CREATE INDEX IF NOT EXISTS job_lines_service ON field.job_lines (service_id);
CREATE INDEX IF NOT EXISTS job_lines_tenant ON field.job_lines (tenant_id);

-- Parts taken off stock for a flat-rate line are included in its price
ALTER TABLE field.job_parts ADD COLUMN IF NOT EXISTS line_id uuid REFERENCES field.job_lines(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS job_parts_line ON field.job_parts (line_id);

CREATE TABLE IF NOT EXISTS field.equipment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES accounting.customers(id) ON DELETE SET NULL,
  customer_name text NOT NULL CHECK (length(customer_name) BETWEEN 1 AND 200),
  site_address text CHECK (site_address IS NULL OR length(site_address) <= 500),
  kind text NOT NULL CHECK (length(kind) BETWEEN 1 AND 80),
  make text CHECK (make IS NULL OR length(make) <= 80),
  model text CHECK (model IS NULL OR length(model) <= 120),
  serial_number text CHECK (serial_number IS NULL OR length(serial_number) <= 80),
  installed_on date,
  warranty_ends date,
  location_note text CHECK (location_note IS NULL OR length(location_note) <= 500),
  service_every_months int CHECK (service_every_months IS NULL OR service_every_months BETWEEN 1 AND 120),
  last_service_on date,
  next_service_on date,
  custom jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(custom) = 'object'),
  notes text CHECK (notes IS NULL OR length(notes) <= 4000),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'retired')),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS equipment_tenant ON field.equipment (tenant_id, status);
CREATE INDEX IF NOT EXISTS equipment_customer ON field.equipment (customer_id);

CREATE TABLE IF NOT EXISTS field.equipment_photos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  equipment_id uuid NOT NULL REFERENCES field.equipment(id) ON DELETE CASCADE,
  storage_path text NOT NULL UNIQUE CHECK (length(storage_path) <= 400),
  caption text CHECK (caption IS NULL OR length(caption) <= 200),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS equipment_photos_unit ON field.equipment_photos (equipment_id);
CREATE INDEX IF NOT EXISTS equipment_photos_tenant ON field.equipment_photos (tenant_id);

CREATE TABLE IF NOT EXISTS field.job_equipment (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id uuid NOT NULL REFERENCES field.jobs(id) ON DELETE CASCADE,
  equipment_id uuid NOT NULL REFERENCES field.equipment(id) ON DELETE CASCADE,
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (job_id, equipment_id)
);
CREATE INDEX IF NOT EXISTS job_equipment_unit ON field.job_equipment (equipment_id);
CREATE INDEX IF NOT EXISTS job_equipment_tenant ON field.job_equipment (tenant_id);

ALTER TABLE field.settings ADD COLUMN IF NOT EXISTS equipment_alerts boolean NOT NULL DEFAULT true;
ALTER TABLE field.settings ADD COLUMN IF NOT EXISTS warranty_lead_days int NOT NULL DEFAULT 30;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pb_services', 'pb_service_materials', 'pb_materials', 'job_lines', 'equipment', 'equipment_photos', 'job_equipment'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON field.%I FOR SELECT USING (field.is_member(tenant_id))', t);
  END LOOP;
END $$;

-- Helpers --------------------------------------------------------------------------------------------------------------

-- Sell price of a material: average cost plus markup, or the list price when the item has no cost yet
CREATE OR REPLACE FUNCTION field.pb_material_price(i inventory.items, p_markup numeric)
RETURNS numeric LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT CASE WHEN coalesce(i.avg_cost, 0) > 0 THEN round(i.avg_cost * (1 + coalesce(p_markup, 0) / 100), 2)
    ELSE coalesce(i.price, 0) END;
$$;

CREATE OR REPLACE FUNCTION field.pb_service_json(sv field.pb_services)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH m AS (
    SELECT sm.item_id, sm.quantity, i.name, i.sku, i.unit, coalesce(i.avg_cost, 0) AS cost,
      field.pb_material_price(i, pm.markup_pct) AS sell
    FROM field.pb_service_materials sm JOIN inventory.items i ON i.id = sm.item_id
    LEFT JOIN field.pb_materials pm ON pm.tenant_id = sm.tenant_id AND pm.item_id = sm.item_id
    WHERE sm.service_id = sv.id
  ), rate AS (SELECT coalesce((SELECT labour_rate FROM field.settings WHERE tenant_id = sv.tenant_id), 0) AS r)
  SELECT jsonb_build_object('id', sv.id, 'code', sv.code, 'name', sv.name, 'customer_description', sv.customer_description,
    'category', sv.category, 'family', sv.family, 'tier', sv.tier, 'price', sv.price, 'labour_hours', sv.labour_hours,
    'active', sv.active, 'updated_at', sv.updated_at,
    'materials', coalesce((SELECT jsonb_agg(jsonb_build_object('item_id', item_id, 'name', name, 'sku', sku, 'unit', unit,
      'quantity', quantity, 'cost', cost, 'sell', sell) ORDER BY lower(name)) FROM m), '[]'),
    'materials_cost', coalesce((SELECT round(sum(cost * quantity), 2) FROM m), 0),
    'materials_sell', coalesce((SELECT round(sum(sell * quantity), 2) FROM m), 0),
    'labour_value', round(sv.labour_hours * (SELECT r FROM rate), 2),
    'suggested_price', round(sv.labour_hours * (SELECT r FROM rate), 2) + coalesce((SELECT round(sum(sell * quantity), 2) FROM m), 0),
    'times_used', (SELECT count(*) FROM field.job_lines jl WHERE jl.service_id = sv.id));
$$;

-- Flat custom fields: up to 50 keys, text values up to 500 characters
CREATE OR REPLACE FUNCTION field.equipment_clean_custom(p jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE k text; v jsonb; out jsonb := '{}'; n int := 0;
BEGIN
  IF p IS NULL OR jsonb_typeof(p) = 'null' THEN RETURN '{}'; END IF;
  IF jsonb_typeof(p) <> 'object' THEN RAISE EXCEPTION 'Custom fields must be a list of names and values'; END IF;
  FOR k, v IN SELECT * FROM jsonb_each(p) LOOP
    CONTINUE WHEN btrim(k) = '' OR v IS NULL OR jsonb_typeof(v) = 'null';
    IF jsonb_typeof(v) IN ('object', 'array') THEN RAISE EXCEPTION 'Custom field "%" must be a single value', left(k, 60); END IF;
    CONTINUE WHEN btrim(v #>> '{}') = '';
    n := n + 1;
    IF n > 50 THEN RAISE EXCEPTION 'A unit can have up to 50 custom fields'; END IF;
    out := out || jsonb_build_object(left(btrim(k), 60), CASE WHEN jsonb_typeof(v) = 'string' THEN to_jsonb(left(btrim(v #>> '{}'), 500)) ELSE v END);
  END LOOP;
  RETURN out;
END $$;

CREATE OR REPLACE FUNCTION field.equipment_json(e field.equipment)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', e.id, 'customer_id', e.customer_id, 'customer_name', e.customer_name, 'site_address', e.site_address,
    'kind', e.kind, 'make', e.make, 'model', e.model, 'serial_number', e.serial_number, 'installed_on', e.installed_on,
    'warranty_ends', e.warranty_ends, 'location_note', e.location_note, 'service_every_months', e.service_every_months,
    'last_service_on', e.last_service_on, 'next_service_on', e.next_service_on, 'custom', e.custom, 'notes', e.notes,
    'status', e.status, 'created_at', e.created_at, 'updated_at', e.updated_at,
    'label', concat_ws(' ', e.make, e.model, e.kind),
    'warranty_state', CASE WHEN e.warranty_ends IS NULL THEN NULL WHEN e.warranty_ends < current_date THEN 'ended'
      WHEN e.warranty_ends <= current_date + coalesce((SELECT warranty_lead_days FROM field.settings WHERE tenant_id = e.tenant_id), 30) THEN 'ending'
      ELSE 'covered' END,
    'service_state', CASE WHEN e.next_service_on IS NULL OR e.status <> 'active' THEN NULL WHEN e.next_service_on < current_date THEN 'overdue'
      WHEN e.next_service_on <= current_date + 14 THEN 'due' ELSE 'planned' END,
    'jobs', (SELECT count(*) FROM field.job_equipment je WHERE je.equipment_id = e.id),
    'photo_count', (SELECT count(*) FROM field.equipment_photos p WHERE p.equipment_id = e.id));
$$;

-- Price book: read -----------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.pb_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := field.require_member(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'services', coalesce((SELECT jsonb_agg(field.pb_service_json(sv) ORDER BY lower(coalesce(sv.category, '')), lower(coalesce(sv.family, sv.name)),
      array_position(ARRAY['good', 'better', 'best'], sv.tier), lower(sv.code)) FROM field.pb_services sv WHERE sv.tenant_id = p_tenant), '[]'),
    'materials', coalesce((SELECT jsonb_agg(jsonb_build_object('id', pm.id, 'item_id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
        'cost', coalesce(i.avg_cost, 0), 'list_price', coalesce(i.price, 0), 'markup_pct', pm.markup_pct,
        'sell', field.pb_material_price(i, pm.markup_pct), 'no_cost', coalesce(i.avg_cost, 0) <= 0, 'active', pm.active,
        'in_stock', coalesce(i.quantity, 0)) ORDER BY lower(i.name))
      FROM field.pb_materials pm JOIN inventory.items i ON i.id = pm.item_id WHERE pm.tenant_id = p_tenant), '[]'),
    'categories', coalesce((SELECT jsonb_agg(c ORDER BY lower(c)) FROM (SELECT DISTINCT category AS c FROM field.pb_services
      WHERE tenant_id = p_tenant AND category IS NOT NULL) x), '[]'),
    'families', coalesce((SELECT jsonb_agg(f ORDER BY lower(f)) FROM (SELECT DISTINCT family AS f FROM field.pb_services
      WHERE tenant_id = p_tenant AND family IS NOT NULL) x), '[]'),
    'labour_rate', coalesce((SELECT labour_rate FROM field.settings WHERE tenant_id = p_tenant), 0),
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant LIMIT 1), 'USD'),
    'can_manage', r IN ('owner', 'admin'));
END $$;

-- Inventory items to add as materials
CREATE OR REPLACE FUNCTION field.pb_items(p_tenant uuid, p_search text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY lower(x->>'name')) FROM (
    SELECT jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'cost', coalesce(i.avg_cost, 0),
      'list_price', coalesce(i.price, 0), 'in_stock', coalesce(i.quantity, 0),
      'in_price_book', EXISTS (SELECT 1 FROM field.pb_materials pm WHERE pm.tenant_id = p_tenant AND pm.item_id = i.id)) AS x
    FROM inventory.items i WHERE i.tenant_id = p_tenant
      AND (v IS NULL OR i.name ILIKE '%' || v || '%' OR coalesce(i.sku, '') ILIKE '%' || v || '%' OR coalesce(i.barcode, '') = v)
    ORDER BY lower(i.name) LIMIT 50) q), '[]');
END $$;

-- Price book: write (owners, admins, Access managers) -----------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.pb_save_service(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sv field.pb_services;
  v_code text := upper(left(btrim(coalesce(p_data->>'code', '')), 40));
  v_name text := left(btrim(coalesce(p_data->>'name', '')), 200);
  v_family text := nullif(left(btrim(coalesce(p_data->>'family', '')), 120), '');
  v_tier text := nullif(lower(btrim(coalesce(p_data->>'tier', ''))), '');
  v_price numeric := nullif(btrim(coalesce(p_data->>'price', '')), '')::numeric;
  v_hours numeric := coalesce(nullif(btrim(coalesce(p_data->>'labour_hours', '')), '')::numeric, 0);
  v_mat jsonb := coalesce(p_data->'materials', '[]');
  m jsonb; v_item uuid; v_qty numeric;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_code = '' THEN RAISE EXCEPTION 'Give the service a short code, like BOIL-01'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the service a name'; END IF;
  IF v_price IS NULL OR v_price < 0 OR v_price > 100000000 THEN RAISE EXCEPTION 'Enter the fixed price'; END IF;
  IF v_hours < 0 OR v_hours > 1000 THEN RAISE EXCEPTION 'Labour hours must be between 0 and 1,000'; END IF;
  IF v_tier IS NOT NULL AND v_tier NOT IN ('good', 'better', 'best') THEN RAISE EXCEPTION 'The tier must be Good, Better or Best'; END IF;
  IF v_tier IS NOT NULL AND v_family IS NULL THEN RAISE EXCEPTION 'Name the family this tier belongs to, like "Boiler replacement"'; END IF;
  IF jsonb_typeof(v_mat) <> 'array' OR jsonb_array_length(v_mat) > 30 THEN RAISE EXCEPTION 'A service can include up to 30 materials'; END IF;
  IF EXISTS (SELECT 1 FROM field.pb_services WHERE tenant_id = p_tenant AND lower(code) = lower(v_code) AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'The code % is already used', v_code;
  END IF;
  IF v_tier IS NOT NULL AND EXISTS (SELECT 1 FROM field.pb_services WHERE tenant_id = p_tenant AND lower(family) = lower(v_family)
      AND tier = v_tier AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION '% already has a % tier', v_family, initcap(v_tier);
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO field.pb_services (tenant_id, code, name, customer_description, category, family, tier, price, labour_hours, active)
    VALUES (p_tenant, v_code, v_name, nullif(left(btrim(coalesce(p_data->>'customer_description', '')), 2000), ''),
      nullif(left(btrim(coalesce(p_data->>'category', '')), 80), ''), v_family, v_tier, round(v_price, 2), round(v_hours, 2),
      coalesce((p_data->>'active')::boolean, true))
    RETURNING * INTO sv;
  ELSE
    UPDATE field.pb_services SET code = v_code, name = v_name,
      customer_description = nullif(left(btrim(coalesce(p_data->>'customer_description', '')), 2000), ''),
      category = nullif(left(btrim(coalesce(p_data->>'category', '')), 80), ''), family = v_family, tier = v_tier,
      price = round(v_price, 2), labour_hours = round(v_hours, 2), active = coalesce((p_data->>'active')::boolean, true), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO sv;
    IF sv.id IS NULL THEN RAISE EXCEPTION 'Service not found'; END IF;
  END IF;

  DELETE FROM field.pb_service_materials WHERE service_id = sv.id;
  FOR m IN SELECT * FROM jsonb_array_elements(v_mat) LOOP
    v_item := field.uuid_or_null(m->>'item_id');
    v_qty := coalesce(nullif(btrim(coalesce(m->>'quantity', '')), '')::numeric, 1);
    CONTINUE WHEN v_item IS NULL;
    IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = v_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Material not found'; END IF;
    IF v_qty <= 0 OR v_qty > 100000 THEN RAISE EXCEPTION 'Check the quantity of each material'; END IF;
    INSERT INTO field.pb_service_materials (tenant_id, service_id, item_id, quantity) VALUES (p_tenant, sv.id, v_item, round(v_qty, 3))
    ON CONFLICT (service_id, item_id) DO UPDATE SET quantity = field.pb_service_materials.quantity + EXCLUDED.quantity;
  END LOOP;
  RETURN field.pb_service_json(sv);
END $$;

-- Delete a service. Lines already on jobs keep their own copy.
CREATE OR REPLACE FUNCTION field.pb_delete_service(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.pb_services WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Service not found'; END IF;
  RETURN jsonb_build_object('id', p_id, 'deleted', true);
END $$;

CREATE OR REPLACE FUNCTION field.pb_save_material(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_markup numeric := coalesce(nullif(btrim(coalesce(p_data->>'markup_pct', '')), '')::numeric, 0); pm field.pb_materials; i inventory.items;
BEGIN
  PERFORM field.require_manager(p_tenant);
  SELECT * INTO i FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF i.id IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF v_markup < 0 OR v_markup > 1000 THEN RAISE EXCEPTION 'Markup must be between 0 and 1,000 percent'; END IF;
  INSERT INTO field.pb_materials (tenant_id, item_id, markup_pct, active)
  VALUES (p_tenant, p_item, round(v_markup, 2), coalesce((p_data->>'active')::boolean, true))
  ON CONFLICT (tenant_id, item_id) DO UPDATE SET markup_pct = EXCLUDED.markup_pct, active = EXCLUDED.active, updated_at = now()
  RETURNING * INTO pm;
  RETURN jsonb_build_object('id', pm.id, 'item_id', i.id, 'name', i.name, 'markup_pct', pm.markup_pct, 'active', pm.active,
    'sell', field.pb_material_price(i, pm.markup_pct));
END $$;

CREATE OR REPLACE FUNCTION field.pb_delete_material(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  DELETE FROM field.pb_materials WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Material not found'; END IF;
  RETURN jsonb_build_object('id', p_id, 'deleted', true);
END $$;

-- Estimates: lines picked from the price book keep their service or item --------------------------------------------

CREATE OR REPLACE FUNCTION field.clean_options(p_options jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE
  o JSONB; l JSONB; v_lines JSONB; v_out JSONB := '[]'; v_total NUMERIC; v_qty NUMERIC; v_price NUMERIC; v_desc TEXT; v_name TEXT; i INT := 0;
BEGIN
  IF p_options IS NULL OR jsonb_typeof(p_options) <> 'array' OR jsonb_array_length(p_options) = 0 THEN
    RAISE EXCEPTION 'Add at least one option';
  END IF;
  IF jsonb_array_length(p_options) > 3 THEN
    RAISE EXCEPTION 'An estimate can have up to three options';
  END IF;
  FOR o IN SELECT * FROM jsonb_array_elements(p_options) LOOP
    i := i + 1;
    v_name := left(btrim(coalesce(o->>'name', '')), 60);
    IF v_name = '' THEN v_name := (ARRAY['Good', 'Better', 'Best'])[i]; END IF;
    v_lines := '[]'; v_total := 0;
    FOR l IN SELECT * FROM jsonb_array_elements(coalesce(o->'lines', '[]')) LOOP
      v_desc := left(btrim(coalesce(l->>'description', '')), 300);
      CONTINUE WHEN v_desc = '';
      v_qty := coalesce(nullif(l->>'quantity', '')::numeric, 1);
      v_price := coalesce(nullif(l->>'unit_price', '')::numeric, 0);
      IF v_qty <= 0 OR v_qty > 100000 OR v_price < 0 OR v_price > 100000000 THEN
        RAISE EXCEPTION 'Check the quantity and price on "%"', v_desc;
      END IF;
      v_lines := v_lines || (jsonb_build_object('description', v_desc, 'quantity', v_qty, 'unit_price', v_price, 'amount', round(v_qty * v_price, 2))
        || jsonb_strip_nulls(jsonb_build_object(
          'service_id', CASE WHEN coalesce(l->>'service_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN l->>'service_id' END,
          'item_id', CASE WHEN coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN l->>'item_id' END)));
      v_total := v_total + round(v_qty * v_price, 2);
    END LOOP;
    IF jsonb_array_length(v_lines) = 0 THEN
      RAISE EXCEPTION 'Add at least one line to the % option', v_name;
    END IF;
    IF jsonb_array_length(v_lines) > 50 THEN
      RAISE EXCEPTION 'An option can have up to 50 lines';
    END IF;
    v_out := v_out || jsonb_build_object('key', (ARRAY['good', 'better', 'best'])[i], 'name', v_name,
      'description', nullif(left(btrim(coalesce(o->>'description', '')), 500), ''), 'lines', v_lines, 'total', v_total);
  END LOOP;
  RETURN v_out;
END;
$function$;

-- Jobs: price book lines, materials and linked equipment --------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.job_extras(p_tenant uuid, p_job uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE j field.jobs; r text := field.require_member(p_tenant);
BEGIN
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF j.id IS NULL THEN RAISE EXCEPTION 'Job not found'; END IF;
  RETURN jsonb_build_object('job_id', j.id, 'status', j.status,
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant LIMIT 1), 'USD'),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'service_id', l.service_id, 'code', l.code, 'description', l.description,
        'quantity', l.quantity, 'unit_price', l.unit_price, 'amount', round(l.quantity * l.unit_price, 2),
        'included_parts', (SELECT count(*) FROM field.job_parts p WHERE p.line_id = l.id)) ORDER BY l.created_at, l.id)
      FROM field.job_lines l WHERE l.job_id = j.id), '[]'),
    'lines_total', coalesce((SELECT round(sum(round(quantity * unit_price, 2)), 2) FROM field.job_lines WHERE job_id = j.id), 0),
    'equipment', coalesce((SELECT jsonb_agg(field.equipment_json(e) || jsonb_build_object('link_note', je.note) ORDER BY lower(e.kind), e.created_at)
      FROM field.job_equipment je JOIN field.equipment e ON e.id = je.equipment_id WHERE je.job_id = j.id), '[]'),
    'candidates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'label', concat_ws(' ', e.make, e.model, e.kind),
        'serial_number', e.serial_number, 'location_note', e.location_note, 'site_address', e.site_address) ORDER BY lower(e.kind))
      FROM field.equipment e WHERE e.tenant_id = p_tenant AND e.status = 'active'
        AND (e.customer_id = j.customer_id OR lower(e.customer_name) = lower(j.customer_name))
        AND NOT EXISTS (SELECT 1 FROM field.job_equipment je WHERE je.job_id = j.id AND je.equipment_id = e.id)), '[]'));
END $$;

-- Add a charge line: a flat-rate service (optionally taking its materials off stock) or a line typed by hand
CREATE OR REPLACE FUNCTION field.job_line_add(p_tenant uuid, p_job uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  j field.jobs; sv field.pb_services; v_line uuid; v_before uuid[]; m record;
  v_service uuid := field.uuid_or_null(p_data->>'service_id');
  v_desc text := left(btrim(coalesce(p_data->>'description', '')), 500);
  v_qty numeric := coalesce(nullif(btrim(coalesce(p_data->>'quantity', '')), '')::numeric, 1);
  v_price numeric := nullif(btrim(coalesce(p_data->>'unit_price', '')), '')::numeric;
  v_take boolean := coalesce((p_data->>'take_stock')::boolean, true);
  v_location uuid := field.uuid_or_null(p_data->>'location_id');
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF j.id IS NULL THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status IN ('completed', 'cancelled') OR j.invoice_id IS NOT NULL THEN RAISE EXCEPTION 'This job is closed, so its charges can no longer change'; END IF;
  IF (SELECT count(*) FROM field.job_lines WHERE job_id = j.id) >= 100 THEN RAISE EXCEPTION 'A job can have up to 100 lines'; END IF;
  IF v_service IS NOT NULL THEN
    SELECT * INTO sv FROM field.pb_services WHERE id = v_service AND tenant_id = p_tenant;
    IF sv.id IS NULL THEN RAISE EXCEPTION 'Service not found'; END IF;
    IF NOT sv.active THEN RAISE EXCEPTION 'That service is switched off in the price book'; END IF;
    IF v_desc = '' THEN v_desc := left(sv.name, 500); END IF;
    v_price := coalesce(v_price, sv.price);
  END IF;
  IF v_desc = '' THEN RAISE EXCEPTION 'Describe the line'; END IF;
  IF v_price IS NULL THEN RAISE EXCEPTION 'Enter a price for "%"', v_desc; END IF;
  IF v_qty <= 0 OR v_qty > 100000 OR v_price < 0 OR v_price > 100000000 THEN RAISE EXCEPTION 'Check the quantity and price on "%"', v_desc; END IF;

  INSERT INTO field.job_lines (tenant_id, job_id, service_id, code, description, quantity, unit_price)
  VALUES (p_tenant, j.id, sv.id, sv.code, v_desc, round(v_qty, 2), round(v_price, 2)) RETURNING id INTO v_line;

  IF sv.id IS NOT NULL AND v_take THEN
    SELECT coalesce(array_agg(id), '{}') INTO v_before FROM field.job_parts WHERE job_id = j.id;
    FOR m IN SELECT item_id, quantity FROM field.pb_service_materials WHERE service_id = sv.id LOOP
      PERFORM field.add_part(p_tenant, j.id, m.item_id, greatest(1, ceil(m.quantity * v_qty))::int, v_location);
    END LOOP;
    UPDATE field.job_parts SET unit_price = 0, line_id = v_line WHERE job_id = j.id AND NOT (id = ANY (v_before));
  END IF;
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
  VALUES (p_tenant, j.id, j.status, left('Added ' || coalesce(sv.code || ' ', '') || v_desc || ' to the charges', 500));
  RETURN field.job_extras(p_tenant, j.id);
END $$;

-- Remove a line and put back any materials it took off stock
CREATE OR REPLACE FUNCTION field.job_line_remove(p_tenant uuid, p_line uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l field.job_lines; j field.jobs; v_part uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO l FROM field.job_lines WHERE id = p_line AND tenant_id = p_tenant;
  IF l.id IS NULL THEN RAISE EXCEPTION 'Line not found'; END IF;
  SELECT * INTO j FROM field.jobs WHERE id = l.job_id FOR UPDATE;
  IF j.status IN ('completed', 'cancelled') OR j.invoice_id IS NOT NULL THEN RAISE EXCEPTION 'This job is closed, so its charges can no longer change'; END IF;
  FOR v_part IN SELECT id FROM field.job_parts WHERE line_id = l.id LOOP
    PERFORM field.remove_part(p_tenant, v_part);
  END LOOP;
  DELETE FROM field.job_lines WHERE id = l.id;
  RETURN field.job_extras(p_tenant, j.id);
END $$;

-- A price book material used on a job: a normal job part, billed at the marked-up price
CREATE OR REPLACE FUNCTION field.job_material_add(p_tenant uuid, p_job uuid, p_item uuid, p_quantity integer, p_location uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_before uuid[]; i inventory.items; pm field.pb_materials;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO i FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF i.id IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  SELECT * INTO pm FROM field.pb_materials WHERE tenant_id = p_tenant AND item_id = p_item AND active;
  SELECT coalesce(array_agg(id), '{}') INTO v_before FROM field.job_parts WHERE job_id = p_job AND tenant_id = p_tenant;
  PERFORM field.add_part(p_tenant, p_job, p_item, p_quantity, p_location);
  IF pm.id IS NOT NULL THEN
    UPDATE field.job_parts SET unit_price = field.pb_material_price(i, pm.markup_pct)
    WHERE job_id = p_job AND tenant_id = p_tenant AND NOT (id = ANY (v_before));
  END IF;
  RETURN field.job_extras(p_tenant, p_job);
END $$;

-- Link a unit to a job (gives the unit its service history)
CREATE OR REPLACE FUNCTION field.job_equipment_link(p_tenant uuid, p_job uuid, p_equipment uuid, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE j field.jobs; e field.equipment;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF j.id IS NULL THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status = 'cancelled' THEN RAISE EXCEPTION 'This job is cancelled'; END IF;
  SELECT * INTO e FROM field.equipment WHERE id = p_equipment AND tenant_id = p_tenant;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  IF (SELECT count(*) FROM field.job_equipment WHERE job_id = j.id) >= 50 THEN RAISE EXCEPTION 'A job can have up to 50 units'; END IF;
  INSERT INTO field.job_equipment (tenant_id, job_id, equipment_id, note)
  VALUES (p_tenant, j.id, e.id, nullif(left(btrim(coalesce(p_note, '')), 500), ''))
  ON CONFLICT (job_id, equipment_id) DO UPDATE SET note = EXCLUDED.note;
  -- Linking a job that is already done counts as a service
  IF j.status = 'completed' AND (e.last_service_on IS NULL OR e.last_service_on < coalesce(j.completed_at, now())::date) THEN
    UPDATE field.equipment SET last_service_on = coalesce(j.completed_at, now())::date,
      next_service_on = CASE WHEN service_every_months IS NOT NULL
        THEN (coalesce(j.completed_at, now())::date + make_interval(months => service_every_months))::date ELSE next_service_on END,
      updated_at = now()
    WHERE id = e.id;
  END IF;
  RETURN field.job_extras(p_tenant, j.id);
END $$;

CREATE OR REPLACE FUNCTION field.job_equipment_unlink(p_tenant uuid, p_job uuid, p_equipment uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  DELETE FROM field.job_equipment WHERE job_id = p_job AND equipment_id = p_equipment AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That unit is not on this job'; END IF;
  RETURN field.job_extras(p_tenant, p_job);
END $$;

-- When a job is completed, its units were serviced
CREATE OR REPLACE FUNCTION field.equipment_on_job_done()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status = 'completed' AND OLD.status IS DISTINCT FROM 'completed' THEN
    UPDATE field.equipment e SET last_service_on = coalesce(NEW.completed_at, now())::date,
      next_service_on = CASE WHEN e.service_every_months IS NOT NULL
        THEN (coalesce(NEW.completed_at, now())::date + make_interval(months => e.service_every_months))::date ELSE e.next_service_on END,
      updated_at = now()
    FROM field.job_equipment je WHERE je.job_id = NEW.id AND e.id = je.equipment_id;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS zz_equipment_service ON field.jobs;
CREATE TRIGGER zz_equipment_service AFTER UPDATE OF status ON field.jobs FOR EACH ROW EXECUTE FUNCTION field.equipment_on_job_done();

-- Invoice: bill price book lines, and skip parts already included in a flat-rate line ---------------------------------

CREATE OR REPLACE FUNCTION field.draft_invoice(p_job uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  j field.jobs;
  jt field.job_types;
  s field.settings;
  rate NUMERIC;
  lines JSONB := '[]';
  cust UUID;
  q crm.quotes;
  inv accounting.invoices;
BEGIN
  SELECT * INTO j FROM field.jobs WHERE id = p_job FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Job not found';
  END IF;
  IF j.invoice_id IS NOT NULL THEN
    RAISE EXCEPTION 'This job already has an invoice';
  END IF;
  SELECT * INTO jt FROM field.job_types WHERE id = j.job_type_id;
  SELECT * INTO s FROM field.settings WHERE tenant_id = j.tenant_id;
  rate := coalesce(jt.labour_rate, s.labour_rate, 0);

  IF coalesce(j.labour_minutes, 0) > 0 THEN
    lines := lines || jsonb_build_array(jsonb_build_object(
      'description', left('Labour: ' || coalesce(jt.name, j.title) || ' (' || field.label(j.number) || ')', 500),
      'quantity', round(j.labour_minutes / 60.0, 2), 'unit_price', rate));
  END IF;
  -- Flat-rate services and lines typed on the job (895)
  SELECT lines || coalesce(jsonb_agg(jsonb_build_object('description', left(coalesce(l.code || ' ', '') || l.description, 500),
      'quantity', l.quantity, 'unit_price', l.unit_price) ORDER BY l.created_at, l.id), '[]')
    INTO lines
    FROM field.job_lines l WHERE l.job_id = j.id;
  SELECT lines || coalesce(jsonb_agg(jsonb_build_object('description', left(i.name, 500), 'quantity', p.qty, 'unit_price', p.unit_price)
      ORDER BY lower(i.name)), '[]')
    INTO lines
    FROM (SELECT item_id, unit_price, sum(quantity) AS qty FROM field.job_parts WHERE job_id = j.id AND line_id IS NULL GROUP BY 1, 2) p
    JOIN inventory.items i ON i.id = p.item_id;
  IF jsonb_array_length(lines) = 0 THEN
    UPDATE field.jobs SET invoice_note = 'Nothing to bill yet. Add labour time, parts or price book lines, then create the invoice.' WHERE id = j.id;
    RETURN NULL;
  END IF;

  IF j.customer_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.customers WHERE id = j.customer_id AND is_active) THEN
    cust := j.customer_id;
  ELSIF j.contact_id IS NOT NULL THEN
    q.tenant_id := j.tenant_id;
    q.contact_id := j.contact_id;
    cust := crm.customer_for_quote(q);
  ELSE
    SELECT c.id INTO cust FROM accounting.customers c
      WHERE c.tenant_id = j.tenant_id AND c.is_active
        AND (lower(c.name) = lower(j.customer_name) OR (j.customer_email IS NOT NULL AND lower(c.email) = lower(j.customer_email)))
      ORDER BY (lower(c.name) = lower(j.customer_name)) DESC LIMIT 1;
    IF cust IS NULL THEN
      INSERT INTO accounting.customers (tenant_id, name, email, phone, address)
      VALUES (j.tenant_id, j.customer_name, j.customer_email, j.customer_phone, j.site_address)
      RETURNING id INTO cust;
    END IF;
  END IF;

  INSERT INTO accounting.invoices (tenant_id, customer_id, due_date, amount, currency, line_items, description)
  VALUES (j.tenant_id, cust, current_date + 14, 0, accounting.base_currency(j.tenant_id), lines,
    left('Field job ' || field.label(j.number) || ': ' || j.title, 500))
  RETURNING * INTO inv;

  UPDATE field.jobs SET invoice_id = inv.id, customer_id = cust, invoice_note = NULL WHERE id = j.id;
  IF j.contact_id IS NOT NULL THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, contact_id, owner_id)
    VALUES (j.tenant_id, 'note', left('Invoice ' || inv.invoice_number || ' drafted for field job ' || field.label(j.number) || ': ' || j.title, 300),
      j.contact_id, scheduler.current_member(j.tenant_id, auth.uid()));
  END IF;
  INSERT INTO field.job_events (tenant_id, job_id, status, note) VALUES (j.tenant_id, j.id, 'invoiced', 'Invoice ' || inv.invoice_number || ' drafted');
  RETURN inv.id;
END;
$function$;

-- Equipment: read ------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.equipment_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := field.require_member(p_tenant); v_lead int;
BEGIN
  v_lead := coalesce((SELECT warranty_lead_days FROM field.settings WHERE tenant_id = p_tenant), 30);
  RETURN jsonb_build_object(
    'equipment', coalesce((SELECT jsonb_agg(field.equipment_json(e) ORDER BY lower(e.customer_name), lower(e.kind), e.created_at)
      FROM field.equipment e WHERE e.tenant_id = p_tenant), '[]'),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'address', c.address) ORDER BY lower(c.name))
      FROM (SELECT * FROM accounting.customers WHERE tenant_id = p_tenant AND is_active ORDER BY lower(name) LIMIT 1000) c), '[]'),
    'kinds', coalesce((SELECT jsonb_agg(k ORDER BY lower(k)) FROM (SELECT DISTINCT kind AS k FROM field.equipment WHERE tenant_id = p_tenant) x), '[]'),
    'stats', jsonb_build_object(
      'active', (SELECT count(*) FROM field.equipment WHERE tenant_id = p_tenant AND status = 'active'),
      'warranty_ending', (SELECT count(*) FROM field.equipment WHERE tenant_id = p_tenant AND status = 'active'
        AND warranty_ends BETWEEN current_date AND current_date + v_lead),
      'service_due', (SELECT count(*) FROM field.equipment WHERE tenant_id = p_tenant AND status = 'active'
        AND next_service_on BETWEEN current_date AND current_date + 14),
      'service_overdue', (SELECT count(*) FROM field.equipment WHERE tenant_id = p_tenant AND status = 'active' AND next_service_on < current_date)),
    'settings', jsonb_build_object('equipment_alerts', coalesce((SELECT equipment_alerts FROM field.settings WHERE tenant_id = p_tenant), true),
      'warranty_lead_days', v_lead),
    'can_manage', r IN ('owner', 'admin'),
    'can_edit', r <> 'viewer');
END $$;

CREATE OR REPLACE FUNCTION field.equipment_detail(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE e field.equipment;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO e FROM field.equipment WHERE id = p_id AND tenant_id = p_tenant;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  RETURN field.equipment_json(e) || jsonb_build_object(
    'photos', coalesce((SELECT jsonb_agg(jsonb_build_object('id', ph.id, 'storage_path', ph.storage_path, 'caption', ph.caption, 'created_at', ph.created_at)
      ORDER BY ph.created_at) FROM field.equipment_photos ph WHERE ph.equipment_id = e.id), '[]'),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('job_id', j.id, 'number', field.label(j.number), 'title', j.title, 'status', j.status,
        'date', coalesce(j.completed_at, j.scheduled_start, j.created_at), 'completed_at', j.completed_at,
        'technician', (SELECT t.display_name FROM field.technicians t WHERE t.id = j.technician_id),
        'work_summary', j.work_summary, 'note', je.note) ORDER BY coalesce(j.completed_at, j.scheduled_start, j.created_at) DESC)
      FROM field.job_equipment je JOIN field.jobs j ON j.id = je.job_id WHERE je.equipment_id = e.id), '[]'));
END $$;

-- Equipment: write -----------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.equipment_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e field.equipment; c accounting.customers;
  v_customer uuid := field.uuid_or_null(p_data->>'customer_id');
  v_name text := left(btrim(coalesce(p_data->>'customer_name', '')), 200);
  v_kind text := left(btrim(coalesce(p_data->>'kind', '')), 80);
  v_make text := nullif(left(btrim(coalesce(p_data->>'make', '')), 80), '');
  v_serial text := nullif(left(btrim(coalesce(p_data->>'serial_number', '')), 80), '');
  v_installed date := nullif(p_data->>'installed_on', '')::date;
  v_warranty date := nullif(p_data->>'warranty_ends', '')::date;
  v_every int := nullif(btrim(coalesce(p_data->>'service_every_months', '')), '')::int;
  v_last date := nullif(p_data->>'last_service_on', '')::date;
  v_next date := nullif(p_data->>'next_service_on', '')::date;
  v_status text := coalesce(nullif(p_data->>'status', ''), 'active');
  v_custom jsonb := field.equipment_clean_custom(p_data->'custom');
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO e FROM field.equipment WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF e.id IS NULL THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  END IF;
  IF v_customer IS NOT NULL THEN
    SELECT * INTO c FROM accounting.customers WHERE id = v_customer AND tenant_id = p_tenant;
    IF c.id IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
    v_name := coalesce(nullif(v_name, ''), c.name);
  END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Choose or type the customer'; END IF;
  IF v_kind = '' THEN RAISE EXCEPTION 'Say what type of equipment it is, like boiler or air conditioner'; END IF;
  IF v_status NOT IN ('active', 'retired') THEN RAISE EXCEPTION 'Status must be in use or retired'; END IF;
  IF v_every IS NOT NULL AND (v_every < 1 OR v_every > 120) THEN RAISE EXCEPTION 'Service every 1 to 120 months'; END IF;
  IF v_installed IS NOT NULL AND v_installed > current_date + 365 THEN RAISE EXCEPTION 'Check the install date'; END IF;
  IF v_installed IS NOT NULL AND v_warranty IS NOT NULL AND v_warranty < v_installed THEN RAISE EXCEPTION 'The warranty cannot end before the install date'; END IF;
  IF v_serial IS NOT NULL AND EXISTS (SELECT 1 FROM field.equipment WHERE tenant_id = p_tenant AND lower(serial_number) = lower(v_serial)
      AND lower(coalesce(make, '')) = lower(coalesce(v_make, '')) AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'A unit with serial number % is already recorded', v_serial;
  END IF;
  -- With an interval and no next date, plan one from the last service or the install date
  IF v_next IS NULL AND v_every IS NOT NULL AND coalesce(v_last, v_installed) IS NOT NULL THEN
    v_next := (coalesce(v_last, v_installed) + make_interval(months => v_every))::date;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO field.equipment (tenant_id, customer_id, customer_name, site_address, kind, make, model, serial_number, installed_on,
      warranty_ends, location_note, service_every_months, last_service_on, next_service_on, custom, notes, status)
    VALUES (p_tenant, v_customer, v_name, coalesce(nullif(left(btrim(coalesce(p_data->>'site_address', '')), 500), ''), nullif(c.address, '')),
      v_kind, v_make, nullif(left(btrim(coalesce(p_data->>'model', '')), 120), ''), v_serial, v_installed, v_warranty,
      nullif(left(btrim(coalesce(p_data->>'location_note', '')), 500), ''), v_every, v_last, v_next, v_custom,
      nullif(left(btrim(coalesce(p_data->>'notes', '')), 4000), ''), v_status)
    RETURNING * INTO e;
  ELSE
    UPDATE field.equipment SET customer_id = v_customer, customer_name = v_name,
      site_address = nullif(left(btrim(coalesce(p_data->>'site_address', '')), 500), ''), kind = v_kind, make = v_make,
      model = nullif(left(btrim(coalesce(p_data->>'model', '')), 120), ''), serial_number = v_serial, installed_on = v_installed,
      warranty_ends = v_warranty, location_note = nullif(left(btrim(coalesce(p_data->>'location_note', '')), 500), ''),
      service_every_months = v_every, last_service_on = v_last, next_service_on = v_next, custom = v_custom,
      notes = nullif(left(btrim(coalesce(p_data->>'notes', '')), 4000), ''), status = v_status, updated_at = now()
    WHERE id = e.id RETURNING * INTO e;
  END IF;
  RETURN field.equipment_json(e);
END $$;

-- Delete a unit (owners and admins). Returns photo paths so the page removes the files.
CREATE OR REPLACE FUNCTION field.equipment_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_paths jsonb;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.equipment WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  SELECT coalesce(jsonb_agg(storage_path), '[]') INTO v_paths FROM field.equipment_photos WHERE equipment_id = p_id;
  DELETE FROM field.equipment WHERE id = p_id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('id', p_id, 'deleted', true, 'storage_paths', v_paths);
END $$;

CREATE OR REPLACE FUNCTION field.equipment_add_photo(p_tenant uuid, p_id uuid, p_path text, p_caption text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM field.equipment WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Equipment not found'; END IF;
  IF (SELECT count(*) FROM field.equipment_photos WHERE equipment_id = p_id) >= 20 THEN RAISE EXCEPTION 'A unit can have up to 20 photos'; END IF;
  IF p_path IS NULL OR p_path NOT LIKE p_tenant::text || '/equipment/' || p_id::text || '/%'
     OR array_length(storage.foldername(p_path), 1) <> 3
     OR NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'field-photos' AND name = p_path) THEN
    RAISE EXCEPTION 'Upload the picture first';
  END IF;
  IF EXISTS (SELECT 1 FROM field.equipment_photos WHERE storage_path = p_path) THEN RAISE EXCEPTION 'That photo is already added'; END IF;
  INSERT INTO field.equipment_photos (tenant_id, equipment_id, storage_path, caption)
  VALUES (p_tenant, p_id, p_path, nullif(left(btrim(coalesce(p_caption, '')), 200), ''));
  RETURN field.equipment_detail(p_tenant, p_id);
END $$;

CREATE OR REPLACE FUNCTION field.equipment_remove_photo(p_tenant uuid, p_photo uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE ph field.equipment_photos;
BEGIN
  PERFORM field.require_editor(p_tenant);
  DELETE FROM field.equipment_photos WHERE id = p_photo AND tenant_id = p_tenant RETURNING * INTO ph;
  IF ph.id IS NULL THEN RAISE EXCEPTION 'Photo not found'; END IF;
  RETURN jsonb_build_object('storage_path', ph.storage_path, 'equipment', field.equipment_detail(p_tenant, ph.equipment_id));
END $$;

CREATE OR REPLACE FUNCTION field.equipment_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_on boolean := coalesce((p_data->>'equipment_alerts')::boolean, true);
  v_lead int := coalesce(nullif(btrim(coalesce(p_data->>'warranty_lead_days', '')), '')::int, 30);
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_lead < 1 OR v_lead > 365 THEN RAISE EXCEPTION 'Warn 1 to 365 days before a warranty ends'; END IF;
  INSERT INTO field.settings (tenant_id, equipment_alerts, warranty_lead_days, updated_at) VALUES (p_tenant, v_on, v_lead, now())
  ON CONFLICT (tenant_id) DO UPDATE SET equipment_alerts = EXCLUDED.equipment_alerts, warranty_lead_days = EXCLUDED.warranty_lead_days, updated_at = now();
  RETURN jsonb_build_object('equipment_alerts', v_on, 'warranty_lead_days', v_lead);
END $$;

-- Storage: unit photos in field-photos at <tenant>/equipment/<unit>/<file> (read and delete use the existing rules)
CREATE OR REPLACE FUNCTION field.can_upload_equipment_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
  v_tenant uuid := field.uuid_or_null(folders[1]);
  v_unit uuid := field.uuid_or_null(folders[3]);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR folders[2] <> 'equipment' OR v_tenant IS NULL OR v_unit IS NULL THEN RETURN false; END IF;
  RETURN coalesce(field.role_of(v_tenant) IN ('owner', 'admin', 'member'), false)
    AND EXISTS (SELECT 1 FROM field.equipment WHERE id = v_unit AND tenant_id = v_tenant)
    AND (SELECT coalesce(sum(coalesce((metadata->>'size')::bigint, 0)), 0) FROM storage.objects
         WHERE bucket_id = 'field-photos' AND name LIKE v_tenant::text || '/%') < 1073741824;
END $$;
DROP POLICY IF EXISTS field_equipment_photos_upload ON storage.objects;
CREATE POLICY field_equipment_photos_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'field-photos' AND field.can_upload_equipment_file(name));

-- Daily bell alerts ----------------------------------------------------------------------------------------------------

-- Owners and admins: warranty ends within the lead days, within 7 days, and has ended (up to 30 days ago);
-- service due within 14 days, and overdue (up to 60 days). One bell per stage and date.
CREATE OR REPLACE FUNCTION field.equipment_alerts()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  WITH units AS (
    SELECT e.*, coalesce(s.warranty_lead_days, 30) AS lead, concat_ws(' ', e.make, e.model, e.kind) AS what
    FROM field.equipment e LEFT JOIN field.settings s ON s.tenant_id = e.tenant_id
    WHERE e.status = 'active' AND coalesce(s.equipment_alerts, true)
  ), due AS (
    SELECT tenant_id, id, what, customer_name, warranty_ends AS on_date, 'warranty' AS kind,
      CASE WHEN warranty_ends < current_date THEN 'ended' WHEN warranty_ends <= current_date + 7 THEN '7' ELSE 'lead' END AS stage
    FROM units WHERE warranty_ends BETWEEN current_date - 30 AND current_date + lead
    UNION ALL
    SELECT tenant_id, id, what, customer_name, next_service_on, 'service',
      CASE WHEN next_service_on < current_date THEN 'overdue' ELSE 'due' END
    FROM units WHERE next_service_on BETWEEN current_date - 60 AND current_date + 14
  )
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT u.tenant_id, m.user_id,
    left(CASE WHEN u.kind = 'warranty' THEN CASE WHEN u.stage = 'ended' THEN 'Warranty ended: ' ELSE 'Warranty ending: ' END
      ELSE CASE WHEN u.stage = 'overdue' THEN 'Service overdue: ' ELSE 'Service due: ' END END || u.what || ' at ' || u.customer_name, 200),
    CASE WHEN u.kind = 'warranty' THEN
      CASE WHEN u.stage = 'ended' THEN 'The warranty ended on ' ELSE 'The warranty ends on ' END || to_char(u.on_date, 'FMDy DD Mon YYYY')
        || '. Offer the customer a service plan or an extended warranty.'
    ELSE CASE WHEN u.stage = 'overdue' THEN 'The service was due on ' ELSE 'The service is due on ' END || to_char(u.on_date, 'FMDy DD Mon YYYY')
        || '. Book a visit and link the job to the unit.' END,
    '/saas/field/equipment?unit=' || u.id, 'field-equipment-' || u.kind || ':' || u.id || ':' || u.on_date || ':' || u.stage
  FROM due u JOIN public.tenant_members m ON m.tenant_id = u.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Grants ---------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION field.pb_material_price(inventory.items, numeric), field.pb_service_json(field.pb_services),
  field.equipment_clean_custom(jsonb), field.equipment_json(field.equipment), field.equipment_on_job_done(), field.equipment_alerts()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION field.pb_overview(uuid), field.pb_items(uuid, text), field.pb_save_service(uuid, uuid, jsonb),
  field.pb_delete_service(uuid, uuid), field.pb_save_material(uuid, uuid, jsonb), field.pb_delete_material(uuid, uuid),
  field.job_extras(uuid, uuid), field.job_line_add(uuid, uuid, jsonb), field.job_line_remove(uuid, uuid),
  field.job_material_add(uuid, uuid, uuid, integer, uuid), field.job_equipment_link(uuid, uuid, uuid, text),
  field.job_equipment_unlink(uuid, uuid, uuid), field.equipment_list(uuid), field.equipment_detail(uuid, uuid),
  field.equipment_save(uuid, uuid, jsonb), field.equipment_delete(uuid, uuid), field.equipment_add_photo(uuid, uuid, text, text),
  field.equipment_remove_photo(uuid, uuid), field.equipment_save_settings(uuid, jsonb), field.can_upload_equipment_file(text)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION field.pb_overview(uuid), field.pb_items(uuid, text), field.pb_save_service(uuid, uuid, jsonb),
  field.pb_delete_service(uuid, uuid), field.pb_save_material(uuid, uuid, jsonb), field.pb_delete_material(uuid, uuid),
  field.job_extras(uuid, uuid), field.job_line_add(uuid, uuid, jsonb), field.job_line_remove(uuid, uuid),
  field.job_material_add(uuid, uuid, uuid, integer, uuid), field.job_equipment_link(uuid, uuid, uuid, text),
  field.job_equipment_unlink(uuid, uuid, uuid), field.equipment_list(uuid), field.equipment_detail(uuid, uuid),
  field.equipment_save(uuid, uuid, jsonb), field.equipment_delete(uuid, uuid), field.equipment_add_photo(uuid, uuid, text, text),
  field.equipment_remove_photo(uuid, uuid), field.equipment_save_settings(uuid, jsonb), field.can_upload_equipment_file(text)
  TO authenticated;

SELECT cron.unschedule('field-equipment-alerts') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'field-equipment-alerts');
SELECT cron.schedule('field-equipment-alerts', '35 6 * * *', 'SELECT field.equipment_alerts()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
