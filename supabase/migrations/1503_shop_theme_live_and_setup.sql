-- 1503: Shop admin redesign
--  * The Theme page now drives the live shop. Before this, commerce.save_theme wrote to commerce.shop_themes,
--    which no storefront code reads. The look now lives on commerce.settings (logo_url, brand_color + theme jsonb)
--    and commerce.shop_brand hands it to the public shop.
--  * commerce.setup_checklist: what is left before the online shop is ready, for the Shop home page.
--  * commerce.set_products_online: sell many products online (or stop) in one go, from the Products list.

ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS theme jsonb;

-- Theme for the editor: the real logo and brand colour plus the extra look settings
CREATE OR REPLACE FUNCTION commerce.get_theme(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r commerce.settings; t jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO r FROM commerce.settings WHERE tenant_id = p_tenant;
  t := coalesce(r.theme, '{}'::jsonb);
  RETURN jsonb_build_object(
    'saved', r.tenant_id IS NOT NULL,
    'shop_name', r.shop_name, 'slug', r.slug, 'enabled', coalesce(r.enabled, false), 'about', r.about,
    'logo_url', r.logo_url,
    'brand_color', coalesce(r.brand_color, '#1f6feb'),
    'preset', coalesce(t->>'preset', 'clean'),
    'background', coalesce(t->>'background', '#ffffff'),
    'text', coalesce(t->>'text', '#16181d'),
    'font', coalesce(t->>'font', 'system'),
    'corners', coalesce(t->>'corners', 'soft'),
    'announcement', t->>'announcement',
    'updated_at', r.updated_at);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_theme(p_tenant uuid, p_data jsonb)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role text;
  v_logo text := nullif(btrim(coalesce(p_data->>'logo_url', '')), '');
  v_brand text := lower(btrim(coalesce(p_data->>'brand_color', '')));
  v_bg text := lower(btrim(coalesce(p_data->>'background', '#ffffff')));
  v_text text := lower(btrim(coalesce(p_data->>'text', '#16181d')));
  v_font text := coalesce(p_data->>'font', 'system');
  v_corners text := coalesce(p_data->>'corners', 'soft');
  v_preset text := left(coalesce(nullif(btrim(p_data->>'preset'), ''), 'custom'), 30);
  v_note text := nullif(btrim(coalesce(p_data->>'announcement', '')), '');
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the shop theme');
  IF NOT EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Save your shop name and web address in Shop settings first';
  END IF;
  IF v_brand !~ '^#[0-9a-f]{6}$' OR v_bg !~ '^#[0-9a-f]{6}$' OR v_text !~ '^#[0-9a-f]{6}$' THEN
    RAISE EXCEPTION 'Pick colours like #1f6feb';
  END IF;
  IF v_font NOT IN ('system', 'serif', 'rounded', 'mono') THEN RAISE EXCEPTION 'Pick one of the listed fonts'; END IF;
  IF v_corners NOT IN ('square', 'soft', 'round') THEN RAISE EXCEPTION 'Pick square, soft or round corners'; END IF;
  IF v_logo IS NOT NULL AND (v_logo !~* '^https://[^\s"<>]+$' OR char_length(v_logo) > 500) THEN
    RAISE EXCEPTION 'The logo needs to be a web link starting with https://';
  END IF;
  IF char_length(v_note) > 120 THEN RAISE EXCEPTION 'Keep the announcement under 120 characters'; END IF;
  UPDATE commerce.settings SET logo_url = v_logo, brand_color = v_brand,
    theme = jsonb_build_object('preset', v_preset, 'background', v_bg, 'text', v_text, 'font', v_font, 'corners', v_corners, 'announcement', v_note),
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.get_theme(p_tenant);
END $$;

-- Public shop: brand plus theme (nothing private in it)
CREATE OR REPLACE FUNCTION commerce.shop_brand(p_slug text)
  RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('logo_url', s.logo_url, 'brand_color', s.brand_color,
    'delivery_enabled', s.delivery_enabled, 'pickup_enabled', s.pickup_enabled, 'pickup_note', s.pickup_note,
    'theme', s.theme)
  FROM commerce.settings s WHERE s.slug = lower(btrim(p_slug)) AND s.enabled;
$$;

-- What is left before the online shop is ready. Rules only: each step is a fact in the books.
CREATE OR REPLACE FUNCTION commerce.setup_checklist(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r commerce.settings; v_online int; v_photos int; v_steps jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO r FROM commerce.settings WHERE tenant_id = p_tenant;
  SELECT count(*), count(*) FILTER (WHERE nullif(p.photo_url, '') IS NOT NULL)
    INTO v_online, v_photos FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.online;
  v_steps := jsonb_build_array(
    jsonb_build_object('key', 'address', 'label', 'Choose your shop name and web address', 'done', r.tenant_id IS NOT NULL AND r.slug IS NOT NULL,
      'href', '/dashboard/shop/settings', 'line', 'Shoppers find you at this link.'),
    jsonb_build_object('key', 'products', 'label', 'Put products on sale online', 'done', v_online > 0,
      'href', '/dashboard/shop/products', 'line', CASE WHEN v_online > 0 THEN v_online || ' on sale online' ELSE 'Tick the products the web shop shows.' END),
    jsonb_build_object('key', 'photos', 'label', 'Add photos to what you sell online', 'done', v_online > 0 AND v_photos = v_online,
      'href', '/dashboard/shop/products', 'line', CASE WHEN v_online > 0 THEN v_photos || ' of ' || v_online || ' have a photo' ELSE 'Products with photos sell better.' END),
    jsonb_build_object('key', 'theme', 'label', 'Make the shop look like your brand', 'done', r.theme IS NOT NULL OR r.logo_url IS NOT NULL,
      'href', '/dashboard/shop/theme', 'line', 'Logo, colours, font and an announcement bar.'),
    jsonb_build_object('key', 'shipping', 'label', 'Set delivery fees or pickup', 'done',
      coalesce(r.pickup_enabled, false) OR coalesce(r.shipping_fee, 0) > 0 OR r.free_shipping_over IS NOT NULL
        OR EXISTS (SELECT 1 FROM commerce.shipping_zones z WHERE z.tenant_id = p_tenant),
      'href', '/dashboard/shop/shipping-rates', 'line', 'What shoppers pay to get their order.'),
    jsonb_build_object('key', 'payments', 'label', 'Choose how shoppers pay', 'done',
      coalesce(r.pay_on_delivery, false) OR coalesce(r.bank_transfer, false)
        OR EXISTS (SELECT 1 FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active),
      'href', '/dashboard/shop/settings#card-payments', 'line', 'Your own card gateway, bank transfer or pay on delivery.'),
    jsonb_build_object('key', 'open', 'label', 'Open the shop', 'done', coalesce(r.enabled, false),
      'href', '/dashboard/shop/settings', 'line', 'Switch it on when you are ready.'),
    jsonb_build_object('key', 'first_order', 'label', 'Get your first online order', 'done',
      EXISTS (SELECT 1 FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.channel = 'online'),
      'href', '/dashboard/shop/discounts', 'line', 'Share your link, or make a launch discount code.')
  );
  RETURN jsonb_build_object('steps', v_steps,
    'done', (SELECT count(*) FROM jsonb_array_elements(v_steps) e WHERE (e->>'done')::boolean),
    'total', jsonb_array_length(v_steps));
END $$;

-- Bulk: sell these products online, or stop. Items without a price are skipped (they cannot sell).
CREATE OR REPLACE FUNCTION commerce.set_products_online(p_tenant uuid, p_items uuid[], p_online boolean)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_changed int := 0; v_skipped int := 0; i uuid; v_priced boolean;
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), 'Not found');
  IF coalesce(array_length(p_items, 1), 0) = 0 THEN RAISE EXCEPTION 'Pick at least one product'; END IF;
  IF array_length(p_items, 1) > 500 THEN RAISE EXCEPTION 'Pick up to 500 products at a time'; END IF;
  FOREACH i IN ARRAY p_items LOOP
    IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = i AND tenant_id = p_tenant) THEN v_skipped := v_skipped + 1; CONTINUE; END IF;
    IF p_online THEN
      v_priced := coalesce((SELECT price FROM inventory.items WHERE id = i), 0) > 0
        OR EXISTS (SELECT 1 FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
                   WHERE v.product_item_id = i AND v.active AND coalesce(vi.price, 0) > 0);
      IF NOT v_priced THEN v_skipped := v_skipped + 1; CONTINUE; END IF;
    END IF;
    INSERT INTO commerce.products (tenant_id, item_id, online, updated_at) VALUES (p_tenant, i, p_online, now())
      ON CONFLICT (tenant_id, item_id) DO UPDATE SET online = EXCLUDED.online, updated_at = now();
    v_changed := v_changed + 1;
  END LOOP;
  RETURN jsonb_build_object('changed', v_changed, 'skipped', v_skipped);
END $$;

-- Carry a theme saved on the old table (453) over, so nobody loses their colours
UPDATE commerce.settings s SET
  theme = jsonb_build_object('preset', 'custom', 'background', lower(t.background_color), 'text', lower(t.text_color),
    'font', CASE WHEN t.font_family ILIKE '%georgia%' OR t.font_family ILIKE '%serif%' AND t.font_family NOT ILIKE '%sans%' THEN 'serif'
                 WHEN t.font_family ILIKE '%mono%' OR t.font_family ILIKE '%courier%' THEN 'mono' ELSE 'system' END,
    'corners', 'soft', 'announcement', NULL),
  brand_color = coalesce(s.brand_color, lower(t.primary_color)),
  logo_url = coalesce(s.logo_url, CASE WHEN t.logo_url ~* '^https://' THEN t.logo_url END)
FROM commerce.shop_themes t
WHERE t.tenant_id = s.tenant_id AND t.is_active AND s.theme IS NULL
  AND t.background_color ~ '^#[0-9A-Fa-f]{6}$' AND t.text_color ~ '^#[0-9A-Fa-f]{6}$' AND t.primary_color ~ '^#[0-9A-Fa-f]{6}$';

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_theme(uuid)', 'commerce.save_theme(uuid,jsonb)', 'commerce.setup_checklist(uuid)',
    'commerce.set_products_online(uuid,uuid[],boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
-- The public shop reads the brand without signing in, as before
GRANT EXECUTE ON FUNCTION commerce.shop_brand(text) TO anon, authenticated;
