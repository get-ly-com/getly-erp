-- 8460 Dashboard filters, drill-down and saved views (Power BI gap #1 and #2)
--
-- 1. Click to filter: a tile can be run with "picks" ([{group, value}]). Every report tile whose
--    data set can be grouped by that field narrows to that value. Expressions come from the
--    trusted report_def; user values only ever travel as bound parameters.
-- 2. Page slicers: run_tile takes a period that overrides each tile's own period.
-- 3. Drill: tile_records lists the records behind a tile (or one bar of it), newest first.
-- 4. Saved views: a named set of slicers and picks on a dashboard, private or shared.

-- run_report: same as before, plus spec.pick and group_key / picked in the answer
CREATE OR REPLACE FUNCTION analytics.report_pick_where(p_def jsonb, p_pick jsonb, OUT clause text, OUT vals text[], OUT applied jsonb)
LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
DECLARE
  item jsonb;
  g jsonb;
  n int := 0;
BEGIN
  clause := '';
  vals := ARRAY[]::text[];
  applied := '[]'::jsonb;
  IF p_pick IS NULL OR jsonb_typeof(p_pick) <> 'array' THEN RETURN; END IF;
  FOR item IN SELECT e FROM jsonb_array_elements(p_pick) e LIMIT 5 LOOP
    CONTINUE WHEN item->>'value' IS NULL OR item->>'value' = 'Everything else' OR length(item->>'value') > 300;
    SELECT e INTO g FROM jsonb_array_elements(p_def->'groups') e WHERE e->>'key' = item->>'group';
    CONTINUE WHEN g IS NULL;
    n := n + 1;
    vals := vals || (item->>'value');
    -- $4 is the values array in run_report / report_records
    clause := clause || format(' AND coalesce(nullif(btrim((%s)::text), ''''), ''(blank)'') = $4[%s]', g->>'expr', n);
    applied := applied || jsonb_build_object('group', g->>'key', 'label', g->>'label', 'value', item->>'value');
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION analytics.run_report(p_tenant uuid, p_spec jsonb)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '8s'
AS $function$
DECLARE
  parts JSONB;
  from_day DATE;
  to_day DATE;
  by_month BOOLEAN := coalesce((p_spec->>'by_month')::boolean, false);
  date_expr TEXT;
  agg TEXT;
  query TEXT;
  result JSON;
  pick RECORD;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  parts := analytics.report_parts(p_spec);
  IF parts->'def'->>'perm' IS NOT NULL AND NOT coalesce((access.decide(p_tenant, auth.uid(), parts->'def'->>'perm')->>'allowed')::boolean, false) THEN
    RAISE EXCEPTION 'You don’t have access to report on %', lower(parts->'def'->>'label') USING ERRCODE = '42501';
  END IF;
  date_expr := parts->'date'->>'expr';

  IF date_expr IS NOT NULL THEN
    BEGIN
      from_day := (p_spec->>'from')::date;
      to_day := (p_spec->>'to')::date;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Choose a start and end date';
    END;
    IF from_day IS NULL OR to_day IS NULL OR from_day > to_day THEN
      RAISE EXCEPTION 'Choose a start date before the end date';
    END IF;
    IF to_day - from_day > 731 THEN
      RAISE EXCEPTION 'Choose up to two years';
    END IF;
  ELSE
    by_month := false;
  END IF;

  pick := analytics.report_pick_where(parts->'def', p_spec->'pick');
  agg := CASE WHEN parts->'measure'->>'agg' = 'avg' THEN 'round(avg(val), 2)' ELSE 'coalesce(sum(val), 0)' END;

  query := format($q$
    WITH base AS (
      SELECT coalesce(nullif(btrim((%1$s)::text), ''), '(blank)') AS grp,
        %2$s AS month,
        (%3$s)::numeric AS val
      FROM %4$s
      WHERE x.tenant_id = $1 %5$s %6$s %8$s
    ), ranked AS (
      SELECT grp, row_number() OVER (ORDER BY %7$s DESC NULLS LAST, grp) AS place FROM base GROUP BY grp
    ), labelled AS (
      SELECT CASE WHEN r.place <= 20 THEN b.grp ELSE 'Everything else' END AS grp,
        least(r.place, 21) AS place, b.month, b.val
      FROM base b JOIN ranked r ON r.grp = b.grp
    )
    SELECT json_build_object(
      'groups', (SELECT coalesce(json_agg(t ORDER BY t.place), '[]'::json) FROM (
        SELECT grp AS label, min(place) AS place, %7$s AS value, count(*) AS records FROM labelled GROUP BY grp) t),
      'cells', (SELECT coalesce(json_agg(t ORDER BY t.month, t.place), '[]'::json) FROM (
        SELECT grp AS label, min(place) AS place, month, %7$s AS value, count(*) AS records
        FROM labelled WHERE month IS NOT NULL GROUP BY grp, month) t),
      'total', (SELECT json_build_object('value', %7$s, 'records', count(*)) FROM base))
    $q$,
    parts->'group'->>'expr',
    CASE WHEN by_month THEN format('date_trunc(''month'', %s)::date', date_expr) ELSE 'NULL::date' END,
    parts->'measure'->>'expr',
    parts->'def'->>'from',
    CASE WHEN date_expr IS NULL THEN '' ELSE format('AND (%1$s) >= $2 AND (%1$s) < $3 + 1', date_expr) END,
    CASE WHEN parts->'filter' IS NULL OR parts->'filter' = 'null'::jsonb THEN '' ELSE format('AND (%s)', parts->'filter'->>'where') END,
    agg,
    pick.clause);

  EXECUTE query INTO result USING p_tenant, from_day, to_day, pick.vals;

  RETURN json_build_object(
    'dataset', parts->'def'->>'label',
    'group', parts->'group'->>'label',
    'group_key', parts->'group'->>'key',
    'groups_available', (SELECT jsonb_agg(e->>'key') FROM jsonb_array_elements(parts->'def'->'groups') e),
    'picked', pick.applied,
    'measure', parts->'measure'->>'label',
    'money', coalesce((parts->'measure'->>'money')::boolean, false),
    'average', parts->'measure'->>'agg' = 'avg',
    'date_field', parts->'date'->>'label',
    'filter', parts->'filter'->>'label',
    'by_month', by_month,
    'from', from_day, 'to', to_day,
    'months', CASE WHEN by_month THEN (
      SELECT json_agg(g::date ORDER BY g) FROM generate_series(date_trunc('month', from_day), date_trunc('month', to_day), interval '1 month') g) END,
    'currency', coalesce((SELECT s.base_currency FROM accounting.settings s WHERE s.tenant_id = p_tenant), 'USD'),
    'result', result);
END;
$function$;

-- The records behind a report, newest first, capped at 200
CREATE OR REPLACE FUNCTION analytics.report_records(p_tenant uuid, p_spec jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '8s'
AS $function$
DECLARE
  parts JSONB;
  date_expr TEXT;
  cols TEXT;
  query TEXT;
  result JSONB;
  pick RECORD;
  from_day DATE := (p_spec->>'from')::date;
  to_day DATE := (p_spec->>'to')::date;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  parts := analytics.report_parts(p_spec);
  IF parts->'def'->>'perm' IS NOT NULL AND NOT coalesce((access.decide(p_tenant, auth.uid(), parts->'def'->>'perm')->>'allowed')::boolean, false) THEN
    RAISE EXCEPTION 'You don’t have access to report on %', lower(parts->'def'->>'label') USING ERRCODE = '42501';
  END IF;
  date_expr := parts->'date'->>'expr';
  pick := analytics.report_pick_where(parts->'def', p_spec->'pick');

  SELECT string_agg(format('%L, (%s)::text', 'g_' || (e->>'key'), e->>'expr'), ', ') INTO cols
    FROM jsonb_array_elements(parts->'def'->'groups') e;

  query := format($q$
    SELECT jsonb_build_object(
      'count', (SELECT count(*) FROM %1$s WHERE x.tenant_id = $1 %3$s %4$s %6$s),
      'rows', coalesce((SELECT jsonb_agg(r) FROM (
        SELECT jsonb_build_object('date', %2$s, 'value', (%5$s)::numeric, %7$s) AS r
        FROM %1$s WHERE x.tenant_id = $1 %3$s %4$s %6$s
        ORDER BY %2$s DESC NULLS LAST LIMIT 200) t), '[]'::jsonb))
    $q$,
    parts->'def'->>'from',
    coalesce(date_expr, 'NULL::date'),
    CASE WHEN date_expr IS NULL OR from_day IS NULL THEN '' ELSE format('AND (%1$s) >= $2 AND (%1$s) < $3 + 1', date_expr) END,
    CASE WHEN parts->'filter' IS NULL OR parts->'filter' = 'null'::jsonb THEN '' ELSE format('AND (%s)', parts->'filter'->>'where') END,
    parts->'measure'->>'expr',
    pick.clause,
    cols);

  EXECUTE query INTO result USING p_tenant, from_day, to_day, pick.vals;

  RETURN result || jsonb_build_object(
    'dataset', parts->'def'->>'label',
    'measure', parts->'measure'->>'label',
    'money', coalesce((parts->'measure'->>'money')::boolean, false),
    'date_field', parts->'date'->>'label',
    'columns', (SELECT jsonb_agg(jsonb_build_object('key', 'g_' || (e->>'key'), 'label', e->>'label')) FROM jsonb_array_elements(parts->'def'->'groups') e),
    'picked', pick.applied,
    'from', from_day, 'to', to_day,
    'currency', coalesce((SELECT s.base_currency FROM accounting.settings s WHERE s.tenant_id = p_tenant), 'USD'));
END;
$function$;

-- run_source gains p_pick (report tiles only; questions ignore it and say so)
DROP FUNCTION IF EXISTS analytics.run_source(uuid, text, uuid, text, jsonb, text);
CREATE FUNCTION analytics.run_source(p_tenant uuid, p_source text, p_report uuid, p_question text, p_params jsonb,
  p_period text DEFAULT NULL, p_pick jsonb DEFAULT NULL, p_records boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_params JSONB := analytics.clean_tile_params(p_params);
  v_period TEXT := coalesce(nullif(p_period, 'saved'), v_params->>'period');
  v_spec JSONB;
  v_dates DATE[];
BEGIN
  IF p_period IS NOT NULL AND p_period NOT IN ('saved', 'month', 'last_month', 'quarter', 'year', '12') THEN
    RAISE EXCEPTION 'Choose a period from the list';
  END IF;
  IF p_source = 'report' THEN
    SELECT r.spec INTO v_spec FROM analytics.reports r WHERE r.id = p_report AND r.tenant_id = p_tenant;
    IF v_spec IS NULL THEN RAISE EXCEPTION 'The saved report for this tile was deleted'; END IF;
    v_period := coalesce(nullif(v_period, 'saved'), v_spec->>'period', 'year');
    IF v_period = 'custom' AND v_spec->>'from' IS NOT NULL THEN
      v_dates := ARRAY[(v_spec->>'from')::date, (v_spec->>'to')::date];
    ELSE
      v_dates := analytics.period_dates(CASE WHEN v_period = 'custom' THEN 'year' ELSE v_period END);
    END IF;
    v_spec := v_spec || jsonb_build_object('from', v_dates[1], 'to', v_dates[2]);
    IF p_pick IS NOT NULL THEN v_spec := v_spec || jsonb_build_object('pick', p_pick); END IF;
    IF p_records THEN
      RETURN jsonb_build_object('type', 'records', 'data', analytics.report_records(p_tenant, v_spec));
    END IF;
    RETURN jsonb_build_object('type', 'report', 'data', analytics.run_report(p_tenant, v_spec)::jsonb);
  ELSIF p_source = 'question' THEN
    IF p_records THEN RAISE EXCEPTION 'This tile answers a question, so it has no records to list'; END IF;
    IF p_question IS NULL OR p_question !~ '^[a-z_]{1,40}$' THEN RAISE EXCEPTION 'Choose a question'; END IF;
    IF v_period IS NOT NULL AND v_period <> 'saved' THEN
      v_dates := analytics.period_dates(v_period);
      v_params := v_params || jsonb_build_object('from', v_dates[1], 'to', v_dates[2]);
    END IF;
    RETURN jsonb_build_object('type', 'question', 'data', planning.ask(p_tenant, p_question, v_params - 'period')::jsonb);
  END IF;
  RAISE EXCEPTION 'Choose what this tile shows';
END;
$function$;
REVOKE ALL ON FUNCTION analytics.run_source(uuid, text, uuid, text, jsonb, text, jsonb, boolean) FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS analytics.run_tile(uuid, uuid);
CREATE FUNCTION analytics.run_tile(p_tenant uuid, p_tile uuid, p_period text DEFAULT NULL, p_pick jsonb DEFAULT NULL, p_records boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE t analytics.dashboard_tiles;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT x.* INTO t FROM analytics.dashboard_tiles x JOIN analytics.dashboards d ON d.id = x.dashboard_id
   WHERE x.id = p_tile AND x.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid());
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN analytics.run_source(p_tenant, t.source, t.report_id, t.question, t.params, p_period, p_pick, p_records);
END;
$function$;
REVOKE ALL ON FUNCTION analytics.run_tile(uuid, uuid, text, jsonb, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.run_tile(uuid, uuid, text, jsonb, boolean) TO authenticated;

REVOKE ALL ON FUNCTION analytics.report_records(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.report_records(uuid, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION analytics.report_pick_where(jsonb, jsonb) FROM PUBLIC, anon, authenticated;

-- Saved views
CREATE TABLE IF NOT EXISTS analytics.dashboard_views (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  dashboard_id uuid NOT NULL REFERENCES analytics.dashboards(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  state jsonb NOT NULL DEFAULT '{}'::jsonb,
  shared boolean NOT NULL DEFAULT false,
  created_by uuid NOT NULL DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (dashboard_id, created_by, name)
);
CREATE INDEX IF NOT EXISTS dashboard_views_dash ON analytics.dashboard_views (tenant_id, dashboard_id);
ALTER TABLE analytics.dashboard_views ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS access_view ON analytics.dashboard_views;
CREATE POLICY access_view ON analytics.dashboard_views FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('analytics.view')) AND (shared OR created_by = auth.uid()));
REVOKE ALL ON analytics.dashboard_views FROM anon;

-- state: {period: text, pick: [{group, value}]} - cleaned so nothing else is stored
CREATE OR REPLACE FUNCTION analytics.clean_view_state(p_state jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT jsonb_build_object(
    'period', CASE WHEN p_state->>'period' IN ('saved', 'month', 'last_month', 'quarter', 'year', '12') THEN p_state->>'period' ELSE 'saved' END,
    'pick', coalesce((SELECT jsonb_agg(jsonb_build_object('group', left(e->>'group', 40), 'value', left(e->>'value', 300)))
      FROM (SELECT e FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_state->'pick') = 'array' THEN p_state->'pick' ELSE '[]' END) e LIMIT 5) s
      WHERE e->>'group' ~ '^[a-z_]{1,40}$' AND e->>'value' IS NOT NULL), '[]'::jsonb));
$$;

CREATE OR REPLACE FUNCTION analytics.list_dashboard_views(p_tenant uuid, p_dashboard uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM analytics.require_role(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM analytics.dashboards d WHERE d.id = p_dashboard AND d.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'state', v.state, 'shared', v.shared,
      'mine', v.created_by = auth.uid()) ORDER BY v.created_by = auth.uid() DESC, v.name)
    FROM analytics.dashboard_views v
    WHERE v.tenant_id = p_tenant AND v.dashboard_id = p_dashboard AND (v.shared OR v.created_by = auth.uid())), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.save_dashboard_view(p_tenant uuid, p_dashboard uuid, p_name text, p_state jsonb, p_shared boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM analytics.dashboards d WHERE d.id = p_dashboard AND d.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the view a name up to 80 letters'; END IF;
  IF (SELECT count(*) FROM analytics.dashboard_views WHERE dashboard_id = p_dashboard AND created_by = auth.uid()) >= 50 THEN
    RAISE EXCEPTION 'You can keep up to 50 views on one dashboard';
  END IF;
  INSERT INTO analytics.dashboard_views (tenant_id, dashboard_id, name, state, shared)
  VALUES (p_tenant, p_dashboard, btrim(p_name), analytics.clean_view_state(p_state), coalesce(p_shared, false))
  ON CONFLICT (dashboard_id, created_by, name) DO UPDATE SET state = excluded.state, shared = excluded.shared
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.delete_dashboard_view(p_tenant uuid, p_view uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM analytics.require_role(p_tenant);
  DELETE FROM analytics.dashboard_views WHERE id = p_view AND tenant_id = p_tenant AND created_by = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'Only the person who saved a view can delete it'; END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

REVOKE ALL ON FUNCTION analytics.clean_view_state(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.list_dashboard_views(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.save_dashboard_view(uuid, uuid, text, jsonb, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.delete_dashboard_view(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.list_dashboard_views(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.save_dashboard_view(uuid, uuid, text, jsonb, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.delete_dashboard_view(uuid, uuid) TO authenticated;
