-- 806: Online shop look and pickup. The web shop itself (pages/shop/[slug], commerce.shop_info / shop_checkout)
-- already exists; this adds a logo, a brand colour, and "collect from the shop" as a choice next to delivery.
-- Additive only: new nullable/defaulted columns, two new functions, and a guarded text patch of shop_checkout.

ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS logo_url TEXT;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS brand_color TEXT;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS delivery_enabled BOOLEAN NOT NULL DEFAULT true;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS pickup_enabled BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS pickup_note TEXT;

-- Owner side: read and save the look and fulfilment choices
CREATE OR REPLACE FUNCTION commerce.storefront_brand(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r commerce.settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM commerce.settings WHERE tenant_id = p_tenant;
  RETURN json_build_object('saved', r.tenant_id IS NOT NULL, 'logo_url', r.logo_url, 'brand_color', r.brand_color,
    'delivery_enabled', coalesce(r.delivery_enabled, true), 'pickup_enabled', coalesce(r.pickup_enabled, false), 'pickup_note', r.pickup_note);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_storefront_brand(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_logo TEXT := nullif(btrim(coalesce(p_data->>'logo_url', '')), '');
  v_color TEXT := nullif(lower(btrim(coalesce(p_data->>'brand_color', ''))), '');
  v_del BOOLEAN := coalesce((p_data->>'delivery_enabled')::boolean, true);
  v_pick BOOLEAN := coalesce((p_data->>'pickup_enabled')::boolean, false);
  v_note TEXT := nullif(btrim(coalesce(p_data->>'pickup_note', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Save your shop name and web address first';
  END IF;
  IF v_logo IS NOT NULL AND (v_logo !~* '^https://[^\s"<>]+$' OR char_length(v_logo) > 500) THEN
    RAISE EXCEPTION 'The logo needs to be a web link starting with https://';
  END IF;
  IF v_color IS NOT NULL AND v_color !~ '^#[0-9a-f]{6}$' THEN RAISE EXCEPTION 'Pick a colour like #1f6feb'; END IF;
  IF NOT v_del AND NOT v_pick THEN RAISE EXCEPTION 'Turn on delivery, pickup or both so shoppers can order'; END IF;
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the pickup details under 300 characters'; END IF;
  UPDATE commerce.settings SET logo_url = v_logo, brand_color = v_color, delivery_enabled = v_del, pickup_enabled = v_pick,
    pickup_note = v_note, updated_at = now() WHERE tenant_id = p_tenant;
  RETURN commerce.storefront_brand(p_tenant);
END $$;

-- Public side: what the shop page needs to look right and offer pickup
CREATE OR REPLACE FUNCTION commerce.shop_brand(p_slug text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT json_build_object('logo_url', s.logo_url, 'brand_color', s.brand_color,
    'delivery_enabled', s.delivery_enabled, 'pickup_enabled', s.pickup_enabled, 'pickup_note', s.pickup_note)
  FROM commerce.settings s WHERE s.slug = lower(btrim(p_slug)) AND s.enabled;
$$;

-- Used inside shop_checkout: a pickup order pays no shipping; a delivery order is refused if the shop is pickup-only
CREATE OR REPLACE FUNCTION commerce.storefront_fulfilment_totals(p_tenant uuid, p_data jsonb, p_totals jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.settings; v_ship NUMERIC;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  IF coalesce(p_data->>'fulfilment', 'delivery') = 'pickup' THEN
    IF NOT coalesce(s.pickup_enabled, false) THEN RAISE EXCEPTION 'This shop does not offer pickup. Choose delivery.'; END IF;
    v_ship := coalesce((p_totals->>'shipping')::numeric, 0);
    RETURN p_totals || jsonb_build_object('shipping', 0, 'shipping_saved', 0,
      'total', coalesce((p_totals->>'total')::numeric, 0) - v_ship);
  END IF;
  IF NOT coalesce(s.delivery_enabled, true) THEN RAISE EXCEPTION 'This shop only takes pickup orders. Choose pickup.'; END IF;
  RETURN p_totals;
END $$;

-- Patch shop_checkout in place (text replace, each piece must be found or nothing changes)
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.shop_checkout(text,jsonb)'::regprocedure); o TEXT;
BEGIN
  IF position('storefront_fulfilment_totals' IN d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, 'v_totals := commerce.online_totals(v_tenant, p_data->''lines'', p_data->>''discount_code'', v_email, true);',
    'v_totals := commerce.storefront_fulfilment_totals(v_tenant, p_data, commerce.online_totals(v_tenant, p_data->''lines'', p_data->>''discount_code'', v_email, true)::jsonb);');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: totals line not found'; END IF;
  o := d;
  d := replace(d, 'IF v_line1 IS NULL OR char_length(v_line1) > 200',
    'IF (v_line1 IS NULL AND coalesce(p_data->>''fulfilment'', '''') <> ''pickup'') OR char_length(v_line1) > 200');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: address line not found'; END IF;
  o := d;
  d := replace(d, 'IF v_city IS NULL OR char_length(v_city) > 100',
    'IF (v_city IS NULL AND coalesce(p_data->>''fulfilment'', '''') <> ''pickup'') OR char_length(v_city) > 100');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: city line not found'; END IF;
  o := d;
  d := replace(d, 'v_note TEXT := commerce.clean(p_data->>''note'', 501);',
    'v_note TEXT := commerce.clean(CASE WHEN p_data->>''fulfilment'' = ''pickup'' THEN ''PICKUP: customer collects. '' ELSE '''' END || coalesce(p_data->>''note'', ''''), 529);');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: note line not found'; END IF;
  d := replace(d, 'IF char_length(v_note) > 500 THEN', 'IF char_length(v_note) > 528 THEN');
  EXECUTE d;
END $patch$;

REVOKE ALL ON FUNCTION commerce.storefront_fulfilment_totals(uuid, jsonb, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.storefront_brand(uuid), commerce.save_storefront_brand(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shop_brand(text) TO anon, authenticated;
