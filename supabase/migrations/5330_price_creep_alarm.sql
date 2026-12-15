-- 5330 Price Creep Alarm (wave 4, pain: "supplier prices keep rising and I don't notice")
-- procure.price_history (1594) answers "what did I pay" on demand. Nothing compared each new purchase price with the
-- one before it. This reads every placed PO line and every bill line that names a stock item, in base currency:
--   procure.price_creep(p_tenant, p_days, p_min_pct)  items whose latest supplier price rose at least p_min_pct over
--     the purchase before it, with the money impact over the last 90 days of buying, the margin hit against the
--     selling price, and the cheapest other supplier for that item in the last year.
-- Owners, admins and accountants only. Read-only.

CREATE OR REPLACE FUNCTION procure._purchase_prices(p_tenant uuid)
RETURNS TABLE (item_id uuid, vendor_id uuid, bought_on date, qty numeric, unit_price numeric, source text, doc_id uuid)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT (l->>'item_id')::uuid, po.vendor_id, po.order_date,
         nullif(l->>'quantity', '')::numeric,
         round(nullif(l->>'unit_price', '')::numeric * coalesce(nullif(po.exchange_rate, 0), 1), 4),
         'po', po.id
  FROM accounting.purchase_orders po, jsonb_array_elements(CASE WHEN jsonb_typeof(po.line_items) = 'array' THEN po.line_items ELSE '[]' END) l
  WHERE po.tenant_id = p_tenant AND po.status IN ('approved', 'billed')
    AND coalesce(l->>'item_id', '') ~ '^[0-9a-f-]{36}$'
    AND nullif(l->>'unit_price', '')::numeric > 0 AND nullif(l->>'quantity', '')::numeric > 0
  UNION ALL
  SELECT (l->>'item_id')::uuid, b.vendor_id, b.bill_date,
         nullif(l->>'quantity', '')::numeric,
         round(nullif(l->>'amount', '')::numeric / nullif(l->>'quantity', '')::numeric * coalesce(nullif(b.exchange_rate, 0), 1), 4),
         'bill', b.id
  FROM accounting.bills b, jsonb_array_elements(CASE WHEN jsonb_typeof(b.line_items) = 'array' THEN b.line_items ELSE '[]' END) l
  WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid')
    AND b.po_id IS NULL                                   -- a billed PO is already counted once
    AND coalesce(l->>'item_id', '') ~ '^[0-9a-f-]{36}$'
    AND nullif(l->>'amount', '')::numeric > 0 AND nullif(l->>'quantity', '')::numeric > 0
$$;

CREATE OR REPLACE FUNCTION procure.price_creep(p_tenant uuid, p_days int DEFAULT 90, p_min_pct numeric DEFAULT 5)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
        v_pct numeric := least(greatest(coalesce(p_min_pct, 5), 1), 100);
        v_rows jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
                 AND m.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can see supplier price rises';
  END IF;

  WITH p AS (
    SELECT pp.*, row_number() OVER (PARTITION BY pp.item_id, pp.vendor_id ORDER BY pp.bought_on DESC, pp.doc_id) AS rn
    FROM procure._purchase_prices(p_tenant) pp
    WHERE pp.bought_on >= current_date - 400
  ), pairs AS (
    SELECT a.item_id, a.vendor_id, a.bought_on AS last_on, a.unit_price AS last_price, a.source, a.doc_id,
           b.bought_on AS prev_on, b.unit_price AS prev_price
    FROM p a JOIN p b ON b.item_id = a.item_id AND b.vendor_id = a.vendor_id AND b.rn = 2
    WHERE a.rn = 1 AND a.bought_on >= current_date - v_days
      AND a.unit_price >= b.unit_price * (1 + v_pct / 100)
  ), volume AS (
    SELECT item_id, vendor_id, sum(qty) AS qty_90
    FROM procure._purchase_prices(p_tenant) WHERE bought_on >= current_date - 90 GROUP BY 1, 2
  ), cheaper AS (
    SELECT DISTINCT ON (x.item_id) x.item_id, x.vendor_id, x.unit_price, x.bought_on
    FROM p x WHERE x.rn = 1 AND x.bought_on >= current_date - 365
    ORDER BY x.item_id, x.unit_price
  )
  SELECT coalesce(jsonb_agg(r ORDER BY (r->>'impact_90d')::numeric DESC), '[]') INTO v_rows FROM (
    SELECT jsonb_build_object(
      'item_id', pr.item_id, 'item', i.name, 'sku', i.sku,
      'vendor_id', pr.vendor_id, 'vendor', v.name,
      'prev_price', pr.prev_price, 'prev_on', pr.prev_on,
      'last_price', pr.last_price, 'last_on', pr.last_on, 'source', pr.source, 'doc_id', pr.doc_id,
      'rise_pct', round((pr.last_price / pr.prev_price - 1) * 100, 1),
      'qty_90d', coalesce(vo.qty_90, 0),
      'impact_90d', round((pr.last_price - pr.prev_price) * coalesce(vo.qty_90, 0), 2),
      'sell_price', i.price,
      'margin_before_pct', CASE WHEN i.price > 0 THEN round((i.price - pr.prev_price) / i.price * 100, 1) END,
      'margin_now_pct', CASE WHEN i.price > 0 THEN round((i.price - pr.last_price) / i.price * 100, 1) END,
      'cheaper_vendor_id', CASE WHEN c.vendor_id <> pr.vendor_id AND c.unit_price < pr.last_price THEN c.vendor_id END,
      'cheaper_vendor', CASE WHEN c.vendor_id <> pr.vendor_id AND c.unit_price < pr.last_price THEN cv.name END,
      'cheaper_price', CASE WHEN c.vendor_id <> pr.vendor_id AND c.unit_price < pr.last_price THEN c.unit_price END,
      'cheaper_on', CASE WHEN c.vendor_id <> pr.vendor_id AND c.unit_price < pr.last_price THEN c.bought_on END
    ) AS r
    FROM pairs pr
    JOIN inventory.items i ON i.id = pr.item_id AND i.tenant_id = p_tenant
    LEFT JOIN accounting.vendors v ON v.id = pr.vendor_id
    LEFT JOIN volume vo ON vo.item_id = pr.item_id AND vo.vendor_id = pr.vendor_id
    LEFT JOIN cheaper c ON c.item_id = pr.item_id
    LEFT JOIN accounting.vendors cv ON cv.id = c.vendor_id
  ) z;

  RETURN jsonb_build_object(
    'days', v_days, 'min_pct', v_pct,
    'rises', jsonb_array_length(v_rows),
    'impact_90d', (SELECT coalesce(sum((x->>'impact_90d')::numeric), 0) FROM jsonb_array_elements(v_rows) x),
    'with_cheaper', (SELECT count(*) FROM jsonb_array_elements(v_rows) x WHERE x->>'cheaper_vendor_id' IS NOT NULL),
    'items', v_rows);
END $$;

REVOKE ALL ON FUNCTION procure._purchase_prices(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION procure.price_creep(uuid, int, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.price_creep(uuid, int, numeric) TO authenticated;
