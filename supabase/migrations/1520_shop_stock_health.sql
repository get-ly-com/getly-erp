-- 1520: Shop stock health (disruption round 8)
-- Inventory distortion costs retail about $1.7 trillion a year and 65.6% of that is out-of-stocks (IHL, via BRC).
-- commerce.stock_health(p_tenant) looks at every item the shop sells online or at the till and says, by rules only:
--   * daily sales rate: units a day, weighted 60% on the last 30 days and 40% on the last 90 days
--     (order lines on orders that are not cancelled, less units returned)
--   * stock now (inventory.items.quantity; each variant is its own item through commerce.product_variants)
--   * days of stock left, and what is already on order (open purchase orders and draft bills)
--   * supplier lead time in days, best evidence first:
--       1. how long this supplier really took: bill date minus purchase order date, last 365 days
--       2. what this supplier promised: promised or expected date minus order date on its purchase orders
--       3. the item's drop-ship rule lead days
--       4. 7 days
--   * reorder point = rate x lead days, never below the item's own reorder level
--   * suggested order = enough for the lead time plus 30 days (never below the item's reorder-to or reorder level),
--     less stock now and what is on order
--   * status: out (no stock), runs_out (runs out within the lead time), order_soon (within lead time + 14 days,
--     or at or below the reorder point), healthy, not_selling (stock but no sales in 90 days; the money tied up is
--     quantity x average cost)
-- Read only. Purchase orders are drafted with the existing inventory.create_reorder_orders.

CREATE OR REPLACE FUNCTION commerce.stock_health(p_tenant uuid)
  RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result json;
BEGIN
  PERFORM commerce.require_reader(p_tenant);

  WITH sold AS (
    SELECT l.item_id,
      coalesce(sum(greatest(l.quantity - coalesce(l.returned, 0), 0)) FILTER (WHERE o.created_at >= now() - interval '30 days'), 0) AS u30,
      coalesce(sum(greatest(l.quantity - coalesce(l.returned, 0), 0)), 0) AS u90,
      max(o.created_at) AS last_sold
    FROM commerce.order_lines l
    JOIN commerce.orders o ON o.id = l.order_id AND o.tenant_id = p_tenant
    WHERE l.tenant_id = p_tenant AND l.item_id IS NOT NULL
      AND o.status <> 'cancelled' AND o.created_at >= now() - interval '90 days'
    GROUP BY l.item_id
  ), variants AS (
    SELECT v.item_id, v.product_item_id,
      coalesce(nullif(btrim(v.title), ''), nullif(concat_ws(' / ', nullif(v.option1, ''), nullif(v.option2, ''), nullif(v.option3, '')), '')) AS title
    FROM commerce.product_variants v
    WHERE v.tenant_id = p_tenant AND v.active AND v.item_id IS NOT NULL
  ), parents AS (
    SELECT DISTINCT product_item_id AS item_id FROM variants
  ), scope AS (
    SELECT item_id FROM commerce.products WHERE tenant_id = p_tenant
    UNION SELECT item_id FROM variants
    UNION SELECT item_id FROM sold
  ), ordered AS (
    SELECT (l->>'item_id')::uuid AS item_id, (l->>'quantity')::numeric AS quantity
    FROM accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'pending', 'approved')
      AND coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      AND coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    UNION ALL
    SELECT (l->>'item_id')::uuid, (l->>'quantity')::numeric
    FROM accounting.bills b, jsonb_array_elements(b.line_items) l
    WHERE b.tenant_id = p_tenant AND b.status = 'draft'
      AND coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      AND coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
  ), on_order AS (
    SELECT item_id, sum(quantity) AS quantity FROM ordered GROUP BY 1
  ), last_cost AS (
    SELECT DISTINCT ON (item_id) item_id, round(cost / change, 4) AS unit_cost
    FROM inventory.movements
    WHERE tenant_id = p_tenant AND bill_id IS NOT NULL AND change > 0 AND cost IS NOT NULL
    ORDER BY item_id, created_at DESC
  ), actual_lead AS (
    SELECT p.vendor_id, round(avg(b.bill_date - p.order_date))::int AS days
    FROM accounting.bills b
    JOIN accounting.purchase_orders p ON p.id = b.po_id AND p.tenant_id = p_tenant
    WHERE b.tenant_id = p_tenant AND b.status <> 'draft' AND p.order_date >= current_date - 365
      AND b.bill_date >= p.order_date
    GROUP BY p.vendor_id
  ), promised_lead AS (
    SELECT vendor_id, round(avg(coalesce(supplier_promised_date, expected_date) - order_date))::int AS days
    FROM accounting.purchase_orders
    WHERE tenant_id = p_tenant AND status <> 'rejected' AND order_date >= current_date - 365
      AND coalesce(supplier_promised_date, expected_date) >= order_date
    GROUP BY vendor_id
  ), drop_lead AS (
    SELECT DISTINCT ON (item_id) item_id, lead_days
    FROM inventory.drop_ship_rules
    WHERE tenant_id = p_tenant AND active AND lead_days > 0
    ORDER BY item_id, updated_at DESC
  ), base AS (
    SELECT i.id AS item_id, i.sku, i.unit, i.vendor_id, ven.name AS vendor_name,
      CASE WHEN va.item_id IS NOT NULL THEN pi.name || coalesce(' – ' || va.title, '') ELSE i.name END AS name,
      greatest(coalesce(i.quantity, 0), 0) AS quantity, coalesce(i.quantity, 0) AS raw_quantity,
      coalesce(oo.quantity, 0) AS on_order,
      coalesce(i.avg_cost, 0) AS avg_cost, coalesce(lc.unit_cost, i.avg_cost, 0) AS unit_cost, coalesce(i.price, 0) AS price,
      coalesce(i.reorder_level, 0) AS reorder_level, coalesce(i.reorder_to, 0) AS reorder_to,
      coalesce(sd.u30, 0) AS u30, coalesce(sd.u90, 0) AS u90, sd.last_sold,
      round(0.6 * coalesce(sd.u30, 0) / 30.0 + 0.4 * coalesce(sd.u90, 0) / 90.0, 3) AS rate,
      CASE
        WHEN al.days > 0 THEN least(al.days, 365)
        WHEN pl.days > 0 THEN least(pl.days, 365)
        WHEN dl.lead_days > 0 THEN least(dl.lead_days, 365)
        ELSE 7
      END AS lead_days,
      CASE
        WHEN al.days > 0 THEN 'supplier_actual'
        WHEN pl.days > 0 THEN 'supplier_promised'
        WHEN dl.lead_days > 0 THEN 'drop_ship_rule'
        ELSE 'default'
      END AS lead_source
    FROM scope sc
    JOIN inventory.items i ON i.id = sc.item_id AND i.tenant_id = p_tenant
    LEFT JOIN variants va ON va.item_id = i.id
    LEFT JOIN inventory.items pi ON pi.id = va.product_item_id AND pi.tenant_id = p_tenant
    LEFT JOIN sold sd ON sd.item_id = i.id
    LEFT JOIN on_order oo ON oo.item_id = i.id
    LEFT JOIN last_cost lc ON lc.item_id = i.id
    LEFT JOIN accounting.vendors ven ON ven.id = i.vendor_id AND ven.tenant_id = p_tenant
    LEFT JOIN actual_lead al ON al.vendor_id = i.vendor_id
    LEFT JOIN promised_lead pl ON pl.vendor_id = i.vendor_id
    LEFT JOIN drop_lead dl ON dl.item_id = i.id
    -- A product with variants keeps its stock on the variants; skip the parent unless it sold or holds stock itself
    WHERE NOT (i.id IN (SELECT item_id FROM parents) AND sd.item_id IS NULL AND coalesce(i.quantity, 0) <= 0)
  ), calc AS (
    SELECT b.*,
      CASE WHEN b.rate > 0 THEN round(b.quantity / b.rate, 1) END AS days_left,
      greatest(ceil(b.rate * b.lead_days), b.reorder_level)::int AS reorder_point,
      greatest(ceil(b.rate * (b.lead_days + 30)), b.reorder_to, b.reorder_level)::int AS target,
      round(b.quantity * b.avg_cost, 2) AS stock_value
    FROM base b
  ), rows AS (
    SELECT c.*,
      greatest(c.target - c.quantity - c.on_order, 0)::int AS suggested,
      CASE
        WHEN c.raw_quantity <= 0 THEN 'out'
        WHEN c.rate <= 0 THEN 'not_selling'
        WHEN c.days_left <= c.lead_days THEN 'runs_out'
        WHEN c.days_left <= c.lead_days + 14 OR c.quantity <= c.reorder_point THEN 'order_soon'
        ELSE 'healthy'
      END AS status
    FROM calc c
  )
  SELECT json_build_object(
    'default_lead_days', 7,
    'cover_days', 30,
    'totals', json_build_object(
      'items', count(*),
      'out', count(*) FILTER (WHERE status = 'out'),
      'runs_out', count(*) FILTER (WHERE status = 'runs_out'),
      'order_soon', count(*) FILTER (WHERE status = 'order_soon'),
      'healthy', count(*) FILTER (WHERE status = 'healthy'),
      'not_selling', count(*) FILTER (WHERE status = 'not_selling'),
      'tied_up', coalesce(sum(stock_value) FILTER (WHERE status = 'not_selling'), 0),
      'lost_per_day', coalesce(round(sum(rate * price) FILTER (WHERE status = 'out'), 2), 0),
      'stock_value', coalesce(sum(stock_value), 0)
    ),
    'items', coalesce(json_agg(json_build_object(
      'item_id', item_id, 'sku', sku, 'name', name, 'unit', unit,
      'vendor_id', vendor_id, 'vendor_name', vendor_name,
      'quantity', raw_quantity, 'on_order', on_order,
      'units_30', u30, 'units_90', u90, 'last_sold', last_sold, 'rate', rate,
      'days_left', days_left, 'lead_days', lead_days, 'lead_source', lead_source,
      'reorder_level', reorder_level, 'reorder_to', reorder_to, 'reorder_point', reorder_point,
      'suggested', suggested, 'status', status,
      'avg_cost', avg_cost, 'unit_cost', unit_cost, 'price', price, 'stock_value', stock_value,
      'lost_per_day', CASE WHEN status = 'out' THEN round(rate * price, 2) ELSE 0 END
    ) ORDER BY
      CASE status WHEN 'out' THEN 0 WHEN 'runs_out' THEN 1 WHEN 'order_soon' THEN 2 WHEN 'not_selling' THEN 3 ELSE 4 END,
      days_left NULLS LAST, stock_value DESC, name), '[]'::json)
  ) INTO result
  FROM rows;

  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION commerce.stock_health(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.stock_health(uuid) TO authenticated;
