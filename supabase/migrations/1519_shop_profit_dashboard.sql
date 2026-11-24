-- 1519: True profit on the Shop home, not just sales
--  * commerce.profit_summary(p_tenant, p_days): for the last 7, 30 or 90 days (1 to 366 allowed) and the same
--    length of time before it:
--      revenue before tax (subtotal - discount + shipping - points paid), cost of goods, refunds, profit, margin %;
--      profit by day, by channel (online and in store), the 10 best earners and the products losing money
--      or on a thin margin (price against average cost).
--  * Cost of goods per order is the same rule as commerce.order_insight (1508): the stock movements posted
--    against the order's invoice (sales are negative changes). Orders with no movement cost yet are estimated
--    from today's average cost on the quantity kept (sold minus returned).
--  * Goods put back on the shelf from a refund (commerce.refunds.stock_cost) come off the cost again, because the
--    sale movement counted them in full. Estimated orders already leave returned quantities out.
--  * Card fees and the shop's own delivery costs are not in here; the page says so.

-- The same five numbers for the period, the previous period and each channel
CREATE OR REPLACE FUNCTION commerce.profit_block(p_orders bigint, p_estimated bigint, p_revenue numeric, p_cogs numeric,
  p_refunds numeric, p_profit numeric)
  RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'orders', coalesce(p_orders, 0),
    'estimated_orders', coalesce(p_estimated, 0),
    'revenue', round(coalesce(p_revenue, 0), 2),
    'cost_of_goods', round(coalesce(p_cogs, 0), 2),
    'refunds', round(coalesce(p_refunds, 0), 2),
    'profit', round(coalesce(p_profit, 0), 2),
    'margin_pct', CASE WHEN coalesce(p_revenue, 0) > 0 THEN round(coalesce(p_profit, 0) / p_revenue * 100, 1) END);
$$;

CREATE OR REPLACE FUNCTION commerce.profit_summary(p_tenant uuid, p_days int DEFAULT 30)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_days int := least(greatest(coalesce(p_days, 30), 1), 366);
  v_from date;
  v_prev date;
  v_cur text;
  v_out jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  v_from := current_date - (v_days - 1);
  v_prev := v_from - v_days;
  v_cur := (commerce.settings_or_default(p_tenant)).currency;

  WITH ord AS (
    SELECT o.id, o.channel, o.created_at::date AS day, o.created_at::date >= v_from AS is_cur,
      coalesce(o.subtotal, 0) - coalesce(o.discount, 0) + coalesce(o.shipping, 0) - coalesce(o.points_value, 0) AS revenue,
      coalesce(o.refunded, 0) AS refunded,
      coalesce(mv.cost, 0) AS moved_cost,
      coalesce(est.cost, 0) AS est_cost,
      coalesce(rs.stock_cost, 0) AS restocked
    FROM commerce.orders o
    LEFT JOIN LATERAL (
      SELECT sum(abs(m.cost)) AS cost FROM inventory.movements m
      WHERE o.invoice_id IS NOT NULL AND m.tenant_id = p_tenant AND m.invoice_id = o.invoice_id AND m.change < 0
    ) mv ON true
    LEFT JOIN LATERAL (
      SELECT sum((l.quantity - l.returned) * coalesce(i.avg_cost, 0)) AS cost
      FROM commerce.order_lines l JOIN inventory.items i ON i.id = l.item_id
      WHERE l.order_id = o.id AND l.tenant_id = p_tenant
    ) est ON true
    LEFT JOIN LATERAL (
      SELECT sum(r.stock_cost) FILTER (WHERE r.restocked) AS stock_cost FROM commerce.refunds r
      WHERE r.order_id = o.id AND r.tenant_id = p_tenant
    ) rs ON true
    WHERE o.tenant_id = p_tenant AND o.status <> 'cancelled' AND o.created_at >= v_prev
  ), costed AS (
    SELECT id, channel, day, is_cur, revenue, refunded,
      moved_cost = 0 AS estimated,
      CASE WHEN moved_cost > 0 THEN greatest(moved_cost - restocked, 0) ELSE est_cost END AS cogs
    FROM ord
  ), tot AS (
    SELECT is_cur,
      count(*) AS orders,
      count(*) FILTER (WHERE estimated) AS estimated,
      sum(revenue) AS revenue, sum(cogs) AS cogs, sum(refunded) AS refunds,
      sum(revenue - cogs - refunded) AS profit
    FROM costed GROUP BY is_cur
  )
  SELECT jsonb_build_object(
    'currency', v_cur,
    'days', v_days,
    'from', v_from,
    'to', current_date,
    'totals', coalesce((SELECT commerce.profit_block(t.orders, t.estimated, t.revenue, t.cogs, t.refunds, t.profit) FROM tot t WHERE t.is_cur),
      commerce.profit_block(0, 0, 0, 0, 0, 0)),
    'previous', coalesce((SELECT commerce.profit_block(t.orders, t.estimated, t.revenue, t.cogs, t.refunds, t.profit) FROM tot t WHERE NOT t.is_cur),
      commerce.profit_block(0, 0, 0, 0, 0, 0)),
    'by_day', coalesce((
      SELECT jsonb_agg(jsonb_build_object('day', d::date,
        'revenue', round(coalesce(x.revenue, 0), 2), 'profit', round(coalesce(x.profit, 0), 2), 'orders', coalesce(x.orders, 0)) ORDER BY d)
      FROM generate_series(v_from, current_date, interval '1 day') d
      LEFT JOIN (
        SELECT day, sum(revenue) AS revenue, sum(revenue - cogs - refunded) AS profit, count(*) AS orders
        FROM costed WHERE is_cur GROUP BY day
      ) x ON x.day = d::date
    ), '[]'::jsonb),
    'by_channel', coalesce((
      SELECT jsonb_agg(jsonb_build_object('channel', c.channel, 'label', CASE c.channel WHEN 'pos' THEN 'In store' ELSE 'Online' END)
        || commerce.profit_block(coalesce(x.orders, 0), coalesce(x.estimated, 0), x.revenue, x.cogs, x.refunds, x.profit) ORDER BY c.sort)
      FROM (VALUES ('online', 1), ('pos', 2)) c(channel, sort)
      LEFT JOIN (
        SELECT channel, count(*) AS orders, count(*) FILTER (WHERE estimated) AS estimated,
          sum(revenue) AS revenue, sum(cogs) AS cogs, sum(refunded) AS refunds, sum(revenue - cogs - refunded) AS profit
        FROM costed WHERE is_cur GROUP BY channel
      ) x ON x.channel = c.channel
    ), '[]'::jsonb),
    -- Best earners: what each product kept after its cost, on the quantity not returned (line prices, before tax)
    'top_products', coalesce((
      SELECT jsonb_agg(jsonb_build_object('item_id', p.item_id, 'name', p.name, 'quantity', p.qty,
        'revenue', round(p.revenue, 2), 'cost', round(p.cost, 2), 'profit', round(p.revenue - p.cost, 2),
        'margin_pct', CASE WHEN p.revenue > 0 THEN round((p.revenue - p.cost) / p.revenue * 100, 1) END)
        ORDER BY p.revenue - p.cost DESC, p.name)
      FROM (
        SELECT l.item_id, min(l.name) AS name, sum(l.quantity - l.returned) AS qty,
          sum(l.net - round(l.net * l.returned / l.quantity, 2)) AS revenue,
          sum((l.quantity - l.returned) * coalesce(uc.unit_cost, i.avg_cost, 0)) AS cost
        FROM commerce.order_lines l
        JOIN commerce.orders o ON o.id = l.order_id
        LEFT JOIN inventory.items i ON i.id = l.item_id
        LEFT JOIN LATERAL (
          SELECT sum(abs(m.cost)) / nullif(sum(abs(m.change)), 0) AS unit_cost FROM inventory.movements m
          WHERE o.invoice_id IS NOT NULL AND m.tenant_id = p_tenant AND m.invoice_id = o.invoice_id
            AND m.item_id = l.item_id AND m.change < 0
        ) uc ON true
        WHERE o.tenant_id = p_tenant AND l.tenant_id = p_tenant AND o.status <> 'cancelled'
          AND o.created_at::date >= v_from AND l.item_id IS NOT NULL
        GROUP BY l.item_id
        HAVING sum(l.quantity - l.returned) > 0
        ORDER BY sum(l.net - round(l.net * l.returned / l.quantity, 2)) - sum((l.quantity - l.returned) * coalesce(uc.unit_cost, i.avg_cost, 0)) DESC
        LIMIT 10
      ) p
    ), '[]'::jsonb),
    -- Losing money or a thin margin: today's price against today's average cost, for what the shop sells
    'thin_margin', coalesce((
      SELECT jsonb_agg(jsonb_build_object('item_id', t.id, 'name', t.name, 'price', round(t.price, 2),
        'avg_cost', round(t.avg_cost, 2), 'margin_pct', t.margin, 'sold', t.sold,
        'profit', round(t.sold * (t.price - t.avg_cost), 2),
        'loss', t.price < t.avg_cost) ORDER BY t.margin, t.sold DESC, t.name)
      FROM (
        SELECT i.id, i.name, i.price, i.avg_cost, round((i.price - i.avg_cost) / i.price * 100, 1) AS margin,
          coalesce(sold.qty, 0) AS sold
        FROM inventory.items i
        LEFT JOIN LATERAL (
          SELECT sum(l.quantity - l.returned) AS qty
          FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
          WHERE l.tenant_id = p_tenant AND l.item_id = i.id AND o.status <> 'cancelled' AND o.created_at::date >= v_from
        ) sold ON true
        WHERE i.tenant_id = p_tenant AND coalesce(i.price, 0) > 0 AND coalesce(i.avg_cost, 0) > 0
          AND (i.price - i.avg_cost) / i.price < 0.20
          AND (EXISTS (SELECT 1 FROM commerce.products p WHERE p.tenant_id = p_tenant AND p.item_id = i.id)
            OR coalesce(sold.qty, 0) > 0)
        ORDER BY 5, 6 DESC, i.name
        LIMIT 10
      ) t
    ), '[]'::jsonb),
    'thin_margin_below_pct', 20
  ) INTO v_out;

  RETURN v_out;
END $$;

REVOKE ALL ON FUNCTION commerce.profit_summary(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.profit_summary(uuid, int) TO authenticated;
REVOKE ALL ON FUNCTION commerce.profit_block(bigint, bigint, numeric, numeric, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.profit_block(bigint, bigint, numeric, numeric, numeric, numeric) TO authenticated;
