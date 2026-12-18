-- 8660 Pivot matrix (Power BI gap #4): rows by one field, columns by another, totals both ways.
-- analytics.run_pivot uses the same datasets, access check, filters, dates and picks as run_report,
-- and returns the same shape, with "months" holding the column labels and cells keyed by column.
-- Saved reports keep the chosen columns ("col").

CREATE OR REPLACE FUNCTION analytics.run_pivot(p_tenant uuid, p_spec jsonb)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '8s'
AS $function$
DECLARE
  parts JSONB;
  col_group JSONB;
  from_day DATE;
  to_day DATE;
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
  IF parts->'group'->>'key' = 'none' THEN
    RAISE EXCEPTION 'Choose what to group the rows by';
  END IF;
  SELECT e INTO col_group FROM jsonb_array_elements(parts->'def'->'groups') e WHERE e->>'key' = p_spec->>'col';
  IF col_group IS NULL THEN
    RAISE EXCEPTION 'Choose what to put across the columns';
  END IF;
  IF col_group->>'key' = parts->'group'->>'key' THEN
    RAISE EXCEPTION 'Choose a different field for the columns than for the rows';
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
  END IF;

  pick := analytics.report_pick_where(parts->'def', p_spec->'pick');
  agg := CASE WHEN parts->'measure'->>'agg' = 'avg' THEN 'round(avg(val), 2)' ELSE 'coalesce(sum(val), 0)' END;

  -- Up to 20 rows and 12 columns; the rest are added up as "Everything else"
  query := format($q$
    WITH base AS (
      SELECT coalesce(nullif(btrim((%1$s)::text), ''), '(blank)') AS grp,
        coalesce(nullif(btrim((%2$s)::text), ''), '(blank)') AS col,
        (%3$s)::numeric AS val
      FROM %4$s
      WHERE x.tenant_id = $1 %5$s %6$s %8$s
    ), rrank AS (
      SELECT grp, row_number() OVER (ORDER BY %7$s DESC NULLS LAST, grp) AS place FROM base GROUP BY grp
    ), crank AS (
      SELECT col, row_number() OVER (ORDER BY %7$s DESC NULLS LAST, col) AS cplace FROM base GROUP BY col
    ), labelled AS (
      SELECT CASE WHEN r.place <= 20 THEN b.grp ELSE 'Everything else' END AS grp, least(r.place, 21) AS place,
        CASE WHEN c.cplace <= 12 THEN b.col ELSE 'Everything else' END AS col, least(c.cplace, 13) AS cplace, b.val
      FROM base b JOIN rrank r ON r.grp = b.grp JOIN crank c ON c.col = b.col
    )
    SELECT json_build_object(
      'groups', (SELECT coalesce(json_agg(t ORDER BY t.place), '[]'::json) FROM (
        SELECT grp AS label, min(place) AS place, %7$s AS value, count(*) AS records FROM labelled GROUP BY grp) t),
      'columns', (SELECT coalesce(json_agg(t.col ORDER BY t.cplace), '[]'::json) FROM (
        SELECT col, min(cplace) AS cplace FROM labelled GROUP BY col) t),
      'cells', (SELECT coalesce(json_agg(t ORDER BY t.cplace, t.place), '[]'::json) FROM (
        SELECT grp AS label, min(place) AS place, col AS month, min(cplace) AS cplace, %7$s AS value, count(*) AS records
        FROM labelled GROUP BY grp, col) t),
      'total', (SELECT json_build_object('value', %7$s, 'records', count(*)) FROM base))
    $q$,
    parts->'group'->>'expr',
    col_group->>'expr',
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
    'col', col_group->>'label',
    'col_key', col_group->>'key',
    'groups_available', (SELECT jsonb_agg(e->>'key') FROM jsonb_array_elements(parts->'def'->'groups') e),
    'picked', pick.applied,
    'measure', parts->'measure'->>'label',
    'money', coalesce((parts->'measure'->>'money')::boolean, false),
    'average', parts->'measure'->>'agg' = 'avg',
    'date_field', parts->'date'->>'label',
    'filter', parts->'filter'->>'label',
    'by_month', false,
    'from', from_day, 'to', to_day,
    'months', result->'columns',
    'currency', coalesce((SELECT s.base_currency FROM accounting.settings s WHERE s.tenant_id = p_tenant), 'USD'),
    'result', result);
END;
$function$;
REVOKE ALL ON FUNCTION analytics.run_pivot(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.run_pivot(uuid, jsonb) TO authenticated;

-- Saved reports keep the columns field
CREATE OR REPLACE FUNCTION analytics.save_report(p_tenant uuid, p_report uuid, p_name text, p_spec jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  member_role TEXT;
  clean JSONB;
  clean_pick JSONB;
  new_id UUID;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('analytics.save_report', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  SELECT m.role INTO member_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF member_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF member_role = 'viewer' THEN
    RAISE EXCEPTION 'Viewers can run reports but not save them';
  END IF;
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Enter a name of up to 80 characters';
  END IF;
  PERFORM analytics.report_parts(p_spec);
  IF jsonb_typeof(p_spec->'pick') = 'array' THEN
    SELECT jsonb_agg(jsonb_build_object('group', left(e->>'group', 40), 'value', left(e->>'value', 300)))
      INTO clean_pick
      FROM (SELECT e FROM jsonb_array_elements(p_spec->'pick') e
            WHERE jsonb_typeof(e) = 'object' AND e->>'group' IS NOT NULL AND e->>'value' IS NOT NULL LIMIT 5) s;
  END IF;
  clean := jsonb_strip_nulls(jsonb_build_object(
    'dataset', p_spec->>'dataset', 'group', p_spec->>'group', 'measure', p_spec->>'measure',
    'date_field', p_spec->>'date_field', 'filter', nullif(p_spec->>'filter', ''),
    'by_month', coalesce((p_spec->>'by_month')::boolean, false),
    'col', CASE WHEN p_spec->>'col' ~ '^[a-z_]{1,40}$' THEN p_spec->>'col' END,
    'period', left(p_spec->>'period', 20),
    'from', CASE WHEN p_spec->>'from' ~ '^\d{4}-\d{2}-\d{2}$' THEN p_spec->>'from' END,
    'to', CASE WHEN p_spec->>'to' ~ '^\d{4}-\d{2}-\d{2}$' THEN p_spec->>'to' END,
    'chart', CASE WHEN p_spec->>'chart' IN ('bar', 'table') THEN p_spec->>'chart' END,
    'pick', clean_pick));

  IF p_report IS NOT NULL THEN
    BEGIN
      UPDATE analytics.reports SET name = btrim(p_name), spec = clean, updated_at = now()
        WHERE id = p_report AND tenant_id = p_tenant
          AND (member_role IN ('owner', 'admin') OR created_by = auth.uid());
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION 'There is already a report called %', btrim(p_name);
    END;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Report not found, or it was made by someone else';
    END IF;
    RETURN json_build_object('id', p_report);
  END IF;

  IF (SELECT count(*) FROM analytics.reports r WHERE r.tenant_id = p_tenant) >= 50 THEN
    RAISE EXCEPTION 'A company can save up to 50 reports. Delete one you no longer use.';
  END IF;
  BEGIN
    INSERT INTO analytics.reports (tenant_id, name, spec, created_by)
      VALUES (p_tenant, btrim(p_name), clean, auth.uid()) RETURNING id INTO new_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'There is already a report called %', btrim(p_name);
  END;
  RETURN json_build_object('id', new_id);
END;
$function$;
