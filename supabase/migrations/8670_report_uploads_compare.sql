-- 8670 Your own numbers next to ERP numbers (Power BI gap #5, "Excel joined to ERP data").
-- A person uploads a CSV saved from Excel: targets or budgets per customer, a stock count per item.
-- Each row is matched by name to a customer or item, and analytics.upload_compare shows the uploaded
-- number beside the real figure (invoiced, or in stock) with the difference. Unmatched names are listed.
-- Data is per company; only the functions below read or write it.

CREATE TABLE IF NOT EXISTS analytics.uploads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  match_to text NOT NULL CHECK (match_to IN ('customer', 'item')),
  key_col text NOT NULL CHECK (length(key_col) BETWEEN 1 AND 80),
  value_cols jsonb NOT NULL CHECK (jsonb_typeof(value_cols) = 'array'),
  row_count int NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE TABLE IF NOT EXISTS analytics.upload_rows (
  id bigserial PRIMARY KEY,
  upload_id uuid NOT NULL REFERENCES analytics.uploads(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,
  key text NOT NULL,
  vals jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS upload_rows_upload_idx ON analytics.upload_rows (upload_id);
ALTER TABLE analytics.uploads ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.upload_rows ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON analytics.uploads, analytics.upload_rows FROM PUBLIC, anon, authenticated;

-- What a match compares against
CREATE OR REPLACE FUNCTION analytics.upload_target(p_match_to text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE p_match_to
    WHEN 'customer' THEN jsonb_build_object('dataset', 'invoices', 'group', 'customer', 'default_measure', 'invoiced')
    WHEN 'item' THEN jsonb_build_object('dataset', 'items', 'group', 'item', 'default_measure', 'quantity')
  END;
$function$;

CREATE OR REPLACE FUNCTION analytics.save_upload(p_tenant uuid, p_name text, p_match_to text, p_key_col text, p_value_cols text[], p_rows jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  member_role TEXT;
  new_id UUID;
  n INT;
BEGIN
  SELECT m.role INTO member_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF member_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF member_role = 'viewer' THEN RAISE EXCEPTION 'Viewers can look at uploads but not add them'; END IF;
  IF length(btrim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Enter a name of up to 80 characters'; END IF;
  IF analytics.upload_target(p_match_to) IS NULL THEN RAISE EXCEPTION 'Choose customers or items to match against'; END IF;
  IF length(btrim(coalesce(p_key_col, ''))) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Choose the column with the names'; END IF;
  IF coalesce(array_length(p_value_cols, 1), 0) NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'Choose between 1 and 10 number columns'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_value_cols) c WHERE length(coalesce(c, '')) NOT BETWEEN 1 AND 80) THEN RAISE EXCEPTION 'Column names must be up to 80 characters'; END IF;
  IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  n := jsonb_array_length(p_rows);
  IF n NOT BETWEEN 1 AND 5000 THEN RAISE EXCEPTION 'Upload between 1 and 5,000 rows'; END IF;
  IF (SELECT count(*) FROM analytics.uploads u WHERE u.tenant_id = p_tenant) >= 20 THEN
    RAISE EXCEPTION 'A company can keep up to 20 uploads. Delete one you no longer use.';
  END IF;
  BEGIN
    INSERT INTO analytics.uploads (tenant_id, name, match_to, key_col, value_cols, row_count, created_by)
      VALUES (p_tenant, btrim(p_name), p_match_to, btrim(p_key_col), to_jsonb(p_value_cols), 0, auth.uid()) RETURNING id INTO new_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'There is already an upload called %', btrim(p_name);
  END;
  -- Keep only the chosen number columns, as numbers; skip rows without a name
  INSERT INTO analytics.upload_rows (upload_id, tenant_id, key, vals)
    SELECT new_id, p_tenant, left(btrim(r->>'key'), 200),
      coalesce((SELECT jsonb_object_agg(c, (r->'vals'->>c)::numeric) FROM unnest(p_value_cols) c
                WHERE (r->'vals'->>c) ~ '^-?\d{1,15}(\.\d{1,6})?$'), '{}'::jsonb)
    FROM jsonb_array_elements(p_rows) r
    WHERE jsonb_typeof(r) = 'object' AND length(btrim(coalesce(r->>'key', ''))) > 0;
  GET DIAGNOSTICS n = ROW_COUNT;
  UPDATE analytics.uploads SET row_count = n WHERE id = new_id;
  RETURN json_build_object('id', new_id, 'rows', n);
END;
$function$;

CREATE OR REPLACE FUNCTION analytics.list_uploads(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE member_role TEXT;
BEGIN
  SELECT m.role INTO member_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF member_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('can_add', member_role <> 'viewer', 'uploads', coalesce((
    SELECT json_agg(json_build_object('id', u.id, 'name', u.name, 'match_to', u.match_to, 'key_col', u.key_col,
      'value_cols', u.value_cols, 'rows', u.row_count, 'created_at', u.created_at,
      'can_delete', member_role IN ('owner', 'admin') OR u.created_by = auth.uid()) ORDER BY u.created_at DESC)
    FROM analytics.uploads u WHERE u.tenant_id = p_tenant), '[]'::json));
END;
$function$;

CREATE OR REPLACE FUNCTION analytics.delete_upload(p_tenant uuid, p_upload uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE member_role TEXT;
BEGIN
  SELECT m.role INTO member_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF member_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  DELETE FROM analytics.uploads u WHERE u.id = p_upload AND u.tenant_id = p_tenant
    AND (member_role IN ('owner', 'admin') OR u.created_by = auth.uid());
  IF NOT FOUND THEN RAISE EXCEPTION 'Upload not found, or it was added by someone else'; END IF;
  RETURN json_build_object('ok', true);
END;
$function$;

-- Uploaded number beside the real one, matched by name (case and spacing ignored)
CREATE OR REPLACE FUNCTION analytics.upload_compare(p_tenant uuid, p_upload uuid, p_value_col text, p_measure text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '8s'
AS $function$
DECLARE
  up RECORD;
  target JSONB;
  parts JSONB;
  date_expr TEXT;
  query TEXT;
  result JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO up FROM analytics.uploads u WHERE u.id = p_upload AND u.tenant_id = p_tenant;
  IF up.id IS NULL THEN RAISE EXCEPTION 'Upload not found'; END IF;
  IF NOT up.value_cols ? p_value_col THEN RAISE EXCEPTION 'Choose one of the uploaded number columns'; END IF;
  target := analytics.upload_target(up.match_to);
  parts := analytics.report_parts(jsonb_build_object('dataset', target->>'dataset', 'group', target->>'group',
    'measure', coalesce(p_measure, target->>'default_measure')));
  IF parts->'def'->>'perm' IS NOT NULL AND NOT coalesce((access.decide(p_tenant, auth.uid(), parts->'def'->>'perm')->>'allowed')::boolean, false) THEN
    RAISE EXCEPTION 'You don’t have access to %', lower(parts->'def'->>'label') USING ERRCODE = '42501';
  END IF;
  IF parts->'measure'->>'agg' = 'avg' THEN RAISE EXCEPTION 'Choose a total, not an average, to compare with'; END IF;
  date_expr := parts->'date'->>'expr';
  IF date_expr IS NOT NULL THEN
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a start date before the end date'; END IF;
    IF p_to - p_from > 731 THEN RAISE EXCEPTION 'Choose up to two years'; END IF;
  END IF;

  query := format($q$
    WITH actual AS (
      SELECT lower(regexp_replace(btrim((%1$s)::text), '\s+', ' ', 'g')) AS k, coalesce(sum((%2$s)::numeric), 0) AS v
      FROM %3$s WHERE x.tenant_id = $1 %4$s GROUP BY 1
    ), mine AS (
      SELECT r.key, lower(regexp_replace(btrim(r.key), '\s+', ' ', 'g')) AS k, sum((r.vals->>$4)::numeric) AS v
      FROM analytics.upload_rows r WHERE r.upload_id = $5 AND r.tenant_id = $1 GROUP BY r.key
    ), joined AS (
      SELECT m.key AS label, m.v AS uploaded, a.v AS actual, a.k IS NOT NULL AS matched FROM mine m LEFT JOIN actual a ON a.k = m.k
    )
    SELECT json_build_object(
      'rows', coalesce((SELECT json_agg(json_build_object('label', label, 'uploaded', uploaded, 'actual', actual,
          'difference', CASE WHEN matched THEN coalesce(actual, 0) - coalesce(uploaded, 0) END,
          'percent', CASE WHEN matched AND coalesce(uploaded, 0) <> 0 THEN round(100 * actual / uploaded, 1) END,
          'matched', matched) ORDER BY matched DESC, uploaded DESC NULLS LAST, label) FROM (SELECT * FROM joined LIMIT 2000) j), '[]'::json),
      'total', json_build_object('uploaded', (SELECT sum(uploaded) FROM joined WHERE matched),
                                 'actual', (SELECT sum(actual) FROM joined WHERE matched)),
      'matched', (SELECT count(*) FROM joined WHERE matched),
      'unmatched', (SELECT count(*) FROM joined WHERE NOT matched))
    $q$,
    parts->'group'->>'expr', parts->'measure'->>'expr', parts->'def'->>'from',
    CASE WHEN date_expr IS NULL THEN '' ELSE format('AND (%1$s) >= $2 AND (%1$s) < $3 + 1', date_expr) END);

  EXECUTE query INTO result USING p_tenant, p_from, p_to, p_value_col, p_upload;

  RETURN json_build_object(
    'upload', up.name, 'value_col', p_value_col, 'match_to', up.match_to,
    'measure', parts->'measure'->>'label', 'measure_key', parts->'measure'->>'key',
    'measures', (SELECT json_agg(json_build_object('key', e->>'key', 'label', e->>'label')) FROM jsonb_array_elements(parts->'def'->'measures') e WHERE e->>'agg' <> 'avg'),
    'money', coalesce((parts->'measure'->>'money')::boolean, false),
    'uses_dates', date_expr IS NOT NULL, 'from', p_from, 'to', p_to,
    'currency', coalesce((SELECT s.base_currency FROM accounting.settings s WHERE s.tenant_id = p_tenant), 'USD'),
    'result', result);
END;
$function$;

REVOKE ALL ON FUNCTION analytics.upload_target(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.save_upload(uuid, text, text, text, text[], jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.list_uploads(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.delete_upload(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION analytics.upload_compare(uuid, uuid, text, text, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.save_upload(uuid, text, text, text, text[], jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.list_uploads(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.delete_upload(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.upload_compare(uuid, uuid, text, text, date, date) TO authenticated;
