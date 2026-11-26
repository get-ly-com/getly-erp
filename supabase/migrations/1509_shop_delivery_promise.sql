-- 1509: Delivery promise for the flat delivery fee (shops without shipping zones).
-- How long a shop takes to send (working days) and how long the courier takes, plus a same-day cut-off,
-- so the product page can say "Arrives Thu 27 Nov to Mon 1 Dec" and "Order in 2h 10m to send today".
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS dispatch_days smallint;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS transit_days_min smallint;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS transit_days_max smallint;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS cutoff_hour smallint;

CREATE OR REPLACE FUNCTION commerce.get_delivery_promise(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('saved', s.tenant_id IS NOT NULL, 'dispatch_days', s.dispatch_days,
    'transit_days_min', s.transit_days_min, 'transit_days_max', s.transit_days_max, 'cutoff_hour', s.cutoff_hour);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_delivery_promise(p_tenant uuid, p_data jsonb)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role text;
  v_dispatch int := nullif(p_data->>'dispatch_days', '')::int;
  v_min int := nullif(p_data->>'transit_days_min', '')::int;
  v_max int := nullif(p_data->>'transit_days_max', '')::int;
  v_cut int := nullif(p_data->>'cutoff_hour', '')::int;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change delivery times');
  IF NOT EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant) THEN RAISE EXCEPTION 'Save your shop settings first'; END IF;
  IF v_dispatch IS NOT NULL AND v_dispatch NOT BETWEEN 0 AND 30 THEN RAISE EXCEPTION 'Sending takes 0 to 30 working days'; END IF;
  IF v_min IS NOT NULL AND v_min NOT BETWEEN 0 AND 60 OR v_max IS NOT NULL AND v_max NOT BETWEEN 0 AND 60 THEN RAISE EXCEPTION 'Delivery takes 0 to 60 working days'; END IF;
  IF v_min IS NOT NULL AND v_max IS NOT NULL AND v_max < v_min THEN RAISE EXCEPTION 'The longest delivery time must be at least the shortest'; END IF;
  IF v_cut IS NOT NULL AND v_cut NOT BETWEEN 0 AND 23 THEN RAISE EXCEPTION 'Pick a cut-off hour from 0 to 23'; END IF;
  UPDATE commerce.settings SET dispatch_days = v_dispatch, transit_days_min = v_min, transit_days_max = coalesce(v_max, v_min),
    cutoff_hour = v_cut, updated_at = now() WHERE tenant_id = p_tenant;
  RETURN commerce.get_delivery_promise(p_tenant);
END $$;

-- Public product promise, now with the delivery times
CREATE OR REPLACE FUNCTION commerce.shop_promise(p_slug text, p_item uuid)
  RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; v_stock numeric; v_online boolean;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RETURN NULL; END IF;
  SELECT coalesce(p.online, false) INTO v_online FROM commerce.products p WHERE p.tenant_id = s.tenant_id AND p.item_id = p_item;
  IF NOT coalesce(v_online, false) THEN RETURN NULL; END IF;
  SELECT CASE WHEN EXISTS (SELECT 1 FROM commerce.product_variants v WHERE v.product_item_id = i.id AND v.active)
           THEN (SELECT coalesce(sum(vi.quantity), 0) FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id WHERE v.product_item_id = i.id AND v.active)
           ELSE i.quantity END
    INTO v_stock FROM inventory.items i WHERE i.id = p_item AND i.tenant_id = s.tenant_id;
  RETURN json_build_object(
    'in_stock', greatest(coalesce(v_stock, 0), 0),
    'pickup', coalesce(s.pickup_enabled, false), 'pickup_note', s.pickup_note,
    'delivery', coalesce(s.delivery_enabled, true),
    'flat_fee', s.shipping_fee, 'free_over', s.free_shipping_over,
    'dispatch_days', s.dispatch_days, 'transit_days_min', s.transit_days_min, 'transit_days_max', s.transit_days_max, 'cutoff_hour', s.cutoff_hour,
    'zones', commerce.shipping_zones_on(s.tenant_id),
    'options', coalesce((
      SELECT json_agg(json_build_object('zone', z.name, 'countries', z.countries, 'name', r.name, 'price', r.price,
        'free_over', r.free_over, 'days_min', r.days_min, 'days_max', r.days_max) ORDER BY z.sort, r.sort, r.price)
      FROM commerce.shipping_rates r JOIN commerce.shipping_zones z ON z.id = r.zone_id
      WHERE r.tenant_id = s.tenant_id AND r.active AND z.active), '[]'::json));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_delivery_promise(uuid)', 'commerce.save_delivery_promise(uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_promise(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_promise(text, uuid) TO anon, authenticated;
