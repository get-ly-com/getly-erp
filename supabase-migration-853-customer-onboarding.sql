-- 853 Customer onboarding plans (/saas/crm/onboarding)
--
-- An onboarding plan IS a project (projects.projects.kind = 'onboarding'), built from a template.
-- Projects already give tasks, owners (assignees), due dates, stages (to do / doing / done), milestones
-- and blocked-by links, so nothing is duplicated:
--   * each template phase (kickoff, setup, data import, training, go-live, review) becomes a milestone
--     (projects.milestones.phase), and its tasks hang off that milestone
--   * projects.tasks gets owner_role (who does it) and customer_visible (shown to the customer)
--   * projects.onboardings holds the customer success side: company, deal, target go-live, health,
--     go-live date, handover to account management, onboarding NPS, the share link
--   * projects.onboarding_blockers records what is holding a plan up
-- The plan opens in /saas/projects/[id] like any project for the full task view.
--
-- Starting a plan: by hand from the page (won deals waiting are listed there), or automatically when a
-- deal moves to a won stage and the tenant has a template marked "start automatically" (trigger on
-- crm.deals; it never blocks the win).
-- Customer view: the existing customer portal (Onboarding tab, marketing.portal_onboarding) and a
-- tokenised read-only link (/onboarding/[token], public.onboarding_shared). Both show only
-- customer-visible tasks and phases.

-- ============================================================ project columns
-- Nullable on purpose: save_project and save_task insert whole rows (SELECT p.*), so a NOT NULL
-- column would break them. NULL kind means an ordinary project.
ALTER TABLE projects.projects ADD COLUMN IF NOT EXISTS kind TEXT;
ALTER TABLE projects.projects DROP CONSTRAINT IF EXISTS projects_kind_check;
ALTER TABLE projects.projects ADD CONSTRAINT projects_kind_check CHECK (kind IS NULL OR kind IN ('project', 'onboarding'));
ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS owner_role TEXT;
ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS customer_visible BOOLEAN;
ALTER TABLE projects.milestones ADD COLUMN IF NOT EXISTS phase TEXT;
ALTER TABLE projects.milestones ADD COLUMN IF NOT EXISTS customer_visible BOOLEAN;

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS projects.onboarding_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  description TEXT CHECK (length(description) <= 2000),
  target_days INT NOT NULL DEFAULT 30 CHECK (target_days BETWEEN 1 AND 365),
  auto_start BOOLEAN NOT NULL DEFAULT false,
  archived BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS onboarding_templates_tenant ON projects.onboarding_templates (tenant_id);
CREATE UNIQUE INDEX IF NOT EXISTS onboarding_templates_one_auto ON projects.onboarding_templates (tenant_id) WHERE auto_start AND NOT archived;

CREATE TABLE IF NOT EXISTS projects.onboarding_template_tasks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  template_id UUID NOT NULL REFERENCES projects.onboarding_templates(id) ON DELETE CASCADE,
  phase TEXT NOT NULL CHECK (phase IN ('kickoff', 'setup', 'data_import', 'training', 'go_live', 'review')),
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
  description TEXT CHECK (length(description) <= 5000),
  owner_role TEXT NOT NULL DEFAULT 'onboarding_manager'
    CHECK (owner_role IN ('onboarding_manager', 'account_owner', 'implementation', 'trainer', 'support', 'customer')),
  due_day INT NOT NULL DEFAULT 0 CHECK (due_day BETWEEN 0 AND 365),
  customer_visible BOOLEAN NOT NULL DEFAULT false,
  position INT NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS onboarding_template_tasks_template ON projects.onboarding_template_tasks (template_id, position);

CREATE TABLE IF NOT EXISTS projects.onboardings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL UNIQUE REFERENCES projects.projects(id) ON DELETE CASCADE,
  template_id UUID REFERENCES projects.onboarding_templates(id) ON DELETE SET NULL,
  deal_id UUID UNIQUE REFERENCES crm.deals(id) ON DELETE SET NULL,
  company_id UUID REFERENCES crm.companies(id) ON DELETE SET NULL,
  owner_id UUID,
  account_manager_id UUID,
  roles JSONB NOT NULL DEFAULT '{}'::jsonb,
  start_date DATE NOT NULL,
  target_go_live DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'live', 'handed_over', 'cancelled')),
  went_live_on DATE,
  handed_over_at TIMESTAMPTZ,
  handover_note TEXT CHECK (length(handover_note) <= 2000),
  nps INT CHECK (nps BETWEEN 0 AND 10),
  nps_comment TEXT CHECK (length(nps_comment) <= 2000),
  share_token TEXT UNIQUE,
  started_by TEXT NOT NULL DEFAULT 'manual' CHECK (started_by IN ('manual', 'deal_won')),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (target_go_live >= start_date)
);
CREATE INDEX IF NOT EXISTS onboardings_tenant ON projects.onboardings (tenant_id, status);
CREATE INDEX IF NOT EXISTS onboardings_company ON projects.onboardings (company_id);

CREATE TABLE IF NOT EXISTS projects.onboarding_blockers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  onboarding_id UUID NOT NULL REFERENCES projects.onboardings(id) ON DELETE CASCADE,
  task_id UUID REFERENCES projects.tasks(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
  detail TEXT CHECK (length(detail) <= 2000),
  waiting_on TEXT NOT NULL DEFAULT 'customer' CHECK (waiting_on IN ('us', 'customer', 'third_party')),
  raised_by UUID,
  raised_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at TIMESTAMPTZ,
  resolution TEXT CHECK (length(resolution) <= 2000)
);
CREATE INDEX IF NOT EXISTS onboarding_blockers_plan ON projects.onboarding_blockers (onboarding_id);

-- ============================================================ row level security
-- Reads go through the RPCs; members may also select their own tenant's rows.
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['onboarding_templates', 'onboarding_template_tasks', 'onboardings', 'onboarding_blockers'] LOOP
    EXECUTE format('ALTER TABLE projects.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON projects.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON projects.%I FOR SELECT TO authenticated USING (projects.is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON projects.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON projects.%I TO authenticated', t);
  END LOOP;
END;
$$;

-- ============================================================ helpers
CREATE OR REPLACE FUNCTION projects.onboarding_phases()
RETURNS TEXT[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT ARRAY['kickoff', 'setup', 'data_import', 'training', 'go_live', 'review'];
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_phase_label(p_phase TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_phase WHEN 'kickoff' THEN 'Kickoff' WHEN 'setup' THEN 'Setup' WHEN 'data_import' THEN 'Data import'
    WHEN 'training' THEN 'Training' WHEN 'go_live' THEN 'Go-live' WHEN 'review' THEN 'Review' ELSE p_phase END;
$$;

-- Template days are relative to kickoff. Days up to the template's go-live are stretched or squeezed
-- to fit the plan's own go-live date; days after go-live (review) keep their gap after go-live.
CREATE OR REPLACE FUNCTION projects.onboarding_due(p_start DATE, p_target DATE, p_template_days INT, p_day INT)
RETURNS DATE LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_day <= p_template_days
    THEN p_start + round(p_day * (p_target - p_start)::numeric / greatest(p_template_days, 1))::int
    ELSE p_target + (p_day - p_template_days) END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_can_manage(o projects.onboardings)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT projects.is_manager(o.tenant_id) OR (coalesce(projects.role_of(o.tenant_id), 'viewer') <> 'viewer' AND (
    o.owner_id = auth.uid() OR EXISTS (SELECT 1 FROM projects.projects p WHERE p.id = o.project_id AND p.manager_id = auth.uid())));
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_get(p_tenant UUID, p_id UUID, p_lock BOOLEAN DEFAULT false)
RETURNS projects.onboardings LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o projects.onboardings;
BEGIN
  IF p_lock THEN
    SELECT * INTO o FROM projects.onboardings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  ELSE
    SELECT * INTO o FROM projects.onboardings WHERE id = p_id AND tenant_id = p_tenant;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Onboarding plan not found'; END IF;
  RETURN o;
END;
$$;

-- Progress, overdue work, blockers and health for one plan
CREATE OR REPLACE FUNCTION projects.onboarding_stats(o projects.onboardings)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t RECORD;
  v_blockers INT;
  v_progress INT;
  v_elapsed INT;
  v_phase TEXT;
  v_health TEXT := 'on_track';
  reasons TEXT[] := '{}';
BEGIN
  SELECT count(*) AS total,
         count(*) FILTER (WHERE s.is_done) AS done,
         count(*) FILTER (WHERE NOT s.is_done AND k.due_date < current_date) AS overdue,
         count(*) FILTER (WHERE NOT s.is_done AND k.due_date < current_date AND k.owner_role = 'customer') AS customer_overdue,
         count(*) FILTER (WHERE coalesce(k.customer_visible, false)) AS visible
    INTO t
    FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id
   WHERE k.project_id = o.project_id;

  SELECT count(*) INTO v_blockers FROM projects.onboarding_blockers b WHERE b.onboarding_id = o.id AND b.resolved_at IS NULL;

  -- The current phase is the earliest phase that still has open work
  SELECT m.phase INTO v_phase
    FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id JOIN projects.milestones m ON m.id = k.milestone_id
   WHERE k.project_id = o.project_id AND NOT s.is_done AND m.phase IS NOT NULL
   ORDER BY array_position(projects.onboarding_phases(), m.phase) LIMIT 1;

  v_progress := CASE WHEN t.total = 0 THEN 0 ELSE round(t.done::numeric * 100 / t.total) END;
  IF o.target_go_live > o.start_date THEN
    v_elapsed := greatest(0, least(100, round((current_date - o.start_date)::numeric * 100 / (o.target_go_live - o.start_date))));
  END IF;

  IF o.status IN ('live', 'handed_over') THEN
    v_health := 'live';
  ELSIF o.status = 'cancelled' THEN
    v_health := 'cancelled';
  ELSE
    IF o.target_go_live < current_date THEN
      reasons := array_append(reasons, ('Go-live was due ' || to_char(o.target_go_live, 'FMDD Mon YYYY'))::text);
      v_health := 'late';
    END IF;
    IF t.overdue > 0 THEN
      reasons := array_append(reasons, (t.overdue || CASE WHEN t.overdue = 1 THEN ' task is' ELSE ' tasks are' END || ' overdue'
        || CASE WHEN t.customer_overdue > 0 THEN ' (' || t.customer_overdue || ' with the customer)' ELSE '' END)::text);
    END IF;
    IF v_blockers > 0 THEN
      reasons := array_append(reasons, (v_blockers || CASE WHEN v_blockers = 1 THEN ' open blocker' ELSE ' open blockers' END)::text);
    END IF;
    IF v_elapsed IS NOT NULL AND t.total > 0 AND v_elapsed - v_progress > 20 THEN
      reasons := array_append(reasons, 'Work is behind the calendar'::text);
    END IF;
    IF v_health <> 'late' AND cardinality(reasons) > 0 THEN
      v_health := 'at_risk';
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'tasks_total', t.total, 'tasks_done', t.done, 'tasks_overdue', t.overdue, 'customer_overdue', t.customer_overdue,
    'visible_tasks', t.visible, 'blockers', v_blockers, 'progress', v_progress, 'elapsed', v_elapsed,
    'phase', coalesce(v_phase, CASE WHEN t.total > 0 THEN 'review' ELSE 'kickoff' END),
    'health', v_health, 'reasons', to_jsonb(reasons),
    'days_left', CASE WHEN o.status = 'active' THEN o.target_go_live - current_date END,
    'days_to_live', CASE WHEN o.went_live_on IS NOT NULL THEN o.went_live_on - o.start_date END);
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_json(o projects.onboardings)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (to_jsonb(o) - 'share_token') || jsonb_build_object(
    'name', p.name, 'number', p.number,
    'company_name', (SELECT c.name FROM crm.companies c WHERE c.id = o.company_id),
    'deal_title', (SELECT d.title FROM crm.deals d WHERE d.id = o.deal_id),
    'deal_value', (SELECT d.value FROM crm.deals d WHERE d.id = o.deal_id),
    'template_name', (SELECT t.name FROM projects.onboarding_templates t WHERE t.id = o.template_id),
    'owner_name', projects.person_name(o.tenant_id, o.owner_id),
    'account_manager_name', projects.person_name(o.tenant_id, o.account_manager_id),
    'shared', o.share_token IS NOT NULL,
    'can_manage', projects.onboarding_can_manage(o),
    'stats', projects.onboarding_stats(o))
  FROM projects.projects p WHERE p.id = o.project_id;
$$;

-- What the customer sees: customer-visible phases and tasks only, no internal names or notes
CREATE OR REPLACE FUNCTION projects.onboarding_customer_json(o projects.onboardings)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'name', p.name,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = o.tenant_id),
    'customer', (SELECT c.name FROM crm.companies c WHERE c.id = o.company_id),
    'status', o.status,
    'start_date', o.start_date,
    'target_go_live', o.target_go_live,
    'went_live_on', o.went_live_on,
    'contact', projects.person_name(o.tenant_id, o.owner_id),
    'progress', (projects.onboarding_stats(o))->'progress',
    'updated_at', greatest(o.updated_at, (SELECT max(k.updated_at) FROM projects.tasks k WHERE k.project_id = o.project_id)),
    'phases', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'phase', m.phase, 'label', m.name, 'due_date', m.due_date, 'reached', m.reached_at IS NOT NULL,
        'tasks_total', (SELECT count(*) FROM projects.tasks k WHERE k.milestone_id = m.id AND k.customer_visible),
        'tasks_done', (SELECT count(*) FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id
                        WHERE k.milestone_id = m.id AND k.customer_visible AND s.is_done))
        ORDER BY array_position(projects.onboarding_phases(), m.phase), m.position)
      FROM projects.milestones m WHERE m.project_id = o.project_id AND coalesce(m.customer_visible, true)), '[]'::jsonb),
    'tasks', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'title', k.title, 'phase', m.phase, 'due_date', k.due_date, 'done', s.is_done, 'done_on', k.done_at::date,
        'yours', k.owner_role = 'customer')
        ORDER BY array_position(projects.onboarding_phases(), m.phase), k.due_date NULLS LAST, k.position)
      FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id LEFT JOIN projects.milestones m ON m.id = k.milestone_id
      WHERE k.project_id = o.project_id AND k.customer_visible), '[]'::jsonb))
  FROM projects.projects p WHERE p.id = o.project_id;
$$;

-- Builds the plan: project, stages, a milestone per phase, tasks with owners and dates. No gate here;
-- callers check permissions (onboarding_start) or run as the deal-won hook.
CREATE OR REPLACE FUNCTION projects.onboarding_build(p_tenant UUID, p_template UUID, p_deal UUID, p_company UUID, p_name TEXT,
  p_start DATE, p_target DATE, p_owner UUID, p_roles JSONB, p_source TEXT, p_actor UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  tpl projects.onboarding_templates;
  d crm.deals;
  v_company UUID := p_company;
  v_company_name TEXT;
  v_customer UUID;
  v_start DATE := coalesce(p_start, current_date);
  v_target DATE;
  v_name TEXT;
  v_roles JSONB := '{}'::jsonb;
  r TEXT;
  v_user UUID;
  v_project UUID := gen_random_uuid();
  v_first_stage UUID;
  v_plan UUID := gen_random_uuid();
BEGIN
  SELECT * INTO tpl FROM projects.onboarding_templates WHERE id = p_template AND tenant_id = p_tenant AND NOT archived;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose an onboarding template'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.onboarding_template_tasks WHERE template_id = tpl.id) THEN
    RAISE EXCEPTION 'This template has no tasks yet. Add some first.';
  END IF;

  IF p_deal IS NOT NULL THEN
    SELECT * INTO d FROM crm.deals WHERE id = p_deal AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
    IF EXISTS (SELECT 1 FROM projects.onboardings WHERE deal_id = p_deal) THEN
      RAISE EXCEPTION 'This deal already has an onboarding plan';
    END IF;
    v_company := coalesce(v_company, d.company_id);
  END IF;
  IF v_company IS NOT NULL THEN
    SELECT c.name, c.customer_id INTO v_company_name, v_customer FROM crm.companies c WHERE c.id = v_company AND c.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Company not found'; END IF;
  END IF;
  IF v_company IS NULL AND p_deal IS NULL THEN RAISE EXCEPTION 'Choose the customer company or a won deal'; END IF;

  v_target := coalesce(p_target, v_start + tpl.target_days);
  IF v_target <= v_start THEN RAISE EXCEPTION 'The go-live date must be after the start date'; END IF;
  IF v_target > v_start + 730 THEN RAISE EXCEPTION 'Keep go-live within two years of the start'; END IF;

  v_name := left(coalesce(nullif(btrim(p_name), ''), coalesce(v_company_name, d.title) || ' onboarding'), 200);

  -- Who does each role. Unknown roles and people outside the team are ignored.
  IF p_roles IS NOT NULL AND jsonb_typeof(p_roles) = 'object' THEN
    FOR r IN SELECT jsonb_object_keys(p_roles) LOOP
      IF r IN ('onboarding_manager', 'account_owner', 'implementation', 'trainer', 'support') THEN
        v_user := projects.uid(p_roles->r);
        IF v_user IS NOT NULL THEN
          IF NOT projects.is_person(p_tenant, v_user) THEN RAISE EXCEPTION 'Choose people from your team'; END IF;
          v_roles := v_roles || jsonb_build_object(r, v_user);
        END IF;
      END IF;
    END LOOP;
  END IF;
  IF p_owner IS NOT NULL AND NOT projects.is_person(p_tenant, p_owner) THEN RAISE EXCEPTION 'Choose an owner from your team'; END IF;
  IF p_owner IS NOT NULL AND NOT v_roles ? 'onboarding_manager' THEN v_roles := v_roles || jsonb_build_object('onboarding_manager', p_owner); END IF;
  IF NOT v_roles ? 'account_owner' AND d.owner_id IS NOT NULL AND projects.is_person(p_tenant, d.owner_id) THEN
    v_roles := v_roles || jsonb_build_object('account_owner', d.owner_id);
  END IF;

  INSERT INTO projects.projects (id, tenant_id, number, name, description, customer_id, company_id, manager_id, status,
      start_date, end_date, billing_type, created_by, kind)
    VALUES (v_project, p_tenant, projects.next_number(p_tenant), v_name,
      left('Customer onboarding' || coalesce(' for ' || v_company_name, '') || ', from the ' || tpl.name || ' template.', 5000),
      v_customer, v_company, coalesce(p_owner, (v_roles->>'onboarding_manager')::uuid, p_actor), 'active',
      v_start, v_target, 'non_billable', p_actor, 'onboarding');

  INSERT INTO projects.stages (tenant_id, project_id, name, position, is_done)
    VALUES (p_tenant, v_project, 'To do', 0, false), (p_tenant, v_project, 'In progress', 1, false), (p_tenant, v_project, 'Done', 2, true);
  SELECT id INTO v_first_stage FROM projects.stages WHERE project_id = v_project AND position = 0;

  INSERT INTO projects.milestones (tenant_id, project_id, name, due_date, position, phase, customer_visible)
    SELECT p_tenant, v_project, projects.onboarding_phase_label(ph), NULL, array_position(projects.onboarding_phases(), ph), ph, true
      FROM (SELECT DISTINCT phase AS ph FROM projects.onboarding_template_tasks WHERE template_id = tpl.id) x;
  -- Go-live is always a milestone, even if the template has no go-live tasks
  IF NOT EXISTS (SELECT 1 FROM projects.milestones WHERE project_id = v_project AND phase = 'go_live') THEN
    INSERT INTO projects.milestones (tenant_id, project_id, name, position, phase, customer_visible)
      VALUES (p_tenant, v_project, 'Go-live', 5, 'go_live', true);
  END IF;

  INSERT INTO projects.tasks (tenant_id, project_id, stage_id, milestone_id, title, description, assignees, due_date,
      position, owner_role, customer_visible, tags, created_by)
    SELECT p_tenant, v_project, v_first_stage, m.id, tt.title, tt.description,
      CASE WHEN v_roles ? tt.owner_role THEN ARRAY[(v_roles->>tt.owner_role)::uuid] ELSE '{}'::uuid[] END,
      projects.onboarding_due(v_start, v_target, tpl.target_days, tt.due_day),
      row_number() OVER (ORDER BY array_position(projects.onboarding_phases(), tt.phase), tt.due_day, tt.position) - 1,
      tt.owner_role, tt.customer_visible, ARRAY['onboarding'], p_actor
    FROM projects.onboarding_template_tasks tt
    JOIN projects.milestones m ON m.project_id = v_project AND m.phase = tt.phase
    WHERE tt.template_id = tpl.id;

  UPDATE projects.milestones m SET due_date = CASE WHEN m.phase = 'go_live' THEN v_target
      ELSE (SELECT max(k.due_date) FROM projects.tasks k WHERE k.milestone_id = m.id) END
    WHERE m.project_id = v_project;

  INSERT INTO projects.onboardings (id, tenant_id, project_id, template_id, deal_id, company_id, owner_id, roles,
      start_date, target_go_live, started_by, created_by)
    VALUES (v_plan, p_tenant, v_project, tpl.id, p_deal, v_company, coalesce(p_owner, (v_roles->>'onboarding_manager')::uuid),
      v_roles, v_start, v_target, p_source, p_actor);

  IF v_company IS NOT NULL OR p_deal IS NOT NULL THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, contact_id, company_id)
      VALUES (p_tenant, 'note', left('Onboarding started, go-live planned for ' || to_char(v_target, 'FMDD Mon YYYY'), 300),
        p_deal, d.contact_id, v_company);
  END IF;
  RETURN v_plan;
END;
$$;

-- ============================================================ read
CREATE OR REPLACE FUNCTION projects.onboarding_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_plans JSONB;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT coalesce(jsonb_agg(projects.onboarding_json(o) ORDER BY
      CASE o.status WHEN 'active' THEN 0 WHEN 'live' THEN 1 WHEN 'handed_over' THEN 2 ELSE 3 END, o.target_go_live, o.created_at DESC), '[]'::jsonb)
    INTO v_plans
    FROM (SELECT * FROM projects.onboardings WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 500) o;

  RETURN jsonb_build_object(
    'plans', v_plans,
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'description', t.description, 'target_days', t.target_days, 'auto_start', t.auto_start,
        'archived', t.archived, 'updated_at', t.updated_at,
        'in_use', (SELECT count(*) FROM projects.onboardings o WHERE o.template_id = t.id AND o.status = 'active'),
        'tasks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'phase', x.phase, 'title', x.title, 'description', x.description,
            'owner_role', x.owner_role, 'due_day', x.due_day, 'customer_visible', x.customer_visible)
            ORDER BY array_position(projects.onboarding_phases(), x.phase), x.due_day, x.position)
          FROM projects.onboarding_template_tasks x WHERE x.template_id = t.id), '[]'::jsonb))
        ORDER BY t.archived, t.name)
      FROM projects.onboarding_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    -- Won deals from the last year with no plan yet
    'won_deals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'value', d.value, 'closed_at', d.closed_at,
        'company_id', d.company_id, 'company_name', (SELECT c.name FROM crm.companies c WHERE c.id = d.company_id),
        'owner_id', d.owner_id, 'owner_name', projects.person_name(p_tenant, d.owner_id)) ORDER BY d.closed_at DESC NULLS LAST)
      FROM (SELECT d.* FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
             WHERE d.tenant_id = p_tenant AND s.kind = 'won' AND coalesce(d.closed_at, d.updated_at) > now() - interval '365 days'
               AND NOT EXISTS (SELECT 1 FROM projects.onboardings o WHERE o.deal_id = d.id)
             ORDER BY d.closed_at DESC NULLS LAST LIMIT 50) d), '[]'::jsonb),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT id, name FROM crm.companies WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) c), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', projects.person_name(p_tenant, m.user_id),
        'email', u.email, 'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY projects.person_name(p_tenant, m.user_id))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::jsonb),
    'is_manager', projects.is_manager(p_tenant),
    'stats', jsonb_build_object(
      'active', (SELECT count(*) FROM jsonb_array_elements(v_plans) x WHERE x->>'status' = 'active'),
      'on_track', (SELECT count(*) FROM jsonb_array_elements(v_plans) x WHERE x->'stats'->>'health' = 'on_track'),
      'at_risk', (SELECT count(*) FROM jsonb_array_elements(v_plans) x WHERE x->'stats'->>'health' = 'at_risk'),
      'late', (SELECT count(*) FROM jsonb_array_elements(v_plans) x WHERE x->'stats'->>'health' = 'late'),
      'overdue_tasks', (SELECT coalesce(sum((x->'stats'->>'tasks_overdue')::int), 0) FROM jsonb_array_elements(v_plans) x WHERE x->>'status' = 'active'),
      'avg_days_to_live', (SELECT round(avg(o.went_live_on - o.start_date)) FROM projects.onboardings o
        WHERE o.tenant_id = p_tenant AND o.went_live_on IS NOT NULL AND o.went_live_on > current_date - 365),
      'nps', (SELECT CASE WHEN count(*) = 0 THEN NULL ELSE round((count(*) FILTER (WHERE o.nps >= 9) - count(*) FILTER (WHERE o.nps <= 6)) * 100.0 / count(*)) END
        FROM projects.onboardings o WHERE o.tenant_id = p_tenant AND o.nps IS NOT NULL),
      'nps_answers', (SELECT count(*) FROM projects.onboardings o WHERE o.tenant_id = p_tenant AND o.nps IS NOT NULL)));
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
BEGIN
  PERFORM projects.require_member(p_tenant);
  o := projects.onboarding_get(p_tenant, p_id);
  RETURN projects.onboarding_json(o) || jsonb_build_object(
    'share_token', CASE WHEN projects.onboarding_can_manage(o) THEN o.share_token END,
    'tasks', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', k.id, 'title', k.title, 'description', k.description, 'phase', m.phase, 'owner_role', k.owner_role,
        'assignees', k.assignees,
        'assignee_names', (SELECT coalesce(jsonb_agg(projects.person_name(p_tenant, a)), '[]'::jsonb) FROM unnest(k.assignees) a),
        'due_date', k.due_date, 'done', s.is_done, 'done_at', k.done_at, 'customer_visible', coalesce(k.customer_visible, false),
        'overdue', NOT s.is_done AND k.due_date < current_date, 'blocked_by', k.blocked_by)
        ORDER BY array_position(projects.onboarding_phases(), m.phase) NULLS LAST, k.due_date NULLS LAST, k.position)
      FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id LEFT JOIN projects.milestones m ON m.id = k.milestone_id
      WHERE k.project_id = o.project_id), '[]'::jsonb),
    'phases', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'phase', m.phase, 'label', m.name, 'due_date', m.due_date,
        'reached_at', m.reached_at, 'customer_visible', coalesce(m.customer_visible, true))
        ORDER BY array_position(projects.onboarding_phases(), m.phase) NULLS LAST, m.position)
      FROM projects.milestones m WHERE m.project_id = o.project_id), '[]'::jsonb),
    'blockers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'detail', b.detail, 'waiting_on', b.waiting_on,
        'task_id', b.task_id, 'task_title', (SELECT k.title FROM projects.tasks k WHERE k.id = b.task_id),
        'raised_by', projects.person_name(p_tenant, b.raised_by), 'raised_at', b.raised_at, 'resolved_at', b.resolved_at, 'resolution', b.resolution)
        ORDER BY b.resolved_at IS NOT NULL, b.raised_at DESC)
      FROM projects.onboarding_blockers b WHERE b.onboarding_id = o.id), '[]'::jsonb),
    'roles_named', (SELECT coalesce(jsonb_object_agg(key, projects.person_name(p_tenant, value::uuid)), '{}'::jsonb)
      FROM jsonb_each_text(o.roles)));
END;
$$;

-- ============================================================ write
CREATE OR REPLACE FUNCTION projects.onboarding_start(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF projects.uid(p_data->'deal_id') IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
       WHERE d.id = projects.uid(p_data->'deal_id') AND d.tenant_id = p_tenant AND s.kind = 'won') THEN
    RAISE EXCEPTION 'Win the deal first, then start its onboarding';
  END IF;
  v_id := projects.onboarding_build(p_tenant, projects.uid(p_data->'template_id'), projects.uid(p_data->'deal_id'),
    projects.uid(p_data->'company_id'), projects.txt(p_data->'name', 200, 'the name'),
    projects.day(p_data->'start_date', 'start'), projects.day(p_data->'target_go_live', 'go-live'),
    projects.uid(p_data->'owner_id'), p_data->'roles', 'manual', auth.uid());
  RETURN projects.onboarding_json(projects.onboarding_get(p_tenant, v_id));
END;
$$;

-- Change the plan: name, go-live date (optionally moving open tasks by the same number of days),
-- owner, account manager, cancel or reopen
CREATE OR REPLACE FUNCTION projects.onboarding_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  v_target DATE;
  v_shift INT;
  v_user UUID;
  v_status TEXT;
  v_name TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  o := projects.onboarding_get(p_tenant, p_id, true);
  IF NOT projects.onboarding_can_manage(o) THEN
    RAISE EXCEPTION 'Only the plan owner, the project manager, owners and admins can change this plan';
  END IF;

  IF p_data ? 'name' THEN
    v_name := projects.txt(p_data->'name', 200, 'the name');
    IF v_name IS NULL THEN RAISE EXCEPTION 'Give the plan a name'; END IF;
    UPDATE projects.projects SET name = v_name, updated_at = now() WHERE id = o.project_id;
  END IF;

  IF p_data ? 'target_go_live' THEN
    v_target := projects.day(p_data->'target_go_live', 'go-live');
    IF v_target IS NULL OR v_target <= o.start_date THEN RAISE EXCEPTION 'The go-live date must be after the start date'; END IF;
    IF v_target > o.start_date + 730 THEN RAISE EXCEPTION 'Keep go-live within two years of the start'; END IF;
    v_shift := v_target - o.target_go_live;
    IF v_shift <> 0 AND coalesce((p_data->>'shift_tasks')::boolean, false) THEN
      UPDATE projects.tasks k SET due_date = k.due_date + v_shift, updated_at = now()
        FROM projects.stages s WHERE s.id = k.stage_id AND k.project_id = o.project_id AND NOT s.is_done AND k.due_date IS NOT NULL;
      UPDATE projects.milestones SET due_date = due_date + v_shift WHERE project_id = o.project_id AND reached_at IS NULL AND due_date IS NOT NULL;
    END IF;
    UPDATE projects.milestones SET due_date = v_target WHERE project_id = o.project_id AND phase = 'go_live';
    UPDATE projects.projects SET end_date = v_target, updated_at = now() WHERE id = o.project_id;
    o.target_go_live := v_target;
  END IF;

  IF p_data ? 'owner_id' THEN
    v_user := projects.uid(p_data->'owner_id');
    IF v_user IS NOT NULL AND NOT projects.is_person(p_tenant, v_user) THEN RAISE EXCEPTION 'Choose an owner from your team'; END IF;
    o.owner_id := v_user;
    IF v_user IS NOT NULL THEN
      o.roles := o.roles || jsonb_build_object('onboarding_manager', v_user);
      UPDATE projects.projects SET manager_id = v_user, updated_at = now() WHERE id = o.project_id;
    END IF;
  END IF;
  IF p_data ? 'account_manager_id' THEN
    v_user := projects.uid(p_data->'account_manager_id');
    IF v_user IS NOT NULL AND NOT projects.is_person(p_tenant, v_user) THEN RAISE EXCEPTION 'Choose an account manager from your team'; END IF;
    o.account_manager_id := v_user;
  END IF;

  IF p_data ? 'status' THEN
    v_status := p_data->>'status';
    IF v_status = 'cancelled' AND o.status <> 'cancelled' THEN
      o.status := 'cancelled';
      UPDATE projects.projects SET status = 'cancelled', updated_at = now() WHERE id = o.project_id;
    ELSIF v_status = 'active' AND o.status = 'cancelled' THEN
      o.status := 'active';
      UPDATE projects.projects SET status = 'active', updated_at = now() WHERE id = o.project_id;
    ELSIF v_status IS DISTINCT FROM o.status THEN
      RAISE EXCEPTION 'Use Go live and Hand over to move a plan on';
    END IF;
  END IF;

  UPDATE projects.onboardings SET target_go_live = o.target_go_live, owner_id = o.owner_id, account_manager_id = o.account_manager_id,
    roles = o.roles, status = o.status, updated_at = now() WHERE id = o.id;
  RETURN projects.onboarding_json(projects.onboarding_get(p_tenant, o.id));
END;
$$;

-- Add a task to a plan (p_id null, with onboarding_id and phase) or change one: done, owner role,
-- assignee, due date, customer visibility, phase
CREATE OR REPLACE FUNCTION projects.onboarding_task(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  k projects.tasks;
  st projects.stages;
  v_phase TEXT;
  v_milestone UUID;
  v_user UUID;
  v_done BOOLEAN;
  v_was_done BOOLEAN := false;
  v_title TEXT;
  v_role TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;

  IF p_id IS NOT NULL THEN
    SELECT * INTO k FROM projects.tasks WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
    SELECT * INTO o FROM projects.onboardings WHERE project_id = k.project_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
    SELECT is_done INTO v_was_done FROM projects.stages WHERE id = k.stage_id;
  ELSE
    o := projects.onboarding_get(p_tenant, projects.uid(p_data->'onboarding_id'));
    k.id := gen_random_uuid();
    k.tenant_id := p_tenant;
    k.project_id := o.project_id;
    k.assignees := '{}';
    k.priority := 'normal';
    k.tags := ARRAY['onboarding'];
    k.checklist := '[]';
    k.blocked_by := '{}';
    k.customer_visible := false;
    k.owner_role := 'onboarding_manager';
    k.created_by := auth.uid();
    k.created_at := now();
    SELECT * INTO st FROM projects.stages WHERE project_id = o.project_id ORDER BY position LIMIT 1;
    k.stage_id := st.id;
    k.position := coalesce((SELECT max(position) + 1 FROM projects.tasks WHERE project_id = o.project_id), 0);
  END IF;
  IF o.status = 'cancelled' THEN RAISE EXCEPTION 'This plan is cancelled. Reopen it to change its tasks.'; END IF;

  IF p_data ? 'title' OR p_id IS NULL THEN
    v_title := projects.txt(p_data->'title', 300, 'the title');
    IF v_title IS NULL THEN RAISE EXCEPTION 'Give the task a title'; END IF;
    k.title := v_title;
  END IF;
  IF p_data ? 'description' THEN k.description := projects.txt(p_data->'description', 10000, 'the description'); END IF;

  IF p_data ? 'phase' OR p_id IS NULL THEN
    v_phase := coalesce(p_data->>'phase', '');
    IF NOT v_phase = ANY (projects.onboarding_phases()) THEN RAISE EXCEPTION 'Choose a phase'; END IF;
    SELECT id INTO v_milestone FROM projects.milestones WHERE project_id = o.project_id AND phase = v_phase;
    IF v_milestone IS NULL THEN
      INSERT INTO projects.milestones (tenant_id, project_id, name, position, phase, customer_visible)
        VALUES (p_tenant, o.project_id, projects.onboarding_phase_label(v_phase), array_position(projects.onboarding_phases(), v_phase), v_phase, true)
        RETURNING id INTO v_milestone;
    END IF;
    k.milestone_id := v_milestone;
  END IF;

  IF p_data ? 'owner_role' THEN
    v_role := p_data->>'owner_role';
    IF v_role IS NULL OR v_role NOT IN ('onboarding_manager', 'account_owner', 'implementation', 'trainer', 'support', 'customer') THEN
      RAISE EXCEPTION 'Choose who owns the task';
    END IF;
    k.owner_role := v_role;
    -- A new owner role picks up the person in that role unless an assignee is given
    IF NOT p_data ? 'assignee_id' THEN
      k.assignees := CASE WHEN o.roles ? v_role THEN ARRAY[(o.roles->>v_role)::uuid] ELSE '{}'::uuid[] END;
    END IF;
  END IF;
  IF p_data ? 'assignee_id' THEN
    v_user := projects.uid(p_data->'assignee_id');
    IF v_user IS NOT NULL AND NOT projects.is_person(p_tenant, v_user) THEN RAISE EXCEPTION 'Choose someone from your team'; END IF;
    k.assignees := CASE WHEN v_user IS NULL THEN '{}'::uuid[] ELSE ARRAY[v_user] END;
  END IF;
  IF p_data ? 'due_date' THEN k.due_date := projects.day(p_data->'due_date', 'due'); END IF;
  IF p_data ? 'customer_visible' THEN k.customer_visible := coalesce((p_data->>'customer_visible')::boolean, false); END IF;

  IF p_data ? 'done' THEN
    v_done := coalesce((p_data->>'done')::boolean, false);
    IF v_done IS DISTINCT FROM coalesce(v_was_done, false) THEN
      IF v_done THEN
        PERFORM projects.check_blockers(k);
        SELECT * INTO st FROM projects.stages WHERE project_id = o.project_id AND is_done ORDER BY position DESC LIMIT 1;
      ELSE
        SELECT * INTO st FROM projects.stages WHERE project_id = o.project_id AND NOT is_done ORDER BY position LIMIT 1;
      END IF;
      IF st.id IS NULL THEN RAISE EXCEPTION 'This plan has no done stage. Open it in Projects to fix its stages.'; END IF;
      k.stage_id := st.id;
      k.done_at := CASE WHEN v_done THEN now() END;
    END IF;
  END IF;
  k.updated_at := now();

  IF p_id IS NULL THEN
    INSERT INTO projects.tasks SELECT k.*;
  ELSE
    UPDATE projects.tasks SET title = k.title, description = k.description, milestone_id = k.milestone_id, owner_role = k.owner_role,
      assignees = k.assignees, due_date = k.due_date, customer_visible = k.customer_visible, stage_id = k.stage_id,
      done_at = k.done_at, updated_at = k.updated_at
    WHERE id = k.id;
  END IF;
  UPDATE projects.onboardings SET updated_at = now() WHERE id = o.id;
  RETURN projects.task_json(k) || jsonb_build_object('plan', projects.onboarding_stats(projects.onboarding_get(p_tenant, o.id)));
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_blocker(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b projects.onboarding_blockers;
  o projects.onboardings;
  v_task UUID;
  v_title TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO b FROM projects.onboarding_blockers WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Blocker not found'; END IF;
    o := projects.onboarding_get(p_tenant, b.onboarding_id);
  ELSE
    o := projects.onboarding_get(p_tenant, projects.uid(p_data->'onboarding_id'));
    b.id := gen_random_uuid();
    b.tenant_id := p_tenant;
    b.onboarding_id := o.id;
    b.waiting_on := 'customer';
    b.raised_by := auth.uid();
    b.raised_at := now();
  END IF;

  IF p_data ? 'title' OR p_id IS NULL THEN
    v_title := projects.txt(p_data->'title', 300, 'the blocker');
    IF v_title IS NULL THEN RAISE EXCEPTION 'Say what is blocking the plan'; END IF;
    b.title := v_title;
  END IF;
  IF p_data ? 'detail' THEN b.detail := projects.txt(p_data->'detail', 2000, 'the detail'); END IF;
  IF p_data ? 'waiting_on' THEN
    IF coalesce(p_data->>'waiting_on', '') NOT IN ('us', 'customer', 'third_party') THEN RAISE EXCEPTION 'Choose who it is waiting on'; END IF;
    b.waiting_on := p_data->>'waiting_on';
  END IF;
  IF p_data ? 'task_id' THEN
    v_task := projects.uid(p_data->'task_id');
    IF v_task IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.tasks WHERE id = v_task AND project_id = o.project_id) THEN
      RAISE EXCEPTION 'Choose a task on this plan';
    END IF;
    b.task_id := v_task;
  END IF;
  IF p_data ? 'resolved' THEN
    IF coalesce((p_data->>'resolved')::boolean, false) THEN
      b.resolved_at := coalesce(b.resolved_at, now());
      b.resolution := coalesce(projects.txt(p_data->'resolution', 2000, 'the resolution'), b.resolution);
    ELSE
      b.resolved_at := NULL;
    END IF;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO projects.onboarding_blockers SELECT b.*;
  ELSE
    UPDATE projects.onboarding_blockers SET title = b.title, detail = b.detail, waiting_on = b.waiting_on, task_id = b.task_id,
      resolved_at = b.resolved_at, resolution = b.resolution WHERE id = b.id;
  END IF;
  UPDATE projects.onboardings SET updated_at = now() WHERE id = o.id;
  RETURN to_jsonb(b);
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_go_live(p_tenant UUID, p_id UUID, p_date DATE)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  v_day DATE := coalesce(p_date, current_date);
BEGIN
  PERFORM projects.require_editor(p_tenant);
  o := projects.onboarding_get(p_tenant, p_id, true);
  IF NOT projects.onboarding_can_manage(o) THEN
    RAISE EXCEPTION 'Only the plan owner, the project manager, owners and admins can mark go-live';
  END IF;
  IF o.status <> 'active' THEN RAISE EXCEPTION 'Only an active plan can go live'; END IF;
  IF v_day > current_date THEN RAISE EXCEPTION 'Go-live can’t be in the future'; END IF;
  IF v_day < o.start_date THEN RAISE EXCEPTION 'Go-live can’t be before the plan started'; END IF;
  UPDATE projects.onboardings SET status = 'live', went_live_on = v_day, updated_at = now() WHERE id = o.id;
  UPDATE projects.milestones SET reached_at = coalesce(reached_at, v_day::timestamp) WHERE project_id = o.project_id AND phase = 'go_live';
  IF o.company_id IS NOT NULL THEN
    INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, company_id)
      VALUES (p_tenant, 'note', left('Customer went live, ' || (v_day - o.start_date) || ' days after kickoff', 300), o.deal_id, o.company_id);
  END IF;
  RETURN projects.onboarding_json(projects.onboarding_get(p_tenant, o.id));
END;
$$;

-- Hand over to account management: who looks after the customer now, onboarding NPS, a note.
-- The project is marked done; the company owner moves to the account manager unless asked not to.
CREATE OR REPLACE FUNCTION projects.onboarding_handover(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  v_am UUID;
  v_nps INT;
  v_note TEXT;
  v_comment TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  o := projects.onboarding_get(p_tenant, p_id, true);
  IF NOT projects.onboarding_can_manage(o) THEN
    RAISE EXCEPTION 'Only the plan owner, the project manager, owners and admins can hand over';
  END IF;
  IF o.status <> 'live' THEN RAISE EXCEPTION 'Mark the customer as live first, then hand over'; END IF;
  v_am := projects.uid(p_data->'account_manager_id');
  IF v_am IS NULL THEN RAISE EXCEPTION 'Choose the account manager who looks after the customer now'; END IF;
  IF NOT projects.is_person(p_tenant, v_am) THEN RAISE EXCEPTION 'Choose an account manager from your team'; END IF;
  IF p_data ? 'nps' AND jsonb_typeof(p_data->'nps') <> 'null' AND btrim(p_data->>'nps') <> '' THEN
    IF p_data->>'nps' !~ '^\d{1,2}$' OR (p_data->>'nps')::int > 10 THEN RAISE EXCEPTION 'NPS is a score from 0 to 10'; END IF;
    v_nps := (p_data->>'nps')::int;
  END IF;
  v_comment := projects.txt(p_data->'nps_comment', 2000, 'the comment');
  v_note := projects.txt(p_data->'note', 2000, 'the handover note');

  UPDATE projects.onboardings SET status = 'handed_over', account_manager_id = v_am, nps = v_nps, nps_comment = v_comment,
    handover_note = v_note, handed_over_at = now(), roles = roles || jsonb_build_object('account_owner', v_am), updated_at = now()
    WHERE id = o.id;
  UPDATE projects.projects SET status = 'done', done_at = coalesce(done_at, now()), updated_at = now() WHERE id = o.project_id;
  IF o.company_id IS NOT NULL THEN
    IF coalesce((p_data->>'set_company_owner')::boolean, true) THEN
      UPDATE crm.companies SET owner_id = v_am, updated_at = now() WHERE id = o.company_id;
    END IF;
    INSERT INTO crm.activities (tenant_id, kind, subject, body, deal_id, company_id, owner_id)
      VALUES (p_tenant, 'note', left('Onboarding handed over to ' || projects.person_name(p_tenant, v_am)
          || '. Live in ' || (o.went_live_on - o.start_date) || ' days' || coalesce('. NPS ' || v_nps, ''), 300),
        v_note, o.deal_id, o.company_id, v_am);
  END IF;
  RETURN projects.onboarding_json(projects.onboarding_get(p_tenant, o.id));
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_share(p_tenant UUID, p_id UUID, p_on BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  v_token TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  o := projects.onboarding_get(p_tenant, p_id, true);
  IF NOT projects.onboarding_can_manage(o) THEN
    RAISE EXCEPTION 'Only the plan owner, the project manager, owners and admins can share a plan';
  END IF;
  -- Turning it on again makes a new link, so an old one stops working
  v_token := CASE WHEN p_on THEN encode(extensions.gen_random_bytes(32), 'hex') END;
  UPDATE projects.onboardings SET share_token = v_token, updated_at = now() WHERE id = o.id;
  RETURN jsonb_build_object('share_token', v_token);
END;
$$;

CREATE OR REPLACE FUNCTION projects.onboarding_template_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t projects.onboarding_templates;
  v_name TEXT;
  x JSONB;
  n INT := 0;
  v_role TEXT;
  v_day INT;
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant), 'Only owners and admins can change onboarding templates');
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO t FROM projects.onboarding_templates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  ELSE
    t.id := gen_random_uuid();
    t.tenant_id := p_tenant;
    t.target_days := 30;
    t.auto_start := false;
    t.archived := false;
    t.created_by := auth.uid();
    t.created_at := now();
  END IF;

  IF p_data ? 'name' OR p_id IS NULL THEN
    v_name := projects.txt(p_data->'name', 120, 'the name');
    IF v_name IS NULL THEN RAISE EXCEPTION 'Give the template a name'; END IF;
    t.name := v_name;
  END IF;
  IF p_data ? 'description' THEN t.description := projects.txt(p_data->'description', 2000, 'the description'); END IF;
  IF p_data ? 'target_days' THEN
    IF coalesce(p_data->>'target_days', '') !~ '^\d{1,3}$' OR (p_data->>'target_days')::int NOT BETWEEN 1 AND 365 THEN
      RAISE EXCEPTION 'Days to go-live is a number from 1 to 365';
    END IF;
    t.target_days := (p_data->>'target_days')::int;
  END IF;
  IF p_data ? 'archived' THEN t.archived := coalesce((p_data->>'archived')::boolean, false); END IF;
  IF p_data ? 'auto_start' THEN t.auto_start := coalesce((p_data->>'auto_start')::boolean, false) AND NOT t.archived; END IF;
  IF t.archived THEN t.auto_start := false; END IF;
  t.updated_at := now();

  -- Only one template starts plans automatically
  IF t.auto_start THEN
    UPDATE projects.onboarding_templates SET auto_start = false, updated_at = now() WHERE tenant_id = p_tenant AND auto_start AND id <> t.id;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO projects.onboarding_templates SELECT t.*;
  ELSE
    UPDATE projects.onboarding_templates SET name = t.name, description = t.description, target_days = t.target_days,
      auto_start = t.auto_start, archived = t.archived, updated_at = t.updated_at WHERE id = t.id;
  END IF;

  IF p_data ? 'tasks' THEN
    IF jsonb_typeof(p_data->'tasks') <> 'array' OR jsonb_array_length(p_data->'tasks') > 100 THEN
      RAISE EXCEPTION 'Use up to 100 tasks in a template';
    END IF;
    DELETE FROM projects.onboarding_template_tasks WHERE template_id = t.id;
    FOR x IN SELECT * FROM jsonb_array_elements(p_data->'tasks') LOOP
      n := n + 1;
      IF jsonb_typeof(x) <> 'object' THEN RAISE EXCEPTION 'Task % is not valid', n; END IF;
      IF coalesce(x->>'phase', '') <> ALL (projects.onboarding_phases()) THEN RAISE EXCEPTION 'Choose a phase for task %', n; END IF;
      IF projects.txt(x->'title', 300, 'the task title') IS NULL THEN RAISE EXCEPTION 'Give task % a title', n; END IF;
      v_role := coalesce(nullif(x->>'owner_role', ''), 'onboarding_manager');
      IF v_role NOT IN ('onboarding_manager', 'account_owner', 'implementation', 'trainer', 'support', 'customer') THEN
        RAISE EXCEPTION 'Choose who owns task %', n;
      END IF;
      IF coalesce(x->>'due_day', '0') !~ '^\d{1,3}$' OR coalesce(x->>'due_day', '0')::int > 365 THEN
        RAISE EXCEPTION 'The due day for task % is a number from 0 to 365', n;
      END IF;
      v_day := coalesce(x->>'due_day', '0')::int;
      INSERT INTO projects.onboarding_template_tasks (tenant_id, template_id, phase, title, description, owner_role, due_day, customer_visible, position)
        VALUES (p_tenant, t.id, x->>'phase', projects.txt(x->'title', 300, 'the task title'), projects.txt(x->'description', 5000, 'the description'),
          v_role, v_day, coalesce((x->>'customer_visible')::boolean, false), n);
    END LOOP;
  END IF;
  RETURN t.id;
END;
$$;

-- A ready-made template the team can edit: six phases, sixteen tasks, 30 days to go-live
CREATE OR REPLACE FUNCTION projects.onboarding_template_starter(p_tenant UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_name TEXT := 'Standard onboarding';
BEGIN
  IF EXISTS (SELECT 1 FROM projects.onboarding_templates WHERE tenant_id = p_tenant AND name = v_name) THEN
    v_name := 'Standard onboarding ' || to_char(now(), 'YYYY-MM-DD HH24:MI');
  END IF;
  RETURN projects.onboarding_template_save(p_tenant, NULL, jsonb_build_object(
    'name', v_name,
    'description', 'Kickoff to go-live in 30 days, then a first week check-in and a 30 day review.',
    'target_days', 30,
    'tasks', jsonb_build_array(
      jsonb_build_object('phase', 'kickoff', 'title', 'Internal handover from sales', 'owner_role', 'account_owner', 'due_day', 0, 'customer_visible', false,
        'description', 'Goals, scope, key contacts and anything promised in the sale.'),
      jsonb_build_object('phase', 'kickoff', 'title', 'Kickoff call', 'owner_role', 'onboarding_manager', 'due_day', 2, 'customer_visible', true),
      jsonb_build_object('phase', 'kickoff', 'title', 'Agree goals and the go-live date', 'owner_role', 'customer', 'due_day', 3, 'customer_visible', true),
      jsonb_build_object('phase', 'setup', 'title', 'Name your admin and main contacts', 'owner_role', 'customer', 'due_day', 5, 'customer_visible', true),
      jsonb_build_object('phase', 'setup', 'title', 'Create the account and users', 'owner_role', 'implementation', 'due_day', 6, 'customer_visible', true),
      jsonb_build_object('phase', 'setup', 'title', 'Configure settings to match the customer''s process', 'owner_role', 'implementation', 'due_day', 10, 'customer_visible', false),
      jsonb_build_object('phase', 'data_import', 'title', 'Send your data files', 'owner_role', 'customer', 'due_day', 11, 'customer_visible', true),
      jsonb_build_object('phase', 'data_import', 'title', 'Import and check the data', 'owner_role', 'implementation', 'due_day', 15, 'customer_visible', false),
      jsonb_build_object('phase', 'data_import', 'title', 'Check and sign off the imported data', 'owner_role', 'customer', 'due_day', 17, 'customer_visible', true),
      jsonb_build_object('phase', 'training', 'title', 'Admin training', 'owner_role', 'trainer', 'due_day', 20, 'customer_visible', true),
      jsonb_build_object('phase', 'training', 'title', 'Team training', 'owner_role', 'trainer', 'due_day', 23, 'customer_visible', true),
      jsonb_build_object('phase', 'training', 'title', 'Share help guides and recordings', 'owner_role', 'support', 'due_day', 24, 'customer_visible', true),
      jsonb_build_object('phase', 'go_live', 'title', 'Go-live readiness check', 'owner_role', 'onboarding_manager', 'due_day', 28, 'customer_visible', false),
      jsonb_build_object('phase', 'go_live', 'title', 'Go live', 'owner_role', 'onboarding_manager', 'due_day', 30, 'customer_visible', true),
      jsonb_build_object('phase', 'review', 'title', 'First week check-in', 'owner_role', 'onboarding_manager', 'due_day', 37, 'customer_visible', true),
      jsonb_build_object('phase', 'review', 'title', '30 day review and feedback score', 'owner_role', 'account_owner', 'due_day', 60, 'customer_visible', true))));
END;
$$;

-- Delete path: a plan (and its project, if no time or invoices), a task, a blocker or a template
CREATE OR REPLACE FUNCTION projects.onboarding_delete(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o projects.onboardings;
  k projects.tasks;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_kind = 'plan' THEN
    o := projects.onboarding_get(p_tenant, p_id, true);
    IF NOT projects.onboarding_can_manage(o) THEN
      RAISE EXCEPTION 'Only the plan owner, the project manager, owners and admins can delete a plan';
    END IF;
    IF EXISTS (SELECT 1 FROM projects.time_entries WHERE project_id = o.project_id)
       OR EXISTS (SELECT 1 FROM projects.project_invoices WHERE project_id = o.project_id) THEN
      RAISE EXCEPTION 'This plan has time or invoices on it. Cancel it instead, so the history stays.';
    END IF;
    DELETE FROM projects.onboardings WHERE id = o.id;
    DELETE FROM projects.tasks WHERE project_id = o.project_id;
    DELETE FROM projects.projects WHERE id = o.project_id;
  ELSIF p_kind = 'task' THEN
    SELECT * INTO k FROM projects.tasks WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM projects.onboardings WHERE project_id = k.project_id) THEN RAISE EXCEPTION 'Task not found'; END IF;
    IF EXISTS (SELECT 1 FROM projects.time_entries WHERE task_id = k.id) THEN
      RAISE EXCEPTION 'This task has time logged on it, so it can’t be deleted';
    END IF;
    UPDATE projects.tasks SET blocked_by = array_remove(blocked_by, k.id) WHERE project_id = k.project_id AND k.id = ANY (blocked_by);
    DELETE FROM projects.tasks WHERE id = k.id;
  ELSIF p_kind = 'blocker' THEN
    DELETE FROM projects.onboarding_blockers WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Blocker not found'; END IF;
  ELSIF p_kind = 'template' THEN
    PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant), 'Only owners and admins can delete onboarding templates');
    DELETE FROM projects.onboarding_templates WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- ============================================================ customer view
-- Tokenised read-only link, for customers without a portal login
CREATE OR REPLACE FUNCTION public.onboarding_shared(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE o projects.onboardings;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO o FROM projects.onboardings WHERE share_token = p_token AND status <> 'cancelled';
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN projects.onboarding_customer_json(o);
END;
$$;

-- The customer portal's Onboarding tab: plans for the signed-in customer's company
CREATE OR REPLACE FUNCTION marketing.portal_onboarding(p_session TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE me RECORD;
BEGIN
  SELECT * INTO me FROM marketing.portal_who(p_session);
  IF me.w_kind <> 'customer' THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(projects.onboarding_customer_json(o) ORDER BY o.status = 'handed_over', o.start_date DESC)
    FROM projects.onboardings o
    WHERE o.tenant_id = me.w_tenant AND o.status <> 'cancelled' AND o.company_id IS NOT NULL
      AND ((me.w_customer IS NOT NULL AND o.company_id IN (SELECT c.id FROM crm.companies c WHERE c.tenant_id = me.w_tenant AND c.customer_id = me.w_customer))
        OR (me.w_contact IS NOT NULL AND o.company_id = (SELECT ct.company_id FROM crm.contacts ct WHERE ct.id = me.w_contact AND ct.tenant_id = me.w_tenant)))), '[]'::json);
END;
$$;

-- ============================================================ start on deal won
-- When a deal moves into a won stage and the tenant has a template set to start automatically, start
-- its plan. Only on a stage move (not on insert), so importing old won deals does not create plans.
-- A failure here never blocks the win; the deal stays in the "won deals waiting" list instead.
CREATE OR REPLACE FUNCTION projects.onboarding_on_deal_won()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_template UUID;
  v_owner UUID;
BEGIN
  IF NEW.stage_id IS NOT DISTINCT FROM OLD.stage_id THEN RETURN NULL; END IF;
  IF (SELECT s.kind FROM crm.stages s WHERE s.id = NEW.stage_id) IS DISTINCT FROM 'won' THEN RETURN NULL; END IF;
  SELECT t.id INTO v_template FROM projects.onboarding_templates t WHERE t.tenant_id = NEW.tenant_id AND t.auto_start AND NOT t.archived LIMIT 1;
  IF v_template IS NULL OR EXISTS (SELECT 1 FROM projects.onboardings o WHERE o.deal_id = NEW.id) THEN RETURN NULL; END IF;
  v_owner := CASE WHEN NEW.owner_id IS NOT NULL AND projects.is_person(NEW.tenant_id, NEW.owner_id) THEN NEW.owner_id END;
  BEGIN
    PERFORM projects.onboarding_build(NEW.tenant_id, v_template, NEW.id, NEW.company_id, NULL, current_date, NULL,
      v_owner, NULL, 'deal_won', auth.uid());
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Onboarding was not started for deal %: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS zz_onboarding ON crm.deals;
CREATE TRIGGER zz_onboarding AFTER UPDATE OF stage_id ON crm.deals
  FOR EACH ROW EXECUTE FUNCTION projects.onboarding_on_deal_won();

-- ============================================================ grants
REVOKE EXECUTE ON FUNCTION projects.onboarding_phases(), projects.onboarding_phase_label(TEXT),
  projects.onboarding_due(DATE, DATE, INT, INT), projects.onboarding_can_manage(projects.onboardings),
  projects.onboarding_get(UUID, UUID, BOOLEAN), projects.onboarding_stats(projects.onboardings),
  projects.onboarding_json(projects.onboardings), projects.onboarding_customer_json(projects.onboardings),
  projects.onboarding_build(UUID, UUID, UUID, UUID, TEXT, DATE, DATE, UUID, JSONB, TEXT, UUID),
  projects.onboarding_on_deal_won()
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION projects.onboarding_overview(UUID), projects.onboarding_detail(UUID, UUID),
  projects.onboarding_start(UUID, JSONB), projects.onboarding_save(UUID, UUID, JSONB), projects.onboarding_task(UUID, UUID, JSONB),
  projects.onboarding_blocker(UUID, UUID, JSONB), projects.onboarding_go_live(UUID, UUID, DATE),
  projects.onboarding_handover(UUID, UUID, JSONB), projects.onboarding_share(UUID, UUID, BOOLEAN),
  projects.onboarding_template_save(UUID, UUID, JSONB), projects.onboarding_template_starter(UUID),
  projects.onboarding_delete(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.onboarding_overview(UUID), projects.onboarding_detail(UUID, UUID),
  projects.onboarding_start(UUID, JSONB), projects.onboarding_save(UUID, UUID, JSONB), projects.onboarding_task(UUID, UUID, JSONB),
  projects.onboarding_blocker(UUID, UUID, JSONB), projects.onboarding_go_live(UUID, UUID, DATE),
  projects.onboarding_handover(UUID, UUID, JSONB), projects.onboarding_share(UUID, UUID, BOOLEAN),
  projects.onboarding_template_save(UUID, UUID, JSONB), projects.onboarding_template_starter(UUID),
  projects.onboarding_delete(UUID, TEXT, UUID)
  TO authenticated;
REVOKE EXECUTE ON FUNCTION public.onboarding_shared(TEXT), marketing.portal_onboarding(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.onboarding_shared(TEXT), marketing.portal_onboarding(TEXT) TO anon, authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
