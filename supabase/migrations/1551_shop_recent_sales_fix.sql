-- 1551: shop_recent_sales (1550) put ORDER BY/LIMIT on the aggregate itself; pick the 12 newest first.
CREATE OR REPLACE FUNCTION commerce.shop_recent_sales(p_slug TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s commerce.settings := commerce.growth_shop(p_slug);
  cfg JSONB := commerce.growth_config(s.tenant_id);
  hrs INT := coalesce((cfg#>>'{proof,hours}')::int, 48);
BEGIN
  IF NOT coalesce((cfg#>>'{proof,on}')::boolean, false) THEN RETURN '[]'::jsonb; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('product', y.name, 'item_id', y.item, 'city', y.city, 'at', y.created_at) ORDER BY y.created_at DESC)
    FROM (
      SELECT * FROM (
        SELECT DISTINCT ON (o.id) o.id, o.created_at, nullif(initcap(btrim(o.city)), '') AS city,
          regexp_replace(l.name, '\s+-\s+.*$', '') AS name, coalesce(v.product_item_id, l.item_id) AS item
        FROM commerce.orders o
        JOIN commerce.order_lines l ON l.order_id = o.id
        LEFT JOIN commerce.product_variants v ON v.item_id = l.item_id
        WHERE o.tenant_id = s.tenant_id AND o.status <> 'cancelled' AND o.created_at > now() - make_interval(hours => hrs)
          AND (NOT coalesce((cfg#>>'{proof,online_only}')::boolean, false) OR o.channel = 'online')
        ORDER BY o.id, l.position
      ) x ORDER BY x.created_at DESC LIMIT 12
    ) y), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION commerce.shop_recent_sales(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_recent_sales(text) TO anon, authenticated;
