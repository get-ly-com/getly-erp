-- 5341 Smart Reorder (wave 5, pain: "stock runs out, or I'm stuck with dead stock")
-- The season agent (planning.seasonal_buys, 191) already works out what to buy before each item's busy month, and the
-- markdown agent (planning.slow_stock, 197) finds stock that isn't selling with a clear-out price. Each used only the
-- item's usual supplier. This puts both on one list and picks the best supplier from what you actually paid
-- (procure._purchase_prices, 5330): the cheapest latest price in the last year, then the shortest lead time.
-- Orders are drafted with the existing inventory.create_reorder_orders (one draft PO per supplier).
--   procure.smart_reorder(p_tenant)

CREATE OR REPLACE FUNCTION procure.smart_reorder(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_buy jsonb; v_slow jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members t WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid()
                 AND t.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can plan purchases';
  END IF;

  WITH plan AS (
    SELECT * FROM planning.seasonal_buys(p_tenant) WHERE quantity > 0
  ), latest AS (           -- each supplier's latest price per item in the last year
    SELECT DISTINCT ON (pp.item_id, pp.vendor_id) pp.item_id, pp.vendor_id, pp.unit_price, pp.bought_on
    FROM procure._purchase_prices(p_tenant) pp
    WHERE pp.bought_on >= current_date - 365 AND pp.vendor_id IS NOT NULL
    ORDER BY pp.item_id, pp.vendor_id, pp.bought_on DESC
  ), ranked AS (
    SELECT l.*, coalesce(vt.lead_days, 14) AS lead_days,
           row_number() OVER (PARTITION BY l.item_id ORDER BY l.unit_price, coalesce(vt.lead_days, 14), l.bought_on DESC) AS rk
    FROM latest l LEFT JOIN procure.vendor_terms vt ON vt.vendor_id = l.vendor_id AND vt.tenant_id = p_tenant
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'item_id', p.item_id, 'sku', p.sku, 'name', p.name,
      'quantity', p.quantity, 'stock_pos', p.stock_pos, 'demand', p.demand, 'safety', p.safety,
      'peak_month', p.peak_month, 'peak_pct', p.peak_pct, 'order_by', p.order_by,
      'usual_vendor_id', p.vendor_id, 'usual_vendor', p.vendor, 'usual_price', p.unit_cost,
      'best_vendor_id', coalesce(b.vendor_id, p.vendor_id),
      'best_vendor', coalesce(bv.name, p.vendor),
      'best_price', coalesce(b.unit_price, p.unit_cost),
      'best_lead_days', coalesce(b.lead_days, p.lead_days),
      'best_reason', CASE WHEN b.vendor_id IS NULL THEN 'Your usual supplier (no other prices on record)'
                          WHEN b.vendor_id = p.vendor_id THEN 'Your usual supplier is also the cheapest'
                          ELSE 'Cheapest price you paid in the last year' END,
      'saving', CASE WHEN b.vendor_id IS NOT NULL AND b.vendor_id IS DISTINCT FROM p.vendor_id AND p.unit_cost > b.unit_price
                     THEN round((p.unit_cost - b.unit_price) * p.quantity, 2) ELSE 0 END
    ) ORDER BY p.order_by NULLS LAST, p.name), '[]')
  INTO v_buy
  FROM plan p
  LEFT JOIN ranked b ON b.item_id = p.item_id AND b.rk = 1
  LEFT JOIN accounting.vendors bv ON bv.id = b.vendor_id;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'item_id', s.item_id, 'sku', s.sku, 'name', s.name, 'on_hand', s.on_hand, 'excess', s.excess,
      'price', s.price, 'cost', s.cost, 'cover_days', s.cover_days, 'last_sale', s.last_sale,
      'tied_up', s.tied_up, 'markdown_pct', s.markdown_pct, 'new_price', s.new_price, 'freed', s.freed
    ) ORDER BY s.tied_up DESC), '[]')
  INTO v_slow FROM planning.slow_stock(p_tenant) s;

  RETURN jsonb_build_object(
    'buy', v_buy,
    'buy_count', jsonb_array_length(v_buy),
    'buy_total', (SELECT coalesce(sum((x->>'best_price')::numeric * (x->>'quantity')::numeric), 0) FROM jsonb_array_elements(v_buy) x),
    'saving_total', (SELECT coalesce(sum((x->>'saving')::numeric), 0) FROM jsonb_array_elements(v_buy) x),
    'slow', v_slow,
    'slow_count', jsonb_array_length(v_slow),
    'tied_up_total', (SELECT coalesce(sum((x->>'tied_up')::numeric), 0) FROM jsonb_array_elements(v_slow) x),
    'freed_total', (SELECT coalesce(sum((x->>'freed')::numeric), 0) FROM jsonb_array_elements(v_slow) x));
END $$;

REVOKE ALL ON FUNCTION procure.smart_reorder(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.smart_reorder(uuid) TO authenticated;
