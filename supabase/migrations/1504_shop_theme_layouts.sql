-- 1504: Theme layouts and the theme library
--  * commerce.get_theme / save_theme carry the layout choices the live shop honours:
--    hero (plain, banner, bold, center), density (compact, roomy, spacious), cards (framed, flat, elevated),
--    photo (square, landscape, portrait) and the library key the look came from.
--  * The setup checklist's payments step points at the new Shop > Payments page.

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
    'hero', coalesce(t->>'hero', 'plain'),
    'density', coalesce(t->>'density', 'roomy'),
    'cards', coalesce(t->>'cards', 'framed'),
    'photo', coalesce(t->>'photo', 'landscape'),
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
  v_hero text := coalesce(p_data->>'hero', 'plain');
  v_density text := coalesce(p_data->>'density', 'roomy');
  v_cards text := coalesce(p_data->>'cards', 'framed');
  v_photo text := coalesce(p_data->>'photo', 'landscape');
  v_preset text := left(coalesce(nullif(btrim(p_data->>'preset'), ''), 'custom'), 40);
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
  IF v_hero NOT IN ('plain', 'banner', 'bold', 'center') THEN RAISE EXCEPTION 'Pick one of the listed welcome styles'; END IF;
  IF v_density NOT IN ('compact', 'roomy', 'spacious') THEN RAISE EXCEPTION 'Pick compact, roomy or spacious'; END IF;
  IF v_cards NOT IN ('framed', 'flat', 'elevated') THEN RAISE EXCEPTION 'Pick framed, flat or lifted cards'; END IF;
  IF v_photo NOT IN ('square', 'landscape', 'portrait') THEN RAISE EXCEPTION 'Pick square, wide or tall photos'; END IF;
  IF v_preset !~ '^[a-z0-9-]+$' THEN v_preset := 'custom'; END IF;
  IF v_logo IS NOT NULL AND (v_logo !~* '^https://[^\s"<>]+$' OR char_length(v_logo) > 500) THEN
    RAISE EXCEPTION 'The logo needs to be a web link starting with https://';
  END IF;
  IF char_length(v_note) > 120 THEN RAISE EXCEPTION 'Keep the announcement under 120 characters'; END IF;
  UPDATE commerce.settings SET logo_url = v_logo, brand_color = v_brand,
    theme = jsonb_build_object('preset', v_preset, 'background', v_bg, 'text', v_text, 'font', v_font, 'corners', v_corners,
      'hero', v_hero, 'density', v_density, 'cards', v_cards, 'photo', v_photo, 'announcement', v_note),
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.get_theme(p_tenant);
END $$;

-- Payments step now opens Shop > Payments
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
    jsonb_build_object('key', 'theme', 'label', 'Pick a theme for your shop', 'done', r.theme IS NOT NULL,
      'href', '/dashboard/shop/theme', 'line', '100 ready-made themes, or mix your own.'),
    jsonb_build_object('key', 'shipping', 'label', 'Set delivery fees or pickup', 'done',
      coalesce(r.pickup_enabled, false) OR coalesce(r.shipping_fee, 0) > 0 OR r.free_shipping_over IS NOT NULL
        OR EXISTS (SELECT 1 FROM commerce.shipping_zones z WHERE z.tenant_id = p_tenant),
      'href', '/dashboard/shop/shipping-rates', 'line', 'What shoppers pay to get their order.'),
    jsonb_build_object('key', 'payments', 'label', 'Connect your card payment gateway', 'done',
      EXISTS (SELECT 1 FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active),
      'href', '/dashboard/shop/payments', 'line', 'Paste your own gateway keys to take cards online.'),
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

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_theme(uuid)', 'commerce.save_theme(uuid,jsonb)', 'commerce.setup_checklist(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
