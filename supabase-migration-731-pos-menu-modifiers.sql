-- 731: POS menu modifiers and combos
-- Option groups on a menu item (kind 'modifier' = Size, Extras; kind 'combo' = choose a side, choose a drink).
-- min_choices > 0 makes a group required. Each option can add to the price; a combo item's own price is the combo price.
-- commerce.price_lines prices chosen options server-side (lines without 'modifiers' price exactly as before).
-- Till sales with made-to-order lines now send a ticket to the kitchen screen, with modifiers printed on it.

CREATE TABLE IF NOT EXISTS commerce.menu_modifier_groups (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
  kind TEXT NOT NULL DEFAULT 'modifier' CHECK (kind IN ('modifier', 'combo')),
  min_choices INT NOT NULL DEFAULT 0 CHECK (min_choices BETWEEN 0 AND 10),
  max_choices INT NOT NULL DEFAULT 1 CHECK (max_choices BETWEEN 1 AND 10),
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (max_choices >= min_choices)
);
CREATE INDEX IF NOT EXISTS menu_modifier_groups_item ON commerce.menu_modifier_groups (tenant_id, item_id, position);

CREATE TABLE IF NOT EXISTS commerce.menu_modifier_options (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  group_id UUID NOT NULL REFERENCES commerce.menu_modifier_groups(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
  price_add NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (price_add >= 0 AND price_add <= 100000),
  component_item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  is_default BOOLEAN NOT NULL DEFAULT false,
  active BOOLEAN NOT NULL DEFAULT true,
  position INT NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS menu_modifier_options_group ON commerce.menu_modifier_options (group_id, position);

ALTER TABLE commerce.menu_modifier_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.menu_modifier_options ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.menu_modifier_groups, commerce.menu_modifier_options FROM anon, authenticated;

ALTER TABLE commerce.tab_items ADD COLUMN IF NOT EXISTS modifiers JSONB;

-- List: every item's groups with options
CREATE OR REPLACE FUNCTION commerce.menu_modifiers_list(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'item_id', g.item_id, 'item_name', i.name, 'item_price', i.price,
      'name', g.name, 'kind', g.kind, 'min_choices', g.min_choices, 'max_choices', g.max_choices, 'position', g.position,
      'options', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price_add', o.price_add,
          'component_item_id', o.component_item_id, 'is_default', o.is_default, 'active', o.active) ORDER BY o.position, o.name)
        FROM commerce.menu_modifier_options o WHERE o.group_id = g.id), '[]'))
      ORDER BY i.name, g.position, g.created_at)
    FROM commerce.menu_modifier_groups g JOIN inventory.items i ON i.id = g.item_id
    WHERE g.tenant_id = p_tenant), '[]');
END $$;

-- Save a group and replace its options (p_data: item_id, name, kind, min_choices, max_choices, position, options[])
CREATE OR REPLACE FUNCTION commerce.menu_save_modifier_group(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.menu_modifier_groups; o JSONB; n INT := 0; v_min INT; v_max INT; v_comp UUID; v_keep UUID[] := '{}';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_data->>'item_id', '') !~* '^[0-9a-f-]{36}$' OR NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = (p_data->>'item_id')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the menu item';
  END IF;
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the group, like Size or Choose a drink'; END IF;
  v_min := coalesce(commerce.to_int(p_data->'min_choices', 'required choices'), 0);
  v_max := coalesce(commerce.to_int(p_data->'max_choices', 'most choices'), 1);
  IF v_min < 0 OR v_max < 1 OR v_max > 10 OR v_min > v_max THEN RAISE EXCEPTION 'Required choices must be between 0 and the most choices (1 to 10)'; END IF;
  IF jsonb_typeof(coalesce(p_data->'options', '[]')) <> 'array' OR jsonb_array_length(coalesce(p_data->'options', '[]')) = 0 THEN
    RAISE EXCEPTION 'Add at least one option';
  END IF;
  IF jsonb_array_length(p_data->'options') < v_min THEN RAISE EXCEPTION 'Add at least % options so the required choices can be made', v_min; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.menu_modifier_groups (tenant_id, item_id, name, kind, min_choices, max_choices, position)
      VALUES (p_tenant, (p_data->>'item_id')::uuid, btrim(p_data->>'name'), coalesce(nullif(p_data->>'kind', ''), 'modifier'), v_min, v_max,
        coalesce((p_data->>'position')::int, 0)) RETURNING * INTO g;
  ELSE
    UPDATE commerce.menu_modifier_groups SET item_id = (p_data->>'item_id')::uuid, name = btrim(p_data->>'name'),
        kind = coalesce(nullif(p_data->>'kind', ''), kind), min_choices = v_min, max_choices = v_max,
        position = coalesce((p_data->>'position')::int, position)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO g;
    IF NOT FOUND THEN RAISE EXCEPTION 'Option group not found'; END IF;
  END IF;
  FOR o IN SELECT * FROM jsonb_array_elements(p_data->'options') LOOP
    IF coalesce(btrim(o->>'name'), '') = '' THEN RAISE EXCEPTION 'Every option needs a name'; END IF;
    IF coalesce(commerce.to_num(o->'price_add', 'price add-on'), 0) < 0 THEN RAISE EXCEPTION 'A price add-on cannot be negative'; END IF;
    v_comp := NULL;
    IF coalesce(o->>'component_item_id', '') <> '' THEN
      SELECT id INTO v_comp FROM inventory.items WHERE id = (o->>'component_item_id')::uuid AND tenant_id = p_tenant;
      IF v_comp IS NULL THEN RAISE EXCEPTION 'The combo item for % was not found', o->>'name'; END IF;
    END IF;
    n := n + 1;
    IF coalesce(o->>'id', '') ~* '^[0-9a-f-]{36}$' AND EXISTS (SELECT 1 FROM commerce.menu_modifier_options WHERE id = (o->>'id')::uuid AND group_id = g.id) THEN
      UPDATE commerce.menu_modifier_options SET name = btrim(o->>'name'), price_add = round(coalesce(commerce.to_num(o->'price_add', 'price add-on'), 0), 2),
          component_item_id = v_comp, is_default = coalesce((o->>'is_default')::boolean, false), active = coalesce((o->>'active')::boolean, true), position = n
        WHERE id = (o->>'id')::uuid;
      v_keep := v_keep || (o->>'id')::uuid;
    ELSE
      INSERT INTO commerce.menu_modifier_options (tenant_id, group_id, name, price_add, component_item_id, is_default, active, position)
        VALUES (p_tenant, g.id, btrim(o->>'name'), round(coalesce(commerce.to_num(o->'price_add', 'price add-on'), 0), 2), v_comp,
          coalesce((o->>'is_default')::boolean, false), coalesce((o->>'active')::boolean, true), n)
        RETURNING id INTO v_comp;
      v_keep := v_keep || v_comp;
    END IF;
  END LOOP;
  DELETE FROM commerce.menu_modifier_options WHERE group_id = g.id AND NOT (id = ANY (v_keep));
  RETURN to_jsonb(g);
END $$;

CREATE OR REPLACE FUNCTION commerce.menu_delete_modifier_group(p_tenant UUID, p_id UUID)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM commerce.menu_modifier_groups WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Option group not found'; END IF;
END $$;

-- Price one line's chosen options: returns {add, label, chosen[]}; raises on a missing required choice
CREATE OR REPLACE FUNCTION commerce.menu_price_modifiers(p_tenant UUID, p_item UUID, p_chosen JSONB)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g RECORD; v_ids UUID[]; v_count INT; v_add NUMERIC := 0; v_label TEXT[] := '{}'; v_out JSONB := '[]'; v_name TEXT;
BEGIN
  IF p_chosen IS NULL OR jsonb_typeof(p_chosen) <> 'array' THEN p_chosen := '[]'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_chosen) x WHERE x !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') THEN
    RAISE EXCEPTION 'An option in the cart is no longer available';
  END IF;
  SELECT array_agg(DISTINCT x::uuid) INTO v_ids FROM jsonb_array_elements_text(p_chosen) x;
  v_ids := coalesce(v_ids, '{}');
  IF EXISTS (SELECT 1 FROM unnest(v_ids) c WHERE NOT EXISTS (
      SELECT 1 FROM commerce.menu_modifier_options o JOIN commerce.menu_modifier_groups gg ON gg.id = o.group_id
      WHERE o.id = c AND gg.item_id = p_item AND gg.tenant_id = p_tenant AND o.active)) THEN
    RAISE EXCEPTION 'An option in the cart is no longer available';
  END IF;
  SELECT name INTO v_name FROM inventory.items WHERE id = p_item;
  FOR g IN SELECT * FROM commerce.menu_modifier_groups WHERE tenant_id = p_tenant AND item_id = p_item ORDER BY position, created_at LOOP
    SELECT count(*) INTO v_count FROM commerce.menu_modifier_options o WHERE o.group_id = g.id AND o.id = ANY (v_ids);
    IF v_count < g.min_choices THEN RAISE EXCEPTION 'Choose % for %', lower(g.name), v_name; END IF;
    IF v_count > g.max_choices THEN RAISE EXCEPTION 'Choose up to % for % on %', g.max_choices, lower(g.name), v_name; END IF;
  END LOOP;
  SELECT coalesce(sum(o.price_add), 0), coalesce(array_agg(o.name ORDER BY gg.position, o.position), '{}'),
      coalesce(jsonb_agg(jsonb_build_object('group', gg.name, 'kind', gg.kind, 'name', o.name, 'price_add', o.price_add) ORDER BY gg.position, o.position), '[]')
    INTO v_add, v_label, v_out
    FROM commerce.menu_modifier_options o JOIN commerce.menu_modifier_groups gg ON gg.id = o.group_id WHERE o.id = ANY (v_ids);
  RETURN jsonb_build_object('add', v_add, 'label', array_to_string(v_label, ', '), 'chosen', v_out);
END $$;
REVOKE ALL ON FUNCTION commerce.menu_price_modifiers(UUID, UUID, JSONB) FROM PUBLIC, anon, authenticated;

-- price_lines: unchanged except a line carrying 'modifiers' (array of option ids) is priced with its add-ons
CREATE OR REPLACE FUNCTION commerce.price_lines(p_tenant uuid, p_lines jsonb, p_online boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s commerce.settings := commerce.settings_or_default(p_tenant);
  l JSONB;
  v_norm JSONB := '[]';
  v_out JSONB := '[]';
  v_item inventory.items;
  v_prod commerce.products;
  v_want RECORD;
  v_qty INT;
  v_disc NUMERIC;
  v_seen NUMERIC;
  v_price NUMERIC;
  v_tax_id UUID;
  v_rate NUMERIC;
  v_gross NUMERIC;
  v_tax NUMERIC;
  v_mod JSONB;
  v_name TEXT;
BEGIN
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one product';
  END IF;
  IF jsonb_array_length(p_lines) > 50 THEN
    RAISE EXCEPTION 'An order can have up to 50 lines';
  END IF;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF jsonb_typeof(l) <> 'object' OR coalesce(l->>'item_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'A product in the cart is no longer available';
    END IF;
    v_qty := commerce.to_int(l->'quantity', 'quantity');
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 999 THEN
      RAISE EXCEPTION 'Choose a quantity from 1 to 999';
    END IF;
    v_norm := v_norm || jsonb_build_object('item_id', lower(l->>'item_id'), 'quantity', v_qty,
      'discount', CASE WHEN p_online THEN NULL ELSE l->'discount' END,
      'price', CASE WHEN p_online THEN l->'price' END,
      'modifiers', CASE WHEN p_online THEN NULL ELSE l->'modifiers' END);
  END LOOP;

  PERFORM 1 FROM inventory.items i
    WHERE i.tenant_id = p_tenant AND i.id IN (SELECT (x->>'item_id')::uuid FROM jsonb_array_elements(v_norm) x)
    ORDER BY i.id FOR UPDATE;

  FOR v_want IN
    SELECT (x->>'item_id')::uuid AS item_id, sum((x->>'quantity')::int) AS qty
    FROM jsonb_array_elements(v_norm) x GROUP BY 1
  LOOP
    SELECT * INTO v_item FROM inventory.items WHERE id = v_want.item_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'A product in the cart is no longer available';
    END IF;
    IF p_online AND NOT EXISTS (
      SELECT 1 FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = v_item.id AND p.online
    ) AND NOT EXISTS (
      SELECT 1 FROM commerce.product_variants v JOIN commerce.products p ON p.tenant_id = v.tenant_id AND p.item_id = v.product_item_id
      WHERE v.item_id = v_item.id AND v.tenant_id = p_tenant AND v.active AND p.online
    ) THEN
      RAISE EXCEPTION '% is no longer sold online. Please remove it from your cart.', v_item.name;
    END IF;
    IF p_online AND EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = v_item.id AND v.active) THEN
      RAISE EXCEPTION 'Please choose an option for % before you check out', v_item.name;
    END IF;
    IF v_item.quantity <= 0 THEN
      RAISE EXCEPTION 'Sorry, % is out of stock. Please remove it from your cart.', v_item.name;
    END IF;
    IF v_item.quantity < v_want.qty THEN
      RAISE EXCEPTION 'Only % of % left. Please lower the quantity.', v_item.quantity, v_item.name;
    END IF;
  END LOOP;

  FOR l IN SELECT * FROM jsonb_array_elements(v_norm) LOOP
    SELECT * INTO v_item FROM inventory.items WHERE id = (l->>'item_id')::uuid AND tenant_id = p_tenant;
    v_qty := (l->>'quantity')::int;
    v_price := round(coalesce(v_item.price, 0), 2);
    IF v_price < 0 THEN
      RAISE EXCEPTION '% has no price yet', v_item.name;
    END IF;
    v_mod := NULL;
    v_name := v_item.name;
    IF NOT p_online AND l ? 'modifiers' AND jsonb_typeof(l->'modifiers') = 'array' THEN
      v_mod := commerce.menu_price_modifiers(p_tenant, v_item.id, l->'modifiers');
      v_price := v_price + round((v_mod->>'add')::numeric, 2);
      IF coalesce(v_mod->>'label', '') <> '' THEN v_name := left(v_item.name || ' (' || (v_mod->>'label') || ')', 200); END IF;
    END IF;

    IF p_online THEN
      v_seen := commerce.to_num(l->'price', 'price');
      IF v_seen IS NULL OR round(v_seen, 2) <> v_price THEN
        RAISE EXCEPTION 'The price of % is now % %. Please check your cart and try again.',
          v_item.name, s.currency, to_char(v_price, 'FM999999990.00');
      END IF;
      v_disc := 0;
    ELSE
      v_disc := round(coalesce(commerce.to_num(l->'discount', 'discount'), 0), 2);
      IF v_disc < 0 OR v_disc > round(v_qty * v_price, 2) THEN
        RAISE EXCEPTION 'The discount on % must be between 0 and the line price', v_item.name;
      END IF;
    END IF;

    v_prod := NULL;
    SELECT * INTO v_prod FROM commerce.products WHERE tenant_id = p_tenant
      AND item_id = coalesce(commerce.variant_parent(v_item.id), v_item.id);
    v_tax_id := CASE WHEN coalesce(v_prod.no_tax, false) THEN NULL ELSE coalesce(v_prod.tax_rate_id, s.tax_rate_id) END;
    v_rate := NULL;
    SELECT t.id, t.rate INTO v_tax_id, v_rate FROM accounting.tax_rates t
      WHERE t.id = v_tax_id AND t.tenant_id = p_tenant AND t.is_active;
    IF NOT FOUND THEN
      v_tax_id := NULL;
      v_rate := 0;
    END IF;

    v_gross := round(v_qty * v_price, 2);
    v_tax := round(v_gross * v_rate / 100, 2) - round(v_disc * v_rate / 100, 2);
    v_out := v_out || jsonb_build_object(
      'item_id', v_item.id, 'name', v_name, 'sku', v_item.sku, 'quantity', v_qty, 'unit_price', v_price,
      'discount', v_disc, 'tax_rate_id', v_tax_id, 'tax_rate', v_rate,
      'net', v_gross - v_disc, 'tax', v_tax, 'total', v_gross - v_disc + v_tax)
      || CASE WHEN v_mod IS NOT NULL THEN jsonb_build_object('modifiers', v_mod->'chosen') ELSE '{}'::jsonb END;
  END LOOP;
  RETURN v_out;
END;
$function$;

-- Till sale: same as before, then made-to-order lines go to the kitchen screen as a takeaway ticket
CREATE OR REPLACE FUNCTION commerce.restaurant_sale_once(p_tenant uuid, p_client_id text, p_data jsonb, p_rung_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_done JSONB;
  v_result JSONB;
  v_priced JSONB;
  v_tab UUID;
  l JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_client_id IS NULL OR p_client_id !~ '^[A-Za-z0-9_-]{8,64}$' THEN RAISE EXCEPTION 'This sale has no valid id'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':' || p_client_id, 0));
  SELECT o.result INTO v_done FROM commerce.offline_sales o WHERE o.tenant_id = p_tenant AND o.client_id = p_client_id;
  IF FOUND THEN RETURN v_done || jsonb_build_object('already_applied', true); END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at IS NULL) THEN
    RAISE EXCEPTION 'Open the till before you take a sale';
  END IF;
  v_priced := commerce.price_lines(p_tenant, p_data->'lines', false);
  PERFORM commerce.rest_cook(p_tenant, p_client_id, p_data->'lines', 'Cooked to order');
  v_result := commerce.register_sale_once(p_tenant, p_client_id, p_data, p_rung_at);
  UPDATE commerce.recipe_usage SET order_id = (v_result->>'id')::uuid WHERE tenant_id = p_tenant AND client_id = p_client_id;

  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_priced) x JOIN commerce.menu_settings m
      ON m.tenant_id = p_tenant AND m.item_id = (x->>'item_id')::uuid AND m.made_to_order) THEN
    INSERT INTO commerce.table_tabs (tenant_id, label, source, status, guests, note, opened_by, closed_at)
      VALUES (p_tenant, left('Till #' || coalesce(v_result->>'number', '') , 80), 'takeaway', 'closed', 1,
        left(nullif(btrim(coalesce(p_data->>'note', '')), ''), 300), auth.uid(), now())
      RETURNING id INTO v_tab;
    FOR l IN SELECT x FROM jsonb_array_elements(v_priced) x LOOP
      INSERT INTO commerce.tab_items (tenant_id, tab_id, item_id, name, quantity, unit_price, note, station, kitchen_status, sent_at, order_id, added_by, modifiers)
        SELECT p_tenant, v_tab, m.item_id, i.name, least((l->>'quantity')::int, 99), (l->>'unit_price')::numeric,
          left(nullif((SELECT string_agg(c->>'name', ', ') FROM jsonb_array_elements(coalesce(l->'modifiers', '[]')) c), ''), 200),
          m.station, 'new', now(), (v_result->>'id')::uuid, auth.uid(), l->'modifiers'
        FROM commerce.menu_settings m JOIN inventory.items i ON i.id = m.item_id
        WHERE m.tenant_id = p_tenant AND m.item_id = (l->>'item_id')::uuid AND m.made_to_order;
    END LOOP;
  END IF;
  RETURN v_result;
END;
$function$;

-- Kitchen screen: same as before plus each item's modifiers
CREATE OR REPLACE FUNCTION commerce.kitchen_data(p_tenant uuid, p_station text DEFAULT NULL::text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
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
            'station', i.station, 'status', i.kitchen_status, 'sent_at', i.sent_at, 'status_at', i.status_at, 'modifiers', i.modifiers) ORDER BY i.sent_at, i.created_at)
          FROM commerce.tab_items i WHERE i.tab_id = t.id AND i.kitchen_status IN ('new', 'cooking', 'ready')
            AND (p_station IS NULL OR i.station = p_station)))
        ORDER BY (SELECT min(sent_at) FROM commerce.tab_items x WHERE x.tab_id = t.id AND x.kitchen_status IN ('new', 'cooking', 'ready')))
      FROM commerce.table_tabs t
      WHERE t.tenant_id = p_tenant AND EXISTS (SELECT 1 FROM commerce.tab_items i WHERE i.tab_id = t.id AND i.kitchen_status IN ('new', 'cooking', 'ready')
        AND (p_station IS NULL OR i.station = p_station))), '[]'));
END;
$function$;

REVOKE ALL ON FUNCTION commerce.menu_modifiers_list(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.menu_save_modifier_group(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.menu_delete_modifier_group(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.menu_modifiers_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.menu_save_modifier_group(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.menu_delete_modifier_group(UUID, UUID) TO authenticated;
