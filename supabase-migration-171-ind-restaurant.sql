-- 171: Restaurants and cloud kitchens, built on the Shop register (commerce) and recipes (mfg.boms).
-- * Floor plan: dining areas and tables. A table gets a tab; items are added to the tab and sent to the kitchen.
-- * Kitchen display: tab items move new -> cooking -> ready -> served, per station.
-- * Paying a tab rings it up through the existing commerce.register_sale_once (same invoice, tax, payments
--   and cash drawer as the register). Split by items (one sale per group of items) or evenly (one sale,
--   several card/cash shares).
-- * Made-to-order menu items: when such an item is sold, its active recipe (mfg.boms) is "cooked" first:
--   the ingredients are taken out of stock and the same value is put into the dish, inside the same
--   transaction and before register_sale checks stock. The invoice then takes the dish at that cost
--   (cost of sales), exactly like any stocked product. Inventory value moves 1400 -> 1400, so no extra
--   journal is needed and nothing is counted twice. Fractions of a unit (e.g. 0.25 kg) are carried per
--   ingredient and taken once they add up to a whole unit. Idempotent per sale id.
-- * Tips are kept in commerce.tips, never on the invoice, so they are not revenue.
-- * Only 'normal' recipes are cooked; kits keep their own handling.
-- * Delivery platforms: an intake table for orders typed in or imported. There is no live connection.

-- ---------- tables ----------
CREATE TABLE commerce.dining_areas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_dining_areas_tenant ON commerce.dining_areas (tenant_id, position);

CREATE TABLE commerce.dining_tables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  area_id UUID NOT NULL REFERENCES commerce.dining_areas(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 30),
  seats INT NOT NULL DEFAULT 4 CHECK (seats BETWEEN 1 AND 50),
  position INT NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_dining_tables_area ON commerce.dining_tables (tenant_id, area_id, position);

CREATE TABLE commerce.menu_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  station TEXT NOT NULL DEFAULT 'Kitchen' CHECK (char_length(station) BETWEEN 1 AND 30),
  made_to_order BOOLEAN NOT NULL DEFAULT true,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, item_id)
);

CREATE TABLE commerce.table_tabs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  table_id UUID REFERENCES commerce.dining_tables(id) ON DELETE SET NULL,
  label TEXT NOT NULL CHECK (char_length(label) BETWEEN 1 AND 80),
  source TEXT NOT NULL DEFAULT 'table' CHECK (source IN ('table', 'takeaway', 'delivery')),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'bill', 'closed', 'void')),
  guests INT CHECK (guests BETWEEN 1 AND 100),
  note TEXT CHECK (char_length(note) <= 300),
  opened_by UUID,
  opened_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX uq_table_tabs_one_open ON commerce.table_tabs (table_id) WHERE status IN ('open', 'bill') AND table_id IS NOT NULL;
CREATE INDEX idx_table_tabs_tenant ON commerce.table_tabs (tenant_id, status);

CREATE TABLE commerce.tab_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tab_id UUID NOT NULL REFERENCES commerce.table_tabs(id) ON DELETE CASCADE,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  name TEXT NOT NULL,
  quantity INT NOT NULL CHECK (quantity BETWEEN 1 AND 99),
  unit_price NUMERIC(14, 2) NOT NULL DEFAULT 0,
  note TEXT CHECK (char_length(note) <= 200),
  station TEXT NOT NULL DEFAULT 'Kitchen',
  kitchen_status TEXT NOT NULL DEFAULT 'pending' CHECK (kitchen_status IN ('pending', 'new', 'cooking', 'ready', 'served', 'void')),
  sent_at TIMESTAMPTZ,
  status_at TIMESTAMPTZ,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  added_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_tab_items_tab ON commerce.tab_items (tab_id);
CREATE INDEX idx_tab_items_kitchen ON commerce.tab_items (tenant_id, kitchen_status) WHERE kitchen_status IN ('new', 'cooking', 'ready');

CREATE TABLE commerce.tips (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL,
  tab_id UUID REFERENCES commerce.table_tabs(id) ON DELETE SET NULL,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  shift_id UUID REFERENCES commerce.shifts(id) ON DELETE SET NULL,
  method TEXT NOT NULL CHECK (method IN ('cash', 'card')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0 AND amount < 100000),
  currency TEXT NOT NULL,
  recorded_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, client_id)
);

CREATE TABLE commerce.recipe_carry (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  used_exact NUMERIC NOT NULL DEFAULT 0,
  taken INT NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, item_id)
);

CREATE TABLE commerce.recipe_usage (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL,
  order_id UUID REFERENCES commerce.orders(id) ON DELETE SET NULL,
  dish_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  bom_id UUID,
  ingredient_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  portions INT NOT NULL,
  used_exact NUMERIC NOT NULL,
  taken INT NOT NULL,
  short INT NOT NULL DEFAULT 0,
  cost NUMERIC(14, 2) NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_recipe_usage_client ON commerce.recipe_usage (tenant_id, client_id);
CREATE INDEX idx_recipe_usage_time ON commerce.recipe_usage (tenant_id, created_at DESC);

CREATE TABLE commerce.delivery_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  platform TEXT NOT NULL CHECK (platform IN ('foodpanda', 'ubereats', 'talabat', 'other')),
  external_ref TEXT NOT NULL CHECK (char_length(external_ref) BETWEEN 1 AND 80),
  customer_name TEXT CHECK (char_length(customer_name) <= 120),
  items JSONB NOT NULL DEFAULT '[]',
  total NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (total >= 0),
  currency TEXT,
  status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'in_kitchen', 'done', 'cancelled')),
  tab_id UUID REFERENCES commerce.table_tabs(id) ON DELETE SET NULL,
  raw JSONB,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID,
  UNIQUE (tenant_id, platform, external_ref)
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['dining_areas', 'dining_tables', 'menu_settings', 'table_tabs', 'tab_items', 'tips', 'recipe_carry', 'recipe_usage', 'delivery_orders'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON commerce.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON commerce.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------- helpers ----------
CREATE FUNCTION commerce.rest_uuid(p_value TEXT, p_label TEXT)
RETURNS UUID LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
BEGIN
  IF p_value IS NULL OR p_value !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RAISE EXCEPTION '% not found', p_label;
  END IF;
  RETURN p_value::uuid;
END;
$$;

-- Price and tax of one item, the same way commerce.price_lines works it out
CREATE FUNCTION commerce.rest_item_tax(p_tenant UUID, p_item UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((
    SELECT t.rate FROM accounting.tax_rates t
    WHERE t.tenant_id = p_tenant AND t.is_active AND t.id = (
      SELECT CASE WHEN coalesce(p.no_tax, false) THEN NULL ELSE coalesce(p.tax_rate_id, (commerce.settings_or_default(p_tenant)).tax_rate_id) END
      FROM (SELECT 1) one
      LEFT JOIN commerce.products p ON p.tenant_id = p_tenant AND p.item_id = coalesce(commerce.variant_parent(p_item), p_item))
  ), 0);
$$;

-- Food cost of one portion from the active recipe, at today's average cost of each ingredient
CREATE FUNCTION commerce.rest_food_cost(p_tenant UUID, p_item UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT round(sum(l.quantity * (1 + coalesce(l.scrap_pct, 0) / 100) * coalesce(i.avg_cost, 0)) / max(greatest(b.output_qty, 1)), 4)
  FROM mfg.boms b
  JOIN mfg.bom_lines l ON l.bom_id = b.id AND l.tenant_id = b.tenant_id
  JOIN inventory.items i ON i.id = l.item_id AND i.tenant_id = b.tenant_id
  WHERE b.tenant_id = p_tenant AND b.item_id = p_item AND b.active;
$$;

-- ---------- cooking made-to-order dishes ----------
-- p_lines: [{item_id, quantity}]. Takes ingredients for every made-to-order dish with an active recipe
-- and puts the dish into stock at that cost, so the sale that follows can take it.
CREATE FUNCTION commerce.rest_cook(p_tenant UUID, p_client_id TEXT, p_lines JSONB, p_reason TEXT)
RETURNS NUMERIC LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d RECORD;
  ing RECORD;
  v_bom mfg.boms;
  v_need NUMERIC;
  v_carry commerce.recipe_carry;
  v_due INT;
  v_have INT;
  v_take INT;
  v_moved inventory.movements;
  v_cost NUMERIC;
  v_dish_cost NUMERIC;
  v_all NUMERIC := 0;
BEGIN
  IF jsonb_typeof(p_lines) <> 'array' THEN RETURN 0; END IF;
  FOR d IN
    SELECT (x->>'item_id')::uuid AS item_id, sum((x->>'quantity')::int) AS qty
    FROM jsonb_array_elements(p_lines) x
    WHERE coalesce(x->>'item_id', '') ~* '^[0-9a-f-]{36}$' AND (x->>'quantity') ~ '^[0-9]{1,3}$'
    GROUP BY 1
  LOOP
    CONTINUE WHEN d.qty IS NULL OR d.qty < 1;
    CONTINUE WHEN NOT EXISTS (SELECT 1 FROM commerce.menu_settings m WHERE m.tenant_id = p_tenant AND m.item_id = d.item_id AND m.made_to_order);
    SELECT * INTO v_bom FROM mfg.boms b WHERE b.tenant_id = p_tenant AND b.item_id = d.item_id AND b.active AND b.kind = 'normal' ORDER BY b.version DESC LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    v_dish_cost := 0;
    FOR ing IN
      SELECT l.item_id, sum(l.quantity * (1 + coalesce(l.scrap_pct, 0) / 100)) AS per_batch
      FROM mfg.bom_lines l WHERE l.bom_id = v_bom.id AND l.tenant_id = p_tenant AND l.item_id <> d.item_id
      GROUP BY l.item_id ORDER BY l.item_id
    LOOP
      v_need := ing.per_batch * d.qty / greatest(v_bom.output_qty, 1);
      INSERT INTO commerce.recipe_carry (tenant_id, item_id) VALUES (p_tenant, ing.item_id) ON CONFLICT DO NOTHING;
      UPDATE commerce.recipe_carry SET used_exact = used_exact + v_need
        WHERE tenant_id = p_tenant AND item_id = ing.item_id RETURNING * INTO v_carry;
      v_due := greatest(floor(v_carry.used_exact)::int - v_carry.taken, 0);
      SELECT quantity INTO v_have FROM inventory.items WHERE id = ing.item_id AND tenant_id = p_tenant FOR UPDATE;
      v_take := least(v_due, greatest(coalesce(v_have, 0), 0));
      v_cost := 0;
      IF v_take > 0 THEN
        v_moved := inventory.take_stock(p_tenant, ing.item_id, v_take, NULL, p_reason, NULL, NULL, NULL, NULL);
        v_cost := abs(coalesce(v_moved.cost, 0));
        UPDATE commerce.recipe_carry SET taken = taken + v_take WHERE tenant_id = p_tenant AND item_id = ing.item_id;
      END IF;
      v_dish_cost := v_dish_cost + v_cost;
      INSERT INTO commerce.recipe_usage (tenant_id, client_id, dish_id, bom_id, ingredient_id, portions, used_exact, taken, short, cost)
        VALUES (p_tenant, p_client_id, d.item_id, v_bom.id, ing.item_id, d.qty, v_need, v_take, v_due - v_take, v_cost);
    END LOOP;
    -- the cooked portions go into the dish's stock at what the ingredients cost
    PERFORM inventory.move_stock(p_tenant, d.item_id, d.qty::int, round(v_dish_cost, 2), p_reason, NULL, NULL);
    v_all := v_all + v_dish_cost;
  END LOOP;
  RETURN v_all;
END;
$$;

-- Drop-in for commerce.register_sale_once: cooks made-to-order dishes, then rings the sale. Same id, same result.
CREATE FUNCTION commerce.restaurant_sale_once(p_tenant UUID, p_client_id TEXT, p_data JSONB, p_rung_at TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_done JSONB;
  v_result JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_client_id IS NULL OR p_client_id !~ '^[A-Za-z0-9_-]{8,64}$' THEN RAISE EXCEPTION 'This sale has no valid id'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':' || p_client_id, 0));
  SELECT o.result INTO v_done FROM commerce.offline_sales o WHERE o.tenant_id = p_tenant AND o.client_id = p_client_id;
  IF FOUND THEN RETURN v_done || jsonb_build_object('already_applied', true); END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL) THEN
    RAISE EXCEPTION 'Open the till before you take a sale';
  END IF;
  PERFORM commerce.rest_cook(p_tenant, p_client_id, p_data->'lines', 'Cooked to order');
  v_result := commerce.register_sale_once(p_tenant, p_client_id, p_data, p_rung_at);
  UPDATE commerce.recipe_usage SET order_id = (v_result->>'id')::uuid WHERE tenant_id = p_tenant AND client_id = p_client_id;
  RETURN v_result;
END;
$$;

-- Item ids the register may sell without stock on hand, because they are cooked when sold
CREATE FUNCTION commerce.made_to_order_items(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(m.item_id) FROM commerce.menu_settings m
    WHERE m.tenant_id = p_tenant AND m.made_to_order
      AND EXISTS (SELECT 1 FROM mfg.boms b WHERE b.tenant_id = p_tenant AND b.item_id = m.item_id AND b.active AND b.kind = 'normal')), '[]');
END;
$$;

-- ---------- floor plan ----------
CREATE FUNCTION commerce.tab_json(p_tab UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(t) || jsonb_build_object(
    'table_name', dt.name,
    'items', coalesce((SELECT jsonb_agg(to_jsonb(i) || jsonb_build_object('tax_rate', CASE WHEN i.item_id IS NULL THEN 0 ELSE commerce.rest_item_tax(t.tenant_id, i.item_id) END)
      ORDER BY i.created_at) FROM commerce.tab_items i WHERE i.tab_id = t.id AND i.kitchen_status <> 'void'), '[]'),
    'tips', coalesce((SELECT sum(amount) FROM commerce.tips WHERE tab_id = t.id), 0))
  FROM commerce.table_tabs t LEFT JOIN commerce.dining_tables dt ON dt.id = t.table_id WHERE t.id = p_tab;
$$;

CREATE FUNCTION commerce.floor_data(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN jsonb_build_object(
    'currency', s.currency,
    'shift_open', EXISTS (SELECT 1 FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL),
    'areas', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'tables', coalesce((
        SELECT jsonb_agg(jsonb_build_object('id', dt.id, 'name', dt.name, 'seats', dt.seats,
          'tab_id', tb.id, 'status', coalesce(tb.status, 'free'), 'guests', tb.guests, 'opened_at', tb.opened_at,
          'total', coalesce((SELECT sum(i.quantity * i.unit_price) FROM commerce.tab_items i WHERE i.tab_id = tb.id AND i.order_id IS NULL AND i.kitchen_status <> 'void'), 0),
          'ready', (SELECT count(*) FROM commerce.tab_items i WHERE i.tab_id = tb.id AND i.kitchen_status = 'ready'))
          ORDER BY dt.position, dt.name)
        FROM commerce.dining_tables dt
        LEFT JOIN commerce.table_tabs tb ON tb.table_id = dt.id AND tb.status IN ('open', 'bill')
        WHERE dt.area_id = a.id AND dt.active), '[]')) ORDER BY a.position, a.name)
      FROM commerce.dining_areas a WHERE a.tenant_id = p_tenant), '[]'),
    'other_tabs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label, 'source', t.source, 'status', t.status, 'opened_at', t.opened_at) ORDER BY t.opened_at)
      FROM commerce.table_tabs t WHERE t.tenant_id = p_tenant AND t.table_id IS NULL AND t.status IN ('open', 'bill')), '[]'),
    'menu', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'price', round(coalesce(i.price, 0), 2),
        'station', coalesce(m.station, 'Kitchen'), 'made_to_order', coalesce(m.made_to_order, false), 'quantity', i.quantity) ORDER BY i.name)
      FROM inventory.items i LEFT JOIN commerce.menu_settings m ON m.tenant_id = i.tenant_id AND m.item_id = i.id
      WHERE i.tenant_id = p_tenant AND coalesce(i.price, 0) > 0), '[]'));
END;
$$;

CREATE FUNCTION commerce.save_dining_area(p_tenant UUID, p_id UUID, p_name TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID; v_name TEXT := btrim(coalesce(p_name, ''));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' OR char_length(v_name) > 60 THEN RAISE EXCEPTION 'Give the area a name up to 60 characters'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.dining_areas (tenant_id, name, position)
      VALUES (p_tenant, v_name, coalesce((SELECT max(position) + 1 FROM commerce.dining_areas WHERE tenant_id = p_tenant), 0)) RETURNING id INTO v_id;
  ELSE
    UPDATE commerce.dining_areas SET name = v_name WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Area not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.save_dining_table(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
  v_area UUID := commerce.rest_uuid(p_data->>'area_id', 'Area');
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_seats INT := coalesce(commerce.to_int(p_data->'seats', 'seats'), 4);
  v_active BOOLEAN := coalesce((p_data->>'active')::boolean, true);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.dining_areas WHERE id = v_area AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Area not found'; END IF;
  IF v_name = '' OR char_length(v_name) > 30 THEN RAISE EXCEPTION 'Give the table a name up to 30 characters'; END IF;
  IF v_seats < 1 OR v_seats > 50 THEN RAISE EXCEPTION 'Seats must be from 1 to 50'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.dining_tables (tenant_id, area_id, name, seats, position)
      VALUES (p_tenant, v_area, v_name, v_seats, coalesce((SELECT max(position) + 1 FROM commerce.dining_tables WHERE area_id = v_area), 0)) RETURNING id INTO v_id;
  ELSE
    IF NOT v_active AND EXISTS (SELECT 1 FROM commerce.table_tabs WHERE table_id = p_id AND status IN ('open', 'bill')) THEN
      RAISE EXCEPTION 'Close the open bill on this table first';
    END IF;
    UPDATE commerce.dining_tables SET area_id = v_area, name = v_name, seats = v_seats, active = v_active
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Table not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.save_menu_setting(p_tenant UUID, p_item UUID, p_station TEXT, p_made_to_order BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_station TEXT := coalesce(nullif(btrim(p_station), ''), 'Kitchen');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF char_length(v_station) > 30 THEN RAISE EXCEPTION 'Keep the station name under 30 characters'; END IF;
  INSERT INTO commerce.menu_settings (tenant_id, item_id, station, made_to_order) VALUES (p_tenant, p_item, v_station, coalesce(p_made_to_order, true))
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET station = EXCLUDED.station, made_to_order = EXCLUDED.made_to_order, updated_at = now();
END;
$$;

CREATE FUNCTION commerce.open_tab(p_tenant UUID, p_table UUID, p_label TEXT, p_guests INT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab UUID; v_name TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_guests IS NOT NULL AND (p_guests < 1 OR p_guests > 100) THEN RAISE EXCEPTION 'Guests must be from 1 to 100'; END IF;
  IF p_table IS NOT NULL THEN
    SELECT name INTO v_name FROM commerce.dining_tables WHERE id = p_table AND tenant_id = p_tenant AND active FOR UPDATE;
    IF v_name IS NULL THEN RAISE EXCEPTION 'Table not found'; END IF;
    SELECT id INTO v_tab FROM commerce.table_tabs WHERE table_id = p_table AND status IN ('open', 'bill');
    IF v_tab IS NOT NULL THEN RETURN commerce.tab_json(v_tab); END IF;
    INSERT INTO commerce.table_tabs (tenant_id, table_id, label, source, guests, opened_by)
      VALUES (p_tenant, p_table, 'Table ' || v_name, 'table', p_guests, auth.uid()) RETURNING id INTO v_tab;
  ELSE
    v_name := btrim(coalesce(p_label, ''));
    IF v_name = '' OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Give the order a name, like the customer''s name'; END IF;
    INSERT INTO commerce.table_tabs (tenant_id, label, source, guests, opened_by)
      VALUES (p_tenant, v_name, 'takeaway', p_guests, auth.uid()) RETURNING id INTO v_tab;
  END IF;
  RETURN commerce.tab_json(v_tab);
END;
$$;

CREATE FUNCTION commerce.get_tab(p_tenant UUID, p_tab UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Bill not found'; END IF;
  RETURN commerce.tab_json(p_tab);
END;
$$;

CREATE FUNCTION commerce.add_tab_item(p_tenant UUID, p_tab UUID, p_item UUID, p_quantity INT, p_note TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_item inventory.items; v_station TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM 1 FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant AND status IN ('open', 'bill') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  IF p_quantity IS NULL OR p_quantity < 1 OR p_quantity > 99 THEN RAISE EXCEPTION 'Choose a quantity from 1 to 99'; END IF;
  IF char_length(coalesce(p_note, '')) > 200 THEN RAISE EXCEPTION 'Keep the note under 200 characters'; END IF;
  SELECT * INTO v_item FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  SELECT station INTO v_station FROM commerce.menu_settings WHERE tenant_id = p_tenant AND item_id = p_item;
  INSERT INTO commerce.tab_items (tenant_id, tab_id, item_id, name, quantity, unit_price, note, station, added_by)
    VALUES (p_tenant, p_tab, p_item, v_item.name, p_quantity, round(coalesce(v_item.price, 0), 2), nullif(btrim(p_note), ''), coalesce(v_station, 'Kitchen'), auth.uid());
  UPDATE commerce.table_tabs SET status = 'open' WHERE id = p_tab AND status = 'bill';
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- Actions on a bill: send (unsent items to the kitchen), bill (guest asked for the bill), reopen, void_item, close_empty
CREATE FUNCTION commerce.tab_action(p_tenant UUID, p_tab UUID, p_action TEXT, p_item UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_tab commerce.table_tabs;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_tab FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF v_tab.status NOT IN ('open', 'bill') THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  IF p_action = 'send' THEN
    UPDATE commerce.tab_items SET kitchen_status = 'new', sent_at = now(), status_at = now() WHERE tab_id = p_tab AND kitchen_status = 'pending';
  ELSIF p_action = 'bill' THEN
    UPDATE commerce.table_tabs SET status = 'bill' WHERE id = p_tab;
  ELSIF p_action = 'reopen' THEN
    UPDATE commerce.table_tabs SET status = 'open' WHERE id = p_tab;
  ELSIF p_action = 'void_item' THEN
    UPDATE commerce.tab_items SET kitchen_status = 'void', status_at = now() WHERE id = p_item AND tab_id = p_tab AND order_id IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'That item is already paid or gone'; END IF;
  ELSIF p_action = 'close_empty' THEN
    IF EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_tab AND order_id IS NULL AND kitchen_status <> 'void') THEN
      RAISE EXCEPTION 'There are still unpaid items on this bill';
    END IF;
    UPDATE commerce.table_tabs SET status = CASE WHEN EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_tab AND order_id IS NOT NULL) THEN 'closed' ELSE 'void' END,
      closed_at = now() WHERE id = p_tab;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN commerce.tab_json(p_tab);
END;
$$;

-- Pay part or all of a bill. p_data: {items: [tab item ids] (empty = everything unpaid), payments: [...as register_sale],
-- customer_id, tip: {amount, method}}. Rings the sale through register_sale_once, so it is idempotent on p_client_id.
CREATE FUNCTION commerce.pay_tab(p_tenant UUID, p_tab UUID, p_client_id TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_tab commerce.table_tabs;
  v_ids UUID[];
  v_lines JSONB;
  v_result JSONB;
  v_tip NUMERIC := round(coalesce(nullif(p_data#>>'{tip,amount}', '')::numeric, 0), 2);
  v_tip_method TEXT := coalesce(p_data#>>'{tip,method}', 'card');
  v_shift UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_client_id IS NULL OR p_client_id !~ '^[A-Za-z0-9_-]{8,64}$' THEN RAISE EXCEPTION 'This payment has no valid id'; END IF;
  SELECT * INTO v_tab FROM commerce.table_tabs WHERE id = p_tab AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  -- already rung up with this id: return the same result
  IF EXISTS (SELECT 1 FROM commerce.offline_sales WHERE tenant_id = p_tenant AND client_id = p_client_id) THEN
    RETURN commerce.restaurant_sale_once(p_tenant, p_client_id, '{}'::jsonb, NULL);
  END IF;
  IF v_tab.status NOT IN ('open', 'bill') THEN RAISE EXCEPTION 'This bill is already closed'; END IF;
  IF v_tip < 0 OR v_tip >= 100000 THEN RAISE EXCEPTION 'Enter a valid tip'; END IF;
  IF v_tip_method NOT IN ('cash', 'card') THEN RAISE EXCEPTION 'Tips can be cash or card'; END IF;

  IF jsonb_typeof(p_data->'items') = 'array' AND jsonb_array_length(p_data->'items') > 0 THEN
    SELECT array_agg(commerce.rest_uuid(x, 'Item')) INTO v_ids FROM jsonb_array_elements_text(p_data->'items') x;
  END IF;
  SELECT array_agg(i.id) INTO v_ids FROM commerce.tab_items i
    WHERE i.tab_id = p_tab AND i.order_id IS NULL AND i.kitchen_status <> 'void' AND i.item_id IS NOT NULL
      AND (v_ids IS NULL OR i.id = ANY (v_ids));
  IF v_ids IS NULL THEN RAISE EXCEPTION 'Choose the items to pay for'; END IF;

  SELECT jsonb_agg(jsonb_build_object('item_id', item_id, 'quantity', qty)) INTO v_lines
    FROM (SELECT item_id, sum(quantity) qty FROM commerce.tab_items WHERE id = ANY (v_ids) GROUP BY item_id) g;

  v_result := commerce.restaurant_sale_once(p_tenant, p_client_id,
    jsonb_build_object('lines', v_lines, 'payments', coalesce(p_data->'payments', '[]'::jsonb),
      'customer_id', p_data->>'customer_id', 'note', v_tab.label), now());

  UPDATE commerce.tab_items SET order_id = (v_result->>'id')::uuid WHERE id = ANY (v_ids);
  IF v_tip > 0 THEN
    SELECT id INTO v_shift FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL;
    INSERT INTO commerce.tips (tenant_id, client_id, tab_id, order_id, shift_id, method, amount, currency, recorded_by)
      VALUES (p_tenant, p_client_id, p_tab, (v_result->>'id')::uuid, v_shift, v_tip_method, v_tip, (commerce.settings_or_default(p_tenant)).currency, auth.uid())
      ON CONFLICT (tenant_id, client_id) DO NOTHING;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.tab_items WHERE tab_id = p_tab AND order_id IS NULL AND kitchen_status <> 'void') THEN
    UPDATE commerce.table_tabs SET status = 'closed', closed_at = now() WHERE id = p_tab;
    UPDATE commerce.delivery_orders SET status = 'done' WHERE tab_id = p_tab AND status = 'in_kitchen';
  END IF;
  RETURN v_result || jsonb_build_object('tip', v_tip, 'tab', commerce.tab_json(p_tab));
END;
$$;

-- ---------- kitchen display ----------
CREATE FUNCTION commerce.kitchen_data(p_tenant UUID, p_station TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'now', now(),
    'stations', coalesce((SELECT jsonb_agg(DISTINCT station) FROM (
        SELECT station FROM commerce.menu_settings WHERE tenant_id = p_tenant
        UNION SELECT station FROM commerce.tab_items WHERE tenant_id = p_tenant AND kitchen_status IN ('new', 'cooking', 'ready')) st), '[]'),
    'tickets', coalesce((SELECT jsonb_agg(jsonb_build_object('tab_id', t.id, 'label', t.label, 'source', t.source,
        'sent_at', (SELECT min(sent_at) FROM commerce.tab_items x WHERE x.tab_id = t.id AND x.kitchen_status IN ('new', 'cooking', 'ready')),
        'items', (SELECT jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'quantity', i.quantity, 'note', i.note,
            'station', i.station, 'status', i.kitchen_status, 'sent_at', i.sent_at, 'status_at', i.status_at) ORDER BY i.sent_at, i.created_at)
          FROM commerce.tab_items i WHERE i.tab_id = t.id AND i.kitchen_status IN ('new', 'cooking', 'ready')
            AND (p_station IS NULL OR i.station = p_station)))
        ORDER BY (SELECT min(sent_at) FROM commerce.tab_items x WHERE x.tab_id = t.id AND x.kitchen_status IN ('new', 'cooking', 'ready')))
      FROM commerce.table_tabs t
      WHERE t.tenant_id = p_tenant AND EXISTS (SELECT 1 FROM commerce.tab_items i WHERE i.tab_id = t.id AND i.kitchen_status IN ('new', 'cooking', 'ready')
        AND (p_station IS NULL OR i.station = p_station))), '[]'));
END;
$$;

-- Move items along: new -> cooking -> ready -> served. p_items may hold several ids (a whole ticket).
CREATE FUNCTION commerce.kitchen_bump(p_tenant UUID, p_items UUID[], p_status TEXT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_count INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('new', 'cooking', 'ready', 'served') THEN RAISE EXCEPTION 'Unknown kitchen step'; END IF;
  IF p_items IS NULL OR cardinality(p_items) = 0 OR cardinality(p_items) > 200 THEN RAISE EXCEPTION 'Choose the items to move'; END IF;
  UPDATE commerce.tab_items SET kitchen_status = p_status, status_at = now()
    WHERE tenant_id = p_tenant AND id = ANY (p_items) AND kitchen_status IN ('new', 'cooking', 'ready');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- ---------- food cost and tips ----------
CREATE FUNCTION commerce.menu_costs(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN jsonb_build_object('currency', s.currency,
    'items', coalesce((SELECT jsonb_agg(r ORDER BY r->>'name') FROM (
      SELECT jsonb_build_object('id', i.id, 'name', i.name, 'price', round(coalesce(i.price, 0), 2),
        'station', coalesce(m.station, 'Kitchen'), 'made_to_order', coalesce(m.made_to_order, false), 'set_up', m.item_id IS NOT NULL,
        'has_recipe', EXISTS (SELECT 1 FROM mfg.boms b WHERE b.tenant_id = p_tenant AND b.item_id = i.id AND b.active),
        'food_cost', commerce.rest_food_cost(p_tenant, i.id),
        'food_cost_pct', CASE WHEN coalesce(i.price, 0) > 0 THEN round(100 * commerce.rest_food_cost(p_tenant, i.id) / i.price, 1) END,
        'sold_30d', coalesce((SELECT sum(l.quantity) FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
            WHERE l.tenant_id = p_tenant AND l.item_id = i.id AND o.status = 'paid' AND o.created_at > now() - interval '30 days'), 0)) r
      FROM inventory.items i LEFT JOIN commerce.menu_settings m ON m.tenant_id = i.tenant_id AND m.item_id = i.id
      WHERE i.tenant_id = p_tenant AND (m.item_id IS NOT NULL OR EXISTS (SELECT 1 FROM mfg.boms b WHERE b.tenant_id = p_tenant AND b.item_id = i.id AND b.active))
    ) q), '[]'),
    'usage', coalesce((SELECT jsonb_agg(jsonb_build_object('created_at', u.created_at, 'dish', d.name, 'ingredient', g.name, 'unit', g.unit,
        'portions', u.portions, 'used_exact', round(u.used_exact, 3), 'taken', u.taken, 'short', u.short, 'cost', u.cost, 'order_number', o.number) ORDER BY u.created_at DESC)
      FROM (SELECT * FROM commerce.recipe_usage WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) u
      LEFT JOIN inventory.items d ON d.id = u.dish_id LEFT JOIN inventory.items g ON g.id = u.ingredient_id
      LEFT JOIN commerce.orders o ON o.id = u.order_id), '[]'));
END;
$$;

CREATE FUNCTION commerce.tips_summary(p_tenant UUID, p_days INT DEFAULT 30)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_days INT := least(greatest(coalesce(p_days, 30), 1), 366);
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object('currency', (commerce.settings_or_default(p_tenant)).currency,
    'cash', coalesce((SELECT sum(amount) FROM commerce.tips WHERE tenant_id = p_tenant AND method = 'cash' AND created_at > now() - make_interval(days => v_days)), 0),
    'card', coalesce((SELECT sum(amount) FROM commerce.tips WHERE tenant_id = p_tenant AND method = 'card' AND created_at > now() - make_interval(days => v_days)), 0),
    'tips', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'amount', t.amount, 'method', t.method, 'created_at', t.created_at,
        'label', tb.label, 'order_number', o.number, 'shift_id', t.shift_id) ORDER BY t.created_at DESC)
      FROM (SELECT * FROM commerce.tips WHERE tenant_id = p_tenant AND created_at > now() - make_interval(days => v_days) ORDER BY created_at DESC LIMIT 200) t
      LEFT JOIN commerce.table_tabs tb ON tb.id = t.tab_id LEFT JOIN commerce.orders o ON o.id = t.order_id), '[]'));
END;
$$;

-- ---------- delivery platform intake (typed in or imported; no live connection) ----------
CREATE FUNCTION commerce.add_delivery_order(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
  v_platform TEXT := lower(coalesce(p_data->>'platform', ''));
  v_ref TEXT := btrim(coalesce(p_data->>'external_ref', ''));
  v_items JSONB := '[]';
  l JSONB;
  v_match UUID;
  v_qty INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_platform NOT IN ('foodpanda', 'ubereats', 'talabat', 'other') THEN RAISE EXCEPTION 'Choose Foodpanda, Uber Eats, Talabat or Other'; END IF;
  IF v_ref = '' OR char_length(v_ref) > 80 THEN RAISE EXCEPTION 'Enter the platform''s order number'; END IF;
  IF jsonb_typeof(p_data->'items') <> 'array' OR jsonb_array_length(p_data->'items') = 0 OR jsonb_array_length(p_data->'items') > 50 THEN
    RAISE EXCEPTION 'Add the items on the order';
  END IF;
  FOR l IN SELECT * FROM jsonb_array_elements(p_data->'items') LOOP
    v_qty := commerce.to_int(l->'quantity', 'quantity');
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 99 THEN RAISE EXCEPTION 'Each item needs a quantity from 1 to 99'; END IF;
    IF btrim(coalesce(l->>'name', '')) = '' THEN RAISE EXCEPTION 'Each item needs a name'; END IF;
    v_match := NULL;
    IF coalesce(l->>'item_id', '') ~* '^[0-9a-f-]{36}$' THEN
      SELECT id INTO v_match FROM inventory.items WHERE id = (l->>'item_id')::uuid AND tenant_id = p_tenant;
    END IF;
    IF v_match IS NULL THEN
      SELECT id INTO v_match FROM inventory.items WHERE tenant_id = p_tenant AND lower(name) = lower(btrim(l->>'name')) LIMIT 1;
    END IF;
    v_items := v_items || jsonb_build_object('name', left(btrim(l->>'name'), 120), 'quantity', v_qty, 'item_id', v_match, 'note', left(l->>'note', 200));
  END LOOP;
  INSERT INTO commerce.delivery_orders (tenant_id, platform, external_ref, customer_name, items, total, currency, raw, created_by)
    VALUES (p_tenant, v_platform, v_ref, left(nullif(btrim(p_data->>'customer_name'), ''), 120), v_items,
      round(coalesce(commerce.to_num(p_data->'total', 'total'), 0), 2), (commerce.settings_or_default(p_tenant)).currency, p_data->'raw', auth.uid())
    ON CONFLICT (tenant_id, platform, external_ref) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'That order number is already here'; END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION commerce.delivery_data(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object('currency', (commerce.settings_or_default(p_tenant)).currency,
    'orders', coalesce((SELECT jsonb_agg(to_jsonb(d) - 'raw' ORDER BY d.received_at DESC)
      FROM (SELECT * FROM commerce.delivery_orders WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 200) d), '[]'));
END;
$$;

-- send_to_kitchen opens a delivery bill with the matched items and sends them; cancel; done
CREATE FUNCTION commerce.delivery_action(p_tenant UUID, p_id UUID, p_action TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_d commerce.delivery_orders; v_tab UUID; l JSONB; v_station TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_d FROM commerce.delivery_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF p_action = 'send_to_kitchen' THEN
    IF v_d.status <> 'received' THEN RAISE EXCEPTION 'This order is already in the kitchen or finished'; END IF;
    INSERT INTO commerce.table_tabs (tenant_id, label, source, opened_by)
      VALUES (p_tenant, initcap(replace(v_d.platform, 'ubereats', 'Uber Eats')) || ' #' || v_d.external_ref, 'delivery', auth.uid()) RETURNING id INTO v_tab;
    FOR l IN SELECT * FROM jsonb_array_elements(v_d.items) LOOP
      v_station := NULL;
      IF l->>'item_id' IS NOT NULL THEN SELECT station INTO v_station FROM commerce.menu_settings WHERE tenant_id = p_tenant AND item_id = (l->>'item_id')::uuid; END IF;
      INSERT INTO commerce.tab_items (tenant_id, tab_id, item_id, name, quantity, unit_price, note, station, kitchen_status, sent_at, status_at, added_by)
        VALUES (p_tenant, v_tab, (l->>'item_id')::uuid, l->>'name', (l->>'quantity')::int,
          coalesce((SELECT round(coalesce(price, 0), 2) FROM inventory.items WHERE id = (l->>'item_id')::uuid), 0),
          l->>'note', coalesce(v_station, 'Kitchen'), 'new', now(), now(), auth.uid());
    END LOOP;
    UPDATE commerce.delivery_orders SET status = 'in_kitchen', tab_id = v_tab WHERE id = p_id;
  ELSIF p_action = 'done' THEN
    UPDATE commerce.delivery_orders SET status = 'done' WHERE id = p_id;
  ELSIF p_action = 'cancel' THEN
    IF v_d.status = 'done' THEN RAISE EXCEPTION 'This order is already finished'; END IF;
    UPDATE commerce.tab_items SET kitchen_status = 'void' WHERE tab_id = v_d.tab_id AND order_id IS NULL;
    UPDATE commerce.table_tabs SET status = 'void', closed_at = now() WHERE id = v_d.tab_id AND status IN ('open', 'bill');
    UPDATE commerce.delivery_orders SET status = 'cancelled' WHERE id = p_id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN (SELECT to_jsonb(d) - 'raw' FROM commerce.delivery_orders d WHERE d.id = p_id);
END;
$$;

-- ---------- grants ----------
REVOKE ALL ON FUNCTION commerce.rest_uuid(TEXT, TEXT), commerce.rest_item_tax(UUID, UUID), commerce.rest_food_cost(UUID, UUID),
  commerce.rest_cook(UUID, TEXT, JSONB, TEXT), commerce.tab_json(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.restaurant_sale_once(UUID, TEXT, JSONB, TIMESTAMPTZ), commerce.made_to_order_items(UUID),
  commerce.floor_data(UUID), commerce.save_dining_area(UUID, UUID, TEXT), commerce.save_dining_table(UUID, UUID, JSONB),
  commerce.save_menu_setting(UUID, UUID, TEXT, BOOLEAN), commerce.open_tab(UUID, UUID, TEXT, INT), commerce.get_tab(UUID, UUID),
  commerce.add_tab_item(UUID, UUID, UUID, INT, TEXT), commerce.tab_action(UUID, UUID, TEXT, UUID), commerce.pay_tab(UUID, UUID, TEXT, JSONB),
  commerce.kitchen_data(UUID, TEXT), commerce.kitchen_bump(UUID, UUID[], TEXT), commerce.menu_costs(UUID), commerce.tips_summary(UUID, INT),
  commerce.add_delivery_order(UUID, JSONB), commerce.delivery_data(UUID), commerce.delivery_action(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.restaurant_sale_once(UUID, TEXT, JSONB, TIMESTAMPTZ), commerce.made_to_order_items(UUID),
  commerce.floor_data(UUID), commerce.save_dining_area(UUID, UUID, TEXT), commerce.save_dining_table(UUID, UUID, JSONB),
  commerce.save_menu_setting(UUID, UUID, TEXT, BOOLEAN), commerce.open_tab(UUID, UUID, TEXT, INT), commerce.get_tab(UUID, UUID),
  commerce.add_tab_item(UUID, UUID, UUID, INT, TEXT), commerce.tab_action(UUID, UUID, TEXT, UUID), commerce.pay_tab(UUID, UUID, TEXT, JSONB),
  commerce.kitchen_data(UUID, TEXT), commerce.kitchen_bump(UUID, UUID[], TEXT), commerce.menu_costs(UUID), commerce.tips_summary(UUID, INT),
  commerce.add_delivery_order(UUID, JSONB), commerce.delivery_data(UUID), commerce.delivery_action(UUID, UUID, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';
