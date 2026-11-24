-- 1506: Shop admin, round 2
--  * shop-media: a public storage bucket for product photos and storefront images, one folder per company.
--    Members who can edit upload and delete in their own company's folder; anyone can view (the shop is public).
--  * commerce.set_product_price: change an item's selling price from the product editor (same item as Inventory).
--  * Theme sections: commerce.get_theme / save_theme carry the storefront home page sections
--    (hero, trust, featured, collections, products, text, image_text, faq), in order.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('shop-media', 'shop-media', true, 8388608, ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif'])
ON CONFLICT (id) DO UPDATE SET public = true, file_size_limit = 8388608,
  allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif'];

-- The first folder of the object name is the company id; only its editing members may write there
CREATE OR REPLACE FUNCTION commerce.can_manage_media(p_name text)
  RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_members m
    WHERE m.user_id = auth.uid() AND m.role <> 'viewer'
      AND m.tenant_id::text = split_part(p_name, '/', 1)
  );
$$;
REVOKE ALL ON FUNCTION commerce.can_manage_media(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.can_manage_media(text) TO authenticated;

DROP POLICY IF EXISTS shop_media_upload ON storage.objects;
DROP POLICY IF EXISTS shop_media_update ON storage.objects;
DROP POLICY IF EXISTS shop_media_delete ON storage.objects;
CREATE POLICY shop_media_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'shop-media' AND commerce.can_manage_media(name));
CREATE POLICY shop_media_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'shop-media' AND commerce.can_manage_media(name));
CREATE POLICY shop_media_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'shop-media' AND commerce.can_manage_media(name));

-- Selling price, from the product editor. The item is the Inventory item, so the register and invoices use it too.
CREATE OR REPLACE FUNCTION commerce.set_product_price(p_tenant uuid, p_item uuid, p_price numeric)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer'), 'You can’t change prices');
  IF p_price IS NULL OR p_price < 0 OR p_price >= 1e10 THEN RAISE EXCEPTION 'Enter a price of 0 or more'; END IF;
  UPDATE inventory.items SET price = round(p_price, 2), updated_at = now() WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  RETURN jsonb_build_object('item_id', p_item, 'price', round(p_price, 2));
END $$;
REVOKE ALL ON FUNCTION commerce.set_product_price(uuid, uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.set_product_price(uuid, uuid, numeric) TO authenticated;

-- Sections: an ordered list of home page blocks. Checked here so the public page only gets known shapes.
CREATE OR REPLACE FUNCTION commerce.clean_sections(p_sections jsonb)
  RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE x jsonb; out jsonb := '[]'::jsonb; v_img text;
BEGIN
  IF p_sections IS NULL OR jsonb_typeof(p_sections) <> 'array' THEN RETURN NULL; END IF;
  IF jsonb_array_length(p_sections) > 15 THEN RAISE EXCEPTION 'Use up to 15 sections'; END IF;
  IF octet_length(p_sections::text) > 30000 THEN RAISE EXCEPTION 'The sections are too long'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_sections) LOOP
    IF jsonb_typeof(x) <> 'object' OR coalesce(x->>'type', '') NOT IN ('hero', 'trust', 'featured', 'collections', 'products', 'text', 'image_text', 'faq') THEN
      RAISE EXCEPTION 'Unknown section';
    END IF;
    v_img := nullif(btrim(coalesce(x->>'image_url', '')), '');
    IF v_img IS NOT NULL AND v_img !~* '^https://[^\s"<>]+$' THEN RAISE EXCEPTION 'Section images need a link starting with https://'; END IF;
    out := out || jsonb_build_array(x);
  END LOOP;
  IF (SELECT count(*) FROM jsonb_array_elements(out) e WHERE e->>'type' = 'products') = 0 THEN
    out := out || jsonb_build_array(jsonb_build_object('id', 'products', 'type', 'products', 'title', 'All products'));
  END IF;
  RETURN out;
END $$;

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
    'tenant_id', p_tenant,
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
    'sections', t->'sections',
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
  v_sections jsonb := commerce.clean_sections(p_data->'sections');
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
      'hero', v_hero, 'density', v_density, 'cards', v_cards, 'photo', v_photo, 'announcement', v_note, 'sections', v_sections),
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.get_theme(p_tenant);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_theme(uuid)', 'commerce.save_theme(uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.clean_sections(jsonb) FROM PUBLIC, anon;
