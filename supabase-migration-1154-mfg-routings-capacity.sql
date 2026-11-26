-- 1154: Manufacturing routings and capacity board
-- Routings define the sequence of work centres (operations) needed to make a product.
-- A routing is a template; a production order creates routing runs from it.
-- Capacity board shows utilization across work centres for the week ahead.

CREATE TABLE IF NOT EXISTS mfg.product_routings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bom_id UUID NOT NULL REFERENCES inventory.bom_lines(bom_id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  is_default BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'obsolete')),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, bom_id, name)
);

CREATE TABLE IF NOT EXISTS mfg.routing_operations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  routing_id UUID NOT NULL REFERENCES mfg.product_routings(id) ON DELETE CASCADE,
  sequence INTEGER NOT NULL CHECK (sequence > 0),
  work_centre_id UUID NOT NULL REFERENCES mfg.work_centres(id),
  setup_hours NUMERIC NOT NULL DEFAULT 0 CHECK (setup_hours >= 0),
  run_hours_per_unit NUMERIC NOT NULL DEFAULT 0 CHECK (run_hours_per_unit >= 0),
  queue_days INTEGER NOT NULL DEFAULT 0 CHECK (queue_days >= 0),
  move_days INTEGER NOT NULL DEFAULT 0 CHECK (move_days >= 0),
  scrap_pct NUMERIC NOT NULL DEFAULT 0 CHECK (scrap_pct BETWEEN 0 AND 100),
  note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, routing_id, sequence)
);

CREATE INDEX IF NOT EXISTS routings_bom ON mfg.product_routings(bom_id) WHERE status = 'active';
CREATE INDEX IF NOT EXISTS routing_ops_centre ON mfg.routing_operations(work_centre_id, tenant_id);

ALTER TABLE mfg.product_routings ENABLE ROW LEVEL SECURITY;
ALTER TABLE mfg.routing_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON mfg.product_routings, mfg.routing_operations FROM PUBLIC, anon, authenticated;

-- Production orders now use routings. The app creates planned operations from routing_operations.
-- For now, an order's status (planned/confirmed/in_progress/complete) drives capacity board.

CREATE OR REPLACE FUNCTION mfg.routings_overview(p_tenant UUID)
 RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  RETURN jsonb_build_object(
    'work_centres', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'capacity_hours', w.capacity_hours,
        'hours_booked', coalesce(h.hours, 0), 'hours_available', (w.capacity_hours - coalesce(h.hours, 0)),
        'orders', coalesce(o.orders, 0)))
      FROM mfg.work_centres w
      LEFT JOIN (SELECT work_centre_id, sum(LEAST((ro.setup_hours + ro.run_hours_per_unit * m.output_qty), 24*7)) as hours
        FROM mfg.routing_operations ro
        JOIN mfg.product_routings pr ON pr.id = ro.routing_id
        LEFT JOIN inventory.mro m ON m.bom_id = pr.bom_id
        WHERE ro.tenant_id = p_tenant AND pr.status = 'active'
        GROUP BY work_centre_id) h ON h.work_centre_id = w.id
      LEFT JOIN (SELECT work_centre_id, count(DISTINCT order_id) as orders
        FROM mfg.routing_operations WHERE tenant_id = p_tenant GROUP BY work_centre_id) o ON o.work_centre_id = w.id
      WHERE w.tenant_id = p_tenant
      ORDER BY w.name), '[]'::JSONB),
    'routings', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', pr.id, 'bom_id', pr.bom_id, 'name', pr.name, 'status', pr.status,
        'operations', (SELECT count(*) FROM mfg.routing_operations WHERE routing_id = pr.id)))
      FROM mfg.product_routings pr
      WHERE pr.tenant_id = p_tenant
      ORDER BY pr.name), '[]'::JSONB));
END;
$function$;

CREATE OR REPLACE FUNCTION mfg.routing_save(p_tenant UUID, p_id UUID, p_bom_id UUID, p_data JSONB)
 RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID; v_op JSONB;
BEGIN
  IF COALESCE(p_data->>'name', '') = '' THEN RAISE EXCEPTION 'Routing needs a name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO mfg.product_routings (tenant_id, bom_id, name, is_default)
    VALUES (p_tenant, p_bom_id, p_data->>'name', COALESCE((p_data->>'is_default')::BOOLEAN, FALSE))
    RETURNING id INTO v_id;
  ELSE
    UPDATE mfg.product_routings SET name = p_data->>'name', is_default = COALESCE((p_data->>'is_default')::BOOLEAN, FALSE),
      updated_at = now() WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Routing not found'; END IF;
    DELETE FROM mfg.routing_operations WHERE routing_id = v_id;
  END IF;
  FOR v_op IN SELECT * FROM JSONB_ARRAY_ELEMENTS(COALESCE(p_data->'operations', '[]')) LOOP
    INSERT INTO mfg.routing_operations (tenant_id, routing_id, sequence, work_centre_id, setup_hours, run_hours_per_unit, queue_days, move_days, scrap_pct, note)
    VALUES (p_tenant, v_id, (v_op->>'sequence')::INT, (v_op->>'work_centre_id')::UUID,
      COALESCE((v_op->>'setup_hours')::NUMERIC, 0), COALESCE((v_op->>'run_hours_per_unit')::NUMERIC, 0),
      COALESCE((v_op->>'queue_days')::INT, 0), COALESCE((v_op->>'move_days')::INT, 0),
      COALESCE((v_op->>'scrap_pct')::NUMERIC, 0), v_op->>'note');
  END LOOP;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION mfg.routing_delete(p_tenant UUID, p_id UUID)
 RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  DELETE FROM mfg.product_routings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Routing not found'; END IF;
END;
$function$;

GRANT SELECT ON mfg.work_centres TO authenticated;
REVOKE ALL ON FUNCTION mfg.routings_overview(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION mfg.routing_save(UUID, UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION mfg.routing_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION mfg.routings_overview(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION mfg.routing_save(UUID, UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION mfg.routing_delete(UUID, UUID) TO authenticated;
