-- 812: Company incident log in Governance, /saas/governance/incidents
-- grc.incidents and grc.incident_events already existed (from an earlier attempt, with some sample rows, no RPCs and no page).
-- This extends them with ALTER TABLE only. Every existing column and row is kept.
-- * Any incident: data breach, IT outage, injury, fraud, customer harm, environmental, other. The older kinds
--   security and safety stay valid for rows that already use them.
-- * Severity 1 to 4 (1 is the worst). The existing text column (critical, high, medium, low) stays the stored value;
--   severity_level is a generated 1 to 4 copy for sorting and the stats.
-- * Dates and times it occurred, was detected and was reported; who reported it; the owner; what happened
--   (description), immediate actions, impact, root cause, lessons learned, and an optional linked risk (grc.risks).
-- * Status: open, investigating, contained, resolved, closed. resolved_at is stamped when it first reaches resolved
--   or closed, and cleared if it is reopened. Closing needs a root cause and lessons learned, and, when a regulator
--   must be told, the date they were told.
-- * Timeline in grc.incident_events: note, action (optional due date, can be marked done) and status change, each
--   with who wrote it and when.
-- * Regulator notification: required yes or no, a deadline, and when it was notified. For a data breach, or anything
--   involving personal data, the default is required with a deadline of 72 hours from detection (GDPR art. 33).
-- Gates: every member (viewers too) can report an incident, like speak-up, because anyone must be able to report an
-- injury or a breach. Reporters (and the owner) see their own incidents and can add updates to them. Owners, admins
-- and anyone the Access Brain gives governance.manage see and manage all of them; an explicit deny on governance
-- blocks the manager actions.

-- ============================================================ columns
ALTER TABLE grc.incidents DROP CONSTRAINT incidents_kind_check;
ALTER TABLE grc.incidents ADD CONSTRAINT incidents_kind_check CHECK (kind IN
  ('data_breach', 'it_outage', 'injury', 'fraud', 'customer_harm', 'environmental', 'other', 'security', 'safety'));
ALTER TABLE grc.incidents DROP CONSTRAINT incidents_status_check;
ALTER TABLE grc.incidents ADD CONSTRAINT incidents_status_check CHECK (status IN
  ('open', 'investigating', 'contained', 'resolved', 'closed'));

ALTER TABLE grc.incidents
  ADD COLUMN severity_level SMALLINT GENERATED ALWAYS AS
    (CASE severity WHEN 'critical' THEN 1 WHEN 'high' THEN 2 WHEN 'medium' THEN 3 ELSE 4 END) STORED,
  ADD COLUMN reported_at TIMESTAMPTZ,
  ADD COLUMN immediate_actions TEXT NOT NULL DEFAULT '' CHECK (length(immediate_actions) <= 4000),
  ADD COLUMN lessons_learned TEXT NOT NULL DEFAULT '' CHECK (length(lessons_learned) <= 4000),
  ADD COLUMN resolved_at TIMESTAMPTZ,
  ADD COLUMN regulator_required BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN regulator_name TEXT NOT NULL DEFAULT '' CHECK (length(regulator_name) <= 200),
  ADD COLUMN regulator_due_at TIMESTAMPTZ,
  ADD COLUMN regulator_notified_at TIMESTAMPTZ,
  ADD COLUMN regulator_ref TEXT NOT NULL DEFAULT '' CHECK (length(regulator_ref) <= 200);

-- Rows from before: reported when they were created; closed ones were resolved by the time they closed
UPDATE grc.incidents SET reported_at = created_at WHERE reported_at IS NULL;
UPDATE grc.incidents SET resolved_at = closed_at WHERE resolved_at IS NULL AND closed_at IS NOT NULL AND status IN ('resolved', 'closed');
ALTER TABLE grc.incidents ALTER COLUMN reported_at SET DEFAULT now();
ALTER TABLE grc.incidents ALTER COLUMN reported_at SET NOT NULL;

ALTER TABLE grc.incidents ADD CONSTRAINT incidents_reported_by_fkey FOREIGN KEY (reported_by) REFERENCES auth.users(id) ON DELETE SET NULL;
CREATE INDEX idx_grc_incidents_tenant_status ON grc.incidents (tenant_id, status, detected_at DESC);
CREATE INDEX idx_grc_incidents_reported_by ON grc.incidents (reported_by);

ALTER TABLE grc.incident_events
  ADD COLUMN to_status TEXT CHECK (to_status IS NULL OR to_status IN ('open', 'investigating', 'contained', 'resolved', 'closed'));
ALTER TABLE grc.incident_events ADD CONSTRAINT incident_events_by_user_fkey FOREIGN KEY (by_user) REFERENCES auth.users(id) ON DELETE SET NULL;
CREATE INDEX idx_grc_incident_events_by_user ON grc.incident_events (by_user);
CREATE INDEX idx_grc_incident_events_incident_time ON grc.incident_events (incident_id, created_at);

-- ============================================================ helpers
-- Owners and admins, or anyone the Access Brain gives governance.manage; a deny on governance always wins
CREATE FUNCTION grc.incident_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

-- Row rule: the reporter and the owner see theirs, managers see every incident
CREATE FUNCTION grc.incident_visible(p_tenant UUID, p_reported_by UUID, p_owner UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND (p_reported_by IS NOT DISTINCT FROM auth.uid() OR p_owner IS NOT DISTINCT FROM auth.uid() OR grc.incident_manager(p_tenant));
$$;

CREATE FUNCTION grc.incident_event_visible(p_incident UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM grc.incidents i WHERE i.id = p_incident AND grc.incident_visible(i.tenant_id, i.reported_by, i.owner_id));
$$;

-- Severity 1 to 4 in, stored text out
CREATE FUNCTION grc.incident_severity(p TEXT)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
BEGIN
  RETURN CASE btrim(coalesce(p, '')) WHEN '1' THEN 'critical' WHEN '2' THEN 'high' WHEN '3' THEN 'medium' WHEN '4' THEN 'low'
    WHEN 'critical' THEN 'critical' WHEN 'high' THEN 'high' WHEN 'medium' THEN 'medium' WHEN 'low' THEN 'low'
    ELSE NULL END;
END;
$$;

CREATE FUNCTION grc.ts_or_null(p TEXT)
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql STABLE SET search_path = ''
AS $$
BEGIN
  RETURN nullif(btrim(coalesce(p, '')), '')::timestamptz;
EXCEPTION WHEN others THEN
  RAISE EXCEPTION 'Enter dates and times as YYYY-MM-DD HH:MM';
END;
$$;

-- Where the regulator notice stands: not_required, notified, overdue, due (with a deadline) or no_deadline
CREATE FUNCTION grc.incident_reg_state(i grc.incidents)
RETURNS TEXT
LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT CASE WHEN NOT i.regulator_required THEN 'not_required'
    WHEN i.regulator_notified_at IS NOT NULL THEN 'notified'
    WHEN i.regulator_due_at IS NULL THEN 'no_deadline'
    WHEN i.regulator_due_at < now() THEN 'overdue'
    ELSE 'due' END;
$$;

CREATE FUNCTION grc.incident_json(i grc.incidents, p_manager BOOLEAN)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('id', i.id, 'ref', i.ref, 'code', 'INC-' || lpad(i.ref::text, 4, '0'), 'title', i.title, 'kind', i.kind,
    'severity', i.severity_level, 'status', i.status, 'personal_data', i.personal_data,
    'occurred_at', i.occurred_at, 'detected_at', i.detected_at, 'reported_at', i.reported_at,
    'reported_by', i.reported_by, 'reporter', grc.person_name(i.reported_by), 'owner_id', i.owner_id, 'owner', grc.person_name(i.owner_id),
    'description', i.description, 'immediate_actions', i.immediate_actions, 'impact', i.impact, 'root_cause', i.root_cause,
    'lessons_learned', i.lessons_learned, 'closure_note', i.closure_note,
    'risk_id', i.risk_id, 'risk', (SELECT r.title FROM grc.risks r WHERE r.id = i.risk_id),
    'regulator_required', i.regulator_required, 'regulator_name', i.regulator_name, 'regulator_due_at', i.regulator_due_at,
    'regulator_notified_at', i.regulator_notified_at, 'regulator_ref', i.regulator_ref, 'regulator_state', grc.incident_reg_state(i),
    'resolved_at', i.resolved_at, 'closed_at', i.closed_at, 'created_at', i.created_at, 'updated_at', i.updated_at,
    'mine', i.reported_by IS NOT DISTINCT FROM auth.uid(), 'owned', i.owner_id IS NOT DISTINCT FROM auth.uid(),
    'can_edit', p_manager OR (i.reported_by IS NOT DISTINCT FROM auth.uid() AND i.status = 'open'),
    'updates', (SELECT count(*) FROM grc.incident_events e WHERE e.incident_id = i.id));
$$;

-- Bell alert to managers (not the person acting)
CREATE FUNCTION grc.incident_notify_managers(i grc.incidents, p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT i.tenant_id, m.user_id, left(p_title, 200), left(p_body, 1000), '/saas/governance/incidents?incident=' || i.id, p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = i.tenant_id AND m.role IN ('owner', 'admin') AND m.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- ============================================================ row level security
ALTER TABLE grc.incidents ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.incident_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS own_or_manager ON grc.incidents;
CREATE POLICY own_or_manager ON grc.incidents FOR SELECT TO authenticated
  USING (grc.incident_visible(tenant_id, reported_by, owner_id));
DROP POLICY IF EXISTS own_or_manager ON grc.incident_events;
CREATE POLICY own_or_manager ON grc.incident_events FOR SELECT TO authenticated
  USING (grc.incident_event_visible(incident_id));
GRANT SELECT ON grc.incidents, grc.incident_events TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.incidents FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.incident_events FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ the page
CREATE FUNCTION grc.incident_log(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  result JSON;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.incident_manager(p_tenant);
  WITH mine AS (
    SELECT i.* FROM grc.incidents i
    WHERE i.tenant_id = p_tenant AND (v_mgr OR i.reported_by IS NOT DISTINCT FROM auth.uid() OR i.owner_id IS NOT DISTINCT FROM auth.uid())
  )
  SELECT json_build_object(
    'can_manage', v_mgr,
    'incidents', (SELECT coalesce(json_agg(grc.incident_json(m, v_mgr)
        ORDER BY m.status IN ('resolved', 'closed'), m.severity_level, m.detected_at DESC, m.ref DESC), '[]'::json) FROM mine m),
    'stats', (SELECT json_build_object(
        'open', count(*) FILTER (WHERE m.status NOT IN ('resolved', 'closed')),
        'serious_open', count(*) FILTER (WHERE m.status NOT IN ('resolved', 'closed') AND m.severity_level <= 2),
        'regulator_due', count(*) FILTER (WHERE grc.incident_reg_state(m) IN ('due', 'overdue', 'no_deadline')),
        'regulator_overdue', count(*) FILTER (WHERE grc.incident_reg_state(m) = 'overdue'),
        'resolved_12m', count(*) FILTER (WHERE m.resolved_at >= now() - interval '12 months'),
        'avg_resolve_hours', round((avg(extract(epoch FROM m.resolved_at - m.detected_at) / 3600)
          FILTER (WHERE m.resolved_at >= now() - interval '12 months' AND m.resolved_at >= m.detected_at))::numeric, 1))
      FROM mine m),
    'people', CASE WHEN v_mgr THEN grc.people(p_tenant) ELSE '[]'::json END,
    'risks', CASE WHEN v_mgr THEN (SELECT coalesce(json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'status', r.status)
        ORDER BY r.ref), '[]'::json) FROM grc.risks r WHERE r.tenant_id = p_tenant) ELSE '[]'::json END
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION grc.incident_detail(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v grc.incidents;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.incident_manager(p_tenant);
  SELECT * INTO v FROM grc.incidents WHERE id = p_id AND tenant_id = p_tenant;
  IF v.id IS NULL OR NOT (v_mgr OR v.reported_by IS NOT DISTINCT FROM auth.uid() OR v.owner_id IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'incident', grc.incident_json(v, v_mgr),
    'events', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'kind', e.kind, 'body', e.body, 'to_status', e.to_status,
        'due_on', e.due_on, 'done_at', e.done_at, 'by', grc.person_name(e.by_user), 'mine', e.by_user = auth.uid(), 'created_at', e.created_at)
        ORDER BY e.created_at DESC, e.id), '[]'::json) FROM grc.incident_events e WHERE e.incident_id = v.id));
END;
$$;

-- ============================================================ report and save
-- Anyone in the company reports. The reporter is always the person signed in.
CREATE FUNCTION grc.report_incident(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_sev TEXT := grc.incident_severity(coalesce(p_data->>'severity', '3'));
  v_desc TEXT := btrim(coalesce(p_data->>'description', ''));
  v_actions TEXT := btrim(coalesce(p_data->>'immediate_actions', ''));
  v_occurred TIMESTAMPTZ := grc.ts_or_null(p_data->>'occurred_at');
  v_detected TIMESTAMPTZ := coalesce(grc.ts_or_null(p_data->>'detected_at'), now());
  v_personal BOOLEAN := coalesce((p_data->>'personal_data')::boolean, false) OR v_kind = 'data_breach';
  v_ref INT;
  v grc.incidents;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the incident a short title'; END IF;
  IF v_kind NOT IN ('data_breach', 'it_outage', 'injury', 'fraud', 'customer_harm', 'environmental', 'other') THEN RAISE EXCEPTION 'Choose what kind of incident it is'; END IF;
  IF v_sev IS NULL THEN RAISE EXCEPTION 'Choose a severity from 1 to 4'; END IF;
  IF length(v_desc) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Say what happened'; END IF;
  IF length(v_actions) > 4000 THEN RAISE EXCEPTION 'Keep the immediate actions under 4,000 characters'; END IF;
  IF v_detected > now() + interval '5 minutes' OR v_occurred > now() + interval '5 minutes' THEN RAISE EXCEPTION 'The dates can’t be in the future'; END IF;
  IF v_occurred IS NOT NULL AND v_occurred > v_detected THEN RAISE EXCEPTION 'It can’t be detected before it happened'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('grc.incidents:' || p_tenant::text, 0));
  SELECT coalesce(max(ref), 0) + 1 INTO v_ref FROM grc.incidents WHERE tenant_id = p_tenant;
  INSERT INTO grc.incidents (tenant_id, ref, title, kind, severity, status, personal_data, occurred_at, detected_at, reported_at,
    description, immediate_actions, reported_by, regulator_required, regulator_due_at)
  VALUES (p_tenant, v_ref, v_title, v_kind, v_sev, 'open', v_personal, v_occurred, v_detected, now(),
    v_desc, v_actions, auth.uid(), v_personal, CASE WHEN v_personal THEN v_detected + interval '72 hours' END)
  RETURNING * INTO v;
  INSERT INTO grc.incident_events (tenant_id, incident_id, kind, body, to_status, by_user)
  VALUES (p_tenant, v.id, 'status', 'Reported', 'open', auth.uid());
  PERFORM grc.incident_notify_managers(v, 'Incident reported: INC-' || lpad(v.ref::text, 4, '0'),
    'Severity ' || v.severity_level || '. ' || left(v.title, 150), 'incident-new:' || v.id);
  RETURN v.id;
END;
$$;

-- Managers change any field. The reporter can correct their own while it is still open.
CREATE FUNCTION grc.save_incident(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v grc.incidents;
  n grc.incidents;
  v_sev TEXT;
  v_status TEXT;
  v_risk UUID;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.incident_manager(p_tenant);
  SELECT * INTO v FROM grc.incidents WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v.id IS NULL OR NOT (v_mgr OR v.reported_by IS NOT DISTINCT FROM auth.uid() OR v.owner_id IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_mgr THEN PERFORM accounting.require_member(p_tenant); END IF;
  IF NOT v_mgr AND NOT (v.reported_by IS NOT DISTINCT FROM auth.uid() AND v.status = 'open') THEN
    RAISE EXCEPTION 'A manager is handling this incident now. Add an update instead.';
  END IF;

  n := v;
  n.title := btrim(coalesce(p_data->>'title', v.title));
  n.kind := coalesce(nullif(p_data->>'kind', ''), v.kind);
  v_sev := grc.incident_severity(coalesce(p_data->>'severity', v.severity));
  n.description := btrim(coalesce(p_data->>'description', v.description));
  n.immediate_actions := btrim(coalesce(p_data->>'immediate_actions', v.immediate_actions));
  n.occurred_at := CASE WHEN p_data ? 'occurred_at' THEN grc.ts_or_null(p_data->>'occurred_at') ELSE v.occurred_at END;
  n.detected_at := coalesce(CASE WHEN p_data ? 'detected_at' THEN grc.ts_or_null(p_data->>'detected_at') END, v.detected_at);
  n.personal_data := coalesce((p_data->>'personal_data')::boolean, v.personal_data);
  IF length(n.title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the incident a short title'; END IF;
  IF n.kind NOT IN ('data_breach', 'it_outage', 'injury', 'fraud', 'customer_harm', 'environmental', 'other')
     AND n.kind IS DISTINCT FROM v.kind THEN RAISE EXCEPTION 'Choose what kind of incident it is'; END IF;
  IF v_sev IS NULL THEN RAISE EXCEPTION 'Choose a severity from 1 to 4'; END IF;
  n.severity := v_sev;
  IF length(n.description) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Say what happened'; END IF;
  IF length(n.immediate_actions) > 4000 THEN RAISE EXCEPTION 'Keep the immediate actions under 4,000 characters'; END IF;
  IF n.detected_at > now() + interval '5 minutes' OR n.occurred_at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'The dates can’t be in the future'; END IF;
  IF n.occurred_at IS NOT NULL AND n.occurred_at > n.detected_at THEN RAISE EXCEPTION 'It can’t be detected before it happened'; END IF;

  IF v_mgr THEN
    n.owner_id := CASE WHEN p_data ? 'owner_id' THEN grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id')) ELSE v.owner_id END;
    IF p_data ? 'risk_id' THEN
      v_risk := grc.uuid_or_null(p_data->>'risk_id');
      IF v_risk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.risks r WHERE r.id = v_risk AND r.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a risk from your register'; END IF;
      n.risk_id := v_risk;
    END IF;
    n.impact := btrim(coalesce(p_data->>'impact', v.impact));
    n.root_cause := btrim(coalesce(p_data->>'root_cause', v.root_cause));
    n.lessons_learned := btrim(coalesce(p_data->>'lessons_learned', v.lessons_learned));
    n.closure_note := btrim(coalesce(p_data->>'closure_note', v.closure_note));
    IF length(n.impact) > 2000 OR length(n.root_cause) > 2000 OR length(n.closure_note) > 2000 THEN RAISE EXCEPTION 'Keep impact, root cause and closing note under 2,000 characters each'; END IF;
    IF length(n.lessons_learned) > 4000 THEN RAISE EXCEPTION 'Keep lessons learned under 4,000 characters'; END IF;
    n.regulator_required := coalesce((p_data->>'regulator_required')::boolean, v.regulator_required);
    n.regulator_name := left(btrim(coalesce(p_data->>'regulator_name', v.regulator_name)), 200);
    n.regulator_ref := left(btrim(coalesce(p_data->>'regulator_ref', v.regulator_ref)), 200);
    n.regulator_due_at := CASE WHEN p_data ? 'regulator_due_at' THEN grc.ts_or_null(p_data->>'regulator_due_at') ELSE v.regulator_due_at END;
    n.regulator_notified_at := CASE WHEN p_data ? 'regulator_notified_at' THEN grc.ts_or_null(p_data->>'regulator_notified_at') ELSE v.regulator_notified_at END;
    IF n.regulator_notified_at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'The date the regulator was told can’t be in the future'; END IF;
    -- A data breach gets the GDPR 72 hours from detection unless a deadline is given
    IF n.regulator_required AND n.regulator_due_at IS NULL AND (n.kind = 'data_breach' OR n.personal_data) THEN
      n.regulator_due_at := n.detected_at + interval '72 hours';
    END IF;
    IF NOT n.regulator_required THEN n.regulator_due_at := NULL; n.regulator_notified_at := NULL; END IF;
    v_status := coalesce(nullif(p_data->>'status', ''), v.status);
    IF v_status NOT IN ('open', 'investigating', 'contained', 'resolved', 'closed') THEN RAISE EXCEPTION 'Choose a status'; END IF;
    IF v_status = 'closed' THEN
      IF n.root_cause = '' THEN RAISE EXCEPTION 'Write down the root cause before closing it'; END IF;
      IF n.lessons_learned = '' THEN RAISE EXCEPTION 'Write down the lessons learned before closing it'; END IF;
      IF n.regulator_required AND n.regulator_notified_at IS NULL THEN RAISE EXCEPTION 'Record when the regulator was told before closing it'; END IF;
    END IF;
    n.status := v_status;
    n.resolved_at := CASE WHEN v_status IN ('resolved', 'closed') THEN coalesce(v.resolved_at, now()) END;
    n.closed_at := CASE WHEN v_status = 'closed' THEN coalesce(v.closed_at, now()) END;
  END IF;

  UPDATE grc.incidents SET title = n.title, kind = n.kind, severity = n.severity, description = n.description,
    immediate_actions = n.immediate_actions, occurred_at = n.occurred_at, detected_at = n.detected_at, personal_data = n.personal_data,
    owner_id = n.owner_id, risk_id = n.risk_id, impact = n.impact, root_cause = n.root_cause, lessons_learned = n.lessons_learned,
    closure_note = n.closure_note, regulator_required = n.regulator_required, regulator_name = n.regulator_name, regulator_ref = n.regulator_ref,
    regulator_due_at = n.regulator_due_at, regulator_notified_at = n.regulator_notified_at, status = n.status,
    resolved_at = n.resolved_at, closed_at = n.closed_at, updated_at = now()
  WHERE id = p_id;

  IF n.status IS DISTINCT FROM v.status THEN
    INSERT INTO grc.incident_events (tenant_id, incident_id, kind, body, to_status, by_user)
    VALUES (p_tenant, p_id, 'status', 'Status changed from ' || replace(v.status, '_', ' ') || ' to ' || n.status, n.status, auth.uid());
  END IF;
  IF n.regulator_notified_at IS NOT NULL AND v.regulator_notified_at IS NULL THEN
    INSERT INTO grc.incident_events (tenant_id, incident_id, kind, body, by_user)
    VALUES (p_tenant, p_id, 'action', 'Regulator notified' || CASE WHEN n.regulator_name <> '' THEN ': ' || n.regulator_name ELSE '' END
      || CASE WHEN n.regulator_ref <> '' THEN ' (ref ' || n.regulator_ref || ')' ELSE '' END, auth.uid());
  END IF;
  IF n.owner_id IS NOT NULL AND n.owner_id IS DISTINCT FROM v.owner_id AND n.owner_id <> auth.uid() THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    VALUES (p_tenant, n.owner_id, left('You own incident INC-' || lpad(v.ref::text, 4, '0'), 200), left(n.title, 1000),
      '/saas/governance/incidents?incident=' || p_id, 'incident-owner:' || p_id || ':' || n.owner_id)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
  RETURN p_id;
END;
$$;

-- ============================================================ timeline
-- The reporter and owner add notes to theirs. Managers also add actions and can move the status with the update.
CREATE FUNCTION grc.add_incident_event(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v grc.incidents;
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'note');
  v_body TEXT := btrim(coalesce(p_data->>'body', ''));
  v_status TEXT := nullif(p_data->>'status', '');
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_eid UUID;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.incident_manager(p_tenant);
  SELECT * INTO v FROM grc.incidents WHERE id = p_id AND tenant_id = p_tenant;
  IF v.id IS NULL OR NOT (v_mgr OR v.reported_by IS NOT DISTINCT FROM auth.uid() OR v.owner_id IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_kind NOT IN ('note', 'action') THEN RAISE EXCEPTION 'Choose a note or an action'; END IF;
  IF length(v_body) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Write the update, up to 2,000 characters'; END IF;
  IF NOT v_mgr AND (v_kind <> 'note' OR v_status IS NOT NULL) AND v.owner_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Only a manager or the owner can add actions or change the status';
  END IF;
  IF v_status IS NOT NULL AND NOT v_mgr THEN RAISE EXCEPTION 'Only a manager can change the status'; END IF;
  IF v.status = 'closed' AND NOT v_mgr THEN RAISE EXCEPTION 'This incident is closed'; END IF;

  INSERT INTO grc.incident_events (tenant_id, incident_id, kind, body, due_on, by_user)
  VALUES (p_tenant, p_id, v_kind, v_body, CASE WHEN v_kind = 'action' THEN v_due END, auth.uid())
  RETURNING id INTO v_eid;
  IF v_status IS NOT NULL AND v_status IS DISTINCT FROM v.status THEN
    PERFORM grc.save_incident(p_tenant, p_id, jsonb_build_object('status', v_status));
  ELSE
    UPDATE grc.incidents SET updated_at = now() WHERE id = p_id;
  END IF;
  RETURN v_eid;
END;
$$;

-- Mark an action done, or not done
CREATE FUNCTION grc.set_incident_action_done(p_tenant UUID, p_event UUID, p_done BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_inc grc.incidents;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT i.* INTO v_inc FROM grc.incident_events e JOIN grc.incidents i ON i.id = e.incident_id
  WHERE e.id = p_event AND e.tenant_id = p_tenant AND e.kind = 'action';
  IF v_inc.id IS NULL OR NOT (grc.incident_manager(p_tenant) OR v_inc.owner_id IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  UPDATE grc.incident_events SET done_at = CASE WHEN p_done THEN coalesce(done_at, now()) END WHERE id = p_event;
END;
$$;

-- ============================================================ delete
-- Managers delete an incident (its timeline goes with it) or one timeline entry.
-- A reporter can withdraw their own report while it is still open and nobody else has written on it.
CREATE FUNCTION grc.delete_incident_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v grc.incidents;
  n INT;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.incident_manager(p_tenant);
  IF p_kind = 'incident' THEN
    SELECT * INTO v FROM grc.incidents WHERE id = p_id AND tenant_id = p_tenant;
    IF v.id IS NULL OR NOT (v_mgr OR v.reported_by IS NOT DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT v_mgr AND (v.status <> 'open' OR v.owner_id IS NOT NULL
        OR EXISTS (SELECT 1 FROM grc.incident_events e WHERE e.incident_id = v.id AND e.by_user IS DISTINCT FROM auth.uid())) THEN
      RAISE EXCEPTION 'A manager is handling this incident, so only a manager can delete it';
    END IF;
    IF v_mgr THEN PERFORM accounting.require_manager(p_tenant); END IF;
    DELETE FROM grc.incidents WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'event' THEN
    IF NOT v_mgr THEN RAISE EXCEPTION 'Only a manager can delete timeline entries'; END IF;
    DELETE FROM grc.incident_events WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- ============================================================ regulator deadline alerts
-- Daily: managers and the owner hear about notices due in the next 24 hours or already late
CREATE FUNCTION grc.incident_alerts()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  i grc.incidents;
  v_late BOOLEAN;
BEGIN
  FOR i IN SELECT * FROM grc.incidents WHERE regulator_required AND regulator_notified_at IS NULL AND regulator_due_at IS NOT NULL
      AND regulator_due_at < now() + interval '24 hours' AND status <> 'closed' LOOP
    v_late := i.regulator_due_at < now();
    PERFORM grc.incident_notify_managers(i, CASE WHEN v_late THEN 'Regulator notice late: INC-' ELSE 'Regulator notice due: INC-' END || lpad(i.ref::text, 4, '0'),
      left(i.title, 150), 'incident-reg:' || i.id || ':' || CASE WHEN v_late THEN 'late' ELSE 'soon' END);
    IF i.owner_id IS NOT NULL THEN
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      VALUES (i.tenant_id, i.owner_id, CASE WHEN v_late THEN 'Regulator notice late: INC-' ELSE 'Regulator notice due: INC-' END || lpad(i.ref::text, 4, '0'),
        left(i.title, 1000), '/saas/governance/incidents?incident=' || i.id, 'incident-reg:' || i.id || ':' || CASE WHEN v_late THEN 'late' ELSE 'soon' END)
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END IF;
  END LOOP;
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION grc.incident_manager(UUID), grc.incident_visible(UUID, UUID, UUID), grc.incident_event_visible(UUID),
  grc.incident_severity(TEXT), grc.ts_or_null(TEXT), grc.incident_reg_state(grc.incidents), grc.incident_json(grc.incidents, BOOLEAN),
  grc.incident_notify_managers(grc.incidents, TEXT, TEXT, TEXT), grc.incident_log(UUID), grc.incident_detail(UUID, UUID),
  grc.report_incident(UUID, JSONB), grc.save_incident(UUID, UUID, JSONB), grc.add_incident_event(UUID, UUID, JSONB),
  grc.set_incident_action_done(UUID, UUID, BOOLEAN), grc.delete_incident_record(UUID, TEXT, UUID), grc.incident_alerts()
  FROM PUBLIC, anon, authenticated;
-- The row rules call the visible functions, so signed-in users need them
GRANT EXECUTE ON FUNCTION grc.incident_manager(UUID), grc.incident_visible(UUID, UUID, UUID), grc.incident_event_visible(UUID),
  grc.incident_log(UUID), grc.incident_detail(UUID, UUID), grc.report_incident(UUID, JSONB), grc.save_incident(UUID, UUID, JSONB),
  grc.add_incident_event(UUID, UUID, JSONB), grc.set_incident_action_done(UUID, UUID, BOOLEAN), grc.delete_incident_record(UUID, TEXT, UUID)
  TO authenticated;

SELECT cron.schedule('incident-alerts', '50 6 * * *', 'SELECT grc.incident_alerts()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
