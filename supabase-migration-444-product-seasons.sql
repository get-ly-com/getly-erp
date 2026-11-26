-- 444: Season tag on products (e.g. "SS26", "Winter 2026"), saved and listed with the rest of the product.
-- save_product keeps the season it is sent; a missing or blank season clears it.

ALTER TABLE commerce.products ADD COLUMN IF NOT EXISTS season text
  CHECK (season IS NULL OR (season = btrim(season) AND char_length(season) BETWEEN 1 AND 40));

CREATE OR REPLACE FUNCTION commerce.list_products(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  s := commerce.settings_or_default(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'item_id', i.id, 'name', i.name, 'sku', i.sku, 'barcode', i.barcode, 'unit', i.unit,
      'price', round(coalesce(i.price, 0), 2), 'quantity', i.quantity, 'reorder_level', i.reorder_level,
      'online', coalesce(p.online, false), 'photo_url', p.photo_url, 'description', p.description,
      'tax_rate_id', p.tax_rate_id, 'no_tax', coalesce(p.no_tax, false), 'sort', coalesce(p.sort, 0),
      'season', p.season,
      'tax_name', CASE WHEN coalesce(p.no_tax, false) THEN 'No tax' ELSE t.name END,
      'tax_rate', CASE WHEN coalesce(p.no_tax, false) THEN 0 ELSE coalesce(t.rate, 0) END,
      'sold_30', coalesce(sold.qty, 0),
      'variant_of', (SELECT v.product_item_id FROM commerce.product_variants v WHERE v.item_id = i.id AND v.active),
      'variant_count', va.n, 'variant_stock', va.stock, 'variant_min_price', va.min_price, 'variant_max_price', va.max_price
    ) ORDER BY coalesce(p.online, false) DESC, coalesce(p.sort, 0), i.name)
    FROM inventory.items i
    LEFT JOIN commerce.products p ON p.tenant_id = i.tenant_id AND p.item_id = i.id
    LEFT JOIN accounting.tax_rates t ON t.id = coalesce(p.tax_rate_id, s.tax_rate_id) AND t.tenant_id = i.tenant_id AND t.is_active
    LEFT JOIN LATERAL (
      SELECT sum(ol.quantity - ol.returned) AS qty FROM commerce.order_lines ol JOIN commerce.orders o ON o.id = ol.order_id
      WHERE ol.item_id = i.id AND o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at > now() - interval '30 days'
    ) sold ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::int AS n, coalesce(sum(vi.quantity), 0) AS stock, min(round(vi.price, 2)) AS min_price, max(round(vi.price, 2)) AS max_price
      FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
      WHERE v.product_item_id = i.id AND v.active
    ) va ON true
    WHERE i.tenant_id = p_tenant
  ), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION commerce.save_product(p_tenant uuid, p_item uuid, p_data jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_photo TEXT := nullif(btrim(coalesce(p_data->>'photo_url', '')), '');
  v_desc TEXT := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_tax UUID := CASE WHEN coalesce(p_data->>'tax_rate_id', '') ~* '^[0-9a-f-]{36}$' THEN (p_data->>'tax_rate_id')::uuid END;
  v_sort INT := coalesce(commerce.to_int(p_data->'sort', 'order'), 0);
  v_online BOOLEAN := coalesce((p_data->>'online')::boolean, false);
  v_season TEXT := nullif(btrim(coalesce(p_data->>'season', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Item not found';
  END IF;
  IF v_photo IS NOT NULL AND (v_photo !~ '^https://[^\s<>"'']+$' OR char_length(v_photo) > 500) THEN
    RAISE EXCEPTION 'The photo link must start with https:// and be under 500 characters';
  END IF;
  IF char_length(v_desc) > 1000 THEN RAISE EXCEPTION 'Keep the description under 1,000 characters'; END IF;
  IF char_length(v_season) > 40 THEN RAISE EXCEPTION 'Keep the season under 40 characters'; END IF;
  IF v_tax IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = v_tax AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Tax rate not found';
  END IF;
  IF v_sort NOT BETWEEN -10000 AND 10000 THEN RAISE EXCEPTION 'Choose a position from -10,000 to 10,000'; END IF;
  IF v_online AND coalesce((SELECT price FROM inventory.items WHERE id = p_item), 0) <= 0
     AND NOT EXISTS (SELECT 1 FROM commerce.product_variants v JOIN inventory.items vi ON vi.id = v.item_id
                     WHERE v.product_item_id = p_item AND v.active AND coalesce(vi.price, 0) > 0) THEN
    RAISE EXCEPTION 'Give this item a price in Inventory before you sell it online';
  END IF;

  INSERT INTO commerce.products (tenant_id, item_id, online, photo_url, description, tax_rate_id, no_tax, sort, season, updated_at)
    VALUES (p_tenant, p_item, v_online, v_photo, v_desc, v_tax, coalesce((p_data->>'no_tax')::boolean, false), v_sort, v_season, now())
    ON CONFLICT (tenant_id, item_id) DO UPDATE SET online = EXCLUDED.online, photo_url = EXCLUDED.photo_url,
      description = EXCLUDED.description, tax_rate_id = EXCLUDED.tax_rate_id, no_tax = EXCLUDED.no_tax,
      sort = EXCLUDED.sort, season = EXCLUDED.season, updated_at = now();
END;
$function$;
