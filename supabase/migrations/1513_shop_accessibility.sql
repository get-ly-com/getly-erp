-- 1513: Shop accessibility gate (WCAG 2.2 AA by default)
--  * Photo alt text: commerce.products.photo_alts is a map of photo link -> words that describe the photo for people
--    who use a screen reader. One map covers the main photo (photo_url) and the extra photos (images).
--  * commerce.get_product_alts / commerce.save_product_alts: the product editor reads and writes it. New functions, so
--    save_product and save_product_page stay as they are. Only alt text for the product's current photos is kept.
--  * commerce.shop_photo_alts(slug): the public shop reads the alt text for its online products. Shops without alt
--    text fall back to the product name, as before.
--  * The theme contrast gate (text 4.5:1, buttons 3:1) lives in the Theme page; save_theme is unchanged.

ALTER TABLE commerce.products ADD COLUMN IF NOT EXISTS photo_alts jsonb NOT NULL DEFAULT '{}'::jsonb;
DO $$ BEGIN
  ALTER TABLE commerce.products ADD CONSTRAINT products_photo_alts_check
    CHECK (jsonb_typeof(photo_alts) = 'object' AND pg_column_size(photo_alts) <= 8000);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Staff: the alt text for one product's photos
CREATE OR REPLACE FUNCTION commerce.get_product_alts(p_tenant uuid, p_item uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT p.photo_alts::json FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = p_item), '{}'::json);
END $$;

-- Staff: save the alt text. p_alts is {"https://photo-link": "What the photo shows"}.
-- Links that are not one of the product's photos are dropped; empty text clears that photo's alt text.
CREATE OR REPLACE FUNCTION commerce.save_product_alts(p_tenant uuid, p_item uuid, p_alts jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_photos text[];
  v_out jsonb := '{}'::jsonb;
  k text;
  v text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF p_alts IS NULL OR jsonb_typeof(p_alts) <> 'object' THEN RAISE EXCEPTION 'Send the alt text as photo link and words'; END IF;
  SELECT array_remove(array_prepend(p.photo_url, coalesce(p.images, '{}')), NULL) INTO v_photos
    FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = p_item;
  FOR k, v IN SELECT key, CASE WHEN jsonb_typeof(value) = 'string' THEN value #>> '{}' ELSE NULL END FROM jsonb_each(p_alts) LOOP
    v := btrim(regexp_replace(coalesce(v, ''), '[[:cntrl:]]+', ' ', 'g'));
    IF v = '' OR NOT (k = ANY (coalesce(v_photos, '{}'))) THEN CONTINUE; END IF;
    IF char_length(v) > 250 THEN RAISE EXCEPTION 'Keep alt text under 250 characters'; END IF;
    v_out := v_out || jsonb_build_object(k, v);
  END LOOP;
  INSERT INTO commerce.products (tenant_id, item_id, photo_alts, updated_at) VALUES (p_tenant, p_item, v_out, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET photo_alts = EXCLUDED.photo_alts, updated_at = now();
  RETURN v_out::json;
END $$;

-- Public: alt text for every online product of an open shop, as {"<item id>": {"<photo link>": "alt text"}}
CREATE OR REPLACE FUNCTION commerce.shop_photo_alts(p_slug text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(json_object_agg(p.item_id, p.photo_alts), '{}'::json)
  FROM commerce.settings s
  JOIN commerce.products p ON p.tenant_id = s.tenant_id AND p.online AND p.photo_alts <> '{}'::jsonb
  WHERE s.slug = lower(btrim(p_slug)) AND s.enabled;
$$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.get_product_alts(uuid,uuid)', 'commerce.save_product_alts(uuid,uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.shop_photo_alts(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_photo_alts(text) TO anon, authenticated;
