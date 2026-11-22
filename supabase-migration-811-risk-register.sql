-- 811: Risk register in Governance (/saas/governance/risks)
-- grc.risks, grc.risk_controls and grc.risk_actions already exist (from an earlier attempt, no RPCs and no page).
-- This extends them with ALTER TABLE only and keeps every existing column, because migration 203 (agents) reads
-- grc.risks (status, owner_id, next_review_on) and grc.controls.
-- A risk: title, category, description, owner, likelihood 1-5 and impact 1-5 for inherent and residual risk,
-- score = likelihood x impact with a rating band (low 1-4, medium 5-9, high 10-14, critical 15-25), appetite
-- (within or outside), treatment, review frequency with last and next review dates, and status (open or closed).
-- Linked controls: a control from Controls and evidence (grc.compliance_controls) or an older control (grc.controls).
-- Actions: title, owner, due date and status (open, in progress, done).
-- Gates: accounting.require_member / require_manager, which call the Access Brain gate (module governance).

-- ============================================================ risks
ALTER TABLE grc.risks
  ADD COLUMN inherent_score SMALLINT GENERATED ALWAYS AS (inherent_likelihood * inherent_impact) STORED,
  ADD COLUMN residual_score SMALLINT GENERATED ALWAYS AS (residual_likelihood * residual_impact) STORED,
  ADD COLUMN appetite TEXT CHECK (appetite IN ('within', 'outside')),
  ADD COLUMN last_review_note TEXT NOT NULL DEFAULT '' CHECK (length(last_review_note) <= 2000),
  ADD COLUMN last_reviewed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN closed_on DATE;

-- More categories a well-run register uses; the five existing ones stay
ALTER TABLE grc.risks DROP CONSTRAINT risks_category_check;
ALTER TABLE grc.risks ADD CONSTRAINT risks_category_check CHECK (category IN ('financial', 'operational', 'compliance', 'cyber',
  'strategic', 'people', 'health_safety', 'reputational', 'environmental', 'third_party', 'other'));

CREATE INDEX IF NOT EXISTS risks_tenant_status ON grc.risks (tenant_id, status, next_review_on);
CREATE INDEX IF NOT EXISTS risks_last_reviewed_by ON grc.risks (last_reviewed_by);

-- ============================================================ linked controls
-- The old key (risk_id, control_id) only fits grc.controls. A link can now point at a control from
-- Controls and evidence instead, so each link gets its own id and exactly one of the two control columns.
ALTER TABLE grc.risk_controls
  ADD COLUMN id UUID NOT NULL DEFAULT gen_random_uuid(),
  ADD COLUMN compliance_control_id UUID REFERENCES grc.compliance_controls(id) ON DELETE CASCADE,
  ADD COLUMN created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN created_at TIMESTAMPTZ NOT NULL DEFAULT now();
ALTER TABLE grc.risk_controls DROP CONSTRAINT risk_controls_pkey;
ALTER TABLE grc.risk_controls ALTER COLUMN control_id DROP NOT NULL;
ALTER TABLE grc.risk_controls ADD CONSTRAINT risk_controls_pkey PRIMARY KEY (id);
ALTER TABLE grc.risk_controls ADD CONSTRAINT risk_controls_one_control CHECK (num_nonnulls(control_id, compliance_control_id) = 1);
CREATE UNIQUE INDEX risk_controls_risk_control ON grc.risk_controls (risk_id, control_id) WHERE control_id IS NOT NULL;
CREATE UNIQUE INDEX risk_controls_risk_compliance ON grc.risk_controls (risk_id, compliance_control_id) WHERE compliance_control_id IS NOT NULL;
CREATE INDEX risk_controls_compliance ON grc.risk_controls (compliance_control_id);
CREATE INDEX risk_controls_created_by ON grc.risk_controls (created_by);

-- ============================================================ actions
ALTER TABLE grc.risk_actions
  ADD COLUMN status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'done')),
  ADD COLUMN note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  ADD COLUMN created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN updated_at TIMESTAMPTZ NOT NULL DEFAULT now();
UPDATE grc.risk_actions SET status = 'done' WHERE done_at IS NOT NULL;
CREATE INDEX risk_actions_tenant_status ON grc.risk_actions (tenant_id, status, due_on);
CREATE INDEX risk_actions_created_by ON grc.risk_actions (created_by);

-- ============================================================ row level security and audit trail
-- RLS is already on with the Access Brain policies (access_view, access_own). Reads go through the RPCs below.
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['risks', 'risk_controls', 'risk_actions']
  LOOP
    EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = format('grc.%I', t)::regclass AND tgname = 'audit_changes') THEN
      EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
    END IF;
  END LOOP;
END;
$$;

-- ============================================================ helpers
CREATE FUNCTION grc.risk_band(p_score INT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_score >= 15 THEN 'critical' WHEN p_score >= 10 THEN 'high' WHEN p_score >= 5 THEN 'medium' ELSE 'low' END;
$$;

-- A whole number from 1 to 5, or an error in plain words
CREATE FUNCTION grc.risk_level(p TEXT, p_what TEXT)
RETURNS SMALLINT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v SMALLINT;
BEGIN
  BEGIN
    v := nullif(btrim(coalesce(p, '')), '')::smallint;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Choose % from 1 to 5', p_what;
  END;
  IF v IS NULL OR v NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Choose % from 1 to 5', p_what; END IF;
  RETURN v;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.risk_register(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN json_build_object(
    'risks', coalesce((
      SELECT json_agg(json_build_object(
        'id', r.id, 'ref', r.ref, 'title', r.title, 'description', r.description, 'category', r.category,
        'owner_id', r.owner_id, 'owner', grc.person_name(r.owner_id),
        'inherent_likelihood', r.inherent_likelihood, 'inherent_impact', r.inherent_impact,
        'inherent_score', r.inherent_score, 'inherent_band', grc.risk_band(r.inherent_score),
        'residual_likelihood', r.residual_likelihood, 'residual_impact', r.residual_impact,
        'residual_score', r.residual_score, 'residual_band', grc.risk_band(r.residual_score),
        'appetite', r.appetite, 'treatment', r.treatment, 'treatment_note', r.treatment_note, 'status', r.status,
        'review_months', r.review_months, 'last_reviewed_on', r.last_reviewed_on, 'last_review_note', r.last_review_note,
        'last_reviewed_by', grc.person_name(r.last_reviewed_by), 'next_review_on', r.next_review_on, 'closed_on', r.closed_on,
        'updated_at', r.updated_at,
        'controls', coalesce((
          SELECT json_agg(json_build_object('link_id', l.id,
            'control_id', coalesce(l.compliance_control_id, l.control_id),
            'kind', CASE WHEN l.compliance_control_id IS NOT NULL THEN 'compliance' ELSE 'legacy' END,
            'ref', coalesce(cc.ref, oc.ref), 'title', coalesce(cc.title, oc.title),
            'state', CASE WHEN cc.id IS NOT NULL THEN coalesce(cs.state, CASE WHEN cc.status <> 'active' THEN 'retired' END)
                          WHEN oc.status <> 'active' THEN 'retired'
                          WHEN oc.last_result = 'fail' THEN 'failing'
                          WHEN oc.last_tested_on IS NULL THEN 'not_tested'
                          WHEN oc.last_tested_on + grc.freq_interval(oc.frequency) < current_date THEN 'test_overdue'
                          ELSE 'effective' END)
            ORDER BY coalesce(cc.ref, oc.ref))
          FROM grc.risk_controls l
          LEFT JOIN grc.compliance_controls cc ON cc.id = l.compliance_control_id
          LEFT JOIN grc.controls oc ON oc.id = l.control_id
          LEFT JOIN grc.control_states(p_tenant) cs ON cs.control_id = cc.id
          WHERE l.risk_id = r.id), '[]'::json),
        'actions', coalesce((
          SELECT json_agg(json_build_object('id', a.id, 'title', a.title, 'note', a.note, 'owner_id', a.owner_id,
            'owner', grc.person_name(a.owner_id), 'due_on', a.due_on, 'status', a.status, 'done_at', a.done_at)
            ORDER BY a.status = 'done', a.due_on NULLS LAST, a.created_at)
          FROM grc.risk_actions a WHERE a.risk_id = r.id), '[]'::json))
        ORDER BY r.status = 'closed', r.residual_score DESC, r.inherent_score DESC, r.ref)
      FROM grc.risks r WHERE r.tenant_id = p_tenant), '[]'::json),
    -- Controls that can be linked: Controls and evidence first, then any older controls
    'controls', coalesce((
      SELECT json_agg(x ORDER BY x.kind, x.ref) FROM (
        SELECT 'compliance' AS kind, c.id, c.ref, c.title FROM grc.compliance_controls c WHERE c.tenant_id = p_tenant AND c.status = 'active'
        UNION ALL
        SELECT 'legacy', c.id, c.ref, c.title FROM grc.controls c WHERE c.tenant_id = p_tenant AND c.status = 'active'
      ) x), '[]'::json),
    'stats', json_build_object(
      'open', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open'),
      'high', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.residual_score >= 10),
      'critical', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.residual_score >= 15),
      'outside', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.appetite = 'outside'),
      'overdue', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.next_review_on < current_date),
      'no_owner', (SELECT count(*) FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.owner_id IS NULL),
      'open_actions', (SELECT count(*) FROM grc.risk_actions a JOIN grc.risks r ON r.id = a.risk_id
        WHERE a.tenant_id = p_tenant AND a.status <> 'done' AND r.status = 'open'),
      'late_actions', (SELECT count(*) FROM grc.risk_actions a JOIN grc.risks r ON r.id = a.risk_id
        WHERE a.tenant_id = p_tenant AND a.status <> 'done' AND r.status = 'open' AND a.due_on < current_date)),
    'people', grc.people(p_tenant),
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')));
END;
$$;

-- ============================================================ save a risk
CREATE FUNCTION grc.save_risk(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_category TEXT := coalesce(nullif(p_data->>'category', ''), 'operational');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_il SMALLINT := grc.risk_level(p_data->>'inherent_likelihood', 'the inherent likelihood');
  v_ii SMALLINT := grc.risk_level(p_data->>'inherent_impact', 'the inherent impact');
  v_rl SMALLINT := grc.risk_level(p_data->>'residual_likelihood', 'the residual likelihood');
  v_ri SMALLINT := grc.risk_level(p_data->>'residual_impact', 'the residual impact');
  v_appetite TEXT := nullif(p_data->>'appetite', '');
  v_treatment TEXT := coalesce(nullif(p_data->>'treatment', ''), 'mitigate');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_months SMALLINT;
  v_next DATE := grc.date_or_null(p_data->>'next_review_on');
  v_ref INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the risk a title of up to 200 characters'; END IF;
  IF v_category NOT IN ('financial', 'operational', 'compliance', 'cyber', 'strategic', 'people', 'health_safety', 'reputational',
    'environmental', 'third_party', 'other') THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_appetite IS NOT NULL AND v_appetite NOT IN ('within', 'outside') THEN RAISE EXCEPTION 'Choose within or outside appetite'; END IF;
  IF v_treatment NOT IN ('accept', 'mitigate', 'transfer', 'avoid') THEN RAISE EXCEPTION 'Choose how the risk is treated'; END IF;
  IF v_status NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Choose open or closed'; END IF;
  IF v_rl * v_ri > v_il * v_ii THEN
    RAISE EXCEPTION 'Residual risk is what is left after controls, so its score can''t be above the inherent score';
  END IF;
  BEGIN
    v_months := coalesce(nullif(btrim(coalesce(p_data->>'review_months', '')), ''), '3')::smallint;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Choose how often the risk is reviewed';
  END;
  IF v_months NOT IN (1, 3, 6, 12) THEN RAISE EXCEPTION 'Review every 1, 3, 6 or 12 months'; END IF;
  IF length(coalesce(p_data->>'description', '')) > 4000 THEN RAISE EXCEPTION 'The description can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'treatment_note', '')) > 2000 THEN RAISE EXCEPTION 'The treatment plan can be up to 2,000 characters'; END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('grc.risks:' || p_tenant::text));
    SELECT coalesce(max(ref), 100) + 1 INTO v_ref FROM grc.risks WHERE tenant_id = p_tenant;
    INSERT INTO grc.risks (tenant_id, ref, title, description, category, owner_id, inherent_likelihood, inherent_impact,
      residual_likelihood, residual_impact, appetite, treatment, treatment_note, status, review_months, next_review_on,
      closed_on, created_by)
    VALUES (p_tenant, v_ref, v_title, coalesce(p_data->>'description', ''), v_category, coalesce(v_owner, auth.uid()), v_il, v_ii,
      v_rl, v_ri, v_appetite, v_treatment, coalesce(p_data->>'treatment_note', ''), v_status, v_months,
      coalesce(v_next, (current_date + make_interval(months => v_months))::date),
      CASE WHEN v_status = 'closed' THEN current_date END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.risks SET title = v_title, description = coalesce(p_data->>'description', ''), category = v_category, owner_id = v_owner,
      inherent_likelihood = v_il, inherent_impact = v_ii, residual_likelihood = v_rl, residual_impact = v_ri, appetite = v_appetite,
      treatment = v_treatment, treatment_note = coalesce(p_data->>'treatment_note', ''), status = v_status, review_months = v_months,
      next_review_on = coalesce(v_next, next_review_on),
      closed_on = CASE WHEN v_status = 'closed' THEN coalesce(closed_on, current_date) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ mark reviewed
-- Records today's review and sets the next one from the review frequency (or a new frequency if given)
CREATE FUNCTION grc.review_risk(p_tenant UUID, p_id UUID, p_months INT DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_months SMALLINT;
  v_next DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_months IS NOT NULL AND p_months NOT IN (1, 3, 6, 12) THEN RAISE EXCEPTION 'Review every 1, 3, 6 or 12 months'; END IF;
  IF length(coalesce(p_note, '')) > 2000 THEN RAISE EXCEPTION 'The review note can be up to 2,000 characters'; END IF;
  SELECT CASE WHEN status = 'open' THEN coalesce(p_months, review_months) ELSE 0 END INTO v_months
  FROM grc.risks WHERE id = p_id AND tenant_id = p_tenant;
  IF v_months IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_months = 0 THEN RAISE EXCEPTION 'This risk is closed. Reopen it to review it.'; END IF;
  v_next := (current_date + make_interval(months => v_months))::date;
  UPDATE grc.risks SET last_reviewed_on = current_date, last_reviewed_by = auth.uid(), review_months = v_months,
    last_review_note = coalesce(btrim(p_note), ''), next_review_on = v_next, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  RETURN v_next;
END;
$$;

-- ============================================================ link a control
CREATE FUNCTION grc.link_risk_control(p_tenant UUID, p_risk UUID, p_control UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.risks WHERE id = p_risk AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM grc.compliance_controls WHERE id = p_control AND tenant_id = p_tenant) THEN
    SELECT id INTO v_id FROM grc.risk_controls WHERE risk_id = p_risk AND compliance_control_id = p_control;
    IF v_id IS NULL THEN
      INSERT INTO grc.risk_controls (tenant_id, risk_id, compliance_control_id, created_by)
      VALUES (p_tenant, p_risk, p_control, auth.uid()) RETURNING id INTO v_id;
    END IF;
  ELSIF EXISTS (SELECT 1 FROM grc.controls WHERE id = p_control AND tenant_id = p_tenant) THEN
    SELECT id INTO v_id FROM grc.risk_controls WHERE risk_id = p_risk AND control_id = p_control;
    IF v_id IS NULL THEN
      INSERT INTO grc.risk_controls (tenant_id, risk_id, control_id, created_by)
      VALUES (p_tenant, p_risk, p_control, auth.uid()) RETURNING id INTO v_id;
    END IF;
  ELSE
    RAISE EXCEPTION 'Choose one of your controls';
  END IF;
  UPDATE grc.risks SET updated_at = now() WHERE id = p_risk;
  RETURN v_id;
END;
$$;

-- ============================================================ actions
CREATE FUNCTION grc.save_risk_action(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_risk UUID := grc.uuid_or_null(p_data->>'risk_id');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Say what needs doing, in up to 300 characters'; END IF;
  IF v_status NOT IN ('open', 'in_progress', 'done') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF length(coalesce(p_data->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF v_risk IS NULL OR NOT EXISTS (SELECT 1 FROM grc.risks WHERE id = v_risk AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.risk_actions (tenant_id, risk_id, title, note, owner_id, due_on, status, done_at, created_by)
    VALUES (p_tenant, v_risk, v_title, coalesce(p_data->>'note', ''), v_owner, v_due, v_status,
      CASE WHEN v_status = 'done' THEN now() END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.risk_actions SET title = v_title, note = coalesce(p_data->>'note', note), owner_id = v_owner, due_on = v_due,
      status = v_status, done_at = CASE WHEN v_status = 'done' THEN coalesce(done_at, now()) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id, risk_id INTO v_id, v_risk;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  UPDATE grc.risks SET updated_at = now() WHERE id = v_risk;
  RETURN v_id;
END;
$$;

-- ============================================================ delete
-- A risk: owners and admins (its links and actions go with it). An action or a control link: anyone who can edit.
CREATE FUNCTION grc.delete_risk_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  IF p_kind = 'risk' THEN
    PERFORM accounting.require_manager(p_tenant);
    DELETE FROM grc.risks WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'action' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.risk_actions WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'control_link' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.risk_controls WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.risk_band(INT), grc.risk_level(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.risk_band(INT), grc.risk_level(TEXT, TEXT) TO authenticated;
REVOKE EXECUTE ON FUNCTION grc.risk_register(UUID), grc.save_risk(UUID, UUID, JSONB), grc.review_risk(UUID, UUID, INT, TEXT),
  grc.link_risk_control(UUID, UUID, UUID), grc.save_risk_action(UUID, UUID, JSONB), grc.delete_risk_record(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.risk_register(UUID), grc.save_risk(UUID, UUID, JSONB), grc.review_risk(UUID, UUID, INT, TEXT),
  grc.link_risk_control(UUID, UUID, UUID), grc.save_risk_action(UUID, UUID, JSONB), grc.delete_risk_record(UUID, TEXT, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
