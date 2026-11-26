-- 1512: Disruption round 3
--  * Pay-on-delivery rule, enforced in the database: after N earlier pay-on-delivery online orders that were cancelled
--    without payment (same email or phone), a new pay-on-delivery order is refused with a clear message, so the shopper
--    pays another way. Off until the shop sets N (commerce.settings.cod_max_unpaid). A trigger on commerce.orders,
--    so it holds however the order is placed.
--  * Duties per shipping zone: who pays import duties (the shop, included in the price, or the shopper on arrival) and an
--    optional estimated duty percentage. The product page tells the shopper before checkout. The shop sets the numbers;
--    Get-ly does not guess tariffs.

ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS cod_max_unpaid smallint;
ALTER TABLE commerce.shipping_zones ADD COLUMN IF NOT EXISTS duties_by text NOT NULL DEFAULT 'none';
ALTER TABLE commerce.shipping_zones ADD COLUMN IF NOT EXISTS duty_pct numeric;
DO $$ BEGIN
  ALTER TABLE commerce.shipping_zones ADD CONSTRAINT shipping_zones_duties_by_check CHECK (duties_by IN ('none', 'shop', 'shopper'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE OR REPLACE FUNCTION commerce.cod_guard()
  RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_limit int; v_count int; v_phone text := regexp_replace(coalesce(NEW.phone, ''), '\D', '', 'g');
BEGIN
  IF NEW.channel <> 'online' OR NEW.payment_method <> 'pay_on_delivery' THEN RETURN NEW; END IF;
  SELECT cod_max_unpaid INTO v_limit FROM commerce.settings WHERE tenant_id = NEW.tenant_id;
  IF v_limit IS NULL OR v_limit < 1 THEN RETURN NEW; END IF;
  SELECT count(*) INTO v_count FROM commerce.orders x
  WHERE x.tenant_id = NEW.tenant_id AND x.channel = 'online' AND x.payment_method = 'pay_on_delivery'
    AND x.status = 'cancelled' AND x.paid_at IS NULL
    AND ((nullif(btrim(NEW.email), '') IS NOT NULL AND lower(btrim(x.email)) = lower(btrim(NEW.email)))
      OR (char_length(v_phone) >= 7 AND regexp_replace(coalesce(x.phone, ''), '\D', '', 'g') = v_phone));
  IF v_count >= v_limit THEN
    RAISE EXCEPTION 'Pay on delivery isn''t available for this order. Please choose another way to pay.';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS cod_guard ON commerce.orders;
CREATE TRIGGER cod_guard BEFORE INSERT ON commerce.orders FOR EACH ROW EXECUTE FUNCTION commerce.cod_guard();
REVOKE ALL ON FUNCTION commerce.cod_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.get_cod_rule(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('enabled', coalesce(s.pay_on_delivery, false), 'max_unpaid', s.cod_max_unpaid,
    'blocked_shoppers', (SELECT count(*) FROM (
      SELECT coalesce(nullif(lower(btrim(email)), ''), regexp_replace(coalesce(phone, ''), '\D', '', 'g')) who
      FROM commerce.orders WHERE tenant_id = p_tenant AND channel = 'online' AND payment_method = 'pay_on_delivery' AND status = 'cancelled' AND paid_at IS NULL
      GROUP BY 1 HAVING s.cod_max_unpaid IS NOT NULL AND count(*) >= s.cod_max_unpaid) q));
END $$;

CREATE OR REPLACE FUNCTION commerce.save_cod_rule(p_tenant uuid, p_max int)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change payment rules');
  IF p_max IS NOT NULL AND p_max NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Pick 1 to 10, or turn the rule off'; END IF;
  UPDATE commerce.settings SET cod_max_unpaid = p_max, updated_at = now() WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save your shop settings first'; END IF;
  RETURN commerce.get_cod_rule(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.zone_duties(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_object_agg(z.id::text, jsonb_build_object('duties_by', z.duties_by, 'duty_pct', z.duty_pct))
    FROM commerce.shipping_zones z WHERE z.tenant_id = p_tenant), '{}'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION commerce.set_zone_duties(p_tenant uuid, p_zone uuid, p_by text, p_pct numeric)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')), 'Only owners and admins can change duties');
  IF coalesce(p_by, 'none') NOT IN ('none', 'shop', 'shopper') THEN RAISE EXCEPTION 'Choose who pays duties'; END IF;
  IF p_pct IS NOT NULL AND (p_pct < 0 OR p_pct > 100) THEN RAISE EXCEPTION 'Duty is 0 to 100 percent'; END IF;
  UPDATE commerce.shipping_zones SET duties_by = coalesce(p_by, 'none'), duty_pct = CASE WHEN coalesce(p_by, 'none') = 'shopper' THEN p_pct END, updated_at = now()
  WHERE id = p_zone AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Zone not found'; END IF;
  RETURN commerce.zone_duties(p_tenant);
END $$;

-- Public product promise: zone options now carry duties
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
        'free_over', r.free_over, 'days_min', r.days_min, 'days_max', r.days_max,
        'duties_by', z.duties_by, 'duty_pct', z.duty_pct) ORDER BY z.sort, r.sort, r.price)
      FROM commerce.shipping_rates r JOIN commerce.shipping_zones z ON z.id = r.zone_id
      WHERE r.tenant_id = s.tenant_id AND r.active AND z.active), '[]'::json));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_cod_rule(uuid)', 'commerce.save_cod_rule(uuid,integer)', 'commerce.zone_duties(uuid)', 'commerce.set_zone_duties(uuid,uuid,text,numeric)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_promise(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_promise(text, uuid) TO anon, authenticated;
