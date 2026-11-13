-- =====================================================================================================
-- 148: Custom dashboards, scheduled report emails, and the projects workload view
--
-- 1. analytics.dashboards + analytics.dashboard_tiles. A tile is bound to a saved report
--    (analytics.run_report) or to one question from the fixed catalogue (planning.ask), with checked
--    parameters. No SQL is ever stored or run from a tile.
-- 2. analytics.report_schedules + analytics.schedule_runs. pg_cron calls analytics.schedules_kick()
--    every 5 minutes; when something is due it posts (pg_net) to the Next route
--    /api/analytics/schedules/run with the server key. That route claims the runs, builds the data
--    as the person who made the schedule, renders the email and hands it back to
--    planning.report_srv_send, which sends through Resend with pg_net, the same way finance reminders go
--    (accounting.send_reminders, Vault secrets resend_api_key and reminder_email_from).
--    Each run is logged with its outcome.
-- 3. projects.workload: hours from task estimates spread over working days from start to due,
--    against capacity (projects.weekly_hours, less holidays and approved leave), per person per week.
--    projects.set_capacity lets owners and admins change one person's working week.
-- =====================================================================================================

-- ----------------------------------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS analytics.dashboards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  shared BOOLEAN NOT NULL DEFAULT false,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dashboards_tenant_idx ON analytics.dashboards (tenant_id);

CREATE TABLE IF NOT EXISTS analytics.dashboard_tiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  dashboard_id UUID NOT NULL REFERENCES analytics.dashboards(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  size TEXT NOT NULL DEFAULT 'medium' CHECK (size IN ('small', 'medium', 'large')),
  kind TEXT NOT NULL CHECK (kind IN ('kpi', 'line', 'bar', 'table')),
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 80),
  source TEXT NOT NULL CHECK (source IN ('report', 'question')),
  report_id UUID REFERENCES analytics.reports(id) ON DELETE CASCADE,
  question TEXT,
  params JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((source = 'report' AND report_id IS NOT NULL) OR (source = 'question' AND question IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS dashboard_tiles_dash_idx ON analytics.dashboard_tiles (dashboard_id, position);

CREATE TABLE IF NOT EXISTS analytics.report_schedules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  target TEXT NOT NULL CHECK (target IN ('report', 'dashboard')),
  report_id UUID REFERENCES analytics.reports(id) ON DELETE CASCADE,
  dashboard_id UUID REFERENCES analytics.dashboards(id) ON DELETE CASCADE,
  period TEXT NOT NULL DEFAULT 'month' CHECK (period IN ('month', 'last_month', 'quarter', 'year', '12', 'saved')),
  frequency TEXT NOT NULL CHECK (frequency IN ('daily', 'weekly', 'monthly')),
  weekday SMALLINT NOT NULL DEFAULT 1 CHECK (weekday BETWEEN 1 AND 7),
  month_day SMALLINT NOT NULL DEFAULT 1 CHECK (month_day BETWEEN 1 AND 31),
  send_time TIME NOT NULL DEFAULT '08:00',
  timezone TEXT NOT NULL DEFAULT 'UTC',
  recipients UUID[] NOT NULL DEFAULT '{}',
  format TEXT NOT NULL DEFAULT 'html' CHECK (format IN ('html', 'html_csv')),
  active BOOLEAN NOT NULL DEFAULT true,
  next_run_at TIMESTAMPTZ,
  last_run_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((target = 'report' AND report_id IS NOT NULL) OR (target = 'dashboard' AND dashboard_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS report_schedules_due_idx ON analytics.report_schedules (next_run_at) WHERE active;
CREATE INDEX IF NOT EXISTS report_schedules_tenant_idx ON analytics.report_schedules (tenant_id);

CREATE TABLE IF NOT EXISTS analytics.schedule_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  schedule_id UUID NOT NULL REFERENCES analytics.report_schedules(id) ON DELETE CASCADE,
  manual BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'sending', 'sent', 'partial', 'failed', 'skipped')),
  recipients INT NOT NULL DEFAULT 0,
  delivered INT NOT NULL DEFAULT 0,
  request_ids BIGINT[] NOT NULL DEFAULT '{}',
  error TEXT,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS schedule_runs_schedule_idx ON analytics.schedule_runs (schedule_id, started_at DESC);
CREATE INDEX IF NOT EXISTS schedule_runs_open_idx ON analytics.schedule_runs (status) WHERE status IN ('running', 'sending');

ALTER TABLE analytics.dashboards ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.dashboard_tiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.report_schedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.schedule_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON analytics.dashboards, analytics.dashboard_tiles, analytics.report_schedules, analytics.schedule_runs FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION analytics.member_role(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() $$;

CREATE OR REPLACE FUNCTION analytics.require_role(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT := analytics.member_role(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END;
$$;

-- The same periods as the report builder (components/AnalyticsNav.tsx periodDates)
CREATE OR REPLACE FUNCTION analytics.period_dates(p_period TEXT, p_today DATE DEFAULT current_date)
RETURNS DATE[] LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_period
    WHEN 'last_month' THEN ARRAY[(date_trunc('month', p_today) - interval '1 month')::date, (date_trunc('month', p_today) - interval '1 day')::date]
    WHEN 'quarter' THEN ARRAY[date_trunc('quarter', p_today)::date, (date_trunc('quarter', p_today) + interval '3 months - 1 day')::date]
    WHEN 'year' THEN ARRAY[date_trunc('year', p_today)::date, (date_trunc('year', p_today) + interval '1 year - 1 day')::date]
    WHEN '12' THEN ARRAY[(date_trunc('month', p_today) - interval '11 months')::date, (date_trunc('month', p_today) + interval '1 month - 1 day')::date]
    ELSE ARRAY[date_trunc('month', p_today)::date, (date_trunc('month', p_today) + interval '1 month - 1 day')::date]
  END;
$$;

-- Only known keys of the right shape go on to planning.ask (it checks them again)
CREATE OR REPLACE FUNCTION analytics.clean_tile_params(p_params JSONB)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  p JSONB := CASE WHEN jsonb_typeof(p_params) = 'object' THEN p_params ELSE '{}'::jsonb END;
  out JSONB := '{}'::jsonb;
BEGIN
  IF p->>'period' IN ('month', 'last_month', 'quarter', 'year', '12', 'saved') THEN out := out || jsonb_build_object('period', p->>'period'); END IF;
  IF p->>'group' IN ('month', 'quarter') THEN out := out || jsonb_build_object('group', p->>'group'); END IF;
  IF p->>'limit' ~ '^\d{1,3}$' THEN out := out || jsonb_build_object('limit', least(greatest((p->>'limit')::int, 1), 25)); END IF;
  IF p->>'min_days' ~ '^\d{1,4}$' THEN out := out || jsonb_build_object('min_days', least(greatest((p->>'min_days')::int, 1), 3650)); END IF;
  IF p->>'days' ~ '^\d{1,3}$' THEN out := out || jsonb_build_object('days', least((p->>'days')::int, 365)); END IF;
  RETURN out;
END;
$$;

-- Runs one tile's source as the current person. p_period overrides the tile's own period.
CREATE OR REPLACE FUNCTION analytics.run_source(p_tenant UUID, p_source TEXT, p_report UUID, p_question TEXT, p_params JSONB, p_period TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_params JSONB := analytics.clean_tile_params(p_params);
  v_period TEXT := coalesce(nullif(p_period, 'saved'), v_params->>'period');
  v_spec JSONB;
  v_dates DATE[];
BEGIN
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
    RETURN jsonb_build_object('type', 'report', 'data', analytics.run_report(p_tenant, v_spec)::jsonb);
  ELSIF p_source = 'question' THEN
    IF p_question IS NULL OR p_question !~ '^[a-z_]{1,40}$' THEN RAISE EXCEPTION 'Choose a question'; END IF;
    IF v_period IS NOT NULL AND v_period <> 'saved' THEN
      v_dates := analytics.period_dates(v_period);
      v_params := v_params || jsonb_build_object('from', v_dates[1], 'to', v_dates[2]);
    END IF;
    RETURN jsonb_build_object('type', 'question', 'data', planning.ask(p_tenant, p_question, v_params - 'period')::jsonb);
  END IF;
  RAISE EXCEPTION 'Choose what this tile shows';
END;
$$;

-- ----------------------------------------------------------------------------------------- dashboards
CREATE OR REPLACE FUNCTION analytics.can_edit_dashboard(p_tenant UUID, d analytics.dashboards)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT analytics.member_role(p_tenant) IS NOT NULL AND analytics.member_role(p_tenant) <> 'viewer'
     AND (d.created_by = auth.uid() OR (d.shared AND analytics.member_role(p_tenant) IN ('owner', 'admin')));
$$;

CREATE OR REPLACE FUNCTION analytics.list_dashboards(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT := analytics.require_role(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'can_create', r <> 'viewer',
    'dashboards', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', d.id, 'name', d.name, 'shared', d.shared, 'mine', d.created_by = auth.uid(),
        'created_by', projects.person_name(p_tenant, d.created_by), 'updated_at', d.updated_at,
        'tiles', (SELECT count(*) FROM analytics.dashboard_tiles t WHERE t.dashboard_id = d.id),
        'can_edit', analytics.can_edit_dashboard(p_tenant, d)) ORDER BY lower(d.name))
      FROM analytics.dashboards d WHERE d.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid())), '[]'::jsonb),
    'reports', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'spec', x.spec) ORDER BY lower(x.name))
      FROM analytics.reports x WHERE x.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION analytics.get_dashboard(p_tenant UUID, p_dashboard UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d analytics.dashboards;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT * INTO d FROM analytics.dashboards WHERE id = p_dashboard AND tenant_id = p_tenant AND (shared OR created_by = auth.uid());
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('id', d.id, 'name', d.name, 'shared', d.shared, 'mine', d.created_by = auth.uid(),
    'created_by', projects.person_name(p_tenant, d.created_by), 'can_edit', analytics.can_edit_dashboard(p_tenant, d),
    'tiles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'position', t.position, 'size', t.size, 'kind', t.kind,
        'title', t.title, 'source', t.source, 'report_id', t.report_id, 'report_name', r.name, 'question', t.question, 'params', t.params)
        ORDER BY t.position, t.created_at)
      FROM analytics.dashboard_tiles t LEFT JOIN analytics.reports r ON r.id = t.report_id WHERE t.dashboard_id = d.id), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION analytics.save_dashboard(p_tenant UUID, p_id UUID, p_name TEXT, p_shared BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r TEXT := analytics.require_role(p_tenant);
  d analytics.dashboards;
  v_name TEXT := btrim(coalesce(p_name, ''));
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Viewers can open dashboards but not make them'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the dashboard a name'; END IF;
  IF length(v_name) > 80 THEN RAISE EXCEPTION 'Keep the name under 80 characters'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO analytics.dashboards (tenant_id, name, shared, created_by) VALUES (p_tenant, v_name, coalesce(p_shared, false), auth.uid()) RETURNING * INTO d;
  ELSE
    SELECT * INTO d FROM analytics.dashboards WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF d.id IS NULL OR NOT (d.shared OR d.created_by = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT analytics.can_edit_dashboard(p_tenant, d) THEN RAISE EXCEPTION 'Only the person who made this dashboard, or an owner or admin, can change it'; END IF;
    -- Only its maker can make a shared dashboard private again
    IF d.shared AND NOT coalesce(p_shared, true) AND d.created_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'Only the person who made this dashboard can make it private';
    END IF;
    UPDATE analytics.dashboards SET name = v_name, shared = coalesce(p_shared, shared), updated_at = now() WHERE id = d.id RETURNING * INTO d;
  END IF;
  RETURN jsonb_build_object('id', d.id);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.delete_dashboard(p_tenant UUID, p_dashboard UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d analytics.dashboards;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT * INTO d FROM analytics.dashboards WHERE id = p_dashboard AND tenant_id = p_tenant;
  IF d.id IS NULL OR NOT (d.shared OR d.created_by = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT analytics.can_edit_dashboard(p_tenant, d) THEN RAISE EXCEPTION 'Only the person who made this dashboard, or an owner or admin, can delete it'; END IF;
  DELETE FROM analytics.dashboards WHERE id = d.id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.editable_dashboard(p_tenant UUID, p_dashboard UUID)
RETURNS analytics.dashboards LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d analytics.dashboards;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT * INTO d FROM analytics.dashboards WHERE id = p_dashboard AND tenant_id = p_tenant;
  IF d.id IS NULL OR NOT (d.shared OR d.created_by = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT analytics.can_edit_dashboard(p_tenant, d) THEN RAISE EXCEPTION 'Only the person who made this dashboard, or an owner or admin, can change it'; END IF;
  RETURN d;
END;
$$;

CREATE OR REPLACE FUNCTION analytics.save_tile(p_tenant UUID, p_dashboard UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  d analytics.dashboards := analytics.editable_dashboard(p_tenant, p_dashboard);
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := p_data->>'kind';
  v_size TEXT := coalesce(p_data->>'size', 'medium');
  v_source TEXT := p_data->>'source';
  v_report UUID;
  v_question TEXT;
  v_id UUID;
BEGIN
  IF v_title = '' THEN RAISE EXCEPTION 'Give the tile a title'; END IF;
  IF length(v_title) > 80 THEN RAISE EXCEPTION 'Keep the title under 80 characters'; END IF;
  IF v_kind IS NULL OR v_kind NOT IN ('kpi', 'line', 'bar', 'table') THEN RAISE EXCEPTION 'Choose how to show it: number, line, bars or table'; END IF;
  IF v_size NOT IN ('small', 'medium', 'large') THEN RAISE EXCEPTION 'Choose a size'; END IF;
  IF v_source = 'report' THEN
    SELECT id INTO v_report FROM analytics.reports WHERE tenant_id = p_tenant AND id::text = p_data->>'report_id';
    IF v_report IS NULL THEN RAISE EXCEPTION 'Choose one of your saved reports'; END IF;
  ELSIF v_source = 'question' THEN
    v_question := p_data->>'question';
    IF NOT EXISTS (SELECT 1 FROM json_array_elements(planning.ask_catalogue()::json) q WHERE q->>'key' = v_question) THEN
      RAISE EXCEPTION 'Choose one of the questions';
    END IF;
  ELSE
    RAISE EXCEPTION 'Choose a saved report or a question';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO analytics.dashboard_tiles (tenant_id, dashboard_id, position, size, kind, title, source, report_id, question, params)
    VALUES (p_tenant, d.id, coalesce((SELECT max(position) + 1 FROM analytics.dashboard_tiles WHERE dashboard_id = d.id), 0),
      v_size, v_kind, v_title, v_source, v_report, v_question, analytics.clean_tile_params(p_data->'params'))
    RETURNING id INTO v_id;
  ELSE
    UPDATE analytics.dashboard_tiles SET size = v_size, kind = v_kind, title = v_title, source = v_source,
      report_id = v_report, question = v_question, params = analytics.clean_tile_params(p_data->'params')
    WHERE id = p_id AND dashboard_id = d.id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  UPDATE analytics.dashboards SET updated_at = now() WHERE id = d.id;
  RETURN jsonb_build_object('id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.delete_tile(p_tenant UUID, p_tile UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_dash UUID;
BEGIN
  SELECT dashboard_id INTO v_dash FROM analytics.dashboard_tiles WHERE id = p_tile AND tenant_id = p_tenant;
  IF v_dash IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM analytics.editable_dashboard(p_tenant, v_dash);
  DELETE FROM analytics.dashboard_tiles WHERE id = p_tile;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.reorder_tiles(p_tenant UUID, p_dashboard UUID, p_ids UUID[])
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE d analytics.dashboards := analytics.editable_dashboard(p_tenant, p_dashboard);
BEGIN
  UPDATE analytics.dashboard_tiles t SET position = o.n - 1
    FROM unnest(p_ids) WITH ORDINALITY AS o(id, n)
   WHERE t.id = o.id AND t.dashboard_id = d.id;
  UPDATE analytics.dashboards SET updated_at = now() WHERE id = d.id;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- One tile's numbers, as the person looking. Payroll and other limits apply to them, not the maker.
CREATE OR REPLACE FUNCTION analytics.run_tile(p_tenant UUID, p_tile UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t analytics.dashboard_tiles;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT x.* INTO t FROM analytics.dashboard_tiles x JOIN analytics.dashboards d ON d.id = x.dashboard_id
   WHERE x.id = p_tile AND x.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid());
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN analytics.run_source(p_tenant, t.source, t.report_id, t.question, t.params);
END;
$$;

-- A tile before it is saved, so the builder can show a preview
CREATE OR REPLACE FUNCTION analytics.preview_tile(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_report UUID;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  IF p_data->>'source' = 'report' THEN
    SELECT id INTO v_report FROM analytics.reports WHERE tenant_id = p_tenant AND id::text = p_data->>'report_id';
    IF v_report IS NULL THEN RAISE EXCEPTION 'Choose one of your saved reports'; END IF;
  END IF;
  RETURN analytics.run_source(p_tenant, p_data->>'source', v_report, p_data->>'question', p_data->'params');
END;
$$;

-- ----------------------------------------------------------------------------------------- schedules
-- The next send time after p_after, in the schedule's own time zone
CREATE OR REPLACE FUNCTION analytics.next_run(p_freq TEXT, p_weekday INT, p_month_day INT, p_time TIME, p_tz TEXT, p_after TIMESTAMPTZ)
RETURNS TIMESTAMPTZ LANGUAGE plpgsql STABLE SET search_path = ''
AS $$
DECLARE
  v_day DATE := (p_after AT TIME ZONE p_tz)::date;
  d DATE;
  v_at TIMESTAMPTZ;
  v_last INT;
BEGIN
  FOR i IN 0..63 LOOP
    d := v_day + i;
    v_last := extract(day FROM (date_trunc('month', d) + interval '1 month - 1 day'))::int;
    IF p_freq = 'daily'
       OR (p_freq = 'weekly' AND extract(isodow FROM d)::int = p_weekday)
       OR (p_freq = 'monthly' AND extract(day FROM d)::int = least(p_month_day, v_last)) THEN
      v_at := (d + p_time) AT TIME ZONE p_tz;
      IF v_at > p_after THEN RETURN v_at; END IF;
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION analytics.schedule_json(p_tenant UUID, s analytics.report_schedules)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT to_jsonb(s) - 'tenant_id' || jsonb_build_object(
    'target_name', coalesce((SELECT name FROM analytics.reports WHERE id = s.report_id), (SELECT name FROM analytics.dashboards WHERE id = s.dashboard_id)),
    'created_by_name', projects.person_name(p_tenant, s.created_by),
    'can_edit', analytics.member_role(p_tenant) <> 'viewer' AND (s.created_by = auth.uid() OR analytics.member_role(p_tenant) IN ('owner', 'admin')),
    'recipient_names', (SELECT coalesce(jsonb_agg(projects.person_name(p_tenant, u)), '[]'::jsonb) FROM unnest(s.recipients) u),
    'last_run', (SELECT to_jsonb(r) - 'request_ids' - 'tenant_id' FROM analytics.schedule_runs r WHERE r.schedule_id = s.id ORDER BY r.started_at DESC LIMIT 1));
$$;

CREATE OR REPLACE FUNCTION analytics.list_schedules(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT := analytics.require_role(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'can_create', r <> 'viewer',
    'email_ready', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key') AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from'),
    'schedules', coalesce((SELECT jsonb_agg(analytics.schedule_json(p_tenant, s) ORDER BY lower(s.name)) FROM analytics.report_schedules s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'team', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', projects.person_name(p_tenant, m.user_id), 'email', u.email)
        ORDER BY projects.person_name(p_tenant, m.user_id))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'reports', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name) ORDER BY lower(x.name)) FROM analytics.reports x WHERE x.tenant_id = p_tenant), '[]'::jsonb),
    'dashboards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) ORDER BY lower(d.name)) FROM analytics.dashboards d
      WHERE d.tenant_id = p_tenant AND (d.shared OR d.created_by = auth.uid())), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION analytics.save_schedule(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r TEXT := analytics.require_role(p_tenant);
  s analytics.report_schedules;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_target TEXT := p_data->>'target';
  v_report UUID;
  v_dash UUID;
  v_freq TEXT := p_data->>'frequency';
  v_weekday INT := coalesce(nullif(p_data->>'weekday', '')::int, 1);
  v_month_day INT := coalesce(nullif(p_data->>'month_day', '')::int, 1);
  v_time TIME;
  v_tz TEXT := coalesce(nullif(p_data->>'timezone', ''), 'UTC');
  v_period TEXT := coalesce(p_data->>'period', 'month');
  v_format TEXT := coalesce(p_data->>'format', 'html');
  v_active BOOLEAN := coalesce((p_data->>'active')::boolean, true);
  v_recipients UUID[];
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Viewers can see schedules but not set them up'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the schedule a name'; END IF;
  IF length(v_name) > 80 THEN RAISE EXCEPTION 'Keep the name under 80 characters'; END IF;
  IF v_target = 'report' THEN
    SELECT id INTO v_report FROM analytics.reports WHERE tenant_id = p_tenant AND id::text = p_data->>'report_id';
    IF v_report IS NULL THEN RAISE EXCEPTION 'Choose a saved report to send'; END IF;
  ELSIF v_target = 'dashboard' THEN
    SELECT id INTO v_dash FROM analytics.dashboards WHERE tenant_id = p_tenant AND id::text = p_data->>'dashboard_id' AND (shared OR created_by = auth.uid());
    IF v_dash IS NULL THEN RAISE EXCEPTION 'Choose a dashboard to send'; END IF;
  ELSE
    RAISE EXCEPTION 'Choose a report or a dashboard to send';
  END IF;
  IF v_freq IS NULL OR v_freq NOT IN ('daily', 'weekly', 'monthly') THEN RAISE EXCEPTION 'Choose how often to send it'; END IF;
  IF v_weekday NOT BETWEEN 1 AND 7 THEN RAISE EXCEPTION 'Choose a day of the week'; END IF;
  IF v_month_day NOT BETWEEN 1 AND 31 THEN RAISE EXCEPTION 'Choose a day of the month from 1 to 31'; END IF;
  BEGIN
    v_time := (p_data->>'send_time')::time;
  EXCEPTION WHEN others THEN v_time := NULL;
  END;
  IF v_time IS NULL THEN RAISE EXCEPTION 'Choose a time to send it'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN RAISE EXCEPTION 'That time zone isn''t one we know'; END IF;
  IF v_period NOT IN ('month', 'last_month', 'quarter', 'year', '12', 'saved') THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF v_format NOT IN ('html', 'html_csv') THEN RAISE EXCEPTION 'Choose a format'; END IF;

  -- Only people in this company can receive it
  SELECT coalesce(array_agg(DISTINCT m.user_id), '{}') INTO v_recipients
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'recipients') = 'array' THEN p_data->'recipients' ELSE '[]'::jsonb END) x
    JOIN public.tenant_members m ON m.tenant_id = p_tenant AND m.user_id::text = x;
  IF cardinality(v_recipients) = 0 THEN RAISE EXCEPTION 'Choose at least one person to send it to'; END IF;
  IF cardinality(v_recipients) > 50 THEN RAISE EXCEPTION 'Send to 50 people or fewer'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO analytics.report_schedules (tenant_id, name, target, report_id, dashboard_id, period, frequency, weekday, month_day,
      send_time, timezone, recipients, format, active, created_by)
    VALUES (p_tenant, v_name, v_target, v_report, v_dash, v_period, v_freq, v_weekday, v_month_day, v_time, v_tz, v_recipients, v_format, v_active, auth.uid())
    RETURNING * INTO s;
  ELSE
    SELECT * INTO s FROM analytics.report_schedules WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    IF s.created_by IS DISTINCT FROM auth.uid() AND r NOT IN ('owner', 'admin') THEN
      RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can change it';
    END IF;
    UPDATE analytics.report_schedules SET name = v_name, target = v_target, report_id = v_report, dashboard_id = v_dash, period = v_period,
      frequency = v_freq, weekday = v_weekday, month_day = v_month_day, send_time = v_time, timezone = v_tz, recipients = v_recipients,
      format = v_format, active = v_active, updated_at = now()
    WHERE id = s.id RETURNING * INTO s;
  END IF;
  UPDATE analytics.report_schedules
     SET next_run_at = CASE WHEN active THEN analytics.next_run(frequency, weekday, month_day, send_time, timezone, now()) END
   WHERE id = s.id RETURNING * INTO s;
  RETURN analytics.schedule_json(p_tenant, s);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.delete_schedule(p_tenant UUID, p_schedule UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r TEXT := analytics.require_role(p_tenant);
  s analytics.report_schedules;
BEGIN
  SELECT * INTO s FROM analytics.report_schedules WHERE id = p_schedule AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r = 'viewer' OR (s.created_by IS DISTINCT FROM auth.uid() AND r NOT IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can delete it';
  END IF;
  DELETE FROM analytics.report_schedules WHERE id = s.id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION analytics.schedule_runs(p_tenant UUID, p_schedule UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM analytics.require_role(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(r) - 'request_ids' - 'tenant_id' ORDER BY r.started_at DESC)
    FROM (SELECT * FROM analytics.schedule_runs WHERE tenant_id = p_tenant AND schedule_id = p_schedule ORDER BY started_at DESC LIMIT 30) r), '[]'::jsonb);
END;
$$;

-- Wakes our server to build and send due schedules
CREATE OR REPLACE FUNCTION analytics.wake_sender()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/analytics/schedules/run',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

-- "Send now": the next pass sends it straight away, outside the usual times
CREATE OR REPLACE FUNCTION analytics.send_schedule_now(p_tenant UUID, p_schedule UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r TEXT := analytics.require_role(p_tenant);
  s analytics.report_schedules;
BEGIN
  SELECT * INTO s FROM analytics.report_schedules WHERE id = p_schedule AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r = 'viewer' OR (s.created_by IS DISTINCT FROM auth.uid() AND r NOT IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can send it';
  END IF;
  IF EXISTS (SELECT 1 FROM analytics.schedule_runs WHERE schedule_id = s.id AND status IN ('running', 'sending') AND started_at > now() - interval '15 minutes') THEN
    RAISE EXCEPTION 'This one is already on its way';
  END IF;
  IF EXISTS (SELECT 1 FROM analytics.schedule_runs WHERE schedule_id = s.id AND manual AND started_at > now() - interval '2 minutes') THEN
    RAISE EXCEPTION 'It was just sent. Give it a couple of minutes';
  END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    INSERT INTO analytics.schedule_runs (tenant_id, schedule_id, manual, status, finished_at, error)
    VALUES (p_tenant, s.id, true, 'skipped', now(), 'Emails aren''t sent from the demo company');
    RETURN jsonb_build_object('success', true, 'skipped', true);
  END IF;
  INSERT INTO analytics.schedule_runs (tenant_id, schedule_id, manual) VALUES (p_tenant, s.id, true);
  PERFORM analytics.wake_sender();
  RETURN jsonb_build_object('success', true);
END;
$$;

-- Records what the email service said for runs that were handed over
CREATE OR REPLACE FUNCTION analytics.collect_runs()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  n INT := 0;
BEGIN
  UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = 'The report couldn''t be built in time'
   WHERE status = 'running' AND started_at < now() - interval '15 minutes';
  FOR r IN
    SELECT g.id, g.sent_at, g.recipients, cardinality(g.request_ids) AS asked,
      count(h.id) FILTER (WHERE h.status_code BETWEEN 200 AND 299) AS ok,
      count(h.id) FILTER (WHERE h.status_code IS NOT NULL OR h.timed_out OR h.error_msg IS NOT NULL) AS answered,
      max(left(coalesce(CASE WHEN h.status_code NOT BETWEEN 200 AND 299 THEN 'The email service answered ' || h.status_code || ': ' || h.content END, h.error_msg), 300)) AS err
    FROM analytics.schedule_runs g
    LEFT JOIN net._http_response h ON h.id = ANY (g.request_ids)
    WHERE g.status = 'sending'
    GROUP BY g.id
  LOOP
    IF r.answered >= r.asked OR r.sent_at < now() - interval '30 minutes' THEN
      UPDATE analytics.schedule_runs SET delivered = r.ok, finished_at = now(),
        status = CASE WHEN r.ok >= r.recipients THEN 'sent' WHEN r.ok > 0 THEN 'partial' ELSE 'failed' END,
        error = CASE WHEN r.ok >= r.recipients THEN NULL ELSE coalesce(r.err, 'No answer from the email service') END
      WHERE id = r.id;
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END;
$$;

-- pg_cron, every 5 minutes
CREATE OR REPLACE FUNCTION analytics.schedules_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM analytics.collect_runs();
  IF NOT EXISTS (SELECT 1 FROM analytics.report_schedules WHERE active AND next_run_at <= now())
     AND NOT EXISTS (SELECT 1 FROM analytics.schedule_runs WHERE status = 'running' AND started_at > now() - interval '15 minutes') THEN
    RETURN false;
  END IF;
  RETURN analytics.wake_sender();
END;
$$;

CREATE OR REPLACE FUNCTION analytics.check_key(p_key TEXT)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR p_key IS NULL OR p_key <> k THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
END;
$$;

-- Server: claims what is due. Every claimed schedule gets a run row and its next time.
CREATE OR REPLACE FUNCTION planning.report_srv_due(p_key TEXT, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s RECORD;
  out JSONB := '[]'::jsonb;
BEGIN
  PERFORM analytics.check_key(p_key);
  PERFORM analytics.collect_runs();
  FOR s IN
    SELECT * FROM analytics.report_schedules WHERE active AND next_run_at <= now()
    ORDER BY next_run_at LIMIT least(greatest(coalesce(p_limit, 20), 1), 50) FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE analytics.report_schedules SET last_run_at = now(),
      next_run_at = analytics.next_run(s.frequency, s.weekday, s.month_day, s.send_time, s.timezone, greatest(now(), s.next_run_at))
     WHERE id = s.id;
    IF coalesce(demo.is_demo_tenant(s.tenant_id), false) THEN
      INSERT INTO analytics.schedule_runs (tenant_id, schedule_id, status, finished_at, error)
      VALUES (s.tenant_id, s.id, 'skipped', now(), 'Emails aren''t sent from the demo company');
      CONTINUE;
    END IF;
    INSERT INTO analytics.schedule_runs (tenant_id, schedule_id) VALUES (s.tenant_id, s.id);
  END LOOP;
  -- Runs waiting to be built (new ones above and "Send now" ones)
  SELECT coalesce(jsonb_agg(jsonb_build_object('run', r.id, 'tenant', r.tenant_id) ORDER BY r.started_at), '[]'::jsonb) INTO out
    FROM analytics.schedule_runs r WHERE r.status = 'running' AND r.started_at > now() - interval '15 minutes';
  RETURN out;
END;
$$;

-- Server: everything the email needs, built as the person who set the schedule up
CREATE OR REPLACE FUNCTION planning.report_srv_render_data(p_key TEXT, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  g analytics.schedule_runs;
  s analytics.report_schedules;
  t RECORD;
  v_items JSONB := '[]'::jsonb;
  v_one JSONB;
  v_recipients JSONB;
  v_title TEXT;
  v_period TEXT;
BEGIN
  PERFORM analytics.check_key(p_key);
  SELECT * INTO g FROM analytics.schedule_runs WHERE id = p_run;
  IF g.id IS NULL OR g.status <> 'running' THEN RETURN NULL; END IF;
  SELECT * INTO s FROM analytics.report_schedules WHERE id = g.schedule_id;
  IF s.created_by IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = s.tenant_id AND user_id = s.created_by) THEN
    UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = 'The person who set this up has left the company. Ask someone to set it up again.' WHERE id = g.id;
    RETURN NULL;
  END IF;

  -- Act as the maker for this transaction only, so their access rules apply
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', s.created_by, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', s.created_by::text, true);
  v_period := CASE WHEN s.period = 'saved' THEN NULL ELSE s.period END;

  BEGIN
    IF s.target = 'report' THEN
      SELECT name INTO v_title FROM analytics.reports WHERE id = s.report_id;
      v_one := analytics.run_source(s.tenant_id, 'report', s.report_id, NULL, '{}'::jsonb, v_period);
      v_items := jsonb_build_array(jsonb_build_object('title', v_title, 'kind', 'table', 'result', v_one));
    ELSE
      SELECT name INTO v_title FROM analytics.dashboards WHERE id = s.dashboard_id;
      FOR t IN SELECT * FROM analytics.dashboard_tiles WHERE dashboard_id = s.dashboard_id ORDER BY position, created_at LOOP
        BEGIN
          v_one := analytics.run_source(s.tenant_id, t.source, t.report_id, t.question, t.params, v_period);
          v_items := v_items || jsonb_build_array(jsonb_build_object('title', t.title, 'kind', t.kind, 'result', v_one));
        EXCEPTION WHEN others THEN
          v_items := v_items || jsonb_build_array(jsonb_build_object('title', t.title, 'kind', t.kind, 'error', SQLERRM));
        END;
      END LOOP;
    END IF;
  EXCEPTION WHEN others THEN
    UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = left(SQLERRM, 300) WHERE id = g.id;
    RETURN NULL;
  END;

  SELECT coalesce(jsonb_agg(jsonb_build_object('email', u.email, 'name', projects.person_name(s.tenant_id, u.id))), '[]'::jsonb) INTO v_recipients
    FROM auth.users u JOIN public.tenant_members m ON m.user_id = u.id AND m.tenant_id = s.tenant_id
   WHERE u.id = ANY (s.recipients) AND u.email IS NOT NULL;

  RETURN jsonb_build_object('run', g.id, 'schedule', s.name, 'title', coalesce(v_title, s.name), 'target', s.target,
    'frequency', s.frequency, 'format', s.format, 'company', (SELECT name FROM public.tenants WHERE id = s.tenant_id),
    'period', s.period, 'items', v_items, 'recipients', v_recipients,
    'link', accounting.app_url() || CASE WHEN s.target = 'dashboard' THEN '/saas/analytics/dashboards?id=' || s.dashboard_id ELSE '/saas/analytics/reports' END);
END;
$$;

-- Server: sends the rendered email to each recipient through Resend (pg_net), like finance reminders
CREATE OR REPLACE FUNCTION planning.report_srv_send(p_key TEXT, p_run UUID, p_subject TEXT, p_html TEXT, p_text TEXT, p_attachments JSONB DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  g analytics.schedule_runs;
  s analytics.report_schedules;
  api_key TEXT := einvoice.get_secret('resend_api_key');
  sender TEXT := einvoice.get_secret('reminder_email_from');
  v_company TEXT;
  v_ids BIGINT[] := '{}';
  u RECORD;
BEGIN
  PERFORM analytics.check_key(p_key);
  SELECT * INTO g FROM analytics.schedule_runs WHERE id = p_run FOR UPDATE;
  IF g.id IS NULL OR g.status <> 'running' THEN RAISE EXCEPTION 'This run was already handled'; END IF;
  SELECT * INTO s FROM analytics.report_schedules WHERE id = g.schedule_id;
  IF api_key IS NULL OR sender IS NULL THEN
    UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = 'Email sending isn''t set up yet' WHERE id = g.id;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  IF length(coalesce(p_html, '')) > 900000 OR (p_attachments IS NOT NULL AND length(p_attachments::text) > 2000000) THEN
    UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = 'The report is too large to email' WHERE id = g.id;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  SELECT name INTO v_company FROM public.tenants WHERE id = s.tenant_id;
  FOR u IN
    SELECT DISTINCT au.email FROM auth.users au JOIN public.tenant_members m ON m.user_id = au.id AND m.tenant_id = s.tenant_id
     WHERE au.id = ANY (s.recipients) AND au.email IS NOT NULL
  LOOP
    v_ids := v_ids || net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object(
        'from', '"' || replace(left(coalesce(v_company, 'Get-ly'), 80), '"', '') || '" <' || sender || '>',
        'to', jsonb_build_array(u.email),
        'subject', left(coalesce(p_subject, s.name), 200),
        'html', p_html,
        'text', p_text,
        'attachments', CASE WHEN jsonb_typeof(p_attachments) = 'array' AND jsonb_array_length(p_attachments) > 0 THEN p_attachments END)),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
      timeout_milliseconds := 10000);
  END LOOP;
  IF cardinality(v_ids) = 0 THEN
    UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = 'None of the people it goes to are in the company any more' WHERE id = g.id;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  UPDATE analytics.schedule_runs SET status = 'sending', recipients = cardinality(v_ids), request_ids = v_ids, sent_at = now() WHERE id = g.id;
  RETURN jsonb_build_object('status', 'sending', 'recipients', cardinality(v_ids));
END;
$$;

CREATE OR REPLACE FUNCTION planning.report_srv_fail(p_key TEXT, p_run UUID, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  UPDATE analytics.schedule_runs SET status = 'failed', finished_at = now(), error = left(coalesce(p_error, 'Something went wrong'), 300)
   WHERE id = p_run AND status = 'running';
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'analytics-schedules') THEN PERFORM cron.unschedule('analytics-schedules'); END IF;
  PERFORM cron.schedule('analytics-schedules', '*/5 * * * *', 'SELECT analytics.schedules_kick()');
END $$;

-- ----------------------------------------------------------------------------------------- workload
CREATE OR REPLACE FUNCTION projects.workload(p_tenant UUID, p_from DATE, p_weeks INT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  manager BOOLEAN := projects.is_manager(p_tenant);
  sees_all BOOLEAN;
  v_from DATE := date_trunc('week', coalesce(p_from, current_date))::date;
  v_weeks INT := least(greatest(coalesce(p_weeks, 8), 1), 26);
  v_to DATE;
BEGIN
  PERFORM projects.require_member(p_tenant);
  v_to := v_from + v_weeks * 7 - 1;
  sees_all := manager OR EXISTS (SELECT 1 FROM projects.projects WHERE tenant_id = p_tenant AND manager_id = auth.uid());

  RETURN (
    WITH people AS (
      SELECT m.user_id, projects.person_name(p_tenant, m.user_id) AS name, projects.weekly_hours(p_tenant, m.user_id) AS weekly
      FROM public.tenant_members m
      WHERE m.tenant_id = p_tenant AND (sees_all OR m.user_id = auth.uid())
    ),
    open_tasks AS (
      SELECT k.id, k.title, k.project_id, p.name AS project_name, p.number AS project_number, k.assignees, k.estimated_hours,
        least(coalesce(k.start_date, k.due_date), coalesce(k.due_date, k.start_date)) AS s,
        greatest(coalesce(k.start_date, k.due_date), coalesce(k.due_date, k.start_date)) AS e
      FROM projects.tasks k JOIN projects.projects p ON p.id = k.project_id
      WHERE k.tenant_id = p_tenant AND k.done_at IS NULL AND coalesce(k.estimated_hours, 0) > 0
        AND cardinality(coalesce(k.assignees, '{}')) > 0 AND coalesce(p.status, '') NOT IN ('done', 'cancelled')
    ),
    -- Working days (Monday to Friday) in each task's span; a span of only weekend days uses those days
    spread AS (
      SELECT t.*, d::date AS day,
        count(*) OVER (PARTITION BY t.id) AS n_days
      FROM open_tasks t
      CROSS JOIN LATERAL generate_series(t.s, t.e, interval '1 day') d
      WHERE t.s IS NOT NULL
        AND (extract(isodow FROM d) <= 5 OR NOT EXISTS (
          SELECT 1 FROM generate_series(t.s, t.e, interval '1 day') w WHERE extract(isodow FROM w) <= 5))
    ),
    per_person AS (
      SELECT a AS user_id, x.id, x.title, x.project_id, x.project_name, x.project_number, x.s, x.e, x.estimated_hours,
        date_trunc('week', x.day)::date AS week,
        sum(x.estimated_hours / cardinality(x.assignees) / x.n_days) AS hours
      FROM spread x CROSS JOIN LATERAL unnest(x.assignees) a
      WHERE x.day BETWEEN v_from AND v_to
      GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
    ),
    weeks AS (SELECT (v_from + i * 7) AS week FROM generate_series(0, v_weeks - 1) i)
    SELECT jsonb_build_object(
      'from', v_from, 'to', v_to, 'weeks', (SELECT jsonb_agg(week ORDER BY week) FROM weeks),
      'is_manager', manager,
      'unscheduled', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'project_id', t.project_id,
          'project_name', t.project_name, 'hours', t.estimated_hours, 'assignees', t.assignees))
        FROM open_tasks t WHERE t.s IS NULL AND (sees_all OR auth.uid() = ANY (t.assignees))), '[]'::jsonb),
      'people', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'user_id', pe.user_id, 'name', pe.name, 'weekly_hours', pe.weekly,
          'is_me', pe.user_id = auth.uid(),
          'weeks', (SELECT jsonb_agg(jsonb_build_object(
              'week', w.week,
              'capacity', round((SELECT coalesce(sum(CASE WHEN extract(isodow FROM d) > 5 OR h.id IS NOT NULL THEN 0
                    ELSE pe.weekly / 5 * CASE projects.leave_on(p_tenant, pe.user_id, d::date) WHEN 'full' THEN 0 WHEN 'half' THEN 0.5 ELSE 1 END END), 0)
                  FROM generate_series(w.week, w.week + 6, interval '1 day') d
                  LEFT JOIN hr.holidays h ON h.tenant_id = p_tenant AND h.holiday_date = d::date), 1),
              'hours', round(coalesce((SELECT sum(pp.hours) FROM per_person pp WHERE pp.user_id = pe.user_id AND pp.week = w.week), 0), 1),
              'tasks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', pp.id, 'title', pp.title, 'project_id', pp.project_id,
                  'project', coalesce(pp.project_number || ' ', '') || pp.project_name, 'hours', round(pp.hours, 1),
                  'start', pp.s, 'due', pp.e, 'estimate', pp.estimated_hours) ORDER BY pp.hours DESC)
                FROM per_person pp WHERE pp.user_id = pe.user_id AND pp.week = w.week), '[]'::jsonb)
            ) ORDER BY w.week) FROM weeks w)
        ) ORDER BY pe.user_id <> auth.uid(), pe.name) FROM people pe), '[]'::jsonb)
    )
  );
END;
$$;

-- Owners and admins change one person's working week without touching their rates
CREATE OR REPLACE FUNCTION projects.set_capacity(p_tenant UUID, p_user UUID, p_hours NUMERIC)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT projects.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change someone''s working week'; END IF;
  IF NOT projects.is_person(p_tenant, p_user) THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  IF p_hours IS NOT NULL AND (p_hours < 0 OR p_hours > 100) THEN RAISE EXCEPTION 'Use a working week from 0 to 100 hours'; END IF;
  INSERT INTO projects.people (tenant_id, user_id, weekly_hours) VALUES (p_tenant, p_user, p_hours)
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET weekly_hours = EXCLUDED.weekly_hours, updated_at = now();
  RETURN jsonb_build_object('success', true, 'weekly_hours', projects.weekly_hours(p_tenant, p_user));
END;
$$;

-- ----------------------------------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION
  analytics.member_role(UUID), analytics.require_role(UUID), analytics.period_dates(TEXT, DATE), analytics.clean_tile_params(JSONB),
  analytics.run_source(UUID, TEXT, UUID, TEXT, JSONB, TEXT), analytics.can_edit_dashboard(UUID, analytics.dashboards),
  analytics.editable_dashboard(UUID, UUID), analytics.next_run(TEXT, INT, INT, TIME, TEXT, TIMESTAMPTZ),
  analytics.schedule_json(UUID, analytics.report_schedules), analytics.wake_sender(), analytics.collect_runs(), analytics.schedules_kick(),
  analytics.check_key(TEXT),
  analytics.list_dashboards(UUID), analytics.get_dashboard(UUID, UUID), analytics.save_dashboard(UUID, UUID, TEXT, BOOLEAN),
  analytics.delete_dashboard(UUID, UUID), analytics.save_tile(UUID, UUID, UUID, JSONB), analytics.delete_tile(UUID, UUID),
  analytics.reorder_tiles(UUID, UUID, UUID[]), analytics.run_tile(UUID, UUID), analytics.preview_tile(UUID, JSONB),
  analytics.list_schedules(UUID), analytics.save_schedule(UUID, UUID, JSONB), analytics.delete_schedule(UUID, UUID),
  analytics.schedule_runs(UUID, UUID), analytics.send_schedule_now(UUID, UUID),
  planning.report_srv_due(TEXT, INT), planning.report_srv_render_data(TEXT, UUID), planning.report_srv_send(TEXT, UUID, TEXT, TEXT, TEXT, JSONB), planning.report_srv_fail(TEXT, UUID, TEXT),
  projects.workload(UUID, DATE, INT), projects.set_capacity(UUID, UUID, NUMERIC)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  analytics.list_dashboards(UUID), analytics.get_dashboard(UUID, UUID), analytics.save_dashboard(UUID, UUID, TEXT, BOOLEAN),
  analytics.delete_dashboard(UUID, UUID), analytics.save_tile(UUID, UUID, UUID, JSONB), analytics.delete_tile(UUID, UUID),
  analytics.reorder_tiles(UUID, UUID, UUID[]), analytics.run_tile(UUID, UUID), analytics.preview_tile(UUID, JSONB),
  analytics.list_schedules(UUID), analytics.save_schedule(UUID, UUID, JSONB), analytics.delete_schedule(UUID, UUID),
  analytics.schedule_runs(UUID, UUID), analytics.send_schedule_now(UUID, UUID),
  projects.workload(UUID, DATE, INT), projects.set_capacity(UUID, UUID, NUMERIC)
TO authenticated;

-- The server routes call these with no one signed in; each refuses to run without the server key
GRANT EXECUTE ON FUNCTION planning.report_srv_due(TEXT, INT), planning.report_srv_render_data(TEXT, UUID),
  planning.report_srv_send(TEXT, UUID, TEXT, TEXT, TEXT, JSONB), planning.report_srv_fail(TEXT, UUID, TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
