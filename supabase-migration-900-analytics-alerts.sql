-- 900: Analytics threshold alerts ("tell me when margin drops below 30%").
-- A rule watches one number that already exists: a measure from the KPI registry (core.kpi_measures, migrations
-- 449-453, run through core.kpi_run) or a dashboard tile (analytics.run_source, the same call the tile makes). No new
-- metric queries here. A tile's single number is read the same way frontend/lib/dashboardTiles.ts shape() reads it.
--
-- Comparison: below / above a threshold, or a change of at least X% against the reading taken one day, week or month
-- earlier (the previous period; each check stores its reading in analytics.alert_events, so the baseline is a real
-- earlier value of the same number). Checks run hourly or daily (at a time in a time zone, via analytics.next_run).
-- After a rule fires it stays quiet for quiet_hours even if the number is still past the line.
--
-- Delivery uses the existing paths: the bell is crm.notifications (its a_notification_route trigger applies each
-- person's notification preferences), email is core.notification_outbox (sent by core.notification_email_tick).
-- Email respects a person who turned email off for "Assistant and connections" (category system, where /saas/analytics
-- links land).
--
-- Access: the number is worked out as the person who made the rule. Each recipient is checked as themselves before
-- anything is sent: they must be in the company, pass analytics.view, and
--   * KPI measure: pass <module>.view for every module whose tables the measure reads (access.module_of on the
--     measure function's source, so payroll measures need payroll.view);
--   * tile: see the dashboard (shared or theirs) and get the same number when the tile runs as them.
-- Anyone who fails is skipped and the reason is kept in the history. Rule lists and history hide values from people
-- who can't see the metric.
-- pg_safeupdate: every UPDATE and DELETE has a WHERE.

CREATE TABLE IF NOT EXISTS analytics.alert_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  metric_kind text NOT NULL CHECK (metric_kind IN ('kpi', 'tile')),
  measure text REFERENCES core.kpi_measures(key) ON DELETE SET NULL,
  tile_id uuid REFERENCES analytics.dashboard_tiles(id) ON DELETE SET NULL,
  period text NOT NULL DEFAULT 'saved' CHECK (period IN ('saved', 'month', 'last_month', 'quarter', 'year', '12')),
  comparison text NOT NULL CHECK (comparison IN ('below', 'above', 'change')),
  threshold numeric NOT NULL,
  change_direction text NOT NULL DEFAULT 'any' CHECK (change_direction IN ('any', 'up', 'down')),
  baseline_period text NOT NULL DEFAULT 'week' CHECK (baseline_period IN ('day', 'week', 'month')),
  frequency text NOT NULL DEFAULT 'daily' CHECK (frequency IN ('hourly', 'daily')),
  check_time time NOT NULL DEFAULT '08:00',
  timezone text NOT NULL DEFAULT 'UTC',
  recipients uuid[] NOT NULL DEFAULT '{}',
  channels text[] NOT NULL DEFAULT '{bell}' CHECK (cardinality(channels) >= 1 AND channels <@ ARRAY['bell', 'email']),
  quiet_hours integer NOT NULL DEFAULT 24 CHECK (quiet_hours BETWEEN 1 AND 720),
  active boolean NOT NULL DEFAULT true,
  next_check_at timestamptz,
  last_checked_at timestamptz,
  last_status text,
  last_fired_at timestamptz,
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (comparison <> 'change' OR threshold > 0)
);
CREATE INDEX IF NOT EXISTS idx_alert_rules_tenant ON analytics.alert_rules (tenant_id);
CREATE INDEX IF NOT EXISTS idx_alert_rules_due ON analytics.alert_rules (next_check_at) WHERE active;

CREATE TABLE IF NOT EXISTS analytics.alert_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id uuid NOT NULL REFERENCES analytics.alert_rules(id) ON DELETE CASCADE,
  checked_at timestamptz NOT NULL DEFAULT now(),
  value numeric,
  baseline numeric,
  status text NOT NULL CHECK (status IN ('fired', 'ok', 'quiet', 'no_value', 'no_baseline', 'error')),
  manual boolean NOT NULL DEFAULT false,
  checked_as uuid,
  notified integer NOT NULL DEFAULT 0,
  recipients jsonb NOT NULL DEFAULT '[]',
  detail text
);
CREATE INDEX IF NOT EXISTS idx_alert_events_rule ON analytics.alert_events (rule_id, checked_at DESC);
CREATE INDEX IF NOT EXISTS idx_alert_events_tenant ON analytics.alert_events (tenant_id, checked_at DESC);

ALTER TABLE analytics.alert_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics.alert_events ENABLE ROW LEVEL SECURITY;
-- No direct table reads: access.apply_view_policies adds an analytics.view policy, which would show tile values to
-- people who can't see them. Every read goes through the RPCs below, which hide values.
REVOKE ALL ON analytics.alert_rules, analytics.alert_events FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS member_rows ON analytics.alert_rules;
CREATE POLICY member_rows ON analytics.alert_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()))
    AND (created_by = (SELECT auth.uid()) OR (SELECT auth.uid()) = ANY (recipients)));
DROP POLICY IF EXISTS member_rows ON analytics.alert_events;
CREATE POLICY member_rows ON analytics.alert_events FOR SELECT TO authenticated
  USING (rule_id IN (SELECT r.id FROM analytics.alert_rules r WHERE r.created_by = (SELECT auth.uid())));

-- Helpers ---------------------------------------------------------------------------------------------

-- Act as another person for the rest of this transaction (auth.uid() and the Access Brain read these settings).
CREATE OR REPLACE FUNCTION analytics.alert_act_as(p_user uuid, p_claims text DEFAULT NULL)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  PERFORM set_config('request.jwt.claims', coalesce(p_claims,
    CASE WHEN p_user IS NULL THEN '' ELSE jsonb_build_object('sub', p_user, 'role', 'authenticated')::text END), true);
END $$;

-- Can the current auth.uid() view this permission key? A deny rule says no; an extra allow says yes; otherwise the
-- base role decides (access.base_grants), so a viewer does not see payroll.
CREATE OR REPLACE FUNCTION analytics.alert_can_view(p_tenant uuid, p_key text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE g text; v_role text := access.base_role(p_tenant, (SELECT auth.uid()));
BEGIN
  IF v_role IS NULL THEN RETURN false; END IF;
  g := access.gate(p_tenant, p_key);
  IF g = 'deny' THEN RETURN false; END IF;
  IF g = 'allow' THEN RETURN true; END IF;
  RETURN EXISTS (SELECT 1 FROM access.base_grants(v_role) b WHERE b.effect = 'allow' AND access.matches(b.perm_key, p_key))
     AND NOT EXISTS (SELECT 1 FROM access.base_grants(v_role) b WHERE b.effect = 'deny' AND access.matches(b.perm_key, p_key));
END $$;

-- The modules a KPI measure reads, from its function source (schema.table references mapped by access.module_of).
CREATE OR REPLACE FUNCTION analytics.alert_measure_modules(p_fn text)
 RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(array_agg(DISTINCT mod ORDER BY mod), '{}')
  FROM (SELECT access.module_of(x[1], x[2]) AS mod
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace,
             regexp_matches(p.prosrc, '([a-z_]+)\.([a-z_]+)', 'g') x
        WHERE n.nspname = 'core' AND p.proname = p_fn
          AND x[1] IN (SELECT nspname FROM pg_namespace)) s
  WHERE mod IS NOT NULL AND EXISTS (SELECT 1 FROM access.permissions ap WHERE ap.key = mod || '.view');
$$;

-- One number from a tile, as the current auth.uid(). Mirrors shape() in frontend/lib/dashboardTiles.ts.
CREATE OR REPLACE FUNCTION analytics.alert_tile_value(p_tenant uuid, p_tile uuid, p_period text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t analytics.dashboard_tiles; res jsonb; d jsonb; v numeric; k text; vcol text; sm jsonb;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT x.* INTO t FROM analytics.dashboard_tiles x JOIN analytics.dashboards db ON db.id = x.dashboard_id
   WHERE x.id = p_tile AND x.tenant_id = p_tenant AND (db.shared OR db.created_by = (SELECT auth.uid()));
  IF t.id IS NULL THEN RAISE EXCEPTION 'This tile was deleted or is on a dashboard you can''t open'; END IF;
  res := analytics.run_source(p_tenant, t.source, t.report_id, t.question, t.params, p_period);
  d := res->'data';
  IF res->>'type' = 'report' THEN
    v := nullif(d #>> '{result,total,value}', '')::numeric;
    RETURN jsonb_build_object('value', v, 'money', coalesce((d->>'money')::boolean, false), 'currency', d->>'currency');
  END IF;
  sm := coalesce(d->'summary', '{}');
  SELECT key INTO k FROM unnest(ARRAY['total', 'value', 'cash', 'revenue', 'profit', 'weighted', 'runway_months']) WITH ORDINALITY u(key, n)
   WHERE jsonb_typeof(sm->key) = 'number' OR (sm->>key) ~ '^-?[0-9]+(\.[0-9]+)?$' ORDER BY n LIMIT 1;
  IF k IS NULL THEN
    SELECT e.key INTO k FROM jsonb_each(sm) e WHERE jsonb_typeof(e.value) = 'number' OR (e.value #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$' LIMIT 1;
  END IF;
  IF k IS NOT NULL THEN
    v := (sm->>k)::numeric;
    RETURN jsonb_build_object('value', v, 'money', k !~ '(months|count|items|invoices|bills|deals|periods)', 'currency', d->>'base');
  END IF;
  SELECT c->>'key' INTO vcol FROM jsonb_array_elements(coalesce(d->'columns', '[]')) WITH ORDINALITY c(c, n)
   ORDER BY (c->>'kind' = 'money') DESC, (c->>'kind' IN ('number', 'int', 'percent', 'hours')) DESC, n LIMIT 1;
  IF vcol IS NOT NULL AND EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(d->'columns', '[]')) c
      WHERE c->>'key' = vcol AND c->>'kind' IN ('money', 'number', 'int', 'percent', 'hours')) THEN
    SELECT coalesce(sum(CASE WHEN (r->>vcol) ~ '^-?[0-9]+(\.[0-9]+)?$' THEN (r->>vcol)::numeric ELSE 0 END), 0) INTO v
      FROM jsonb_array_elements(coalesce(d->'rows', '[]')) r;
    RETURN jsonb_build_object('value', v, 'money', EXISTS (SELECT 1 FROM jsonb_array_elements(d->'columns') c WHERE c->>'key' = vcol AND c->>'kind' = 'money'), 'currency', d->>'base');
  END IF;
  RETURN jsonb_build_object('value', jsonb_array_length(coalesce(d->'rows', '[]')), 'money', false, 'currency', d->>'base');
END $$;

-- What the rule watches, for lists and messages.
CREATE OR REPLACE FUNCTION analytics.alert_metric(r analytics.alert_rules)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT CASE WHEN r.metric_kind = 'kpi' THEN
    (SELECT jsonb_build_object('label', coalesce(m.label, 'A measure that was removed'), 'unit', coalesce(m.unit, 'number'),
       'period', m.period, 'higher_is_better', m.higher_is_better, 'missing', m.key IS NULL)
     FROM (SELECT 1) one LEFT JOIN core.kpi_measures m ON m.key = r.measure)
  ELSE
    (SELECT jsonb_build_object('label', coalesce(t.title, 'A tile that was deleted'), 'unit', 'number',
       'period', CASE r.period WHEN 'saved' THEN 'As saved on the tile' WHEN 'month' THEN 'This month' WHEN 'last_month' THEN 'Last month'
         WHEN 'quarter' THEN 'This quarter' WHEN 'year' THEN 'This year' ELSE 'Last 12 months' END,
       'dashboard', db.name, 'dashboard_id', db.id, 'missing', t.id IS NULL)
     FROM (SELECT 1) one LEFT JOIN analytics.dashboard_tiles t ON t.id = r.tile_id
       LEFT JOIN analytics.dashboards db ON db.id = t.dashboard_id)
  END;
$$;

CREATE OR REPLACE FUNCTION analytics.alert_fmt(p_value numeric, p_unit text, p_currency text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT CASE
    WHEN p_value IS NULL THEN 'no number'
    WHEN p_unit = 'percent' THEN trim(to_char(round(p_value, 1), 'FM999,999,990.0')) || '%'
    WHEN p_unit = 'money' THEN coalesce(nullif(p_currency, '') || ' ', '') || trim(to_char(round(p_value, 2), 'FM999,999,999,990.00'))
    WHEN p_unit IN ('days', 'hours', 'minutes') THEN trim(to_char(round(p_value, 1), 'FM999,999,990.0')) || ' ' || p_unit
    ELSE trim(to_char(round(p_value, 2), 'FM999,999,999,990.##'))
  END;
$$;

-- Can the current auth.uid() see this rule's metric? NULL when yes, otherwise a plain reason.
-- For a tile the value has to be worked out as them, which the caller does.
CREATE OR REPLACE FUNCTION analytics.alert_blocker(r analytics.alert_rules)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE mod text; fn text; db analytics.dashboards;
BEGIN
  IF access.base_role(r.tenant_id, (SELECT auth.uid())) IS NULL THEN RETURN 'Not in this company any more'; END IF;
  IF NOT analytics.alert_can_view(r.tenant_id, 'analytics.view') THEN RETURN 'Can''t open analytics'; END IF;
  IF r.metric_kind = 'kpi' THEN
    SELECT m.fn INTO fn FROM core.kpi_measures m WHERE m.key = r.measure;
    IF fn IS NULL THEN RETURN 'The measure was removed'; END IF;
    FOREACH mod IN ARRAY analytics.alert_measure_modules(fn) LOOP
      IF NOT analytics.alert_can_view(r.tenant_id, mod || '.view') THEN
        RETURN 'Can''t see ' || coalesce((SELECT initcap(mod)), mod) || ' numbers';
      END IF;
    END LOOP;
    RETURN NULL;
  END IF;
  SELECT d.* INTO db FROM analytics.dashboard_tiles t JOIN analytics.dashboards d ON d.id = t.dashboard_id
   WHERE t.id = r.tile_id AND t.tenant_id = r.tenant_id;
  IF db.id IS NULL THEN RETURN 'The tile was deleted'; END IF;
  IF NOT (db.shared OR db.created_by = (SELECT auth.uid())) THEN RETURN 'Can''t open the dashboard this tile is on'; END IF;
  RETURN NULL;
END $$;

-- The number as the current auth.uid(): {value, money, currency} or {error}.
CREATE OR REPLACE FUNCTION analytics.alert_read(r analytics.alert_rules)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE fn text; v numeric;
BEGIN
  IF r.metric_kind = 'kpi' THEN
    SELECT m.fn INTO fn FROM core.kpi_measures m WHERE m.key = r.measure;
    IF fn IS NULL THEN RETURN jsonb_build_object('error', 'The measure was removed'); END IF;
    v := core.kpi_run(r.tenant_id, fn);
    RETURN jsonb_build_object('value', v, 'money', false);
  END IF;
  RETURN analytics.alert_tile_value(r.tenant_id, r.tile_id, r.period);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('error', SQLERRM);
END $$;

CREATE OR REPLACE FUNCTION analytics.alert_next_check(r analytics.alert_rules, p_after timestamptz)
 RETURNS timestamptz LANGUAGE sql STABLE SET search_path TO ''
AS $$
  SELECT CASE WHEN r.frequency = 'hourly' THEN date_trunc('hour', p_after) + interval '1 hour'
    ELSE analytics.next_run('daily', 1, 1, r.check_time, r.timezone, p_after) END;
$$;

-- Check one rule. Works the number out as p_as (the rule's maker for scheduled checks, the caller for Test now),
-- records the reading, and on a scheduled check that fires outside its quiet period tells each recipient who can
-- see the number. A test never notifies anyone and never starts the quiet period.
CREATE OR REPLACE FUNCTION analytics.alert_evaluate(p_rule uuid, p_as uuid, p_manual boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  r analytics.alert_rules;
  old_sub text := current_setting('request.jwt.claim.sub', true);
  old_claims text := current_setting('request.jwt.claims', true);
  metric jsonb; got jsonb; mine jsonb; v numeric; b numeric; pct numeric; hit boolean := false;
  status text; detail text; why text; unit text; cur text; title text; body text; link text;
  u uuid; outcome jsonb := '[]'; sent int := 0; ev uuid := gen_random_uuid(); quiet_until timestamptz;
  v_email text;
BEGIN
  SELECT * INTO r FROM analytics.alert_rules WHERE id = p_rule;
  IF r.id IS NULL THEN RETURN NULL; END IF;
  metric := analytics.alert_metric(r);
  unit := coalesce(metric->>'unit', 'number');
  SELECT s.base_currency INTO cur FROM accounting.settings s WHERE s.tenant_id = r.tenant_id;

  PERFORM analytics.alert_act_as(p_as);
  why := analytics.alert_blocker(r);
  IF why IS NOT NULL THEN
    status := 'error'; detail := CASE WHEN p_manual THEN 'You: ' ELSE 'The person who set this up: ' END || lower(left(why, 1)) || substr(why, 2);
  ELSE
    got := analytics.alert_read(r);
    IF got ? 'error' THEN status := 'error'; detail := left(got->>'error', 300);
    ELSE
      v := nullif(got->>'value', '')::numeric;
      IF r.metric_kind = 'tile' THEN
        unit := CASE WHEN coalesce((got->>'money')::boolean, false) THEN 'money' ELSE 'number' END;
        cur := coalesce(nullif(got->>'currency', ''), cur);
      END IF;
    END IF;
  END IF;

  IF status IS NULL THEN
    IF v IS NULL THEN status := 'no_value'; detail := 'There was no number to check (nothing to divide by yet, or no data)';
    ELSIF r.comparison = 'change' THEN
      SELECT e.value INTO b FROM analytics.alert_events e
       WHERE e.rule_id = r.id AND e.value IS NOT NULL
         AND e.checked_at <= now() - CASE r.baseline_period WHEN 'day' THEN interval '1 day' WHEN 'week' THEN interval '7 days' ELSE interval '1 month' END
         AND e.checked_at > now() - 2 * CASE r.baseline_period WHEN 'day' THEN interval '1 day' WHEN 'week' THEN interval '7 days' ELSE interval '1 month' END
       ORDER BY e.checked_at DESC LIMIT 1;
      IF b IS NULL THEN status := 'no_baseline'; detail := 'Waiting for a reading from a ' || r.baseline_period || ' ago to compare with';
      ELSIF b = 0 THEN status := 'no_baseline'; detail := 'The earlier reading was zero, so there is no percentage change';
      ELSE
        pct := round((v - b) * 100 / abs(b), 1);
        hit := CASE r.change_direction WHEN 'up' THEN pct >= r.threshold WHEN 'down' THEN -pct >= r.threshold ELSE abs(pct) >= r.threshold END;
      END IF;
    ELSE
      hit := CASE WHEN r.comparison = 'below' THEN v < r.threshold ELSE v > r.threshold END;
    END IF;
  END IF;

  IF status IS NULL THEN
    quiet_until := r.last_fired_at + make_interval(hours => r.quiet_hours);
    IF NOT hit THEN status := 'ok';
    ELSIF quiet_until > now() THEN status := 'quiet'; detail := 'Past the line, but quiet until ' || to_char(quiet_until AT TIME ZONE r.timezone, 'FMDy DD Mon HH24:MI');
    ELSE status := 'fired';
    END IF;
  END IF;

  IF status = 'fired' OR status = 'quiet' THEN
    title := left(r.name || ': ' || (metric->>'label') || ' is ' || analytics.alert_fmt(v, unit, cur), 200);
    body := CASE r.comparison
      WHEN 'below' THEN 'That is below your line of ' || analytics.alert_fmt(r.threshold, unit, cur) || '.'
      WHEN 'above' THEN 'That is above your line of ' || analytics.alert_fmt(r.threshold, unit, cur) || '.'
      ELSE 'That is ' || CASE WHEN pct >= 0 THEN 'up ' ELSE 'down ' END || trim(to_char(abs(pct), 'FM999,999,990.0')) || '% on a ' || r.baseline_period
        || ' ago (' || analytics.alert_fmt(b, unit, cur) || '), past your ' || trim(to_char(r.threshold, 'FM999,990.##')) || '% line.' END
      || coalesce(' Period: ' || lower(metric->>'period') || '.', '')
      || ' You won''t hear about this rule again for ' || r.quiet_hours || CASE WHEN r.quiet_hours = 1 THEN ' hour.' ELSE ' hours.' END;
    detail := coalesce(detail, body);
  END IF;

  -- Who would get it, each checked as themselves.
  IF status IN ('fired', 'quiet', 'ok', 'no_baseline', 'no_value') THEN
    FOREACH u IN ARRAY r.recipients LOOP
      PERFORM analytics.alert_act_as(u);
      why := analytics.alert_blocker(r);
      IF why IS NULL AND r.metric_kind = 'tile' THEN
        mine := analytics.alert_read(r);
        IF mine ? 'error' THEN why := 'Can''t run this tile';
        ELSIF (nullif(mine->>'value', '')::numeric) IS DISTINCT FROM v THEN why := 'Sees a different number on this tile';
        END IF;
      END IF;
      IF why IS NOT NULL THEN
        outcome := outcome || jsonb_build_object('user_id', u, 'outcome', 'skipped', 'reason', why);
      ELSIF status = 'fired' AND NOT p_manual THEN
        link := '/saas/analytics/alerts?rule=' || r.id;
        IF 'bell' = ANY (r.channels) THEN
          INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          VALUES (r.tenant_id, u, title, body, link, 'analytics-alert:' || ev, 'system')
          ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
        END IF;
        IF 'email' = ANY (r.channels) THEN
          SELECT p.email INTO v_email FROM core.notification_prefs p WHERE p.tenant_id = r.tenant_id AND p.user_id = u AND p.category = 'system';
          IF coalesce(v_email, 'instant') <> 'off' THEN
            INSERT INTO core.notification_outbox (tenant_id, user_id, category, mode, title, body, link, dedupe_key)
            VALUES (r.tenant_id, u, 'system', CASE WHEN v_email = 'daily' THEN 'daily' ELSE 'instant' END, title, left(body, 1000), link, 'analytics-alert:' || ev)
            ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
          END IF;
          v_email := NULL;
        END IF;
        sent := sent + 1;
        outcome := outcome || jsonb_build_object('user_id', u, 'outcome', 'sent');
      ELSE
        outcome := outcome || jsonb_build_object('user_id', u, 'outcome', CASE WHEN status = 'fired' THEN 'would_get' ELSE 'can_see' END);
      END IF;
    END LOOP;
  END IF;

  PERFORM analytics.alert_act_as(nullif(old_sub, '')::uuid, old_claims);

  INSERT INTO analytics.alert_events (id, tenant_id, rule_id, value, baseline, status, manual, checked_as, notified, recipients, detail)
  VALUES (ev, r.tenant_id, r.id, v, b, status, p_manual, p_as, sent, outcome, left(detail, 500));

  IF NOT p_manual THEN
    UPDATE analytics.alert_rules SET last_checked_at = now(), last_status = status,
      last_fired_at = CASE WHEN status = 'fired' THEN now() ELSE last_fired_at END,
      next_check_at = analytics.alert_next_check(r, now())
    WHERE id = r.id;
  END IF;

  RETURN jsonb_build_object('event', ev, 'status', status, 'value', v, 'baseline', b, 'change_pct', pct, 'unit', unit,
    'currency', cur, 'detail', detail, 'notified', sent, 'manual', p_manual, 'recipients', outcome);
EXCEPTION WHEN OTHERS THEN
  PERFORM analytics.alert_act_as(nullif(old_sub, '')::uuid, old_claims);
  RAISE;
END $$;

-- Cron: every rule that is due, plus a tidy of old history.
CREATE OR REPLACE FUNCTION analytics.alerts_tick()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; n int := 0; fired int := 0; res jsonb;
BEGIN
  FOR r IN SELECT id, created_by FROM analytics.alert_rules WHERE active AND next_check_at <= now() ORDER BY next_check_at LIMIT 200 LOOP
    BEGIN
      res := analytics.alert_evaluate(r.id, r.created_by, false);
      n := n + 1;
      IF res->>'status' = 'fired' THEN fired := fired + 1; END IF;
    EXCEPTION WHEN OTHERS THEN
      UPDATE analytics.alert_rules SET last_checked_at = now(), last_status = 'error', next_check_at = now() + interval '1 hour' WHERE id = r.id;
      INSERT INTO analytics.alert_events (tenant_id, rule_id, status, detail, checked_as)
      SELECT tenant_id, id, 'error', left(SQLERRM, 500), created_by FROM analytics.alert_rules WHERE id = r.id;
    END;
  END LOOP;
  DELETE FROM analytics.alert_events WHERE checked_at < now() - interval '120 days';
  RETURN jsonb_build_object('checked', n, 'fired', fired);
END $$;

-- RPCs -----------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION analytics.alert_can_edit(p_tenant uuid, r analytics.alert_rules)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(analytics.member_role(p_tenant), 'viewer') <> 'viewer'
     AND access.gate(p_tenant, 'analytics.edit') <> 'deny'
     AND (r.created_by = (SELECT auth.uid()) OR analytics.member_role(p_tenant) IN ('owner', 'admin'));
$$;

CREATE OR REPLACE FUNCTION analytics.alert_rule_json(p_tenant uuid, r analytics.alert_rules)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE last analytics.alert_events; visible boolean; metric jsonb := analytics.alert_metric(r);
BEGIN
  SELECT * INTO last FROM analytics.alert_events WHERE rule_id = r.id ORDER BY checked_at DESC LIMIT 1;
  visible := analytics.alert_blocker(r) IS NULL
    AND (r.metric_kind = 'kpi' OR r.created_by = (SELECT auth.uid())
      OR coalesce(last.recipients @> jsonb_build_array(jsonb_build_object('user_id', (SELECT auth.uid()))), false));
  RETURN jsonb_build_object('id', r.id, 'name', r.name, 'metric_kind', r.metric_kind, 'measure', r.measure, 'tile_id', r.tile_id,
    'metric', metric, 'period', r.period, 'comparison', r.comparison, 'threshold', r.threshold,
    'change_direction', r.change_direction, 'baseline_period', r.baseline_period, 'frequency', r.frequency,
    'check_time', to_char(r.check_time, 'HH24:MI'), 'timezone', r.timezone, 'recipients', to_jsonb(r.recipients),
    'recipient_names', coalesce((SELECT jsonb_agg(projects.person_name(p_tenant, x) ORDER BY projects.person_name(p_tenant, x)) FROM unnest(r.recipients) x), '[]'),
    'channels', to_jsonb(r.channels), 'quiet_hours', r.quiet_hours, 'active', r.active, 'next_check_at', r.next_check_at,
    'last_checked_at', r.last_checked_at, 'last_status', r.last_status, 'last_fired_at', r.last_fired_at,
    'last_value', CASE WHEN visible THEN last.value END, 'value_hidden', NOT visible AND last.value IS NOT NULL,
    'quiet_until', CASE WHEN r.last_fired_at + make_interval(hours => r.quiet_hours) > now() THEN r.last_fired_at + make_interval(hours => r.quiet_hours) END,
    'created_by_name', projects.person_name(p_tenant, r.created_by), 'can_edit', analytics.alert_can_edit(p_tenant, r));
END $$;

CREATE OR REPLACE FUNCTION analytics.list_alerts(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_role text := analytics.require_role(p_tenant); v_pack jsonb; v_code text;
BEGIN
  IF NOT analytics.alert_can_view(p_tenant, 'analytics.view') THEN RAISE EXCEPTION 'You don''t have access to analytics'; END IF;
  SELECT i.pack, i.code INTO v_pack, v_code FROM core.tenant_industry t JOIN accounting.industry_packs i ON i.code = t.code WHERE t.tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'can_create', v_role <> 'viewer' AND access.gate(p_tenant, 'analytics.edit') <> 'deny',
    'email_ready', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key') AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from'),
    'rules', coalesce((SELECT jsonb_agg(analytics.alert_rule_json(p_tenant, r) ORDER BY lower(r.name))
      FROM analytics.alert_rules r WHERE r.tenant_id = p_tenant AND analytics.alert_blocker(r) IS NULL), '[]'),
    'hidden_rules', (SELECT count(*) FROM analytics.alert_rules r WHERE r.tenant_id = p_tenant AND analytics.alert_blocker(r) IS NOT NULL),
    'team', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', projects.person_name(p_tenant, m.user_id), 'email', u.email, 'role', m.role)
        ORDER BY projects.person_name(p_tenant, m.user_id))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'),
    'measures', coalesce((SELECT jsonb_agg(jsonb_build_object('key', m.key, 'label', m.label, 'unit', m.unit, 'period', m.period,
        'higher_is_better', m.higher_is_better, 'description', m.description, 'in_pack', p.key IS NOT NULL)
        ORDER BY (p.key IS NULL), lower(m.label))
      FROM core.kpi_measures m
      LEFT JOIN (SELECT DISTINCT lm.measure AS key
                 FROM jsonb_array_elements_text(coalesce(v_pack->'kpis', '[]')) k(label)
                 JOIN LATERAL (SELECT x.measure FROM core.kpi_label_map x WHERE x.label_key = lower(btrim(k.label)) AND x.pack IN (v_code, '')
                   ORDER BY x.pack DESC LIMIT 1) lm ON true WHERE lm.measure IS NOT NULL) p ON p.key = m.key), '[]'),
    'tiles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'dashboard', d.name, 'kind', t.kind) ORDER BY lower(d.name), t.position)
      FROM analytics.dashboard_tiles t JOIN analytics.dashboards d ON d.id = t.dashboard_id
      WHERE t.tenant_id = p_tenant AND (d.shared OR d.created_by = (SELECT auth.uid()))), '[]'));
END $$;

CREATE OR REPLACE FUNCTION analytics.save_alert(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_role text := analytics.require_role(p_tenant);
  r analytics.alert_rules; old analytics.alert_rules;
  v_recipients uuid[]; v_channels text[]; u uuid; why text; mine jsonb; ref jsonb;
  old_sub text := current_setting('request.jwt.claim.sub', true);
  old_claims text := current_setting('request.jwt.claims', true);
  me uuid := (SELECT auth.uid());
BEGIN
  IF v_role = 'viewer' OR access.gate(p_tenant, 'analytics.edit') = 'deny' THEN RAISE EXCEPTION 'You can look at alerts but not set them up'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO old FROM analytics.alert_rules WHERE id = p_id AND tenant_id = p_tenant;
    IF old.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT analytics.alert_can_edit(p_tenant, old) THEN RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can change it'; END IF;
    r := old;
  ELSE
    r.id := gen_random_uuid(); r.tenant_id := p_tenant; r.created_by := me; r.created_at := now();
  END IF;

  r.name := btrim(coalesce(p_data->>'name', ''));
  IF r.name = '' THEN RAISE EXCEPTION 'Give the alert a name'; END IF;
  r.metric_kind := coalesce(p_data->>'metric_kind', 'kpi');
  IF r.metric_kind NOT IN ('kpi', 'tile') THEN RAISE EXCEPTION 'Choose what to watch'; END IF;
  r.measure := CASE WHEN r.metric_kind = 'kpi' THEN nullif(p_data->>'measure', '') END;
  r.tile_id := CASE WHEN r.metric_kind = 'tile' THEN nullif(p_data->>'tile_id', '')::uuid END;
  IF r.metric_kind = 'kpi' AND NOT EXISTS (SELECT 1 FROM core.kpi_measures m WHERE m.key = r.measure) THEN RAISE EXCEPTION 'Choose a measure'; END IF;
  IF r.metric_kind = 'tile' AND NOT EXISTS (SELECT 1 FROM analytics.dashboard_tiles t WHERE t.id = r.tile_id AND t.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a tile'; END IF;
  r.period := CASE WHEN r.metric_kind = 'tile' THEN coalesce(nullif(p_data->>'period', ''), 'saved') ELSE 'saved' END;
  r.comparison := coalesce(p_data->>'comparison', 'below');
  IF r.comparison NOT IN ('below', 'above', 'change') THEN RAISE EXCEPTION 'Choose below, above or change'; END IF;
  BEGIN r.threshold := (p_data->>'threshold')::numeric; EXCEPTION WHEN OTHERS THEN r.threshold := NULL; END;
  IF r.threshold IS NULL THEN RAISE EXCEPTION 'Enter the number to compare with'; END IF;
  IF r.comparison = 'change' AND r.threshold <= 0 THEN RAISE EXCEPTION 'Enter a change of more than 0%%'; END IF;
  r.change_direction := coalesce(nullif(p_data->>'change_direction', ''), 'any');
  r.baseline_period := coalesce(nullif(p_data->>'baseline_period', ''), 'week');
  r.frequency := coalesce(nullif(p_data->>'frequency', ''), 'daily');
  r.check_time := coalesce(nullif(p_data->>'check_time', ''), '08:00')::time;
  r.timezone := coalesce(nullif(btrim(p_data->>'timezone'), ''), 'UTC');
  IF NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = r.timezone) THEN RAISE EXCEPTION 'Use a time zone like Europe/London'; END IF;
  BEGIN r.quiet_hours := coalesce((p_data->>'quiet_hours')::int, 24); EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION 'Quiet period must be a whole number of hours'; END;
  IF r.quiet_hours NOT BETWEEN 1 AND 720 THEN RAISE EXCEPTION 'Quiet period must be between 1 hour and 30 days'; END IF;
  r.active := coalesce((p_data->>'active')::boolean, true);
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_channels FROM jsonb_array_elements_text(coalesce(p_data->'channels', '["bell"]')) x WHERE x IN ('bell', 'email');
  IF cardinality(v_channels) = 0 THEN RAISE EXCEPTION 'Pick the bell, email or both'; END IF;
  r.channels := v_channels;
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_recipients FROM jsonb_array_elements_text(coalesce(p_data->'recipients', '[]')) x;
  IF cardinality(v_recipients) = 0 THEN RAISE EXCEPTION 'Pick at least one person to tell'; END IF;
  IF cardinality(v_recipients) > 50 THEN RAISE EXCEPTION 'Pick up to 50 people'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_recipients) x WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = x)) THEN
    RAISE EXCEPTION 'Only people in this company can get alerts';
  END IF;
  r.recipients := v_recipients;

  -- The person saving must see the number, and so must everyone they pick.
  why := analytics.alert_blocker(r);
  IF why IS NOT NULL THEN RAISE EXCEPTION 'You can''t use this number: %', lower(why); END IF;
  IF r.metric_kind = 'tile' THEN
    ref := analytics.alert_read(r);
    IF ref ? 'error' THEN RAISE EXCEPTION 'This tile didn''t give a number: %', ref->>'error'; END IF;
  END IF;
  FOREACH u IN ARRAY v_recipients LOOP
    IF u = me THEN CONTINUE; END IF;
    PERFORM analytics.alert_act_as(u);
    why := analytics.alert_blocker(r);
    IF why IS NULL AND r.metric_kind = 'tile' THEN
      mine := analytics.alert_read(r);
      IF mine ? 'error' OR (mine->>'value') IS DISTINCT FROM (ref->>'value') THEN why := 'Sees a different number on this tile'; END IF;
    END IF;
    PERFORM analytics.alert_act_as(nullif(old_sub, '')::uuid, old_claims);
    IF why IS NOT NULL THEN
      RAISE EXCEPTION '% can''t see this number (%), so they can''t get alerts about it', projects.person_name(p_tenant, u), lower(why);
    END IF;
  END LOOP;

  r.next_check_at := CASE WHEN r.active THEN analytics.alert_next_check(r, now()) END;
  r.updated_at := now();
  IF p_id IS NULL THEN
    INSERT INTO analytics.alert_rules SELECT r.*;
  ELSE
    UPDATE analytics.alert_rules SET name = r.name, metric_kind = r.metric_kind, measure = r.measure, tile_id = r.tile_id, period = r.period,
      comparison = r.comparison, threshold = r.threshold, change_direction = r.change_direction, baseline_period = r.baseline_period,
      frequency = r.frequency, check_time = r.check_time, timezone = r.timezone, recipients = r.recipients, channels = r.channels,
      quiet_hours = r.quiet_hours, active = r.active, next_check_at = r.next_check_at, updated_at = r.updated_at
    WHERE id = r.id AND tenant_id = p_tenant;
  END IF;
  RETURN jsonb_build_object('id', r.id, 'next_check_at', r.next_check_at);
EXCEPTION WHEN OTHERS THEN
  PERFORM analytics.alert_act_as(nullif(old_sub, '')::uuid, old_claims);
  RAISE;
END $$;

-- Test now: works the number out as you and shows who would be told. Nobody is notified.
CREATE OR REPLACE FUNCTION analytics.test_alert(p_tenant uuid, p_rule uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r analytics.alert_rules; res jsonb;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT * INTO r FROM analytics.alert_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT analytics.alert_can_edit(p_tenant, r) THEN RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can test it'; END IF;
  IF analytics.alert_blocker(r) IS NOT NULL THEN RAISE EXCEPTION 'You can''t see this number'; END IF;
  res := analytics.alert_evaluate(r.id, (SELECT auth.uid()), true);
  RETURN res || jsonb_build_object('recipients', coalesce((SELECT jsonb_agg(x || jsonb_build_object('name', projects.person_name(p_tenant, (x->>'user_id')::uuid)))
    FROM jsonb_array_elements(res->'recipients') x), '[]'));
END $$;

CREATE OR REPLACE FUNCTION analytics.alert_history(p_tenant uuid, p_rule uuid DEFAULT NULL, p_limit integer DEFAULT 100)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE me uuid := (SELECT auth.uid());
BEGIN
  PERFORM analytics.require_role(p_tenant);
  IF NOT analytics.alert_can_view(p_tenant, 'analytics.view') THEN RAISE EXCEPTION 'You don''t have access to analytics'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(row_json ORDER BY checked_at DESC) FROM (
      SELECT e.checked_at, jsonb_build_object('id', e.id, 'rule_id', r.id, 'rule_name', r.name, 'checked_at', e.checked_at,
        'status', e.status, 'manual', e.manual, 'notified', e.notified, 'detail', e.detail,
        'checked_by', CASE WHEN e.checked_as IS NOT NULL THEN projects.person_name(p_tenant, e.checked_as) END,
        'value', CASE WHEN vis THEN e.value END, 'baseline', CASE WHEN vis THEN e.baseline END, 'value_hidden', NOT vis AND e.value IS NOT NULL,
        'unit', analytics.alert_metric(r)->>'unit',
        'recipients', coalesce((SELECT jsonb_agg(x || jsonb_build_object('name', projects.person_name(p_tenant, (x->>'user_id')::uuid)))
          FROM jsonb_array_elements(e.recipients) x), '[]')) AS row_json
      FROM analytics.alert_rules r
      CROSS JOIN LATERAL (SELECT analytics.alert_blocker(r) IS NULL AS ok) b
      JOIN analytics.alert_events e ON e.rule_id = r.id
      CROSS JOIN LATERAL (SELECT r.metric_kind = 'kpi' OR e.checked_as = me
          OR e.recipients @> jsonb_build_array(jsonb_build_object('user_id', me)) AS vis) w
      WHERE r.tenant_id = p_tenant AND b.ok AND (p_rule IS NULL OR r.id = p_rule)
      ORDER BY e.checked_at DESC LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)) q), '[]');
END $$;

CREATE OR REPLACE FUNCTION analytics.delete_alert(p_tenant uuid, p_rule uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r analytics.alert_rules;
BEGIN
  PERFORM analytics.require_role(p_tenant);
  SELECT * INTO r FROM analytics.alert_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT analytics.alert_can_edit(p_tenant, r) THEN RAISE EXCEPTION 'Only the person who set this up, or an owner or admin, can delete it'; END IF;
  DELETE FROM analytics.alert_rules WHERE id = r.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('deleted', true);
END $$;

REVOKE ALL ON FUNCTION analytics.alert_act_as(uuid, text), analytics.alert_can_view(uuid, text), analytics.alert_measure_modules(text),
  analytics.alert_tile_value(uuid, uuid, text), analytics.alert_metric(analytics.alert_rules), analytics.alert_fmt(numeric, text, text),
  analytics.alert_blocker(analytics.alert_rules), analytics.alert_read(analytics.alert_rules),
  analytics.alert_next_check(analytics.alert_rules, timestamptz), analytics.alert_evaluate(uuid, uuid, boolean), analytics.alerts_tick(),
  analytics.alert_can_edit(uuid, analytics.alert_rules), analytics.alert_rule_json(uuid, analytics.alert_rules)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION analytics.list_alerts(uuid), analytics.save_alert(uuid, uuid, jsonb), analytics.test_alert(uuid, uuid),
  analytics.alert_history(uuid, uuid, integer), analytics.delete_alert(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.list_alerts(uuid), analytics.save_alert(uuid, uuid, jsonb), analytics.test_alert(uuid, uuid),
  analytics.alert_history(uuid, uuid, integer), analytics.delete_alert(uuid, uuid) TO authenticated;

-- Every 15 minutes; hourly rules are due on the hour, daily rules at their own time.
DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'analytics-alerts';
  PERFORM cron.schedule('analytics-alerts', '*/15 * * * *', 'SELECT analytics.alerts_tick()');
END $$;
