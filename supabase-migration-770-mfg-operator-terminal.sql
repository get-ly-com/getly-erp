-- 770: Shop-floor operator terminal
-- One read RPC feeding the big-button terminal. Start/pause/finish reuse mfg.work_timer,
-- good/scrap reporting reuses mfg.produce (which charges logged minutes x work-centre rate
-- to the order's labour cost).

CREATE OR REPLACE FUNCTION mfg.terminal_queue(p_tenant uuid, p_work_centre uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'work_centres', (
      SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'hourly_cost', hourly_cost) ORDER BY name), '[]'::jsonb)
      FROM mfg.work_centres WHERE tenant_id = p_tenant AND active
    ),
    'orders', (
      SELECT coalesce(jsonb_agg(o ORDER BY o->>'due_date' NULLS LAST, (o->>'number')::int), '[]'::jsonb) FROM (
        SELECT jsonb_build_object(
          'id', mo.id, 'number', mo.number, 'ref', mfg.ref('MO', mo.number), 'status', mo.status,
          'item_name', i.name, 'sku', i.sku, 'unit', i.unit,
          'quantity', mo.quantity, 'produced', mo.produced, 'scrapped', mo.scrapped,
          'left', mo.quantity - mo.produced - mo.scrapped, 'due_date', mo.due_date,
          'labour_cost', mo.labour_cost, 'material_cost', mo.material_cost,
          'steps', (
            SELECT coalesce(jsonb_agg(jsonb_build_object(
              'id', wo.id, 'position', wo.position, 'name', wo.name, 'status', wo.status,
              'work_centre_id', wo.work_centre_id, 'work_centre', wc.name, 'hourly_cost', coalesce(wc.hourly_cost, 0),
              'planned_minutes', wo.planned_minutes, 'charged_minutes', wo.charged_minutes,
              'logged_minutes', round(coalesce((SELECT sum(extract(epoch FROM coalesce(l.ended_at, now()) - l.started_at)) / 60
                 FROM mfg.work_logs l WHERE l.work_order_id = wo.id), 0), 1),
              'running_since', (SELECT max(l.started_at) FROM mfg.work_logs l WHERE l.work_order_id = wo.id AND l.ended_at IS NULL)
            ) ORDER BY wo.position), '[]'::jsonb)
            FROM mfg.work_orders wo LEFT JOIN mfg.work_centres wc ON wc.id = wo.work_centre_id
            WHERE wo.order_id = mo.id
          )
        ) AS o
        FROM mfg.orders mo JOIN inventory.items i ON i.id = mo.item_id
        WHERE mo.tenant_id = p_tenant AND mo.status IN ('confirmed', 'in_progress')
          AND (p_work_centre IS NULL OR EXISTS (SELECT 1 FROM mfg.work_orders w2 WHERE w2.order_id = mo.id AND w2.work_centre_id = p_work_centre))
      ) x
    ),
    'now', now()
  );
END;
$$;

REVOKE ALL ON FUNCTION mfg.terminal_queue(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mfg.terminal_queue(uuid, uuid) TO authenticated;
