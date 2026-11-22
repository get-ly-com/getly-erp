-- 859: ABC stock classification. Page /saas/inventory/abc.
--
-- Classes items by annual consumption value: cost x quantity out over the last 12 full months, Pareto cut-offs
-- per company (default A 80%, B 15%, C the rest). XYZ (optional) by the coefficient of variation of monthly
-- quantity out (default X < 0.5, Y < 1.0, Z otherwise), giving a matrix such as AX or CZ.
--
-- What already existed: procure.cycle_plan (Bins and cycle counts) worked out its own hard-coded ABC each time
-- (invoice quantity x average cost, A 30 days, B 90, C 180) and procure.start_cycle_count used it. Nothing was saved,
-- nothing could be changed and reorder planning did not use it. This migration keeps that screen and extends it:
--
-- * inventory.abc_settings: thresholds, XYZ cut-offs, count frequency per class, service level per class, and two
--   switches: feed_cycle_counts (default on) and feed_service_levels (default off).
-- * inventory.abc_runs + abc_run_items: one saved snapshot per run (monthly cron and on demand), with the class the
--   item had in the run before, so the page shows what changed.
-- * inventory.abc_overrides: a manual class with a reason. Wins over the calculated class everywhere.
-- * procure.cycle_plan now reads the saved class and the per-class count days once the company has a snapshot and
--   feed_cycle_counts is on. Same columns, so the Bins page and start_cycle_count are unchanged. Without a snapshot it
--   behaves exactly as before.
-- * procure.item_plan (Replenishment plan and Demand forecast) uses the class service level for items that have no
--   service level of their own, only when feed_service_levels is on. An item's own level still wins. It also returns
--   abc_class and service_source ('item', 'abc' or 'company').
--
-- Quantity out: stock leaving that is not a transfer, a count correction or a supplier bill correction, less stock
-- coming back on an invoice (credit notes). Value uses the movement's own cost, or quantity x average cost when the
-- movement has no cost.

-- Tables ------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS inventory.abc_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  a_pct NUMERIC(5, 2) NOT NULL DEFAULT 80 CHECK (a_pct > 0 AND a_pct < 100),
  b_pct NUMERIC(5, 2) NOT NULL DEFAULT 15 CHECK (b_pct > 0 AND b_pct < 100),
  use_xyz BOOLEAN NOT NULL DEFAULT true,
  x_cv NUMERIC(6, 3) NOT NULL DEFAULT 0.5 CHECK (x_cv > 0),
  y_cv NUMERIC(6, 3) NOT NULL DEFAULT 1.0 CHECK (y_cv > 0),
  count_days_a INT NOT NULL DEFAULT 30 CHECK (count_days_a BETWEEN 1 AND 730),
  count_days_b INT NOT NULL DEFAULT 90 CHECK (count_days_b BETWEEN 1 AND 730),
  count_days_c INT NOT NULL DEFAULT 365 CHECK (count_days_c BETWEEN 1 AND 730),
  service_a NUMERIC(4, 1) NOT NULL DEFAULT 98 CHECK (service_a IN (80, 85, 90, 95, 97.5, 98, 99, 99.5)),
  service_b NUMERIC(4, 1) NOT NULL DEFAULT 95 CHECK (service_b IN (80, 85, 90, 95, 97.5, 98, 99, 99.5)),
  service_c NUMERIC(4, 1) NOT NULL DEFAULT 90 CHECK (service_c IN (80, 85, 90, 95, 97.5, 98, 99, 99.5)),
  feed_cycle_counts BOOLEAN NOT NULL DEFAULT true,
  feed_service_levels BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (a_pct + b_pct < 100),
  CHECK (x_cv < y_cv)
);
CREATE INDEX IF NOT EXISTS abc_settings_updated_by_idx ON inventory.abc_settings (updated_by);

CREATE TABLE IF NOT EXISTS inventory.abc_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL CHECK (source IN ('monthly', 'manual')),
  period_from DATE NOT NULL,
  period_to DATE NOT NULL,
  a_pct NUMERIC(5, 2) NOT NULL,
  b_pct NUMERIC(5, 2) NOT NULL,
  use_xyz BOOLEAN NOT NULL,
  x_cv NUMERIC(6, 3) NOT NULL,
  y_cv NUMERIC(6, 3) NOT NULL,
  items INT NOT NULL DEFAULT 0,
  total_value NUMERIC(18, 2) NOT NULL DEFAULT 0,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS abc_runs_tenant_idx ON inventory.abc_runs (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS abc_runs_created_by_idx ON inventory.abc_runs (created_by);

CREATE TABLE IF NOT EXISTS inventory.abc_run_items (
  run_id UUID NOT NULL REFERENCES inventory.abc_runs(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  rank INT NOT NULL,
  qty_out NUMERIC(18, 2) NOT NULL DEFAULT 0,
  value NUMERIC(18, 2) NOT NULL DEFAULT 0,
  share NUMERIC(9, 6) NOT NULL DEFAULT 0,
  cum_share NUMERIC(9, 6) NOT NULL DEFAULT 0,
  abc_class TEXT NOT NULL CHECK (abc_class IN ('A', 'B', 'C')),
  avg_month NUMERIC(18, 4) NOT NULL DEFAULT 0,
  cv NUMERIC(12, 4),
  xyz_class TEXT CHECK (xyz_class IN ('X', 'Y', 'Z')),
  months_moved INT NOT NULL DEFAULT 0,
  prev_class TEXT CHECK (prev_class IN ('A', 'B', 'C')),
  prev_xyz TEXT CHECK (prev_xyz IN ('X', 'Y', 'Z')),
  last_movement_at TIMESTAMPTZ,
  PRIMARY KEY (run_id, item_id)
);
CREATE INDEX IF NOT EXISTS abc_run_items_item_idx ON inventory.abc_run_items (item_id);
CREATE INDEX IF NOT EXISTS abc_run_items_tenant_idx ON inventory.abc_run_items (tenant_id);

CREATE TABLE IF NOT EXISTS inventory.abc_overrides (
  item_id UUID PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  abc_class TEXT NOT NULL CHECK (abc_class IN ('A', 'B', 'C')),
  xyz_class TEXT CHECK (xyz_class IN ('X', 'Y', 'Z')),
  reason TEXT NOT NULL CHECK (char_length(btrim(reason)) BETWEEN 3 AND 500),
  set_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  set_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS abc_overrides_tenant_idx ON inventory.abc_overrides (tenant_id);
CREATE INDEX IF NOT EXISTS abc_overrides_set_by_idx ON inventory.abc_overrides (set_by);

ALTER TABLE inventory.abc_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.abc_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.abc_run_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.abc_overrides ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON inventory.abc_settings, inventory.abc_runs, inventory.abc_run_items, inventory.abc_overrides FROM anon, authenticated;

-- Helpers ----------------------------------------------------------------------------------------------

-- The company's settings, or the defaults when it has not saved any
CREATE OR REPLACE FUNCTION inventory.abc_cfg(p_tenant UUID)
RETURNS inventory.abc_settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT s FROM inventory.abc_settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, 80, 15, true, 0.5, 1.0, 30, 90, 365, 98, 95, 90, true, false, NULL, now())::inventory.abc_settings)
$$;

CREATE OR REPLACE FUNCTION inventory.abc_latest_run(p_tenant UUID)
RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT id FROM inventory.abc_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC, id LIMIT 1 $$;

-- The class in force for an item: a manual override, else the latest snapshot. NULL when never classed.
CREATE OR REPLACE FUNCTION inventory.abc_effective(p_tenant UUID, p_item UUID)
RETURNS TABLE (abc_class TEXT, xyz_class TEXT, overridden BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(o.abc_class, ri.abc_class), coalesce(o.xyz_class, ri.xyz_class), o.item_id IS NOT NULL
  FROM (SELECT 1) one
  LEFT JOIN inventory.abc_overrides o ON o.item_id = p_item AND o.tenant_id = p_tenant
  LEFT JOIN inventory.abc_run_items ri ON ri.run_id = inventory.abc_latest_run(p_tenant) AND ri.item_id = p_item
  WHERE coalesce(o.abc_class, ri.abc_class) IS NOT NULL
$$;

-- The service level the replenishment plan should use for an item, or NULL to fall back to the company default
CREATE OR REPLACE FUNCTION inventory.abc_service_level(p_tenant UUID, p_item UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE e.abc_class WHEN 'A' THEN c.service_a WHEN 'B' THEN c.service_b WHEN 'C' THEN c.service_c END
  FROM inventory.abc_cfg(p_tenant) c
  JOIN inventory.abc_effective(p_tenant, p_item) e ON true
  WHERE c.feed_service_levels
$$;

-- Works out and saves one snapshot. Called by abc_run (on demand) and abc_monthly (cron).
CREATE OR REPLACE FUNCTION inventory.abc_run_internal(p_tenant UUID, p_source TEXT, p_user UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c inventory.abc_settings := inventory.abc_cfg(p_tenant);
  v_to DATE := date_trunc('month', current_date)::date;
  v_from DATE := (date_trunc('month', current_date) - interval '12 months')::date;
  v_prev UUID := inventory.abc_latest_run(p_tenant);
  v_run UUID;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8590));
  -- One on-demand snapshot a day: a second run the same day replaces the first
  IF p_source = 'manual' THEN
    DELETE FROM inventory.abc_runs WHERE tenant_id = p_tenant AND source = 'manual' AND created_at::date = current_date;
    v_prev := inventory.abc_latest_run(p_tenant);
  END IF;

  INSERT INTO inventory.abc_runs (tenant_id, source, period_from, period_to, a_pct, b_pct, use_xyz, x_cv, y_cv, created_by)
    VALUES (p_tenant, p_source, v_from, (v_to - 1), c.a_pct, c.b_pct, c.use_xyz, c.x_cv, c.y_cv, p_user)
    RETURNING id INTO v_run;

  WITH mv AS (
    SELECT m.item_id, date_trunc('month', m.created_at)::date AS mon, -m.change::numeric AS q,
      CASE WHEN coalesce(m.cost, 0) = 0 THEN -m.change * coalesce(i.avg_cost, 0) ELSE -m.cost END AS v
    FROM inventory.movements m JOIN inventory.items i ON i.id = m.item_id
    WHERE m.tenant_id = p_tenant AND m.created_at >= v_from AND m.created_at < v_to
      AND ((m.change < 0 AND m.transfer_id IS NULL AND m.count_id IS NULL AND m.bill_id IS NULL)
        OR (m.change > 0 AND m.invoice_id IS NOT NULL))
  ), monthly AS (
    SELECT item_id, mon, greatest(sum(q), 0) AS q, sum(v) AS v FROM mv GROUP BY 1, 2
  ), per AS (
    SELECT i.id, i.sku,
      coalesce(sum(mo.q), 0) AS qty_out,
      greatest(coalesce(sum(mo.v), 0), 0) AS value,
      count(mo.mon) FILTER (WHERE mo.q > 0) AS months_moved,
      coalesce(sum(mo.q), 0) / 12.0 AS mean,
      coalesce(sum(mo.q * mo.q), 0) / 12.0 AS mean_sq,
      (SELECT max(x.created_at) FROM inventory.movements x WHERE x.item_id = i.id) AS last_at
    FROM inventory.items i LEFT JOIN monthly mo ON mo.item_id = i.id
    WHERE i.tenant_id = p_tenant
    GROUP BY i.id, i.sku
  ), ranked AS (
    SELECT p.*,
      row_number() OVER (ORDER BY p.value DESC, p.sku, p.id) AS rnk,
      sum(p.value) OVER (ORDER BY p.value DESC, p.sku, p.id ROWS UNBOUNDED PRECEDING) AS cum,
      sum(p.value) OVER () AS total,
      CASE WHEN p.mean > 0 THEN sqrt(greatest(p.mean_sq - p.mean * p.mean, 0)) / p.mean END AS cv
    FROM per p
  )
  INSERT INTO inventory.abc_run_items (run_id, tenant_id, item_id, rank, qty_out, value, share, cum_share, abc_class,
    avg_month, cv, xyz_class, months_moved, prev_class, prev_xyz, last_movement_at)
  SELECT v_run, p_tenant, r.id, r.rnk, round(r.qty_out, 2), round(r.value, 2),
    CASE WHEN r.total > 0 THEN round(r.value / r.total, 6) ELSE 0 END,
    CASE WHEN r.total > 0 THEN round(r.cum / r.total, 6) ELSE 0 END,
    CASE WHEN r.value <= 0 OR r.total <= 0 THEN 'C'
      WHEN (r.cum - r.value) / r.total < c.a_pct / 100 THEN 'A'
      WHEN (r.cum - r.value) / r.total < (c.a_pct + c.b_pct) / 100 THEN 'B'
      ELSE 'C' END,
    round(r.mean, 4), round(r.cv, 4),
    CASE WHEN NOT c.use_xyz THEN NULL WHEN r.cv IS NULL THEN 'Z' WHEN r.cv < c.x_cv THEN 'X' WHEN r.cv < c.y_cv THEN 'Y' ELSE 'Z' END,
    r.months_moved, pr.abc_class, pr.xyz_class, r.last_at
  FROM ranked r
  LEFT JOIN inventory.abc_run_items pr ON pr.run_id = v_prev AND pr.item_id = r.id;

  UPDATE inventory.abc_runs SET
    items = (SELECT count(*) FROM inventory.abc_run_items WHERE run_id = v_run),
    total_value = (SELECT coalesce(sum(value), 0) FROM inventory.abc_run_items WHERE run_id = v_run)
  WHERE id = v_run;
  RETURN v_run;
END;
$$;

-- Monthly cron: a fresh snapshot for every company that moved stock out in the last 12 full months
CREATE OR REPLACE FUNCTION inventory.abc_monthly()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t UUID;
  done INT := 0;
BEGIN
  FOR t IN
    SELECT DISTINCT m.tenant_id FROM inventory.movements m
    WHERE m.change < 0 AND m.created_at >= date_trunc('month', current_date) - interval '12 months'
      AND NOT EXISTS (SELECT 1 FROM inventory.abc_runs r WHERE r.tenant_id = m.tenant_id AND r.source = 'monthly'
        AND r.created_at >= date_trunc('month', current_date))
  LOOP
    BEGIN
      PERFORM inventory.abc_run_internal(t, 'monthly', NULL);
      done := done + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'ABC classification failed for %: %', t, SQLERRM;
    END;
  END LOOP;
  RETURN done;
END;
$$;

-- API ---------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION inventory.abc_overview(p_tenant UUID, p_run UUID DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  my TEXT := procure.require_read(p_tenant);
  c inventory.abc_settings := inventory.abc_cfg(p_tenant);
  v_latest UUID := inventory.abc_latest_run(p_tenant);
  v_run UUID := coalesce(p_run, v_latest);
  run inventory.abc_runs;
  result JSON;
BEGIN
  IF p_run IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.abc_runs WHERE id = p_run AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Snapshot not found';
  END IF;
  SELECT * INTO run FROM inventory.abc_runs WHERE id = v_run;

  WITH counted AS (
    SELECT cl.item_id, max(ct.applied_at) AS at FROM inventory.counts ct JOIN inventory.count_lines cl ON cl.count_id = ct.id
    WHERE ct.tenant_id = p_tenant AND ct.status = 'applied' AND cl.counted IS NOT NULL GROUP BY 1
  ), rows AS (
    SELECT i.id, i.sku, i.name, i.unit, i.quantity AS on_hand, round(i.quantity * coalesce(i.avg_cost, 0), 2) AS stock_value,
      cat.name AS category, ri.rank, ri.qty_out, ri.value, ri.share, ri.cum_share, ri.abc_class AS calc_class, ri.xyz_class AS calc_xyz,
      ri.cv, ri.avg_month, ri.months_moved, ri.prev_class, ri.prev_xyz, ri.last_movement_at,
      CASE WHEN v_run = v_latest THEN o.abc_class END AS override_class,
      CASE WHEN v_run = v_latest THEN o.xyz_class END AS override_xyz,
      CASE WHEN v_run = v_latest THEN o.reason END AS override_reason,
      CASE WHEN v_run = v_latest THEN o.set_by END AS override_by,
      CASE WHEN v_run = v_latest THEN o.set_at END AS override_at,
      cn.at AS last_counted
    FROM inventory.items i
    LEFT JOIN inventory.categories cat ON cat.id = i.category_id
    LEFT JOIN inventory.abc_run_items ri ON ri.run_id = v_run AND ri.item_id = i.id
    LEFT JOIN inventory.abc_overrides o ON o.item_id = i.id
    LEFT JOIN counted cn ON cn.item_id = i.id
    WHERE i.tenant_id = p_tenant AND (ri.item_id IS NOT NULL OR v_run = v_latest OR v_run IS NULL)
  ), eff AS (
    SELECT r.*, coalesce(r.override_class, r.calc_class) AS abc_class, coalesce(r.override_xyz, r.calc_xyz) AS xyz_class
    FROM rows r
  ), policy AS (
    SELECT e.*,
      CASE e.abc_class WHEN 'A' THEN c.count_days_a WHEN 'B' THEN c.count_days_b WHEN 'C' THEN c.count_days_c END AS count_days,
      CASE e.abc_class WHEN 'A' THEN c.service_a WHEN 'B' THEN c.service_b WHEN 'C' THEN c.service_c END AS service_level
    FROM eff e
  )
  SELECT json_build_object(
    'role', my,
    'settings', (SELECT row_to_json(x) FROM (SELECT c.a_pct, c.b_pct, round(100 - c.a_pct - c.b_pct, 2) AS c_pct, c.use_xyz, c.x_cv, c.y_cv,
      c.count_days_a, c.count_days_b, c.count_days_c, c.service_a, c.service_b, c.service_c,
      procure.z(c.service_a) AS z_a, procure.z(c.service_b) AS z_b, procure.z(c.service_c) AS z_c,
      c.feed_cycle_counts, c.feed_service_levels, c.updated_at, procure.user_name(c.updated_by) AS updated_by) x),
    'run', CASE WHEN run.id IS NULL THEN NULL ELSE json_build_object('id', run.id, 'source', run.source, 'period_from', run.period_from,
      'period_to', run.period_to, 'a_pct', run.a_pct, 'b_pct', run.b_pct, 'use_xyz', run.use_xyz, 'x_cv', run.x_cv, 'y_cv', run.y_cv,
      'items', run.items, 'total_value', run.total_value, 'created_at', run.created_at, 'created_by', procure.user_name(run.created_by),
      'latest', run.id = v_latest) END,
    'runs', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'source', r.source, 'created_at', r.created_at,
        'period_from', r.period_from, 'period_to', r.period_to, 'items', r.items, 'total_value', r.total_value,
        'created_by', procure.user_name(r.created_by),
        'a', (SELECT count(*) FROM inventory.abc_run_items x WHERE x.run_id = r.id AND x.abc_class = 'A'),
        'b', (SELECT count(*) FROM inventory.abc_run_items x WHERE x.run_id = r.id AND x.abc_class = 'B'),
        'c', (SELECT count(*) FROM inventory.abc_run_items x WHERE x.run_id = r.id AND x.abc_class = 'C'),
        'changed', (SELECT count(*) FROM inventory.abc_run_items x WHERE x.run_id = r.id AND x.prev_class IS NOT NULL AND x.prev_class <> x.abc_class)
      ) ORDER BY r.created_at DESC), '[]'::json)
      FROM (SELECT * FROM inventory.abc_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 24) r),
    'items', (SELECT coalesce(json_agg(json_build_object(
        'item_id', p.id, 'sku', p.sku, 'name', p.name, 'unit', p.unit, 'category', p.category, 'on_hand', p.on_hand, 'stock_value', p.stock_value,
        'rank', p.rank, 'qty_out', p.qty_out, 'value', p.value, 'share', p.share, 'cum_share', p.cum_share,
        'calc_class', p.calc_class, 'calc_xyz', p.calc_xyz, 'abc_class', p.abc_class, 'xyz_class', p.xyz_class,
        'cv', p.cv, 'avg_month', p.avg_month, 'months_moved', p.months_moved, 'prev_class', p.prev_class, 'prev_xyz', p.prev_xyz,
        'changed', p.prev_class IS NOT NULL AND p.calc_class IS NOT NULL AND p.prev_class <> p.calc_class,
        'last_movement_at', p.last_movement_at,
        'dead', p.calc_class IS NOT NULL AND p.on_hand > 0 AND coalesce(p.qty_out, 0) <= 0,
        'override', CASE WHEN p.override_class IS NULL THEN NULL ELSE json_build_object('abc_class', p.override_class, 'xyz_class', p.override_xyz,
          'reason', p.override_reason, 'by', procure.user_name(p.override_by), 'at', p.override_at) END,
        'count_days', p.count_days, 'last_counted', p.last_counted,
        'next_count', CASE WHEN p.count_days IS NULL THEN NULL ELSE coalesce((p.last_counted + make_interval(days => p.count_days))::date, current_date) END,
        'service_level', p.service_level, 'z', CASE WHEN p.service_level IS NULL THEN NULL ELSE procure.z(p.service_level) END
      ) ORDER BY p.rank NULLS LAST, p.name), '[]'::json) FROM policy p),
    'due', CASE WHEN v_run = v_latest THEN (SELECT coalesce(json_agg(json_build_object('item_id', d.item_id, 'name', d.name, 'sku', d.sku,
        'location_id', d.location_id, 'location', d.location, 'bin', d.bin, 'class', d.class, 'every_days', d.every_days,
        'last_counted', d.last_counted, 'due_on', d.due_on) ORDER BY d.location, d.class, d.due_on, d.name), '[]'::json)
      FROM procure.cycle_plan(p_tenant) d WHERE d.overdue) ELSE '[]'::json END,
    'people', grc.people(p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.abc_run(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_run UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE tenant_id = p_tenant) THEN RAISE EXCEPTION 'Add items before classifying stock'; END IF;
  v_run := inventory.abc_run_internal(p_tenant, 'manual', auth.uid());
  RETURN (SELECT json_build_object('id', r.id, 'items', r.items, 'total_value', r.total_value,
    'changed', (SELECT count(*) FROM inventory.abc_run_items x WHERE x.run_id = r.id AND x.prev_class IS NOT NULL AND x.prev_class <> x.abc_class))
    FROM inventory.abc_runs r WHERE r.id = v_run);
END;
$$;

CREATE OR REPLACE FUNCTION inventory.abc_save_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d inventory.abc_settings := inventory.abc_cfg(p_tenant);
  levels NUMERIC[] := ARRAY[80, 85, 90, 95, 97.5, 98, 99, 99.5];
  v_a NUMERIC; v_b NUMERIC; v_x NUMERIC; v_y NUMERIC;
  v_da INT; v_db INT; v_dc INT; v_sa NUMERIC; v_sb NUMERIC; v_sc NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  BEGIN
    v_a := coalesce(nullif(p_data->>'a_pct', '')::numeric, d.a_pct);
    v_b := coalesce(nullif(p_data->>'b_pct', '')::numeric, d.b_pct);
    v_x := coalesce(nullif(p_data->>'x_cv', '')::numeric, d.x_cv);
    v_y := coalesce(nullif(p_data->>'y_cv', '')::numeric, d.y_cv);
    v_da := coalesce(nullif(p_data->>'count_days_a', '')::int, d.count_days_a);
    v_db := coalesce(nullif(p_data->>'count_days_b', '')::int, d.count_days_b);
    v_dc := coalesce(nullif(p_data->>'count_days_c', '')::int, d.count_days_c);
    v_sa := coalesce(nullif(p_data->>'service_a', '')::numeric, d.service_a);
    v_sb := coalesce(nullif(p_data->>'service_b', '')::numeric, d.service_b);
    v_sc := coalesce(nullif(p_data->>'service_c', '')::numeric, d.service_c);
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
    RAISE EXCEPTION 'Use numbers for the thresholds, days and service levels';
  END;
  IF v_a <= 0 OR v_b <= 0 OR v_a >= 100 OR v_b >= 100 THEN RAISE EXCEPTION 'Class A and B shares are between 1%% and 99%%'; END IF;
  IF v_a + v_b >= 100 THEN RAISE EXCEPTION 'Class A and B together must leave some value for class C'; END IF;
  IF v_x <= 0 OR v_y <= 0 OR v_x >= v_y THEN RAISE EXCEPTION 'The X limit must be above zero and below the Y limit'; END IF;
  IF v_y > 100 THEN RAISE EXCEPTION 'Keep the Y limit at 100 or less'; END IF;
  IF v_da NOT BETWEEN 1 AND 730 OR v_db NOT BETWEEN 1 AND 730 OR v_dc NOT BETWEEN 1 AND 730 THEN
    RAISE EXCEPTION 'Count every 1 to 730 days';
  END IF;
  IF NOT (v_sa = ANY(levels) AND v_sb = ANY(levels) AND v_sc = ANY(levels)) THEN RAISE EXCEPTION 'Choose a service level from the list'; END IF;

  INSERT INTO inventory.abc_settings (tenant_id, a_pct, b_pct, use_xyz, x_cv, y_cv, count_days_a, count_days_b, count_days_c,
    service_a, service_b, service_c, feed_cycle_counts, feed_service_levels, updated_by, updated_at)
  VALUES (p_tenant, v_a, v_b, coalesce((p_data->>'use_xyz')::boolean, d.use_xyz), v_x, v_y, v_da, v_db, v_dc, v_sa, v_sb, v_sc,
    coalesce((p_data->>'feed_cycle_counts')::boolean, d.feed_cycle_counts), coalesce((p_data->>'feed_service_levels')::boolean, d.feed_service_levels),
    auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET a_pct = excluded.a_pct, b_pct = excluded.b_pct, use_xyz = excluded.use_xyz, x_cv = excluded.x_cv,
    y_cv = excluded.y_cv, count_days_a = excluded.count_days_a, count_days_b = excluded.count_days_b, count_days_c = excluded.count_days_c,
    service_a = excluded.service_a, service_b = excluded.service_b, service_c = excluded.service_c,
    feed_cycle_counts = excluded.feed_cycle_counts, feed_service_levels = excluded.feed_service_levels,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.abc_set_override(p_tenant UUID, p_item UUID, p_class TEXT, p_xyz TEXT, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF coalesce(p_class, '') NOT IN ('A', 'B', 'C') THEN RAISE EXCEPTION 'Choose class A, B or C'; END IF;
  IF nullif(p_xyz, '') IS NOT NULL AND p_xyz NOT IN ('X', 'Y', 'Z') THEN RAISE EXCEPTION 'Choose X, Y or Z'; END IF;
  IF char_length(btrim(coalesce(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'Say why you are changing the class'; END IF;
  IF char_length(p_reason) > 500 THEN RAISE EXCEPTION 'Keep the reason under 500 characters'; END IF;
  INSERT INTO inventory.abc_overrides (item_id, tenant_id, abc_class, xyz_class, reason, set_by, set_at)
    VALUES (p_item, p_tenant, p_class, nullif(p_xyz, ''), btrim(p_reason), auth.uid(), now())
  ON CONFLICT (item_id) DO UPDATE SET abc_class = excluded.abc_class, xyz_class = excluded.xyz_class, reason = excluded.reason,
    set_by = excluded.set_by, set_at = excluded.set_at;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.abc_clear_override(p_tenant UUID, p_item UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM inventory.abc_overrides WHERE item_id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That item has no manual class'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION inventory.abc_delete_run(p_tenant UUID, p_run UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM inventory.abc_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Snapshot not found'; END IF;
END;
$$;

-- For reorder rules and other screens: the class, count frequency and suggested service level of one item
CREATE OR REPLACE FUNCTION inventory.abc_item_policy(p_tenant UUID, p_item UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c inventory.abc_settings := inventory.abc_cfg(p_tenant);
  e RECORD;
  lvl NUMERIC;
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  SELECT * INTO e FROM inventory.abc_effective(p_tenant, p_item);
  lvl := CASE e.abc_class WHEN 'A' THEN c.service_a WHEN 'B' THEN c.service_b WHEN 'C' THEN c.service_c END;
  RETURN json_build_object('item_id', p_item, 'abc_class', e.abc_class, 'xyz_class', e.xyz_class, 'overridden', coalesce(e.overridden, false),
    'count_days', CASE e.abc_class WHEN 'A' THEN c.count_days_a WHEN 'B' THEN c.count_days_b WHEN 'C' THEN c.count_days_c END,
    'service_level', lvl, 'z', CASE WHEN lvl IS NULL THEN NULL ELSE procure.z(lvl) END,
    'feeds_replenishment', c.feed_service_levels, 'feeds_cycle_counts', c.feed_cycle_counts);
END;
$$;

-- Connect: cycle counts -------------------------------------------------------------------------------
-- Same columns as before. Uses the saved class and per-class days once a snapshot exists and the switch is on.

CREATE OR REPLACE FUNCTION procure.cycle_plan(p_tenant uuid)
 RETURNS TABLE(item_id uuid, sku text, name text, location_id uuid, location text, bin_id uuid, bin text, quantity integer, class text, every_days integer, last_counted timestamp without time zone, due_on date, overdue boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH usage AS (
    SELECT i.id, i.sku, i.name, coalesce(sum(-m.change) FILTER (WHERE m.invoice_id IS NOT NULL), 0) * i.avg_cost AS value
    FROM inventory.items i
    LEFT JOIN inventory.movements m ON m.item_id = i.id AND m.created_at > now() - interval '365 days'
    WHERE i.tenant_id = p_tenant GROUP BY i.id
  ), ranked AS (
    SELECT u.*, (sum(value) OVER (ORDER BY value DESC, u.name ROWS UNBOUNDED PRECEDING) - value) / nullif(sum(value) OVER (), 0) AS share FROM usage u
  ), abc AS (
    SELECT cf.feed_cycle_counts AND inventory.abc_latest_run(p_tenant) IS NOT NULL AS used, inventory.abc_latest_run(p_tenant) AS run_id,
      cf.count_days_a, cf.count_days_b, cf.count_days_c
    FROM inventory.abc_cfg(p_tenant) cf
  ), classed0 AS (
    SELECT r.id, r.sku, r.name, abc.used, abc.count_days_a, abc.count_days_b, abc.count_days_c,
      CASE WHEN abc.used THEN coalesce(o.abc_class, ri.abc_class, 'C')
        WHEN r.share IS NULL OR r.value = 0 THEN 'C' WHEN r.share < 0.8 THEN 'A' WHEN r.share < 0.95 THEN 'B' ELSE 'C' END AS class
    FROM ranked r CROSS JOIN abc
    LEFT JOIN inventory.abc_overrides o ON abc.used AND o.item_id = r.id
    LEFT JOIN inventory.abc_run_items ri ON abc.used AND ri.run_id = abc.run_id AND ri.item_id = r.id
  ), classed AS (
    SELECT c0.id, c0.sku, c0.name, c0.class,
      CASE WHEN c0.used THEN CASE c0.class WHEN 'A' THEN c0.count_days_a WHEN 'B' THEN c0.count_days_b ELSE c0.count_days_c END
        ELSE CASE c0.class WHEN 'A' THEN 30 WHEN 'B' THEN 90 ELSE 180 END END AS every
    FROM classed0 c0
  ), spots AS (
    SELECT s.item_id, s.location_id, s.quantity FROM inventory.stock_levels s WHERE s.tenant_id = p_tenant AND s.quantity > 0
    UNION
    SELECT ib.item_id, ib.location_id, coalesce((SELECT quantity FROM inventory.stock_levels x WHERE x.item_id = ib.item_id AND x.location_id = ib.location_id), 0)
    FROM procure.item_bins ib WHERE ib.tenant_id = p_tenant
  )
  SELECT c.id, c.sku, c.name, sp.location_id, l.name, ib.bin_id, b.code, sp.quantity, c.class,
    c.every,
    lc.counted_at,
    coalesce((lc.counted_at + make_interval(days => c.every))::date, current_date),
    coalesce((lc.counted_at + make_interval(days => c.every))::date, current_date) <= current_date
  FROM spots sp
  JOIN classed c ON c.id = sp.item_id
  JOIN inventory.locations l ON l.id = sp.location_id AND l.active
  LEFT JOIN procure.item_bins ib ON ib.item_id = sp.item_id AND ib.location_id = sp.location_id
  LEFT JOIN procure.bins b ON b.id = ib.bin_id
  LEFT JOIN LATERAL (
    SELECT max(ct.applied_at) AS counted_at FROM inventory.counts ct JOIN inventory.count_lines cl ON cl.count_id = ct.id
    WHERE ct.location_id = sp.location_id AND cl.item_id = sp.item_id AND ct.status = 'applied' AND cl.counted IS NOT NULL
  ) lc ON true
$function$;

-- Connect: replenishment service level ----------------------------------------------------------------
-- Three exact edits to procure.item_plan, checked so a changed function fails loudly instead of silently.

DO $$
DECLARE
  def TEXT := pg_get_functiondef('procure.item_plan(uuid,uuid)'::regprocedure);
  a1 TEXT := E'  method TEXT;\nBEGIN';
  b1 TEXT := E'  method TEXT;\n  abc_level NUMERIC;\nBEGIN';
  a2 TEXT := '  service := coalesce(plan.service_level, s.service_level);';
  b2 TEXT := E'  abc_level := inventory.abc_service_level(p_tenant, p_item);\n  service := coalesce(plan.service_level, abc_level, s.service_level);';
  a3 TEXT := '  RETURN jsonb_build_object(';
  b3 TEXT := E'  RETURN jsonb_build_object(''abc_class'', (SELECT e.abc_class FROM inventory.abc_effective(p_tenant, p_item) e),\n    ''service_source'', CASE WHEN plan.service_level IS NOT NULL THEN ''item'' WHEN abc_level IS NOT NULL THEN ''abc'' ELSE ''company'' END) || jsonb_build_object(';
BEGIN
  IF position('abc_level' IN def) > 0 THEN RETURN; END IF;
  IF position(a1 IN def) = 0 OR position(a2 IN def) = 0 OR position(a3 IN def) = 0 THEN
    RAISE EXCEPTION 'procure.item_plan has changed; update migration 859 by hand';
  END IF;
  def := replace(replace(replace(def, a1, b1), a2, b2), a3, b3);
  EXECUTE def;
END $$;

-- Grants -------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION inventory.abc_cfg(UUID), inventory.abc_latest_run(UUID), inventory.abc_effective(UUID, UUID),
  inventory.abc_service_level(UUID, UUID), inventory.abc_run_internal(UUID, TEXT, UUID), inventory.abc_monthly(),
  inventory.abc_overview(UUID, UUID), inventory.abc_run(UUID), inventory.abc_save_settings(UUID, JSONB),
  inventory.abc_set_override(UUID, UUID, TEXT, TEXT, TEXT), inventory.abc_clear_override(UUID, UUID),
  inventory.abc_delete_run(UUID, UUID), inventory.abc_item_policy(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION inventory.abc_overview(UUID, UUID), inventory.abc_run(UUID), inventory.abc_save_settings(UUID, JSONB),
  inventory.abc_set_override(UUID, UUID, TEXT, TEXT, TEXT), inventory.abc_clear_override(UUID, UUID),
  inventory.abc_delete_run(UUID, UUID), inventory.abc_item_policy(UUID, UUID)
  TO authenticated;
-- procure.item_plan and procure.cycle_plan keep their grants (CREATE OR REPLACE keeps them)

SELECT cron.schedule('abc-classification-monthly', '20 2 1 * *', 'SELECT inventory.abc_monthly()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
