-- 802: Business continuity in Governance (/saas/governance/continuity)
-- Continuity plans: one per critical process or site, with an owner, recovery time and recovery point targets in hours,
-- the critical dependencies, the plan text and a review date (reviewed once a year by default).
-- Exercises and drills: fire drill, evacuation, tabletop, disaster recovery test, power or IT failure. Each records the
-- date, site, how many took part, time to evacuate or recover in minutes, the target and whether it was met, findings,
-- and follow-up actions with an owner, due date and status.
-- Stats on the page: plans overdue for review, drills this year, open actions.
-- Gates: accounting.require_member / require_manager, which call the Access Brain gate (module governance).

CREATE TABLE grc.continuity_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  scope_type TEXT NOT NULL DEFAULT 'process' CHECK (scope_type IN ('process', 'site')),
  scope_name TEXT NOT NULL DEFAULT '' CHECK (length(scope_name) <= 200),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  rto_hours NUMERIC CHECK (rto_hours IS NULL OR (rto_hours >= 0 AND rto_hours <= 8760)),
  rpo_hours NUMERIC CHECK (rpo_hours IS NULL OR (rpo_hours >= 0 AND rpo_hours <= 8760)),
  dependencies TEXT NOT NULL DEFAULT '' CHECK (length(dependencies) <= 4000),
  plan_text TEXT NOT NULL DEFAULT '' CHECK (length(plan_text) <= 100000),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('draft', 'active', 'retired')),
  review_on DATE,
  last_reviewed_on DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX continuity_plans_tenant ON grc.continuity_plans (tenant_id, status, review_on);
CREATE INDEX continuity_plans_owner ON grc.continuity_plans (owner_id);

CREATE TABLE grc.continuity_exercises (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID REFERENCES grc.continuity_plans(id) ON DELETE SET NULL,
  exercise_type TEXT NOT NULL CHECK (exercise_type IN ('fire_drill', 'evacuation', 'tabletop', 'dr_test', 'outage')),
  title TEXT NOT NULL DEFAULT '' CHECK (length(title) <= 200),
  held_on DATE NOT NULL,
  site TEXT NOT NULL DEFAULT '' CHECK (length(site) <= 200),
  participants INT CHECK (participants IS NULL OR participants BETWEEN 0 AND 1000000),
  duration_minutes NUMERIC CHECK (duration_minutes IS NULL OR (duration_minutes >= 0 AND duration_minutes <= 525600)),
  target_minutes NUMERIC CHECK (target_minutes IS NULL OR (target_minutes >= 0 AND target_minutes <= 525600)),
  target_met BOOLEAN,
  findings TEXT NOT NULL DEFAULT '' CHECK (length(findings) <= 8000),
  status TEXT NOT NULL DEFAULT 'completed' CHECK (status IN ('planned', 'completed', 'cancelled')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX continuity_exercises_tenant ON grc.continuity_exercises (tenant_id, held_on DESC);
CREATE INDEX continuity_exercises_plan ON grc.continuity_exercises (plan_id);

CREATE TABLE grc.continuity_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  exercise_id UUID NOT NULL REFERENCES grc.continuity_exercises(id) ON DELETE CASCADE,
  action TEXT NOT NULL CHECK (length(btrim(action)) BETWEEN 1 AND 500),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done')),
  done_on DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX continuity_actions_exercise ON grc.continuity_actions (exercise_id);
CREATE INDEX continuity_actions_tenant ON grc.continuity_actions (tenant_id, status, due_on);
CREATE INDEX continuity_actions_owner ON grc.continuity_actions (owner_id);

-- ============================================================ row level security
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['continuity_plans', 'continuity_exercises', 'continuity_actions']
  LOOP
    EXECUTE format('ALTER TABLE grc.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON grc.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.continuity(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.must_read(p_tenant);
  RETURN json_build_object(
    'plans', coalesce((
      SELECT json_agg(json_build_object(
        'id', p.id, 'name', p.name, 'scope_type', p.scope_type, 'scope_name', p.scope_name,
        'owner_id', p.owner_id, 'owner', grc.person_name(p.owner_id), 'rto_hours', p.rto_hours, 'rpo_hours', p.rpo_hours,
        'dependencies', p.dependencies, 'plan_text', p.plan_text, 'status', p.status, 'review_on', p.review_on,
        'last_reviewed_on', p.last_reviewed_on, 'updated_at', p.updated_at,
        'last_exercise_on', (SELECT max(e.held_on) FROM grc.continuity_exercises e WHERE e.plan_id = p.id AND e.status = 'completed'),
        'exercises', (SELECT count(*) FROM grc.continuity_exercises e WHERE e.plan_id = p.id AND e.status = 'completed'))
        ORDER BY p.status = 'retired', p.name)
      FROM grc.continuity_plans p WHERE p.tenant_id = p_tenant), '[]'::json),
    'exercises', coalesce((
      SELECT json_agg(json_build_object(
        'id', e.id, 'plan_id', e.plan_id, 'plan', (SELECT p.name FROM grc.continuity_plans p WHERE p.id = e.plan_id),
        'exercise_type', e.exercise_type, 'title', e.title, 'held_on', e.held_on, 'site', e.site,
        'participants', e.participants, 'duration_minutes', e.duration_minutes, 'target_minutes', e.target_minutes,
        'target_met', e.target_met, 'findings', e.findings, 'status', e.status, 'updated_at', e.updated_at,
        'actions', coalesce((SELECT json_agg(json_build_object('id', a.id, 'action', a.action, 'owner_id', a.owner_id,
            'owner', grc.person_name(a.owner_id), 'due_on', a.due_on, 'status', a.status, 'done_on', a.done_on)
            ORDER BY a.status = 'done', a.due_on NULLS LAST, a.created_at)
          FROM grc.continuity_actions a WHERE a.exercise_id = e.id), '[]'::json))
        ORDER BY e.held_on DESC, e.created_at DESC)
      FROM grc.continuity_exercises e WHERE e.tenant_id = p_tenant), '[]'::json),
    'stats', json_build_object(
      'plans_overdue', (SELECT count(*) FROM grc.continuity_plans p WHERE p.tenant_id = p_tenant AND p.status = 'active'
        AND p.review_on IS NOT NULL AND p.review_on < current_date),
      'drills_this_year', (SELECT count(*) FROM grc.continuity_exercises e WHERE e.tenant_id = p_tenant AND e.status = 'completed'
        AND e.held_on >= date_trunc('year', current_date)::date AND e.held_on <= current_date),
      'open_actions', (SELECT count(*) FROM grc.continuity_actions a WHERE a.tenant_id = p_tenant AND a.status = 'open'),
      'late_actions', (SELECT count(*) FROM grc.continuity_actions a WHERE a.tenant_id = p_tenant AND a.status = 'open' AND a.due_on < current_date)),
    'people', grc.people(p_tenant),
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')));
END;
$$;

-- ============================================================ plans
CREATE FUNCTION grc.save_continuity_plan(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_scope TEXT := coalesce(nullif(p_data->>'scope_type', ''), 'process');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_rto NUMERIC;
  v_rpo NUMERIC;
  v_review DATE := grc.date_or_null(p_data->>'review_on');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the plan a name'; END IF;
  IF v_scope NOT IN ('process', 'site') THEN RAISE EXCEPTION 'Choose a process or a site'; END IF;
  IF v_status NOT IN ('draft', 'active', 'retired') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  BEGIN
    v_rto := nullif(btrim(coalesce(p_data->>'rto_hours', '')), '')::numeric;
    v_rpo := nullif(btrim(coalesce(p_data->>'rpo_hours', '')), '')::numeric;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the recovery targets as hours, for example 4 or 0.5';
  END;
  IF v_rto < 0 OR v_rto > 8760 OR v_rpo < 0 OR v_rpo > 8760 THEN RAISE EXCEPTION 'Recovery targets are between 0 and 8,760 hours'; END IF;
  IF length(coalesce(p_data->>'scope_name', '')) > 200 THEN RAISE EXCEPTION 'The process or site name can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'dependencies', '')) > 4000 THEN RAISE EXCEPTION 'Dependencies can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'plan_text', '')) > 100000 THEN RAISE EXCEPTION 'A plan can be up to 100,000 characters'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.continuity_plans (tenant_id, name, scope_type, scope_name, owner_id, rto_hours, rpo_hours, dependencies,
      plan_text, status, review_on, created_by)
    VALUES (p_tenant, v_name, v_scope, btrim(coalesce(p_data->>'scope_name', '')), coalesce(v_owner, auth.uid()), v_rto, v_rpo,
      coalesce(p_data->>'dependencies', ''), coalesce(p_data->>'plan_text', ''), v_status,
      coalesce(v_review, (current_date + interval '1 year')::date), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.continuity_plans SET name = v_name, scope_type = v_scope, scope_name = btrim(coalesce(p_data->>'scope_name', '')),
      owner_id = v_owner, rto_hours = v_rto, rpo_hours = v_rpo, dependencies = coalesce(p_data->>'dependencies', ''),
      plan_text = coalesce(p_data->>'plan_text', plan_text), status = v_status, review_on = v_review, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Marks the plan reviewed today and sets the next review a year out
CREATE FUNCTION grc.review_continuity_plan(p_tenant UUID, p_id UUID)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_next DATE := (current_date + interval '1 year')::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE grc.continuity_plans SET last_reviewed_on = current_date, review_on = v_next, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_next;
END;
$$;

-- ============================================================ exercises and drills
CREATE FUNCTION grc.save_continuity_exercise(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_type TEXT := coalesce(nullif(p_data->>'exercise_type', ''), 'fire_drill');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'completed');
  v_held DATE := grc.date_or_null(p_data->>'held_on');
  v_plan UUID := grc.uuid_or_null(p_data->>'plan_id');
  v_people INT;
  v_minutes NUMERIC;
  v_target NUMERIC;
  v_met BOOLEAN;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_type NOT IN ('fire_drill', 'evacuation', 'tabletop', 'dr_test', 'outage') THEN RAISE EXCEPTION 'Choose the type of exercise'; END IF;
  IF v_status NOT IN ('planned', 'completed', 'cancelled') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_held IS NULL THEN RAISE EXCEPTION 'Add the date'; END IF;
  IF v_status = 'completed' AND v_held > current_date THEN RAISE EXCEPTION 'A completed exercise can''t be in the future. Set it to planned.'; END IF;
  IF v_plan IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.continuity_plans WHERE id = v_plan AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose one of your plans';
  END IF;
  BEGIN
    v_people := nullif(btrim(coalesce(p_data->>'participants', '')), '')::int;
    v_minutes := nullif(btrim(coalesce(p_data->>'duration_minutes', '')), '')::numeric;
    v_target := nullif(btrim(coalesce(p_data->>'target_minutes', '')), '')::numeric;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter people and minutes as numbers';
  END;
  IF v_people < 0 OR v_minutes < 0 OR v_target < 0 THEN RAISE EXCEPTION 'Numbers can''t be below zero'; END IF;
  IF v_minutes > 525600 OR v_target > 525600 THEN RAISE EXCEPTION 'Minutes can be up to one year (525,600)'; END IF;
  IF length(coalesce(p_data->>'findings', '')) > 8000 THEN RAISE EXCEPTION 'Findings can be up to 8,000 characters'; END IF;
  -- Target met: what was entered, otherwise worked out from the time against the target
  v_met := CASE WHEN p_data->>'target_met' IN ('true', 'false') THEN (p_data->>'target_met')::boolean
                WHEN v_minutes IS NOT NULL AND v_target IS NOT NULL THEN v_minutes <= v_target END;
  IF v_status <> 'completed' THEN v_met := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.continuity_exercises (tenant_id, plan_id, exercise_type, title, held_on, site, participants, duration_minutes,
      target_minutes, target_met, findings, status, created_by)
    VALUES (p_tenant, v_plan, v_type, left(btrim(coalesce(p_data->>'title', '')), 200), v_held, left(btrim(coalesce(p_data->>'site', '')), 200),
      v_people, v_minutes, v_target, v_met, coalesce(p_data->>'findings', ''), v_status, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.continuity_exercises SET plan_id = v_plan, exercise_type = v_type, title = left(btrim(coalesce(p_data->>'title', '')), 200),
      held_on = v_held, site = left(btrim(coalesce(p_data->>'site', '')), 200), participants = v_people, duration_minutes = v_minutes,
      target_minutes = v_target, target_met = v_met, findings = coalesce(p_data->>'findings', ''), status = v_status, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ follow-up actions
CREATE FUNCTION grc.save_continuity_action(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_text TEXT := btrim(coalesce(p_data->>'action', ''));
  v_exercise UUID := grc.uuid_or_null(p_data->>'exercise_id');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_text) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Say what needs doing'; END IF;
  IF v_status NOT IN ('open', 'done') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF p_id IS NULL THEN
    IF v_exercise IS NULL OR NOT EXISTS (SELECT 1 FROM grc.continuity_exercises WHERE id = v_exercise AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Not found';
    END IF;
    INSERT INTO grc.continuity_actions (tenant_id, exercise_id, action, owner_id, due_on, status, done_on, created_by)
    VALUES (p_tenant, v_exercise, v_text, v_owner, grc.date_or_null(p_data->>'due_on'), v_status,
      CASE WHEN v_status = 'done' THEN current_date END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.continuity_actions SET action = v_text, owner_id = v_owner, due_on = grc.date_or_null(p_data->>'due_on'),
      status = v_status, done_on = CASE WHEN v_status = 'done' THEN coalesce(done_on, current_date) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ delete
-- Plans and exercises: owners and admins. A follow-up action: anyone who can edit.
CREATE FUNCTION grc.delete_continuity(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  IF p_kind = 'plan' THEN
    PERFORM accounting.require_manager(p_tenant);
    DELETE FROM grc.continuity_plans WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'exercise' THEN
    PERFORM accounting.require_manager(p_tenant);
    DELETE FROM grc.continuity_exercises WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'action' THEN
    PERFORM accounting.require_member(p_tenant);
    DELETE FROM grc.continuity_actions WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.continuity(UUID), grc.save_continuity_plan(UUID, UUID, JSONB), grc.review_continuity_plan(UUID, UUID),
  grc.save_continuity_exercise(UUID, UUID, JSONB), grc.save_continuity_action(UUID, UUID, JSONB), grc.delete_continuity(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.continuity(UUID), grc.save_continuity_plan(UUID, UUID, JSONB), grc.review_continuity_plan(UUID, UUID),
  grc.save_continuity_exercise(UUID, UUID, JSONB), grc.save_continuity_action(UUID, UUID, JSONB), grc.delete_continuity(UUID, TEXT, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
