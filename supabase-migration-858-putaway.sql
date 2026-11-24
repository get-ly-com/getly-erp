-- 858: Warehouse put-away suggestions. After goods in, every received stock line becomes a put-away task with a
-- suggested bin and the reason for it. Staff confirm the bin or choose another one, and the stock is placed.
--
-- What already existed and is reused, not replaced:
-- * procure.bins (code, zone, sort order) and procure.item_bins (one home bin per item per warehouse). Pick lists
--   and wave sheets walk bins by the home bin, and goods in (procure.receive) defaults each line to the home bin
--   and sets it the first time an item is received into a bin. That is the only location logic goods in has.
-- * Stock is kept per warehouse (inventory.stock_levels), not per bin. So this adds procure.bin_stock, a light
--   ledger of what put-away placed in each bin. Bin contents are read through procure.putaway_occupancy, which
--   scales the ledger down when stock has since been picked and puts any untracked stock in the home bin.
-- * procure.receiving_overview (replaced in 848) is not touched. Tasks are made from procure.receipt_lines by
--   procure.putaway_sync, which procure.putaway_board runs on every load.
-- * Confirming uses the existing RPCs: procure.set_item_bin for the bin (when the item has no home bin there yet,
--   or the user asks to make it the new home bin), and inventory.transfer_stock when the chosen bin is in another
--   warehouse than the one the goods arrived at.
--
-- New tables: procure.putaway_settings, putaway_bin_specs, putaway_item_specs, putaway_rules, bin_stock,
-- putaway_tasks. Side tables keep procure.bins and inventory.items as they are.

-- Tables ------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS procure.putaway_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS procure.putaway_bin_specs (
  bin_id UUID PRIMARY KEY REFERENCES procure.bins(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  capacity_qty NUMERIC CHECK (capacity_qty > 0 AND capacity_qty < 1e9),
  length_cm NUMERIC CHECK (length_cm > 0 AND length_cm < 100000),
  width_cm NUMERIC CHECK (width_cm > 0 AND width_cm < 100000),
  height_cm NUMERIC CHECK (height_cm > 0 AND height_cm < 100000),
  level INT NOT NULL DEFAULT 0 CHECK (level BETWEEN 0 AND 20),
  dispatch_rank INT CHECK (dispatch_rank BETWEEN 0 AND 9999),
  hazard_ok BOOLEAN NOT NULL DEFAULT false,
  temp_class TEXT NOT NULL DEFAULT 'ambient' CHECK (temp_class IN ('ambient', 'chilled', 'frozen')),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS putaway_bin_specs_tenant_idx ON procure.putaway_bin_specs (tenant_id);

CREATE TABLE IF NOT EXISTS procure.putaway_item_specs (
  item_id UUID PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  length_cm NUMERIC CHECK (length_cm > 0 AND length_cm < 100000),
  width_cm NUMERIC CHECK (width_cm > 0 AND width_cm < 100000),
  height_cm NUMERIC CHECK (height_cm > 0 AND height_cm < 100000),
  hazardous BOOLEAN NOT NULL DEFAULT false,
  temp_class TEXT NOT NULL DEFAULT 'ambient' CHECK (temp_class IN ('ambient', 'chilled', 'frozen')),
  fixed_bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS putaway_item_specs_tenant_idx ON procure.putaway_item_specs (tenant_id);

CREATE TABLE IF NOT EXISTS procure.putaway_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  priority INT NOT NULL CHECK (priority BETWEEN 1 AND 999),
  kind TEXT NOT NULL CHECK (kind IN ('consolidate', 'fixed_bin', 'category_zone', 'velocity', 'any_bin', 'capacity', 'segregation')),
  category_id UUID REFERENCES inventory.categories(id) ON DELETE CASCADE,
  zone TEXT CHECK (length(zone) <= 40),
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (kind <> 'category_zone' OR (category_id IS NOT NULL AND zone IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS putaway_rules_tenant_idx ON procure.putaway_rules (tenant_id, priority);

CREATE TABLE IF NOT EXISTS procure.bin_stock (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bin_id UUID NOT NULL REFERENCES procure.bins(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  quantity NUMERIC NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (bin_id, item_id)
);
CREATE INDEX IF NOT EXISTS bin_stock_tenant_idx ON procure.bin_stock (tenant_id, item_id);

CREATE TABLE IF NOT EXISTS procure.putaway_tasks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  receipt_id UUID NOT NULL REFERENCES procure.receipts(id) ON DELETE CASCADE,
  receipt_line_id UUID NOT NULL REFERENCES procure.receipt_lines(id) ON DELETE CASCADE,
  split_from UUID REFERENCES procure.putaway_tasks(id) ON DELETE SET NULL,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  location_id UUID NOT NULL REFERENCES inventory.locations(id) ON DELETE CASCADE,
  from_bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  quantity INT NOT NULL CHECK (quantity > 0),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  suggested_bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  suggested_rule TEXT,
  reason TEXT,
  fits BOOLEAN,
  chosen_bin_id UUID REFERENCES procure.bins(id) ON DELETE SET NULL,
  overridden BOOLEAN,
  note TEXT CHECK (length(note) <= 300),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'done', 'skipped')),
  transfer_id UUID REFERENCES inventory.transfers(id) ON DELETE SET NULL,
  done_by UUID,
  done_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS putaway_tasks_line_uq ON procure.putaway_tasks (receipt_line_id) WHERE split_from IS NULL;
CREATE INDEX IF NOT EXISTS putaway_tasks_tenant_idx ON procure.putaway_tasks (tenant_id, status, location_id);
CREATE INDEX IF NOT EXISTS putaway_tasks_item_idx ON procure.putaway_tasks (item_id);

ALTER TABLE procure.putaway_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.putaway_bin_specs ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.putaway_item_specs ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.putaway_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.bin_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.putaway_tasks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON procure.putaway_settings, procure.putaway_bin_specs, procure.putaway_item_specs, procure.putaway_rules,
  procure.bin_stock, procure.putaway_tasks FROM anon, authenticated;
GRANT SELECT ON procure.putaway_bin_specs, procure.putaway_item_specs, procure.putaway_rules, procure.bin_stock,
  procure.putaway_tasks TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['putaway_bin_specs', 'putaway_item_specs', 'putaway_rules', 'bin_stock', 'putaway_tasks'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON procure.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON procure.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;

-- Helpers ----------------------------------------------------------------------------------------------

-- The tenant's rules in priority order, or the defaults when it has not set any
CREATE OR REPLACE FUNCTION procure.putaway_effective_rules(p_tenant UUID)
RETURNS TABLE (id UUID, priority INT, kind TEXT, category_id UUID, zone TEXT, active BOOLEAN, is_default BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT r.id, r.priority, r.kind, r.category_id, r.zone, r.active, false FROM procure.putaway_rules r WHERE r.tenant_id = p_tenant
  UNION ALL
  SELECT NULL::uuid, d.p, d.k, NULL::uuid, NULL::text, true, true
  FROM (VALUES (1, 'consolidate'), (2, 'fixed_bin'), (3, 'velocity'), (4, 'any_bin'), (5, 'capacity'), (6, 'segregation')) d(p, k)
  WHERE NOT EXISTS (SELECT 1 FROM procure.putaway_rules r WHERE r.tenant_id = p_tenant)
  ORDER BY 2;
$$;

-- Units out over the last 90 days per item (sales, issues and picks; not transfers or count corrections).
-- The top 20% of movers are fast, the next 30% medium, the rest and anything that did not move slow.
CREATE OR REPLACE FUNCTION procure.putaway_velocity(p_tenant UUID)
RETURNS TABLE (item_id UUID, units_out NUMERIC, speed TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT i.id, coalesce(o.u, 0),
    CASE WHEN coalesce(o.u, 0) = 0 THEN 'slow' WHEN o.pr < 0.2 THEN 'fast' WHEN o.pr < 0.5 THEN 'medium' ELSE 'slow' END
  FROM inventory.items i
  LEFT JOIN (
    SELECT m.item_id, sum(-m.change)::numeric AS u, percent_rank() OVER (ORDER BY sum(-m.change) DESC) AS pr
    FROM inventory.movements m
    WHERE m.tenant_id = p_tenant AND m.change < 0 AND m.transfer_id IS NULL AND m.count_id IS NULL
      AND m.created_at >= localtimestamp - interval '90 days'
    GROUP BY m.item_id
  ) o ON o.item_id = i.id
  WHERE i.tenant_id = p_tenant;
$$;

-- What sits in each bin at a warehouse. Put-away placements (bin_stock) are scaled down when stock has since left;
-- stock the ledger does not cover sits in the item's home bin. Goods waiting to be put away are on the dock, in no bin.
CREATE OR REPLACE FUNCTION procure.putaway_occupancy(p_tenant UUID, p_location UUID)
RETURNS TABLE (bin_id UUID, item_id UUID, quantity NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH pend AS (
    SELECT t.item_id, sum(t.quantity)::numeric AS q FROM procure.putaway_tasks t
    WHERE t.tenant_id = p_tenant AND t.location_id = p_location AND t.status = 'pending' GROUP BY t.item_id
  ), shelf AS (
    SELECT s.item_id, greatest(s.quantity - coalesce(p.q, 0), 0)::numeric AS q
    FROM inventory.stock_levels s LEFT JOIN pend p ON p.item_id = s.item_id
    WHERE s.tenant_id = p_tenant AND s.location_id = p_location
  ), bs AS (
    SELECT s.bin_id, s.item_id, s.quantity AS q FROM procure.bin_stock s JOIN procure.bins b ON b.id = s.bin_id
    WHERE s.tenant_id = p_tenant AND b.location_id = p_location AND s.quantity > 0
  ), tot AS (
    SELECT bs.item_id, sum(bs.q) AS q FROM bs GROUP BY bs.item_id
  )
  SELECT bs.bin_id, bs.item_id, round(bs.q * least(1, coalesce(sh.q, 0) / t.q), 2)
  FROM bs JOIN tot t ON t.item_id = bs.item_id LEFT JOIN shelf sh ON sh.item_id = bs.item_id
  UNION ALL
  SELECT ib.bin_id, sh.item_id, sh.q - coalesce(t.q, 0)
  FROM shelf sh JOIN procure.item_bins ib ON ib.item_id = sh.item_id AND ib.location_id = p_location
  LEFT JOIN tot t ON t.item_id = sh.item_id
  WHERE sh.q - coalesce(t.q, 0) > 0;
$$;

-- Every active bin at a warehouse, judged for one item and quantity: whether it may take the item (hazard and
-- temperature), how many more units fit (by quantity or by volume when both have dimensions) and what is there.
CREATE OR REPLACE FUNCTION procure.putaway_bins(p_tenant UUID, p_location UUID, p_item UUID, p_qty NUMERIC,
  p_capacity BOOLEAN, p_segregation BOOLEAN)
RETURNS TABLE (bin_id UUID, code TEXT, zone TEXT, sort_order INT, level INT, dispatch_rank INT, temp_class TEXT,
  hazard_ok BOOLEAN, allowed BOOLEAN, why_not TEXT, room NUMERIC, fits BOOLEAN, item_here NUMERIC, used NUMERIC,
  is_home BOOLEAN, is_fixed BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH it AS (
    SELECT coalesce(s.hazardous, false) AS haz, coalesce(s.temp_class, 'ambient') AS temp, s.fixed_bin_id,
      s.length_cm * s.width_cm * s.height_cm AS vol
    FROM (SELECT 1) one LEFT JOIN procure.putaway_item_specs s ON s.item_id = p_item AND s.tenant_id = p_tenant
  ), occ AS (
    SELECT o.bin_id, sum(o.quantity) AS q, sum(o.quantity * coalesce(s.length_cm * s.width_cm * s.height_cm, 0)) AS v,
      coalesce(sum(o.quantity) FILTER (WHERE o.item_id = p_item), 0) AS mine
    FROM procure.putaway_occupancy(p_tenant, p_location) o LEFT JOIN procure.putaway_item_specs s ON s.item_id = o.item_id
    GROUP BY o.bin_id
  ), judged AS (
    SELECT b.id, b.code, b.zone, b.sort_order, coalesce(bs.level, 0) AS level,
      coalesce(bs.dispatch_rank, b.sort_order, 0) AS dispatch_rank, coalesce(bs.temp_class, 'ambient') AS temp_class,
      coalesce(bs.hazard_ok, false) AS hazard_ok,
      CASE WHEN NOT p_segregation THEN NULL
        WHEN it.haz AND NOT coalesce(bs.hazard_ok, false) THEN 'not a hazardous goods bin'
        WHEN NOT it.haz AND coalesce(bs.hazard_ok, false) THEN 'kept for hazardous goods'
        WHEN it.temp <> coalesce(bs.temp_class, 'ambient') THEN coalesce(bs.temp_class, 'ambient') || ' bin, item is ' || it.temp
      END AS why_not,
      -- No capacity and no sizes on the bin: room is unknown (NULL), so any quantity fits
      CASE WHEN p_capacity THEN (SELECT CASE WHEN x.r IS NOT NULL THEN greatest(x.r, 0) END FROM (SELECT least(
        bs.capacity_qty - coalesce(o.q, 0),
        CASE WHEN it.vol > 0 AND bs.length_cm * bs.width_cm * bs.height_cm > 0
          THEN floor((bs.length_cm * bs.width_cm * bs.height_cm - coalesce(o.v, 0)) / it.vol) END
      ) AS r) x) END AS room,
      coalesce(o.mine, 0) AS item_here, coalesce(o.q, 0) AS used,
      EXISTS (SELECT 1 FROM procure.item_bins ib WHERE ib.item_id = p_item AND ib.location_id = p_location AND ib.bin_id = b.id) AS is_home,
      it.fixed_bin_id IS NOT DISTINCT FROM b.id AS is_fixed
    FROM procure.bins b CROSS JOIN it
    LEFT JOIN procure.putaway_bin_specs bs ON bs.bin_id = b.id
    LEFT JOIN occ o ON o.bin_id = b.id
    WHERE b.tenant_id = p_tenant AND b.location_id = p_location AND b.active
  )
  SELECT j.id, j.code, j.zone, j.sort_order, j.level, j.dispatch_rank, j.temp_class, j.hazard_ok, j.why_not IS NULL, j.why_not,
    j.room, j.room IS NULL OR j.room >= p_qty, j.item_here, j.used, j.is_home, j.is_fixed
  FROM judged j;
$$;

-- The suggested bin for one item and quantity at a warehouse, with the rule and reason that picked it
CREATE OR REPLACE FUNCTION procure.putaway_suggest(p_tenant UUID, p_location UUID, p_item UUID, p_qty NUMERIC)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_cap BOOLEAN; v_seg BOOLEAN; r RECORD; c RECORD; v_cat UUID; v_speed TEXT; v_units NUMERIC; v_any BOOLEAN;
BEGIN
  SELECT coalesce(bool_or(e.kind = 'capacity' AND e.active), false), coalesce(bool_or(e.kind = 'segregation' AND e.active), false)
    INTO v_cap, v_seg FROM procure.putaway_effective_rules(p_tenant) e;
  SELECT i.category_id INTO v_cat FROM inventory.items i WHERE i.id = p_item AND i.tenant_id = p_tenant;
  SELECT v.speed, v.units_out INTO v_speed, v_units FROM procure.putaway_velocity(p_tenant) v WHERE v.item_id = p_item;

  FOR r IN SELECT e.* FROM procure.putaway_effective_rules(p_tenant) e
    WHERE e.active AND e.kind IN ('consolidate', 'fixed_bin', 'category_zone', 'velocity', 'any_bin') ORDER BY e.priority LOOP
    c := NULL;
    IF r.kind = 'consolidate' THEN
      SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
        WHERE b.allowed AND b.fits AND b.item_here > 0 ORDER BY b.item_here DESC, b.dispatch_rank, b.code LIMIT 1;
      IF c.bin_id IS NOT NULL THEN
        RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
          'reason', format('Same item already in %s', c.code));
      END IF;
    ELSIF r.kind = 'fixed_bin' THEN
      SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
        WHERE b.allowed AND b.fits AND (b.is_fixed OR b.is_home) ORDER BY b.is_fixed DESC LIMIT 1;
      IF c.bin_id IS NOT NULL THEN
        RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
          'reason', CASE WHEN c.is_fixed THEN format('Fixed bin for this item (%s)', c.code) ELSE format('Home bin for this item (%s)', c.code) END);
      END IF;
    ELSIF r.kind = 'category_zone' THEN
      IF v_cat IS NOT DISTINCT FROM r.category_id THEN
        SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
          WHERE b.allowed AND b.fits AND lower(coalesce(b.zone, '')) = lower(r.zone) ORDER BY b.item_here DESC, b.used, b.sort_order, b.code LIMIT 1;
        IF c.bin_id IS NOT NULL THEN
          RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
            'reason', format('%s goes in zone %s', (SELECT name FROM inventory.categories WHERE id = r.category_id), r.zone));
        END IF;
      END IF;
    ELSIF r.kind = 'velocity' THEN
      IF v_speed = 'fast' THEN
        SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
          WHERE b.allowed AND b.fits ORDER BY b.dispatch_rank, b.level, b.code LIMIT 1;
        IF c.bin_id IS NOT NULL THEN
          RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
            'reason', format('Fast mover (%s out in 90 days), so near dispatch', procure.num(v_units)));
        END IF;
      ELSIF v_speed = 'slow' THEN
        SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
          WHERE b.allowed AND b.fits ORDER BY b.level DESC, b.dispatch_rank DESC, b.code LIMIT 1;
        IF c.bin_id IS NOT NULL THEN
          RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
            'reason', CASE WHEN coalesce(v_units, 0) = 0 THEN 'No sales in 90 days, so high up or far from dispatch'
              ELSE format('Slow mover (%s out in 90 days), so high up or far from dispatch', procure.num(v_units)) END);
        END IF;
      END IF;
    ELSIF r.kind = 'any_bin' THEN
      SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
        WHERE b.allowed AND b.fits ORDER BY b.used, b.sort_order, b.code LIMIT 1;
      IF c.bin_id IS NOT NULL THEN
        RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', r.kind, 'fits', true, 'room', c.room,
          'reason', CASE WHEN c.used = 0 THEN format('%s is empty', c.code) ELSE format('%s has room', c.code) END);
      END IF;
    END IF;
  END LOOP;

  -- Nothing takes the whole quantity: offer the suitable bin with the most room, so the rest can be split
  SELECT b.* INTO c FROM procure.putaway_bins(p_tenant, p_location, p_item, p_qty, v_cap, v_seg) b
    WHERE b.allowed AND (b.room IS NULL OR b.room > 0) ORDER BY b.room DESC NULLS FIRST, b.code LIMIT 1;
  IF c.bin_id IS NOT NULL THEN
    RETURN jsonb_build_object('bin_id', c.bin_id, 'code', c.code, 'rule', 'split', 'fits', false, 'room', c.room,
      'reason', format('No bin has room for all %s. %s has room for %s, put the rest somewhere else', procure.num(p_qty), c.code, procure.num(c.room)));
  END IF;
  SELECT EXISTS (SELECT 1 FROM procure.bins b WHERE b.tenant_id = p_tenant AND b.location_id = p_location AND b.active) INTO v_any;
  RETURN jsonb_build_object('bin_id', NULL, 'code', NULL, 'rule', 'none', 'fits', false, 'room', 0,
    'reason', CASE WHEN v_any THEN 'No bin here suits this item or has room. Check hazard, temperature and capacity'
      ELSE 'No bins set up at this warehouse yet' END);
END;
$$;

-- Turns received stock lines into put-away tasks (from the day the tenant first opened put-away) and refreshes
-- the suggestion on every task still waiting
CREATE OR REPLACE FUNCTION procure.putaway_sync(p_tenant UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_start TIMESTAMPTZ; t RECORD; s JSONB; n INT := 0;
BEGIN
  INSERT INTO procure.putaway_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  SELECT started_at INTO v_start FROM procure.putaway_settings WHERE tenant_id = p_tenant;
  INSERT INTO procure.putaway_tasks (tenant_id, receipt_id, receipt_line_id, item_id, location_id, from_bin_id, quantity, received_at)
    SELECT p_tenant, rc.id, rl.id, rl.item_id, rc.location_id, rl.bin_id, (rl.quantity - rl.rejected)::int, rc.created_at
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id
    WHERE rc.tenant_id = p_tenant AND rl.item_id IS NOT NULL AND rl.quantity - rl.rejected >= 1
      AND rc.created_at >= v_start - interval '1 day'
      AND NOT EXISTS (SELECT 1 FROM procure.putaway_tasks x WHERE x.receipt_line_id = rl.id)
    ON CONFLICT (receipt_line_id) WHERE split_from IS NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  FOR t IN SELECT id, location_id, item_id, quantity FROM procure.putaway_tasks
    WHERE tenant_id = p_tenant AND status = 'pending' ORDER BY received_at LIMIT 300 LOOP
    s := procure.putaway_suggest(p_tenant, t.location_id, t.item_id, t.quantity);
    UPDATE procure.putaway_tasks SET suggested_bin_id = (s->>'bin_id')::uuid, suggested_rule = s->>'rule', reason = s->>'reason',
      fits = (s->>'fits')::boolean WHERE id = t.id;
  END LOOP;
  RETURN n;
END;
$$;

REVOKE ALL ON FUNCTION procure.putaway_effective_rules(UUID), procure.putaway_velocity(UUID), procure.putaway_occupancy(UUID, UUID),
  procure.putaway_bins(UUID, UUID, UUID, NUMERIC, BOOLEAN, BOOLEAN), procure.putaway_suggest(UUID, UUID, UUID, NUMERIC),
  procure.putaway_sync(UUID) FROM PUBLIC, anon, authenticated;

-- Screen RPCs ------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION procure.putaway_board(p_tenant UUID, p_location UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE my TEXT := procure.require_read(p_tenant); v_loc UUID; result JSON;
BEGIN
  PERFORM procure.putaway_sync(p_tenant);
  SELECT l.id INTO v_loc FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active
    ORDER BY (l.id = p_location) DESC, (SELECT count(*) FROM procure.putaway_tasks t WHERE t.location_id = l.id AND t.status = 'pending') DESC,
      l.is_main DESC, l.name LIMIT 1;

  SELECT json_build_object(
    'role', my,
    'can_manage', my IN ('owner', 'admin'),
    'location', v_loc,
    'locations', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main,
        'pending', (SELECT count(*) FROM procure.putaway_tasks t WHERE t.location_id = l.id AND t.status = 'pending'),
        'bins', (SELECT count(*) FROM procure.bins b WHERE b.location_id = l.id AND b.active)) ORDER BY l.is_main DESC, l.name)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active), '[]'::json),
    'stats', (SELECT json_build_object(
        'pending', count(*) FILTER (WHERE t.status = 'pending'),
        'pending_units', coalesce(sum(t.quantity) FILTER (WHERE t.status = 'pending'), 0),
        'oldest_hours', round(extract(epoch FROM now() - min(t.received_at) FILTER (WHERE t.status = 'pending')) / 3600, 1),
        'done_30', count(*) FILTER (WHERE t.status = 'done' AND t.done_at >= now() - interval '30 days'),
        'avg_minutes', round(avg(extract(epoch FROM t.done_at - t.received_at) / 60) FILTER (WHERE t.status = 'done' AND t.done_at >= now() - interval '30 days')),
        'override_pct', round(100.0 * count(*) FILTER (WHERE t.status = 'done' AND t.overridden AND t.done_at >= now() - interval '30 days')
          / nullif(count(*) FILTER (WHERE t.status = 'done' AND t.done_at >= now() - interval '30 days'), 0), 1),
        'skipped_30', count(*) FILTER (WHERE t.status = 'skipped' AND t.done_at >= now() - interval '30 days'))
      FROM procure.putaway_tasks t WHERE t.tenant_id = p_tenant),
    'tasks', coalesce((SELECT json_agg(x ORDER BY x.received_at, x.name) FROM (
      SELECT t.id, t.receipt_id, procure.ref('GR', rc.number) AS receipt, po.po_number, t.item_id, i.name, i.sku, i.unit, t.quantity,
        t.location_id, l.name AS location, fb.code AS from_bin, t.suggested_bin_id, sb.code AS suggested_bin, sb.zone AS suggested_zone,
        t.suggested_rule AS rule, t.reason, t.fits, t.received_at, t.split_from IS NOT NULL AS split, v.speed, v.units_out
      FROM procure.putaway_tasks t
      JOIN inventory.items i ON i.id = t.item_id JOIN inventory.locations l ON l.id = t.location_id
      JOIN procure.receipts rc ON rc.id = t.receipt_id LEFT JOIN accounting.purchase_orders po ON po.id = rc.po_id
      LEFT JOIN procure.bins fb ON fb.id = t.from_bin_id LEFT JOIN procure.bins sb ON sb.id = t.suggested_bin_id
      LEFT JOIN procure.putaway_velocity(p_tenant) v ON v.item_id = t.item_id
      WHERE t.tenant_id = p_tenant AND t.status = 'pending' LIMIT 300) x), '[]'::json),
    'done', coalesce((SELECT json_agg(x ORDER BY x.done_at DESC) FROM (
      SELECT t.id, i.name, i.sku, t.quantity, t.status, procure.ref('GR', rc.number) AS receipt, sb.code AS suggested_bin, cb.code AS chosen_bin,
        cl.name AS chosen_location, t.overridden, t.note, t.done_at, t.received_at,
        round(extract(epoch FROM t.done_at - t.received_at) / 60) AS minutes, t.done_by,
        (SELECT tr.number FROM inventory.transfers tr WHERE tr.id = t.transfer_id) AS transfer_number
      FROM procure.putaway_tasks t JOIN inventory.items i ON i.id = t.item_id JOIN procure.receipts rc ON rc.id = t.receipt_id
      LEFT JOIN procure.bins sb ON sb.id = t.suggested_bin_id LEFT JOIN procure.bins cb ON cb.id = t.chosen_bin_id
      LEFT JOIN inventory.locations cl ON cl.id = cb.location_id
      WHERE t.tenant_id = p_tenant AND t.status <> 'pending' ORDER BY t.done_at DESC LIMIT 40) x), '[]'::json),
    'rules', coalesce((SELECT json_agg(json_build_object('id', e.id, 'priority', e.priority, 'kind', e.kind, 'category_id', e.category_id,
        'category', c.name, 'zone', e.zone, 'active', e.active, 'is_default', e.is_default) ORDER BY e.priority)
      FROM procure.putaway_effective_rules(p_tenant) e LEFT JOIN inventory.categories c ON c.id = e.category_id), '[]'::json),
    'bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code, 'zone', b.zone, 'capacity_qty', s.capacity_qty,
        'length_cm', s.length_cm, 'width_cm', s.width_cm, 'height_cm', s.height_cm, 'level', coalesce(s.level, 0),
        'dispatch_rank', s.dispatch_rank, 'hazard_ok', coalesce(s.hazard_ok, false), 'temp_class', coalesce(s.temp_class, 'ambient'),
        'used', coalesce(o.q, 0), 'items', o.items) ORDER BY b.sort_order, b.code)
      FROM procure.bins b LEFT JOIN procure.putaway_bin_specs s ON s.bin_id = b.id
      LEFT JOIN (SELECT oc.bin_id, sum(oc.quantity) AS q, string_agg(i.name || ' ' || procure.num(oc.quantity), ', ' ORDER BY i.name) AS items
        FROM procure.putaway_occupancy(p_tenant, v_loc) oc JOIN inventory.items i ON i.id = oc.item_id GROUP BY oc.bin_id) o ON o.bin_id = b.id
      WHERE b.tenant_id = p_tenant AND b.location_id = v_loc AND b.active), '[]'::json),
    'all_bins', coalesce((SELECT json_agg(json_build_object('id', b.id, 'code', b.code, 'zone', b.zone, 'location_id', b.location_id) ORDER BY b.sort_order, b.code)
      FROM procure.bins b JOIN inventory.locations l ON l.id = b.location_id WHERE b.tenant_id = p_tenant AND b.active AND l.active), '[]'::json),
    'items', coalesce((SELECT json_agg(json_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'category_id', i.category_id,
        'category', c.name, 'speed', v.speed, 'units_out', v.units_out, 'length_cm', s.length_cm, 'width_cm', s.width_cm, 'height_cm', s.height_cm,
        'hazardous', coalesce(s.hazardous, false), 'temp_class', coalesce(s.temp_class, 'ambient'), 'fixed_bin_id', s.fixed_bin_id,
        'home_bin', (SELECT b.code FROM procure.item_bins ib JOIN procure.bins b ON b.id = ib.bin_id WHERE ib.item_id = i.id AND ib.location_id = v_loc))
        ORDER BY i.name)
      FROM inventory.items i LEFT JOIN inventory.categories c ON c.id = i.category_id
      LEFT JOIN procure.putaway_item_specs s ON s.item_id = i.id LEFT JOIN procure.putaway_velocity(p_tenant) v ON v.item_id = i.id
      WHERE i.tenant_id = p_tenant), '[]'::json),
    'categories', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name) ORDER BY c.name) FROM inventory.categories c WHERE c.tenant_id = p_tenant), '[]'::json),
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

-- The bins at a warehouse judged for one task, so staff can pick another bin with the room and fit in view
CREATE OR REPLACE FUNCTION procure.putaway_options(p_tenant UUID, p_task UUID, p_location UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t procure.putaway_tasks; v_cap BOOLEAN; v_seg BOOLEAN; result JSON;
BEGIN
  PERFORM procure.require_read(p_tenant);
  SELECT * INTO t FROM procure.putaway_tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_location IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = p_location AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;
  SELECT coalesce(bool_or(e.kind = 'capacity' AND e.active), false), coalesce(bool_or(e.kind = 'segregation' AND e.active), false)
    INTO v_cap, v_seg FROM procure.putaway_effective_rules(p_tenant) e;
  SELECT coalesce(json_agg(row_to_json(b) ORDER BY b.allowed DESC, b.fits DESC, b.sort_order, b.code), '[]'::json) INTO result
    FROM procure.putaway_bins(p_tenant, coalesce(p_location, t.location_id), t.item_id, t.quantity, v_cap, v_seg) b;
  RETURN result;
END;
$$;

-- Confirm a put-away into the suggested bin or another one. p_data: bin_id, quantity (less than the task splits it),
-- note, make_home (make this the item's home bin), force (put it in even though the bin looks full)
CREATE OR REPLACE FUNCTION procure.putaway_confirm(p_tenant UUID, p_task UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t procure.putaway_tasks; b procure.bins; c RECORD; rc procure.receipts;
  v_qty INT; v_cap BOOLEAN; v_seg BOOLEAN; v_home UUID; v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_transfer JSON; v_rest UUID; v_home_set BOOLEAN := false;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM procure.putaway_tasks WHERE id = p_task AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF t.status <> 'pending' THEN RAISE EXCEPTION 'This put-away is already done'; END IF;
  IF NOT procure.is_uuid(p_data->>'bin_id') THEN RAISE EXCEPTION 'Choose a bin'; END IF;
  SELECT * INTO b FROM procure.bins WHERE id = (p_data->>'bin_id')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose an active bin'; END IF;
  IF NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = b.location_id AND active) THEN RAISE EXCEPTION 'That warehouse is archived'; END IF;
  IF coalesce(nullif(p_data->>'quantity', ''), t.quantity::text) !~ '^\d{1,9}$' THEN RAISE EXCEPTION 'Enter a whole quantity'; END IF;
  v_qty := coalesce(nullif(p_data->>'quantity', ''), t.quantity::text)::int;
  IF v_qty < 1 OR v_qty > t.quantity THEN RAISE EXCEPTION 'Put away between 1 and %', t.quantity; END IF;
  IF length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the note under 300 characters'; END IF;
  SELECT * INTO rc FROM procure.receipts WHERE id = t.receipt_id;

  SELECT coalesce(bool_or(e.kind = 'capacity' AND e.active), false), coalesce(bool_or(e.kind = 'segregation' AND e.active), false)
    INTO v_cap, v_seg FROM procure.putaway_effective_rules(p_tenant) e;
  SELECT * INTO c FROM procure.putaway_bins(p_tenant, b.location_id, t.item_id, v_qty, v_cap, v_seg) x WHERE x.bin_id = b.id;
  IF NOT c.allowed THEN RAISE EXCEPTION '% can''t take this item: %', b.code, c.why_not; END IF;
  IF NOT c.fits AND NOT coalesce((p_data->>'force')::boolean, false) THEN
    RAISE EXCEPTION 'Bin is full: % has room for % more, not %', b.code, procure.num(c.room), v_qty;
  END IF;

  -- Part of the line: the rest stays waiting as its own task
  IF v_qty < t.quantity THEN
    INSERT INTO procure.putaway_tasks (tenant_id, receipt_id, receipt_line_id, split_from, item_id, location_id, from_bin_id, quantity, received_at)
      VALUES (p_tenant, t.receipt_id, t.receipt_line_id, t.id, t.item_id, t.location_id, t.from_bin_id, t.quantity - v_qty, t.received_at)
      RETURNING id INTO v_rest;
  END IF;

  -- A bin in another warehouse: move the stock there with the existing stock transfer
  IF b.location_id <> t.location_id THEN
    v_transfer := inventory.transfer_stock(p_tenant, t.location_id, b.location_id,
      jsonb_build_array(jsonb_build_object('item_id', t.item_id, 'quantity', v_qty)), 'Put-away of ' || procure.ref('GR', rc.number));
  END IF;

  INSERT INTO procure.bin_stock AS s (tenant_id, bin_id, item_id, quantity) VALUES (p_tenant, b.id, t.item_id, v_qty)
    ON CONFLICT (bin_id, item_id) DO UPDATE SET quantity = s.quantity + EXCLUDED.quantity, updated_at = now();

  -- The bin becomes the home bin (pick lists walk it) when the item has none there yet, or when asked
  SELECT bin_id INTO v_home FROM procure.item_bins WHERE item_id = t.item_id AND location_id = b.location_id;
  IF v_home IS NULL OR (coalesce((p_data->>'make_home')::boolean, false) AND v_home <> b.id) THEN
    PERFORM procure.set_item_bin(p_tenant, t.item_id, b.location_id, b.id);
    v_home_set := true;
  END IF;

  UPDATE procure.putaway_tasks SET quantity = v_qty, status = 'done', chosen_bin_id = b.id,
    overridden = t.suggested_bin_id IS DISTINCT FROM b.id, note = v_note,
    transfer_id = CASE WHEN v_transfer IS NOT NULL THEN (v_transfer->>'id')::uuid END,
    done_by = auth.uid(), done_at = now()
  WHERE id = t.id;

  IF v_rest IS NOT NULL THEN
    UPDATE procure.putaway_tasks x SET suggested_bin_id = (s.j->>'bin_id')::uuid, suggested_rule = s.j->>'rule', reason = s.j->>'reason',
      fits = (s.j->>'fits')::boolean
    FROM (SELECT procure.putaway_suggest(p_tenant, t.location_id, t.item_id, t.quantity - v_qty) AS j) s WHERE x.id = v_rest;
  END IF;

  RETURN json_build_object('id', t.id, 'bin', b.code, 'quantity', v_qty, 'overridden', t.suggested_bin_id IS DISTINCT FROM b.id,
    'home_set', v_home_set, 'transfer_number', v_transfer->>'number', 'rest_task', v_rest);
END;
$$;

-- Nothing to put away (already shelved, sent back): close the task without moving anything
CREATE OR REPLACE FUNCTION procure.putaway_skip(p_tenant UUID, p_task UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF nullif(btrim(coalesce(p_note, '')), '') IS NULL THEN RAISE EXCEPTION 'Say why it is not being put away'; END IF;
  IF length(p_note) > 300 THEN RAISE EXCEPTION 'Keep the note under 300 characters'; END IF;
  UPDATE procure.putaway_tasks SET status = 'skipped', note = btrim(p_note), done_by = auth.uid(), done_at = now()
    WHERE id = p_task AND tenant_id = p_tenant AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a waiting put-away can be skipped'; END IF;
END;
$$;

-- Rules (managers). The first change copies the defaults in, so the order is the tenant's own from then on.
CREATE OR REPLACE FUNCTION procure.putaway_own_rules(p_tenant UUID)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO procure.putaway_rules (tenant_id, priority, kind, active)
    SELECT p_tenant, e.priority, e.kind, e.active FROM procure.putaway_effective_rules(p_tenant) e WHERE e.is_default;
$$;
REVOKE ALL ON FUNCTION procure.putaway_own_rules(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION procure.putaway_save_rule(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_kind TEXT := p_data->>'kind'; v_cat UUID; v_zone TEXT := nullif(btrim(coalesce(p_data->>'zone', '')), ''); v_id UUID;
  v_active BOOLEAN := coalesce((p_data->>'active')::boolean, true);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8580));
  PERFORM procure.putaway_own_rules(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT kind INTO v_kind FROM procure.putaway_rules WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF v_kind IS NULL OR v_kind NOT IN ('consolidate', 'fixed_bin', 'category_zone', 'velocity', 'any_bin', 'capacity', 'segregation') THEN
    RAISE EXCEPTION 'Choose a kind of rule';
  END IF;
  IF v_kind = 'category_zone' THEN
    IF NOT procure.is_uuid(p_data->>'category_id') THEN RAISE EXCEPTION 'Choose a category'; END IF;
    SELECT id INTO v_cat FROM inventory.categories WHERE id = (p_data->>'category_id')::uuid AND tenant_id = p_tenant;
    IF v_cat IS NULL THEN RAISE EXCEPTION 'Choose a category'; END IF;
    IF v_zone IS NULL THEN RAISE EXCEPTION 'Enter the zone, as it is written on the bins'; END IF;
    IF length(v_zone) > 40 THEN RAISE EXCEPTION 'Keep the zone under 40 characters'; END IF;
  ELSIF p_id IS NULL AND EXISTS (SELECT 1 FROM procure.putaway_rules WHERE tenant_id = p_tenant AND kind = v_kind) THEN
    RAISE EXCEPTION 'That rule is already in the list';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO procure.putaway_rules (tenant_id, priority, kind, category_id, zone, active)
      VALUES (p_tenant, coalesce((SELECT max(priority) FROM procure.putaway_rules WHERE tenant_id = p_tenant), 0) + 1, v_kind,
        v_cat, CASE WHEN v_kind = 'category_zone' THEN v_zone END, v_active)
      RETURNING id INTO v_id;
  ELSE
    UPDATE procure.putaway_rules SET active = v_active,
      category_id = CASE WHEN v_kind = 'category_zone' THEN v_cat ELSE NULL END,
      zone = CASE WHEN v_kind = 'category_zone' THEN v_zone ELSE NULL END
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- Turn a default rule on or off by kind (before the tenant has its own list)
CREATE OR REPLACE FUNCTION procure.putaway_toggle_rule(p_tenant UUID, p_id UUID, p_kind TEXT, p_active BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8580));
  PERFORM procure.putaway_own_rules(p_tenant);
  UPDATE procure.putaway_rules SET active = coalesce(p_active, true)
    WHERE tenant_id = p_tenant AND (id = p_id OR (p_id IS NULL AND kind = p_kind AND kind <> 'category_zone'));
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION procure.putaway_move_rule(p_tenant UUID, p_id UUID, p_kind TEXT, p_up BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me procure.putaway_rules; other procure.putaway_rules;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8580));
  PERFORM procure.putaway_own_rules(p_tenant);
  SELECT * INTO me FROM procure.putaway_rules WHERE tenant_id = p_tenant
    AND (id = p_id OR (p_id IS NULL AND kind = p_kind AND kind <> 'category_zone')) LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO other FROM procure.putaway_rules WHERE tenant_id = p_tenant AND id <> me.id
    AND CASE WHEN p_up THEN priority <= me.priority ELSE priority >= me.priority END
    ORDER BY CASE WHEN p_up THEN -priority ELSE priority END LIMIT 1;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE procure.putaway_rules SET priority = CASE WHEN id = me.id THEN other.priority ELSE me.priority END WHERE id IN (me.id, other.id);
  IF me.priority = other.priority THEN
    UPDATE procure.putaway_rules SET priority = priority + CASE WHEN p_up THEN 1 ELSE -1 END WHERE id = other.id;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION procure.putaway_delete_rule(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM procure.putaway_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- Back to the defaults: deletes the tenant's own list
CREATE OR REPLACE FUNCTION procure.putaway_reset_rules(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM procure.putaway_rules WHERE tenant_id = p_tenant;
END;
$$;

-- Bin size, capacity, height, distance to dispatch, hazard and temperature (managers)
CREATE OR REPLACE FUNCTION procure.putaway_save_bin(p_tenant UUID, p_bin UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM procure.bins WHERE id = p_bin AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  FOREACH k IN ARRAY ARRAY['capacity_qty', 'length_cm', 'width_cm', 'height_cm'] LOOP
    IF coalesce(p_data->>k, '') <> '' AND (p_data->>k !~ '^\d{1,6}(\.\d{1,2})?$' OR (p_data->>k)::numeric <= 0) THEN
      RAISE EXCEPTION 'Sizes and capacity are numbers above zero';
    END IF;
  END LOOP;
  IF coalesce(p_data->>'level', '') <> '' AND (p_data->>'level' !~ '^\d{1,2}$' OR (p_data->>'level')::int > 20) THEN
    RAISE EXCEPTION 'Shelf level is 0 (floor) to 20';
  END IF;
  IF coalesce(p_data->>'dispatch_rank', '') <> '' AND p_data->>'dispatch_rank' !~ '^\d{1,4}$' THEN
    RAISE EXCEPTION 'Distance to dispatch is a whole number from 0 to 9999';
  END IF;
  IF coalesce(p_data->>'temp_class', 'ambient') NOT IN ('ambient', 'chilled', 'frozen') THEN RAISE EXCEPTION 'Choose ambient, chilled or frozen'; END IF;
  INSERT INTO procure.putaway_bin_specs AS s (bin_id, tenant_id, capacity_qty, length_cm, width_cm, height_cm, level, dispatch_rank, hazard_ok, temp_class)
    VALUES (p_bin, p_tenant, nullif(p_data->>'capacity_qty', '')::numeric, nullif(p_data->>'length_cm', '')::numeric,
      nullif(p_data->>'width_cm', '')::numeric, nullif(p_data->>'height_cm', '')::numeric, coalesce(nullif(p_data->>'level', '')::int, 0),
      nullif(p_data->>'dispatch_rank', '')::int, coalesce((p_data->>'hazard_ok')::boolean, false), coalesce(nullif(p_data->>'temp_class', ''), 'ambient'))
    ON CONFLICT (bin_id) DO UPDATE SET capacity_qty = EXCLUDED.capacity_qty, length_cm = EXCLUDED.length_cm, width_cm = EXCLUDED.width_cm,
      height_cm = EXCLUDED.height_cm, level = EXCLUDED.level, dispatch_rank = EXCLUDED.dispatch_rank, hazard_ok = EXCLUDED.hazard_ok,
      temp_class = EXCLUDED.temp_class, updated_at = now();
END;
$$;

-- Item size, hazard, temperature and fixed bin (managers)
CREATE OR REPLACE FUNCTION procure.putaway_save_item(p_tenant UUID, p_item UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT; v_fixed UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  FOREACH k IN ARRAY ARRAY['length_cm', 'width_cm', 'height_cm'] LOOP
    IF coalesce(p_data->>k, '') <> '' AND (p_data->>k !~ '^\d{1,6}(\.\d{1,2})?$' OR (p_data->>k)::numeric <= 0) THEN
      RAISE EXCEPTION 'Sizes are numbers above zero';
    END IF;
  END LOOP;
  IF coalesce(p_data->>'temp_class', 'ambient') NOT IN ('ambient', 'chilled', 'frozen') THEN RAISE EXCEPTION 'Choose ambient, chilled or frozen'; END IF;
  IF coalesce(p_data->>'fixed_bin_id', '') <> '' THEN
    IF NOT procure.is_uuid(p_data->>'fixed_bin_id') THEN RAISE EXCEPTION 'Choose a bin'; END IF;
    SELECT id INTO v_fixed FROM procure.bins WHERE id = (p_data->>'fixed_bin_id')::uuid AND tenant_id = p_tenant AND active;
    IF v_fixed IS NULL THEN RAISE EXCEPTION 'Choose an active bin'; END IF;
  END IF;
  INSERT INTO procure.putaway_item_specs AS s (item_id, tenant_id, length_cm, width_cm, height_cm, hazardous, temp_class, fixed_bin_id)
    VALUES (p_item, p_tenant, nullif(p_data->>'length_cm', '')::numeric, nullif(p_data->>'width_cm', '')::numeric,
      nullif(p_data->>'height_cm', '')::numeric, coalesce((p_data->>'hazardous')::boolean, false),
      coalesce(nullif(p_data->>'temp_class', ''), 'ambient'), v_fixed)
    ON CONFLICT (item_id) DO UPDATE SET length_cm = EXCLUDED.length_cm, width_cm = EXCLUDED.width_cm, height_cm = EXCLUDED.height_cm,
      hazardous = EXCLUDED.hazardous, temp_class = EXCLUDED.temp_class, fixed_bin_id = EXCLUDED.fixed_bin_id, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION procure.putaway_board(UUID, UUID), procure.putaway_options(UUID, UUID, UUID), procure.putaway_confirm(UUID, UUID, JSONB),
  procure.putaway_skip(UUID, UUID, TEXT), procure.putaway_save_rule(UUID, UUID, JSONB), procure.putaway_toggle_rule(UUID, UUID, TEXT, BOOLEAN),
  procure.putaway_move_rule(UUID, UUID, TEXT, BOOLEAN), procure.putaway_delete_rule(UUID, UUID), procure.putaway_reset_rules(UUID),
  procure.putaway_save_bin(UUID, UUID, JSONB), procure.putaway_save_item(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.putaway_board(UUID, UUID), procure.putaway_options(UUID, UUID, UUID), procure.putaway_confirm(UUID, UUID, JSONB),
  procure.putaway_skip(UUID, UUID, TEXT), procure.putaway_save_rule(UUID, UUID, JSONB), procure.putaway_toggle_rule(UUID, UUID, TEXT, BOOLEAN),
  procure.putaway_move_rule(UUID, UUID, TEXT, BOOLEAN), procure.putaway_delete_rule(UUID, UUID), procure.putaway_reset_rules(UUID),
  procure.putaway_save_bin(UUID, UUID, JSONB), procure.putaway_save_item(UUID, UUID, JSONB) TO authenticated;
