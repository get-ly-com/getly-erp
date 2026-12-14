-- 5332 Leak Detector (wave 4, pain: "staff steal or cash goes missing")
-- The till already records each shift's cash over/short, every refund, every discount and every cancelled order with
-- the person who did it, and stock counts record what went missing. Nothing put them side by side per person.
--   commerce.leak_report(p_tenant, p_days)  per staff member: shifts, cash short, refunds, discounts, cancellations,
--     each compared with the team's middle value; a person is flagged only when they stand out on a measure
--     (at least 3 events, and at least twice the team middle, or cash short beyond 1% of their takings).
--     Also: stock lost in counts, valued at average cost. Evidence = the largest events behind each flag.
-- Flags are a reason to look, not proof. Owners and admins only. Read-only.

CREATE OR REPLACE FUNCTION commerce.leak_report(p_tenant uuid, p_days int DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_days int := least(greatest(coalesce(p_days, 30), 7), 365);
        v_from timestamptz;
        v_people jsonb; v_shrink jsonb; v_shrink_total numeric;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
                 AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can see the leak report';
  END IF;
  v_from := now() - make_interval(days => v_days);

  WITH sales AS (
    SELECT created_by AS uid, count(*) AS orders, sum(total) AS takings,
           sum(discount) AS discount_amt, count(*) FILTER (WHERE discount > 0) AS discount_n,
           count(*) FILTER (WHERE status = 'cancelled') AS cancel_n,
           sum(total) FILTER (WHERE status = 'cancelled') AS cancel_amt
    FROM commerce.orders WHERE tenant_id = p_tenant AND created_at >= v_from AND created_by IS NOT NULL GROUP BY 1
  ), refunds AS (
    SELECT created_by AS uid, count(*) AS refund_n, sum(amount) AS refund_amt
    FROM commerce.refunds WHERE tenant_id = p_tenant AND created_at >= v_from AND created_by IS NOT NULL GROUP BY 1
  ), shifts AS (
    SELECT coalesce(closed_by, opened_by) AS uid, count(*) AS shift_n,
           sum(least(over_short, 0)) AS short_amt, count(*) FILTER (WHERE over_short < 0) AS short_n,
           sum(expected_cash) AS expected
    FROM commerce.shifts WHERE tenant_id = p_tenant AND closed_at >= v_from AND coalesce(closed_by, opened_by) IS NOT NULL GROUP BY 1
  ), base AS (
    SELECT u.uid,
           coalesce(s.orders, 0) AS orders, coalesce(s.takings, 0) AS takings,
           coalesce(s.discount_amt, 0) AS discount_amt, coalesce(s.discount_n, 0) AS discount_n,
           coalesce(s.cancel_n, 0) AS cancel_n, coalesce(s.cancel_amt, 0) AS cancel_amt,
           coalesce(r.refund_n, 0) AS refund_n, coalesce(r.refund_amt, 0) AS refund_amt,
           coalesce(h.shift_n, 0) AS shift_n, coalesce(-h.short_amt, 0) AS short_amt, coalesce(h.short_n, 0) AS short_n,
           coalesce(h.expected, 0) AS expected
    FROM (SELECT uid FROM sales UNION SELECT uid FROM refunds UNION SELECT uid FROM shifts) u
    LEFT JOIN sales s ON s.uid = u.uid LEFT JOIN refunds r ON r.uid = u.uid LEFT JOIN shifts h ON h.uid = u.uid
  ), rates AS (
    SELECT b.*,
           CASE WHEN takings > 0 THEN refund_amt / takings END AS refund_rate,
           CASE WHEN takings + discount_amt > 0 THEN discount_amt / (takings + discount_amt) END AS discount_rate,
           CASE WHEN orders > 0 THEN cancel_n::numeric / orders END AS cancel_rate
    FROM base b
  ), mid AS (
    SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY refund_rate) AS refund_mid,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY discount_rate) AS discount_mid,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY cancel_rate) AS cancel_mid
    FROM rates
  ), flagged AS (
    SELECT r.*, m.*,
      array_remove(ARRAY[
        CASE WHEN r.short_n >= 3 AND r.short_amt > greatest(r.expected * 0.01, 0.01) THEN 'cash_short' END,
        CASE WHEN r.refund_n >= 3 AND r.refund_rate >= 2 * nullif(m.refund_mid, 0) THEN 'refunds' END,
        CASE WHEN r.discount_n >= 3 AND r.discount_rate >= 2 * nullif(m.discount_mid, 0) THEN 'discounts' END,
        CASE WHEN r.cancel_n >= 3 AND r.cancel_rate >= 2 * nullif(m.cancel_mid, 0) THEN 'cancellations' END
      ], NULL) AS flags
    FROM rates r CROSS JOIN mid m
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'user_id', f.uid,
      'name', coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
                       nullif(au.raw_user_meta_data->>'full_name', ''), au.email, 'Unknown'),
      'flags', to_jsonb(f.flags),
      'shifts', f.shift_n, 'cash_short', round(f.short_amt, 2), 'short_shifts', f.short_n,
      'orders', f.orders, 'takings', round(f.takings, 2),
      'refunds', f.refund_n, 'refund_amount', round(f.refund_amt, 2), 'refund_rate_pct', round(f.refund_rate * 100, 1),
      'refund_team_pct', round(f.refund_mid::numeric * 100, 1),
      'discounts', f.discount_n, 'discount_amount', round(f.discount_amt, 2), 'discount_rate_pct', round(f.discount_rate * 100, 1),
      'discount_team_pct', round(f.discount_mid::numeric * 100, 1),
      'cancellations', f.cancel_n, 'cancel_rate_pct', round(f.cancel_rate * 100, 1), 'cancel_team_pct', round(f.cancel_mid::numeric * 100, 1),
      'evidence', CASE WHEN cardinality(f.flags) = 0 THEN '[]'::jsonb ELSE (
        SELECT coalesce(jsonb_agg(ev ORDER BY (ev->>'amount')::numeric DESC), '[]') FROM (
          (SELECT jsonb_build_object('type', 'Cash short', 'ref', 'Shift ' || sh.number, 'when', sh.closed_at, 'amount', -sh.over_short) ev
           FROM commerce.shifts sh WHERE 'cash_short' = ANY (f.flags) AND sh.tenant_id = p_tenant AND sh.closed_at >= v_from
             AND coalesce(sh.closed_by, sh.opened_by) = f.uid AND sh.over_short < 0 ORDER BY sh.over_short LIMIT 3)
          UNION ALL
          (SELECT jsonb_build_object('type', 'Refund', 'ref', 'Order ' || o.number || coalesce(' - ' || nullif(rf.reason, ''), ''), 'when', rf.created_at, 'amount', rf.amount)
           FROM commerce.refunds rf LEFT JOIN commerce.orders o ON o.id = rf.order_id
           WHERE 'refunds' = ANY (f.flags) AND rf.tenant_id = p_tenant AND rf.created_at >= v_from AND rf.created_by = f.uid
           ORDER BY rf.amount DESC LIMIT 3)
          UNION ALL
          (SELECT jsonb_build_object('type', 'Discount', 'ref', 'Order ' || o.number || coalesce(' code ' || o.discount_code, ''), 'when', o.created_at, 'amount', o.discount)
           FROM commerce.orders o WHERE 'discounts' = ANY (f.flags) AND o.tenant_id = p_tenant AND o.created_at >= v_from
             AND o.created_by = f.uid AND o.discount > 0 ORDER BY o.discount DESC LIMIT 3)
          UNION ALL
          (SELECT jsonb_build_object('type', 'Cancelled', 'ref', 'Order ' || o.number || coalesce(' - ' || nullif(o.cancel_reason, ''), ''), 'when', o.cancelled_at, 'amount', o.total)
           FROM commerce.orders o WHERE 'cancellations' = ANY (f.flags) AND o.tenant_id = p_tenant AND o.created_at >= v_from
             AND o.created_by = f.uid AND o.status = 'cancelled' ORDER BY o.total DESC LIMIT 3)
        ) q) END
    ) ORDER BY cardinality(f.flags) DESC, f.short_amt DESC, f.refund_amt DESC), '[]')
  INTO v_people
  FROM flagged f
  LEFT JOIN hr.employees e ON e.tenant_id = p_tenant AND e.user_id = f.uid
  LEFT JOIN auth.users au ON au.id = f.uid;

  -- Stock lost in applied counts, valued at average cost
  SELECT coalesce(jsonb_agg(jsonb_build_object('item', i.name, 'sku', i.sku, 'missing', -cl.difference,
            'value', round(-cl.difference * coalesce(i.avg_cost, 0), 2), 'count', c.number, 'on', c.applied_at)
            ORDER BY -cl.difference * coalesce(i.avg_cost, 0) DESC), '[]'),
         coalesce(sum(-cl.difference * coalesce(i.avg_cost, 0)), 0)
    INTO v_shrink, v_shrink_total
  FROM inventory.count_lines cl
  JOIN inventory.counts c ON c.id = cl.count_id AND c.tenant_id = p_tenant
  JOIN inventory.items i ON i.id = cl.item_id
  WHERE cl.tenant_id = p_tenant AND cl.difference < 0 AND c.applied_at >= v_from::timestamp;

  RETURN jsonb_build_object(
    'days', v_days,
    'people', jsonb_array_length(v_people),
    'flagged', (SELECT count(*) FROM jsonb_array_elements(v_people) p WHERE jsonb_array_length(p->'flags') > 0),
    'cash_short', (SELECT coalesce(sum((p->>'cash_short')::numeric), 0) FROM jsonb_array_elements(v_people) p),
    'stock_lost_value', round(v_shrink_total, 2),
    'staff', v_people,
    'stock_lost', (SELECT coalesce(jsonb_agg(x), '[]') FROM (SELECT x FROM jsonb_array_elements(v_shrink) x LIMIT 20) y));
END $$;

REVOKE ALL ON FUNCTION commerce.leak_report(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.leak_report(uuid, int) TO authenticated;
