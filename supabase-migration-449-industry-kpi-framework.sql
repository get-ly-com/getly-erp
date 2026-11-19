-- 449: Gold-standard industry framework: real numbers for each industry's KPIs, and go-live steps that tick themselves.
-- 1. core.kpi_measures: a library of measures. Each one is a function core.kpi_<name>(p_tenant uuid) RETURNS numeric,
--    computed from the company's own data. Measure functions are internal (no direct grants); core.industry_kpis checks
--    membership and calls them, so one broken measure shows as unavailable instead of breaking the page.
-- 2. core.kpi_label_map: each pack KPI name (lower-cased) -> a measure, or NULL with a note saying why it isn't tracked yet.
--    A KPI with no row also shows "Not tracked yet". Never show a made-up number.
-- 3. core.step_checks: go-live steps that tick themselves once the work is really done. A rule is keyed by the step's page
--    path and, when the same page serves different steps, by the step title too (title rule wins). Each rule is a function
--    core.step_<name>(p_tenant uuid) RETURNS boolean. Hand ticks still work for steps without a rule.
-- Measures and rules are added by later migrations (450+).

CREATE TABLE IF NOT EXISTS core.kpi_measures (
  key text PRIMARY KEY CHECK (key ~ '^[a-z][a-z0-9_]*$'),
  label text NOT NULL,
  unit text NOT NULL CHECK (unit IN ('money', 'percent', 'count', 'days', 'hours', 'minutes', 'number')),
  period text NOT NULL,
  fn text NOT NULL UNIQUE CHECK (fn ~ '^kpi_[a-z0-9_]+$'),
  higher_is_better boolean,
  description text NOT NULL
);

-- pack = '' applies to every industry; a row for a specific pack code overrides it (same name, different meaning).
CREATE TABLE IF NOT EXISTS core.kpi_label_map (
  label_key text NOT NULL CHECK (label_key = lower(btrim(label_key))),
  pack text NOT NULL DEFAULT '',
  measure text REFERENCES core.kpi_measures(key) ON DELETE SET NULL,
  note text,
  CHECK (measure IS NOT NULL OR note IS NOT NULL),
  PRIMARY KEY (label_key, pack)
);

CREATE TABLE IF NOT EXISTS core.step_checks (
  path text NOT NULL CHECK (path ~ '^/saas/[a-z0-9/_-]+$'),
  title_key text NOT NULL DEFAULT '' CHECK (title_key = lower(btrim(title_key))),
  fn text NOT NULL CHECK (fn ~ '^step_[a-z0-9_]+$'),
  description text NOT NULL,
  PRIMARY KEY (path, title_key)
);

ALTER TABLE core.kpi_measures ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.kpi_label_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.step_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.kpi_measures, core.kpi_label_map, core.step_checks FROM PUBLIC, anon, authenticated;

-- One measure's value; NULL when it fails, so a single broken measure can't break the panel.
CREATE OR REPLACE FUNCTION core.kpi_run(p_tenant uuid, p_fn text)
 RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v numeric;
BEGIN
  IF p_fn !~ '^kpi_[a-z0-9_]+$' THEN RETURN NULL; END IF;
  EXECUTE format('SELECT core.%I($1)', p_fn) INTO v USING p_tenant;
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION core.step_run(p_tenant uuid, p_fn text)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v boolean;
BEGIN
  IF p_fn !~ '^step_[a-z0-9_]+$' THEN RETURN false; END IF;
  EXECUTE format('SELECT core.%I($1)', p_fn) INTO v USING p_tenant;
  RETURN coalesce(v, false);
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$$;

-- The company's industry KPIs with real values.
CREATE OR REPLACE FUNCTION core.industry_kpis(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE pack jsonb; code text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT i.pack, i.code INTO pack, code FROM core.tenant_industry t JOIN accounting.industry_packs i ON i.code = t.code WHERE t.tenant_id = p_tenant;
  IF pack IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'label', k.label, 'measure', m.key, 'unit', m.unit, 'period', m.period, 'higher_is_better', m.higher_is_better,
      'description', m.description, 'tracked', m.key IS NOT NULL,
      'value', CASE WHEN m.key IS NOT NULL THEN core.kpi_run(p_tenant, m.fn) END,
      'note', CASE WHEN m.key IS NULL THEN coalesce(lm.note, 'Not tracked yet') END) ORDER BY k.n)
    FROM jsonb_array_elements_text(coalesce(pack->'kpis', '[]')) WITH ORDINALITY k(label, n)
    LEFT JOIN LATERAL (SELECT * FROM core.kpi_label_map x WHERE x.label_key = lower(btrim(k.label)) AND x.pack IN (code, '')
      ORDER BY x.pack DESC LIMIT 1) lm ON true
    LEFT JOIN core.kpi_measures m ON m.key = lm.measure), '[]'::jsonb);
END;
$$;

-- Same as before, plus each step's page link and whether it ticked itself (auto). done = ticked by hand or auto.
CREATE OR REPLACE FUNCTION core.my_industry(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT t.code, t.done, t.hidden, i.name, i.pack INTO r
    FROM core.tenant_industry t JOIN accounting.industry_packs i ON i.code = t.code WHERE t.tenant_id = p_tenant;
  IF r.code IS NULL THEN RETURN jsonb_build_object('code', NULL); END IF;
  RETURN jsonb_build_object('code', r.code, 'name', r.name, 'sector', r.pack->>'sector',
    'vocabulary', coalesce(r.pack->'vocabulary', '{}'), 'kpis', coalesce(r.pack->'kpis', '[]'),
    'roles', coalesce(r.pack->'roles', '[]'), 'modules', coalesce(r.pack->'modules', '[]'),
    'coming', coalesce(r.pack->'coming', '[]'), 'hidden', r.hidden,
    'checklist', coalesce((
      SELECT jsonb_agg(jsonb_build_object('step', s.step, 'title', s.title, 'href', s.href,
          'manual', s.manual, 'auto', s.auto, 'done', s.manual OR s.auto) ORDER BY s.step)
      FROM (
        SELECT w.n - 1 AS step, w.t AS title, l.href, (w.n - 1)::smallint = ANY (r.done) AS manual,
          coalesce((SELECT core.step_run(p_tenant, c.fn) FROM core.step_checks c
            WHERE c.path = split_part(l.href, '?', 1) AND c.title_key IN (lower(btrim(w.t)), '')
            ORDER BY c.title_key DESC LIMIT 1), false) AS auto
        FROM jsonb_array_elements_text(coalesce(r.pack->'workflows', '[]')) WITH ORDINALITY w(t, n)
        LEFT JOIN LATERAL (SELECT x->>'href' AS href FROM jsonb_array_elements(coalesce(r.pack->'workflow_links', '[]')) x
          WHERE x->>'title' = w.t LIMIT 1) l ON true) s), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION core.kpi_run(uuid, text), core.step_run(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.industry_kpis(uuid), core.my_industry(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.industry_kpis(uuid), core.my_industry(uuid) TO authenticated;
