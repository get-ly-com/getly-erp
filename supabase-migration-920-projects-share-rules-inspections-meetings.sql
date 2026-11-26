-- 920 Projects: client share view, task automation rules, site inspections with checklists, meetings and minutes.
--
-- Client share view (/saas/projects/[id] "Share with client", public page /project-view/[token])
--   * Builds on what is already there: projects.projects.share_token, projects.share_link (on, off, new link) and
--     projects.public_project (read-only summary), same tokenised design as onboarding plans (853).
--   * New: projects.projects.share_options (what the client sees: tasks none|visible|all, milestones, issued meeting
--     minutes, completed inspections, a short message) and share_expires_at (the link stops working after it).
--     Tasks marked customer_visible (the 853 column) are the "visible" ones.
--   * public.project_shared(token) is the one call the public page makes (anon). public_project now honours the expiry.
--
-- Task automation rules (/saas/projects/automations), the crm.save_automation design applied to project tasks
--   * projects.task_rules: when (task created, moved to a stage by name, completed, due soon, overdue), optional
--     filters (one project or all, a tag, a priority), then 1 to 5 actions: assign, notify, set priority, add tag,
--     move to a stage, create a follow-up task.
--   * Instant events run from a trigger on projects.tasks (AFTER INSERT / UPDATE OF stage_id, done_at), timed events
--     from a daily job. projects.task_rule_runs logs each run; a unique (rule, task, run key) stops repeats.
--   * Rule actions never start other rules (a transaction-local flag), and a failing rule never blocks the save that
--     triggered it (each run is its own subtransaction; a failure is logged as failed).
--   * The recurring tasks trigger from 894 (tasks_repeat_next) is untouched. A rule that moves a task into a done stage
--     sets done_at like move_task does, so the next occurrence is still made.
--
-- Site inspections (/saas/projects/inspections), follows 750/899
--   * projects.inspection_templates: reusable checklists (sections, items: check pass/fail/na, yes/no, number, text,
--     required). Three starter templates can be installed (pre-pour, safety walk, handover).
--   * projects.inspections: numbered per project (INS-001), a copy of the checklist with answers, inspector, schedule,
--     photos (private project-files bucket from 899), result pass | fail | pass_with_actions, signed-off name.
--     Failed items can raise snags straight into projects.punch_items (750) through projects.save_punch_item.
--
-- Meetings and minutes (/saas/projects/meetings)
--   * projects.meetings: numbered per project (MTG-001), attendees (team or outside people, present or apologies),
--     agenda items with minutes, general notes, draft -> issued (minutes locked, attendees get a bell).
--   * projects.meeting_actions: owner, due date, done; an action can become a project task (projects.save_task), then it
--     follows that task. Open actions from earlier meetings carry over on the next meeting of the same project.
--
-- Every DELETE/UPDATE has a WHERE clause (pg_safeupdate).

-- ============================================================ client share columns
-- Nullable on purpose: save_project inserts whole rows (SELECT p.*).
ALTER TABLE projects.projects ADD COLUMN IF NOT EXISTS share_options JSONB;
ALTER TABLE projects.projects ADD COLUMN IF NOT EXISTS share_expires_at TIMESTAMP;
ALTER TABLE projects.projects DROP CONSTRAINT IF EXISTS projects_share_options_check;
ALTER TABLE projects.projects ADD CONSTRAINT projects_share_options_check CHECK (share_options IS NULL OR jsonb_typeof(share_options) = 'object');

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS projects.task_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID REFERENCES projects.projects(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  enabled BOOLEAN NOT NULL DEFAULT true,
  event TEXT NOT NULL CHECK (event IN ('task_created', 'task_stage', 'task_completed', 'task_due_soon', 'task_overdue')),
  stage_name TEXT CHECK (stage_name IS NULL OR length(stage_name) BETWEEN 1 AND 80),
  days INT CHECK (days IS NULL OR days BETWEEN 0 AND 365),
  only_tag TEXT CHECK (only_tag IS NULL OR length(only_tag) BETWEEN 1 AND 40),
  only_priority TEXT CHECK (only_priority IS NULL OR only_priority IN ('low', 'normal', 'high', 'urgent')),
  actions JSONB NOT NULL CHECK (jsonb_typeof(actions) = 'array'),
  run_count INT NOT NULL DEFAULT 0,
  last_run_at TIMESTAMP,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS task_rules_tenant_idx ON projects.task_rules (tenant_id, event) WHERE enabled;
CREATE INDEX IF NOT EXISTS task_rules_project_idx ON projects.task_rules (project_id) WHERE project_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS projects.task_rule_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id UUID NOT NULL REFERENCES projects.task_rules(id) ON DELETE CASCADE,
  task_id UUID NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  run_key TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'done' CHECK (status IN ('done', 'failed', 'skipped')),
  detail TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (rule_id, task_id, run_key)
);
CREATE INDEX IF NOT EXISTS task_rule_runs_tenant_idx ON projects.task_rule_runs (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS task_rule_runs_task_idx ON projects.task_rule_runs (task_id);

CREATE TABLE IF NOT EXISTS projects.inspection_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  category TEXT NOT NULL DEFAULT 'quality' CHECK (category IN ('quality', 'safety', 'handover', 'environmental', 'fire',
    'electrical', 'plumbing', 'structural', 'other')),
  description TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 2000),
  items JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(items) = 'array'),
  archived BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS inspection_templates_name_idx ON projects.inspection_templates (tenant_id, lower(btrim(name)));

CREATE TABLE IF NOT EXISTS projects.inspections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  template_id UUID REFERENCES projects.inspection_templates(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  category TEXT NOT NULL DEFAULT 'quality' CHECK (category IN ('quality', 'safety', 'handover', 'environmental', 'fire',
    'electrical', 'plumbing', 'structural', 'other')),
  location TEXT NOT NULL DEFAULT '',
  inspector_id UUID,
  scheduled_on DATE,
  status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'in_progress', 'completed', 'cancelled')),
  result TEXT CHECK (result IS NULL OR result IN ('pass', 'fail', 'pass_with_actions')),
  items JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(items) = 'array'),
  summary TEXT NOT NULL DEFAULT '',
  signed_name TEXT,
  photos TEXT[] NOT NULL DEFAULT '{}',
  client_visible BOOLEAN NOT NULL DEFAULT false,
  started_at TIMESTAMP,
  completed_at TIMESTAMP,
  completed_by UUID,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);
CREATE INDEX IF NOT EXISTS inspections_tenant_idx ON projects.inspections (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS inspections_template_idx ON projects.inspections (template_id) WHERE template_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS projects.meetings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'progress' CHECK (kind IN ('progress', 'site', 'design', 'client', 'safety', 'kickoff', 'handover', 'other')),
  held_on DATE NOT NULL DEFAULT current_date,
  start_time TIME,
  location TEXT NOT NULL DEFAULT '',
  chair_id UUID,
  attendees JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(attendees) = 'array'),
  agenda JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(agenda) = 'array'),
  notes TEXT NOT NULL DEFAULT '',
  next_meeting_on DATE,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'issued')),
  client_visible BOOLEAN NOT NULL DEFAULT false,
  issued_at TIMESTAMP,
  issued_by UUID,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);
CREATE INDEX IF NOT EXISTS meetings_tenant_idx ON projects.meetings (tenant_id, project_id, held_on DESC);

CREATE TABLE IF NOT EXISTS projects.meeting_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID NOT NULL REFERENCES projects.meetings(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  text TEXT NOT NULL CHECK (length(btrim(text)) BETWEEN 1 AND 500),
  owner_id UUID,
  owner_name TEXT,
  due_date DATE,
  task_id UUID REFERENCES projects.tasks(id) ON DELETE SET NULL,
  done_at TIMESTAMP,
  position INT NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS meeting_actions_meeting_idx ON projects.meeting_actions (meeting_id, position);
CREATE INDEX IF NOT EXISTS meeting_actions_project_idx ON projects.meeting_actions (project_id);
CREATE INDEX IF NOT EXISTS meeting_actions_tenant_idx ON projects.meeting_actions (tenant_id);
CREATE INDEX IF NOT EXISTS meeting_actions_task_idx ON projects.meeting_actions (task_id) WHERE task_id IS NOT NULL;

ALTER TABLE projects.task_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.task_rule_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.inspection_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.inspections ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.meeting_actions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.task_rules, projects.task_rule_runs, projects.inspection_templates, projects.inspections,
  projects.meetings, projects.meeting_actions FROM PUBLIC, anon, authenticated;

-- ============================================================ shared helpers
-- Bell for a list of people on the team. p_skip_me leaves out the person acting.
CREATE OR REPLACE FUNCTION projects.ring_people(p_tenant UUID, p_users UUID[], p_title TEXT, p_body TEXT, p_link TEXT, p_key TEXT, p_skip_me BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, m.user_id, left(p_title, 200), left(p_body, 1000), p_link, p_key || ':' || m.user_id
  FROM public.tenant_members m
  WHERE m.tenant_id = p_tenant AND m.user_id = ANY (coalesce(p_users, '{}'))
    AND (NOT p_skip_me OR m.user_id IS DISTINCT FROM auth.uid())
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END $$;

CREATE OR REPLACE FUNCTION projects.inspection_code(p_number INTEGER)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'INS-' || lpad(p_number::text, 3, '0') $$;

CREATE OR REPLACE FUNCTION projects.meeting_code(p_number INTEGER)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'MTG-' || lpad(p_number::text, 3, '0') $$;

-- ============================================================ task automation rules
-- Who an action points at, as team members. 'assignees', 'project_manager', 'creator', 'managers' or a user id.
CREATE OR REPLACE FUNCTION projects.task_rule_people(k projects.tasks, p projects.projects, p_to TEXT)
RETURNS UUID[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(DISTINCT m.user_id), '{}')
  FROM public.tenant_members m
  WHERE m.tenant_id = k.tenant_id AND m.user_id = ANY (
    CASE p_to
      WHEN 'assignees' THEN coalesce(k.assignees, '{}')
      WHEN 'project_manager' THEN CASE WHEN p.manager_id IS NULL THEN '{}'::uuid[] ELSE ARRAY[p.manager_id] END
      WHEN 'creator' THEN CASE WHEN k.created_by IS NULL THEN '{}'::uuid[] ELSE ARRAY[k.created_by] END
      WHEN 'managers' THEN ARRAY(SELECT x.user_id FROM public.tenant_members x WHERE x.tenant_id = k.tenant_id AND x.role IN ('owner', 'admin'))
      ELSE CASE WHEN p_to ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN ARRAY[p_to::uuid] ELSE '{}'::uuid[] END
    END);
$$;

-- Carries out one rule's actions on one task. Sets a transaction-local flag so the changes it makes do not start
-- other rules. Raises on a real failure; the caller logs it.
CREATE OR REPLACE FUNCTION projects.task_rule_apply(r projects.task_rules, p_task UUID, p_run UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k projects.tasks;
  p projects.projects;
  a JSONB;
  st projects.stages;
  v_to UUID[];
  v_stage UUID;
  v_notes TEXT[] := '{}';
  i INT := 0;
BEGIN
  PERFORM set_config('projects.task_rules_busy', 'on', true);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task FOR UPDATE;
  IF NOT FOUND THEN RETURN 'Task is gone'; END IF;
  SELECT * INTO p FROM projects.projects WHERE id = k.project_id;

  FOR a IN SELECT value FROM jsonb_array_elements(r.actions) LOOP
    i := i + 1;
    IF a->>'type' = 'assign' THEN
      v_to := projects.task_rule_people(k, p, a->>'to');
      v_to := ARRAY(SELECT u FROM unnest(v_to) u WHERE EXISTS (SELECT 1 FROM public.tenant_members m
        WHERE m.tenant_id = k.tenant_id AND m.user_id = u AND m.role <> 'viewer'));
      IF cardinality(v_to) = 0 THEN
        v_notes := v_notes || 'Nobody to assign'::text;
      ELSE
        UPDATE projects.tasks SET assignees = (SELECT array_agg(DISTINCT x) FROM unnest(coalesce(assignees, '{}') || v_to) x),
          updated_at = now() WHERE id = k.id;
        v_notes := v_notes || 'Assigned'::text;
      END IF;

    ELSIF a->>'type' = 'notify' THEN
      v_to := projects.task_rule_people(k, p, a->>'to');
      PERFORM projects.ring_people(k.tenant_id, v_to, a->>'message', k.title || ' (' || p.number || ' ' || p.name || ')',
        '/saas/projects/' || p.id, 'task-rule:' || p_run || ':' || i, false);
      v_notes := v_notes || ('Told ' || cardinality(v_to) || CASE WHEN cardinality(v_to) = 1 THEN ' person' ELSE ' people' END);

    ELSIF a->>'type' = 'priority' THEN
      UPDATE projects.tasks SET priority = a->>'value', updated_at = now() WHERE id = k.id AND priority IS DISTINCT FROM a->>'value';
      v_notes := v_notes || ('Priority ' || (a->>'value'));

    ELSIF a->>'type' = 'tag' THEN
      IF (a->>'value') = ANY (coalesce(k.tags, '{}')) THEN
        v_notes := v_notes || 'Tag already there'::text;
      ELSIF cardinality(coalesce(k.tags, '{}')) >= 10 THEN
        v_notes := v_notes || 'Task has 10 tags already'::text;
      ELSE
        UPDATE projects.tasks SET tags = array_append(coalesce(tags, '{}'), a->>'value'), updated_at = now() WHERE id = k.id;
        v_notes := v_notes || ('Tagged ' || (a->>'value'));
      END IF;

    ELSIF a->>'type' = 'move' THEN
      SELECT * INTO st FROM projects.stages WHERE project_id = k.project_id AND lower(btrim(name)) = lower(btrim(a->>'stage'))
        ORDER BY position LIMIT 1;
      IF st.id IS NULL THEN
        v_notes := v_notes || ('No stage called ' || (a->>'stage') || ' on this project');
      ELSIF st.id = k.stage_id THEN
        v_notes := v_notes || 'Already in that stage'::text;
      ELSE
        IF st.is_done AND EXISTS (SELECT 1 FROM projects.tasks b JOIN projects.stages s ON s.id = b.stage_id
                                  WHERE b.id = ANY (coalesce(k.blocked_by, '{}')) AND NOT s.is_done) THEN
          v_notes := v_notes || 'Not moved: it is waiting on other tasks'::text;
        ELSE
          UPDATE projects.tasks SET stage_id = st.id,
            done_at = CASE WHEN st.is_done THEN coalesce(done_at, now()) END,
            position = coalesce((SELECT max(t.position) + 1 FROM projects.tasks t WHERE t.stage_id = st.id), 0),
            updated_at = now()
            WHERE id = k.id;
          v_notes := v_notes || ('Moved to ' || st.name);
        END IF;
      END IF;

    ELSIF a->>'type' = 'follow_up' THEN
      v_to := projects.task_rule_people(k, p, a->>'to');
      SELECT id INTO v_stage FROM projects.stages WHERE project_id = k.project_id AND NOT is_done ORDER BY position, name LIMIT 1;
      IF v_stage IS NULL THEN
        v_notes := v_notes || 'No open stage for the follow-up'::text;
      ELSE
        INSERT INTO projects.tasks (tenant_id, project_id, stage_id, milestone_id, title, description, assignees, due_date, priority,
            tags, checklist, blocked_by, position, created_by)
          VALUES (k.tenant_id, k.project_id, v_stage, k.milestone_id, left(a->>'title', 300),
            'Made by the rule "' || r.name || '" from "' || k.title || '"', v_to, current_date + coalesce((a->>'due_days')::int, 0), 'normal',
            '{}', '[]'::jsonb, '{}',
            coalesce((SELECT max(t.position) + 1 FROM projects.tasks t WHERE t.stage_id = v_stage), 0), coalesce(auth.uid(), r.created_by));
        v_notes := v_notes || 'Follow-up task made'::text;
      END IF;
    END IF;
    SELECT * INTO k FROM projects.tasks WHERE id = k.id;
  END LOOP;

  PERFORM set_config('projects.task_rules_busy', '', true);
  RETURN array_to_string(v_notes, '; ');
END $$;

-- Runs one rule on one task once per run key. Returns true when it ran (done or failed).
CREATE OR REPLACE FUNCTION projects.task_rule_run_one(r projects.task_rules, p_task UUID, p_key TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_run UUID; v_note TEXT;
BEGIN
  INSERT INTO projects.task_rule_runs (tenant_id, rule_id, task_id, run_key)
    VALUES (r.tenant_id, r.id, p_task, left(p_key, 200))
    ON CONFLICT (rule_id, task_id, run_key) DO NOTHING
    RETURNING id INTO v_run;
  IF v_run IS NULL THEN RETURN false; END IF;
  BEGIN
    v_note := projects.task_rule_apply(r, p_task, v_run);
    UPDATE projects.task_rule_runs SET detail = nullif(left(v_note, 500), '') WHERE id = v_run;
  EXCEPTION WHEN others THEN
    UPDATE projects.task_rule_runs SET status = 'failed', detail = left(SQLERRM, 500) WHERE id = v_run;
  END;
  UPDATE projects.task_rules SET run_count = run_count + 1, last_run_at = now() WHERE id = r.id;
  RETURN true;
END $$;

-- Instant events from the tasks trigger
CREATE OR REPLACE FUNCTION projects.task_rules_fire(p_task UUID, p_event TEXT, p_key TEXT, p_stage UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k projects.tasks;
  v_status TEXT;
  v_stage_name TEXT;
  r projects.task_rules;
  n INT := 0;
BEGIN
  SELECT * INTO k FROM projects.tasks WHERE id = p_task;
  IF NOT FOUND THEN RETURN 0; END IF;
  SELECT status INTO v_status FROM projects.projects WHERE id = k.project_id;
  IF v_status IS NULL OR v_status = 'cancelled' THEN RETURN 0; END IF;
  IF p_stage IS NOT NULL THEN SELECT lower(btrim(name)) INTO v_stage_name FROM projects.stages WHERE id = p_stage; END IF;
  FOR r IN SELECT * FROM projects.task_rules x
      WHERE x.tenant_id = k.tenant_id AND x.enabled AND x.event = p_event
        AND (x.project_id IS NULL OR x.project_id = k.project_id)
        AND (x.event <> 'task_stage' OR lower(btrim(x.stage_name)) = v_stage_name)
        AND (x.only_tag IS NULL OR x.only_tag = ANY (coalesce(k.tags, '{}')))
        AND (x.only_priority IS NULL OR x.only_priority = k.priority)
      ORDER BY x.created_at, x.id LOOP
    IF projects.task_rule_run_one(r, p_task, p_key) THEN n := n + 1; END IF;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION projects.task_rules_on_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(current_setting('projects.task_rules_busy', true), '') = 'on' THEN RETURN NULL; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.task_rules WHERE tenant_id = NEW.tenant_id AND enabled) THEN RETURN NULL; END IF;
  IF TG_OP = 'INSERT' THEN
    PERFORM projects.task_rules_fire(NEW.id, 'task_created', 'created', NULL);
  ELSE
    IF NEW.stage_id IS DISTINCT FROM OLD.stage_id THEN
      PERFORM projects.task_rules_fire(NEW.id, 'task_stage', 'stage:' || NEW.stage_id || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'), NEW.stage_id);
    END IF;
    IF OLD.done_at IS NULL AND NEW.done_at IS NOT NULL THEN
      PERFORM projects.task_rules_fire(NEW.id, 'task_completed', 'done:' || to_char(NEW.done_at, 'YYYYMMDDHH24MISSUS'), NULL);
    END IF;
  END IF;
  RETURN NULL;
END $$;

-- Named to run after tasks_repeat_next (894), which stays as it is.
DROP TRIGGER IF EXISTS tasks_zz_rules ON projects.tasks;
CREATE TRIGGER tasks_zz_rules AFTER INSERT OR UPDATE OF stage_id, done_at ON projects.tasks
  FOR EACH ROW EXECUTE FUNCTION projects.task_rules_on_change();

-- Timed events (due soon, overdue), daily. Moving the due date arms the rule again (the date is in the run key).
CREATE OR REPLACE FUNCTION projects.task_rules_scheduled(p_tenant UUID DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  x RECORD;
  r projects.task_rules;
  n INT := 0;
BEGIN
  FOR x IN
    SELECT ru.id AS rule_id, k.id AS task_id, ru.event, k.due_date
    FROM projects.task_rules ru
    JOIN projects.tasks k ON k.tenant_id = ru.tenant_id AND (ru.project_id IS NULL OR k.project_id = ru.project_id)
    JOIN projects.stages s ON s.id = k.stage_id AND NOT s.is_done
    JOIN projects.projects p ON p.id = k.project_id AND p.status NOT IN ('done', 'cancelled')
    WHERE ru.enabled AND ru.event IN ('task_due_soon', 'task_overdue') AND k.due_date IS NOT NULL
      AND (p_tenant IS NULL OR ru.tenant_id = p_tenant)
      AND ((ru.event = 'task_due_soon' AND current_date BETWEEN k.due_date - coalesce(ru.days, 0) AND k.due_date)
        OR (ru.event = 'task_overdue' AND current_date > k.due_date + coalesce(ru.days, 0)))
      AND (ru.only_tag IS NULL OR ru.only_tag = ANY (coalesce(k.tags, '{}')))
      AND (ru.only_priority IS NULL OR ru.only_priority = k.priority)
      AND NOT EXISTS (SELECT 1 FROM projects.task_rule_runs rr WHERE rr.rule_id = ru.id AND rr.task_id = k.id
        AND rr.run_key = CASE ru.event WHEN 'task_due_soon' THEN 'soon:' ELSE 'overdue:' END || k.due_date)
    ORDER BY ru.created_at
    LIMIT 5000
  LOOP
    SELECT * INTO r FROM projects.task_rules WHERE id = x.rule_id;
    IF projects.task_rule_run_one(r, x.task_id, CASE x.event WHEN 'task_due_soon' THEN 'soon:' ELSE 'overdue:' END || x.due_date) THEN
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END $$;

SELECT cron.unschedule('projects-task-rules') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'projects-task-rules');
SELECT cron.schedule('projects-task-rules', '20 6 * * *', 'SELECT projects.task_rules_scheduled()');

-- Who may change a rule: owners and admins for company-wide rules; the project manager too for a rule on their project.
CREATE OR REPLACE FUNCTION projects.task_rule_can_manage(p_tenant UUID, p_project UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT projects.is_manager(p_tenant) OR (p_project IS NOT NULL AND projects.can_plan(p_tenant, p_project));
$$;

CREATE OR REPLACE FUNCTION projects.task_rules_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_manage_all', projects.is_manager(p_tenant),
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'name', p.name,
        'can_manage', projects.task_rule_can_manage(p_tenant, p.id)) ORDER BY p.status IN ('done', 'cancelled'), p.created_at DESC)
      FROM projects.projects p WHERE p.tenant_id = p_tenant), '[]'::jsonb),
    'stage_names', coalesce((SELECT jsonb_agg(DISTINCT s.name ORDER BY s.name) FROM projects.stages s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'name', r.name, 'enabled', r.enabled, 'event', r.event, 'stage_name', r.stage_name, 'days', r.days,
        'only_tag', r.only_tag, 'only_priority', r.only_priority, 'actions', r.actions,
        'project_id', r.project_id, 'project_number', p.number, 'project_name', p.name,
        'run_count', r.run_count, 'last_run_at', r.last_run_at,
        'failed_recent', (SELECT count(*) FROM projects.task_rule_runs x WHERE x.rule_id = r.id AND x.status = 'failed'
          AND x.created_at > now() - interval '7 days'),
        'can_manage', projects.task_rule_can_manage(p_tenant, r.project_id),
        'created_by_name', projects.person_name(p_tenant, r.created_by)) ORDER BY r.created_at)
      FROM projects.task_rules r LEFT JOIN projects.projects p ON p.id = r.project_id WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((SELECT jsonb_agg(x ORDER BY x->>'at' DESC) FROM (
        SELECT jsonb_build_object('id', rr.id, 'rule_id', rr.rule_id, 'rule_name', r.name, 'task_id', rr.task_id, 'task_title', k.title,
          'project_id', k.project_id, 'project_number', p.number, 'status', rr.status, 'detail', rr.detail, 'at', rr.created_at) x
        FROM projects.task_rule_runs rr JOIN projects.task_rules r ON r.id = rr.rule_id
        JOIN projects.tasks k ON k.id = rr.task_id JOIN projects.projects p ON p.id = k.project_id
        WHERE rr.tenant_id = p_tenant ORDER BY rr.created_at DESC LIMIT 50) q), '[]'::jsonb)
  );
END $$;

-- p_data: name, project_id (null = every project), event, stage_name, days, only_tag, only_priority,
-- actions [{type: assign|notify|priority|tag|move|follow_up, to, message, value, stage, title, due_days}]
CREATE OR REPLACE FUNCTION projects.task_rule_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cur projects.task_rules;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_event TEXT := p_data->>'event';
  v_project UUID := projects.uid(p_data->'project_id');
  v_stage TEXT := nullif(btrim(coalesce(p_data->>'stage_name', '')), '');
  v_days INT;
  v_tag TEXT := nullif(lower(btrim(coalesce(p_data->>'only_tag', ''))), '');
  v_priority TEXT := nullif(p_data->>'only_priority', '');
  item JSONB;
  clean JSONB := '[]'::jsonb;
  person TEXT;
  out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO cur FROM projects.task_rules WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
    PERFORM access.check(p_tenant, true, projects.task_rule_can_manage(p_tenant, cur.project_id),
      'Only owners, admins and the project manager can change this rule');
  END IF;
  IF v_project IS NOT NULL THEN PERFORM projects.get_project(p_tenant, v_project); END IF;
  PERFORM access.check(p_tenant, true, projects.task_rule_can_manage(p_tenant, v_project),
    CASE WHEN v_project IS NULL THEN 'Only owners and admins can make a rule for every project'
      ELSE 'Only owners, admins and the project manager can make rules for this project' END);

  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Enter a rule name of up to 80 characters'; END IF;
  IF coalesce(v_event, '') NOT IN ('task_created', 'task_stage', 'task_completed', 'task_due_soon', 'task_overdue') THEN
    RAISE EXCEPTION 'Choose when this rule runs';
  END IF;
  IF v_event = 'task_stage' AND (v_stage IS NULL OR length(v_stage) > 80) THEN RAISE EXCEPTION 'Enter the stage name, up to 80 characters'; END IF;
  IF v_event <> 'task_stage' THEN v_stage := NULL; END IF;
  IF v_event IN ('task_due_soon', 'task_overdue') THEN
    IF coalesce(p_data->>'days', '') !~ '^\d{1,3}$' OR (p_data->>'days')::int > 365 THEN
      RAISE EXCEPTION 'Enter a number of days up to 365';
    END IF;
    v_days := (p_data->>'days')::int;
  END IF;
  IF v_tag IS NOT NULL AND length(v_tag) > 40 THEN RAISE EXCEPTION 'Keep the tag to 40 characters'; END IF;
  IF v_priority IS NOT NULL AND v_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose a priority'; END IF;

  IF jsonb_typeof(p_data->'actions') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'actions') NOT BETWEEN 1 AND 5 THEN
    RAISE EXCEPTION 'Add between 1 and 5 actions';
  END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_data->'actions') LOOP
    person := nullif(item->>'to', '');
    IF person IS NOT NULL AND person NOT IN ('assignees', 'project_manager', 'creator', 'managers') THEN
      IF person !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR NOT EXISTS (
        SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = person::uuid
          AND (item->>'type' = 'notify' OR m.role <> 'viewer')) THEN
        RAISE EXCEPTION 'That person can''t be chosen for this action';
      END IF;
    END IF;

    IF item->>'type' = 'assign' THEN
      IF person IS NULL OR person IN ('assignees', 'managers') THEN RAISE EXCEPTION 'Choose who to assign the task to'; END IF;
      clean := clean || jsonb_build_object('type', 'assign', 'to', person);
    ELSIF item->>'type' = 'notify' THEN
      IF length(btrim(coalesce(item->>'message', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Enter what the alert should say, up to 200 characters'; END IF;
      IF person IS NULL THEN RAISE EXCEPTION 'Choose who gets the alert'; END IF;
      clean := clean || jsonb_build_object('type', 'notify', 'to', person, 'message', btrim(item->>'message'));
    ELSIF item->>'type' = 'priority' THEN
      IF coalesce(item->>'value', '') NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose the priority to set'; END IF;
      clean := clean || jsonb_build_object('type', 'priority', 'value', item->>'value');
    ELSIF item->>'type' = 'tag' THEN
      IF length(btrim(coalesce(item->>'value', ''))) NOT BETWEEN 1 AND 40 THEN RAISE EXCEPTION 'Enter the tag to add, up to 40 characters'; END IF;
      clean := clean || jsonb_build_object('type', 'tag', 'value', lower(btrim(item->>'value')));
    ELSIF item->>'type' = 'move' THEN
      IF length(btrim(coalesce(item->>'stage', ''))) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Enter the stage to move the task to'; END IF;
      IF v_event = 'task_stage' AND lower(btrim(item->>'stage')) = lower(v_stage) THEN RAISE EXCEPTION 'The task is already in that stage when this rule runs'; END IF;
      clean := clean || jsonb_build_object('type', 'move', 'stage', btrim(item->>'stage'));
    ELSIF item->>'type' = 'follow_up' THEN
      IF length(btrim(coalesce(item->>'title', ''))) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Enter what the follow-up task should say'; END IF;
      IF coalesce(item->>'due_days', '') !~ '^\d{1,3}$' OR (item->>'due_days')::int > 365 THEN RAISE EXCEPTION 'Enter when the follow-up is due, up to 365 days'; END IF;
      IF person = 'managers' THEN RAISE EXCEPTION 'Choose who the follow-up is for'; END IF;
      clean := clean || jsonb_build_object('type', 'follow_up', 'title', btrim(item->>'title'), 'due_days', (item->>'due_days')::int,
        'to', coalesce(person, 'assignees'));
    ELSE
      RAISE EXCEPTION 'Choose an action';
    END IF;
  END LOOP;

  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.task_rules WHERE tenant_id = p_tenant) >= 50 THEN RAISE EXCEPTION 'You can have up to 50 rules'; END IF;
    INSERT INTO projects.task_rules (tenant_id, project_id, name, event, stage_name, days, only_tag, only_priority, actions, created_by)
      VALUES (p_tenant, v_project, v_name, v_event, v_stage, v_days, v_tag, v_priority, clean, auth.uid())
      RETURNING id INTO out_id;
  ELSE
    UPDATE projects.task_rules SET project_id = v_project, name = v_name, event = v_event, stage_name = v_stage, days = v_days,
      only_tag = v_tag, only_priority = v_priority, actions = clean, updated_at = now()
      WHERE id = cur.id RETURNING id INTO out_id;
  END IF;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION projects.task_rule_set_enabled(p_tenant UUID, p_id UUID, p_enabled BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE cur projects.task_rules;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO cur FROM projects.task_rules WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.task_rule_can_manage(p_tenant, cur.project_id),
    'Only owners, admins and the project manager can change this rule');
  UPDATE projects.task_rules SET enabled = coalesce(p_enabled, false), updated_at = now() WHERE id = cur.id;
END $$;

CREATE OR REPLACE FUNCTION projects.task_rule_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE cur projects.task_rules;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO cur FROM projects.task_rules WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.task_rule_can_manage(p_tenant, cur.project_id),
    'Only owners, admins and the project manager can delete this rule');
  DELETE FROM projects.task_rules WHERE id = cur.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END $$;

-- "Run due-date rules now", for owners and admins
CREATE OR REPLACE FUNCTION projects.task_rules_run_now(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant), 'Only owners and admins can run the rules by hand');
  RETURN jsonb_build_object('ran', projects.task_rules_scheduled(p_tenant));
END $$;

-- ============================================================ client share view
CREATE OR REPLACE FUNCTION projects.share_options_clean(p_options JSONB)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'tasks', CASE WHEN coalesce(p_options->>'tasks', '') IN ('none', 'visible', 'all') THEN p_options->>'tasks' ELSE 'visible' END,
    'milestones', coalesce((p_options->>'milestones')::boolean, true),
    'meetings', coalesce((p_options->>'meetings')::boolean, false),
    'inspections', coalesce((p_options->>'inspections')::boolean, false),
    'message', nullif(left(btrim(coalesce(p_options->>'message', '')), 1000), ''));
$$;

CREATE OR REPLACE FUNCTION projects.client_share_get(p_tenant UUID, p_project UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; v_lead BOOLEAN;
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  v_lead := projects.leads(p);
  RETURN jsonb_build_object(
    'project_id', p.id, 'number', p.number, 'name', p.name,
    'can_share', v_lead,
    'shared', p.share_token IS NOT NULL,
    'share_token', CASE WHEN v_lead THEN p.share_token END,
    'expires_at', p.share_expires_at,
    'expired', p.share_expires_at IS NOT NULL AND p.share_expires_at < now(),
    'options', projects.share_options_clean(p.share_options),
    'meetings_shared', (SELECT count(*) FROM projects.meetings m WHERE m.project_id = p.id AND m.status = 'issued' AND m.client_visible),
    'inspections_shared', (SELECT count(*) FROM projects.inspections i WHERE i.project_id = p.id AND i.status = 'completed' AND i.client_visible),
    'tasks', CASE WHEN v_lead THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'title', k.title, 'stage', s.name,
        'done', s.is_done, 'due_date', k.due_date, 'customer_visible', coalesce(k.customer_visible, false)) ORDER BY s.position, k.position)
      FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id WHERE k.project_id = p.id), '[]'::jsonb) ELSE '[]'::jsonb END);
END $$;

-- p_data: options {tasks, milestones, meetings, inspections, message}, expires_on (date or null), visible_tasks [task ids]
-- (when present, exactly these tasks are shown under "visible"). Turning the link on or off stays with projects.share_link.
CREATE OR REPLACE FUNCTION projects.client_share_save(p_tenant UUID, p_project UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; v_exp DATE; v_ids UUID[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF NOT projects.leads(p) THEN RAISE EXCEPTION 'Only the project manager, owners and admins can share a project'; END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_data ? 'options' THEN
    IF jsonb_typeof(p_data->'options') <> 'object' THEN RAISE EXCEPTION 'Choose what the client sees'; END IF;
    IF length(coalesce(p_data->'options'->>'message', '')) > 1000 THEN RAISE EXCEPTION 'Keep the message to 1000 characters'; END IF;
    UPDATE projects.projects SET share_options = projects.share_options_clean(p_data->'options'), updated_at = now() WHERE id = p.id;
  END IF;
  IF p_data ? 'expires_on' THEN
    v_exp := projects.day(p_data->'expires_on', 'expiry');
    IF v_exp IS NOT NULL AND (v_exp < current_date OR v_exp > current_date + 730) THEN
      RAISE EXCEPTION 'Pick an expiry date from today up to two years ahead';
    END IF;
    UPDATE projects.projects SET share_expires_at = CASE WHEN v_exp IS NULL THEN NULL ELSE (v_exp + 1)::timestamp END, updated_at = now()
      WHERE id = p.id;
  END IF;
  IF p_data ? 'visible_tasks' THEN
    IF jsonb_typeof(p_data->'visible_tasks') <> 'array' OR jsonb_array_length(p_data->'visible_tasks') > 1000 THEN
      RAISE EXCEPTION 'Choose the tasks to show';
    END IF;
    SELECT coalesce(array_agg(DISTINCT projects.uid(x)), '{}') INTO v_ids FROM jsonb_array_elements(p_data->'visible_tasks') x;
    UPDATE projects.tasks SET customer_visible = (id = ANY (v_ids))
      WHERE project_id = p.id AND coalesce(customer_visible, false) IS DISTINCT FROM (id = ANY (v_ids));
  END IF;
  RETURN projects.client_share_get(p_tenant, p.id);
END $$;

-- Existing read-only summary, now honouring the expiry (otherwise unchanged)
CREATE OR REPLACE FUNCTION projects.public_project(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  p projects.projects;
  s JSONB;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RETURN NULL;
  END IF;
  SELECT * INTO p FROM projects.projects WHERE share_token = p_token;
  IF NOT FOUND OR (p.share_expires_at IS NOT NULL AND p.share_expires_at < now()) THEN
    RETURN NULL;
  END IF;
  s := projects.stats(p);
  RETURN jsonb_build_object(
    'name', p.name,
    'number', p.number,
    'description', p.description,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p.tenant_id),
    'customer', coalesce((SELECT c.name FROM crm.companies c WHERE c.id = p.company_id),
                         (SELECT c.name FROM accounting.customers c WHERE c.id = p.customer_id)),
    'status', p.status,
    'start_date', p.start_date,
    'end_date', p.end_date,
    'progress', s->'progress',
    'tasks_total', s->'tasks_total',
    'tasks_done', s->'tasks_done',
    'updated_at', greatest(p.updated_at, (SELECT max(k.updated_at) FROM projects.tasks k WHERE k.project_id = p.id)),
    'stages', coalesce((SELECT jsonb_agg(jsonb_build_object('name', st.name, 'is_done', st.is_done,
        'count', (SELECT count(*) FROM projects.tasks k WHERE k.stage_id = st.id)) ORDER BY st.position)
      FROM projects.stages st WHERE st.project_id = p.id), '[]'::jsonb),
    'milestones', coalesce((SELECT jsonb_agg(jsonb_build_object('name', m.name, 'due_date', m.due_date,
        'reached', m.reached_at IS NOT NULL, 'reached_at', m.reached_at,
        'tasks_total', (SELECT count(*) FROM projects.tasks k WHERE k.milestone_id = m.id),
        'tasks_done', (SELECT count(*) FROM projects.tasks k JOIN projects.stages st ON st.id = k.stage_id
                        WHERE k.milestone_id = m.id AND st.is_done))
        ORDER BY m.due_date NULLS LAST, m.position)
      FROM projects.milestones m WHERE m.project_id = p.id), '[]'::jsonb));
END;
$function$;

-- The public page's one call (anon). NULL when the link is wrong, turned off, expired or the project is cancelled.
CREATE OR REPLACE FUNCTION public.project_shared(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; o JSONB; base JSONB;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO p FROM projects.projects WHERE share_token = p_token AND status <> 'cancelled';
  IF NOT FOUND THEN RETURN NULL; END IF;
  base := projects.public_project(p_token);
  IF base IS NULL THEN RETURN NULL; END IF;
  o := projects.share_options_clean(p.share_options);
  RETURN base || jsonb_build_object(
    'message', o->'message',
    'show', o - 'message',
    'expires_at', p.share_expires_at,
    'milestones', CASE WHEN (o->>'milestones')::boolean THEN base->'milestones' ELSE '[]'::jsonb END,
    'tasks', CASE WHEN o->>'tasks' = 'none' THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'title', k.title, 'stage', s.name, 'done', s.is_done, 'due_date', k.due_date, 'done_on', k.done_at::date, 'milestone', m.name)
        ORDER BY s.is_done, k.due_date NULLS LAST, s.position, k.position)
      FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id LEFT JOIN projects.milestones m ON m.id = k.milestone_id
      WHERE k.project_id = p.id AND (o->>'tasks' = 'all' OR coalesce(k.customer_visible, false))), '[]'::jsonb) END,
    'meetings', CASE WHEN (o->>'meetings')::boolean THEN coalesce((SELECT jsonb_agg(jsonb_build_object(
        'code', projects.meeting_code(mt.number), 'title', mt.title, 'kind', mt.kind, 'held_on', mt.held_on, 'location', mt.location,
        'attendees', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', coalesce(a->>'name', projects.person_name(p.tenant_id, (a->>'user_id')::uuid)), 'company', a->>'company',
            'present', coalesce((a->>'present')::boolean, true))), '[]'::jsonb) FROM jsonb_array_elements(mt.attendees) a),
        'agenda', (SELECT coalesce(jsonb_agg(jsonb_build_object('title', g->>'title', 'notes', g->>'notes')), '[]'::jsonb) FROM jsonb_array_elements(mt.agenda) g),
        'notes', mt.notes, 'next_meeting_on', mt.next_meeting_on,
        'actions', (SELECT coalesce(jsonb_agg(jsonb_build_object('text', ac.text,
            'owner', coalesce(ac.owner_name, CASE WHEN ac.owner_id IS NOT NULL THEN projects.person_name(p.tenant_id, ac.owner_id) END),
            'due_date', ac.due_date,
            'done', CASE WHEN ac.task_id IS NOT NULL THEN coalesce((SELECT s.is_done FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id WHERE k.id = ac.task_id), false)
              ELSE ac.done_at IS NOT NULL END) ORDER BY ac.position, ac.created_at), '[]'::jsonb)
          FROM projects.meeting_actions ac WHERE ac.meeting_id = mt.id))
        ORDER BY mt.held_on DESC, mt.number DESC)
      FROM projects.meetings mt WHERE mt.project_id = p.id AND mt.status = 'issued' AND mt.client_visible), '[]'::jsonb) ELSE '[]'::jsonb END,
    'inspections', CASE WHEN (o->>'inspections')::boolean THEN coalesce((SELECT jsonb_agg(jsonb_build_object(
        'code', projects.inspection_code(i.number), 'title', i.title, 'category', i.category, 'location', i.location,
        'completed_on', i.completed_at::date, 'result', i.result, 'summary', i.summary, 'signed_name', i.signed_name,
        'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('section', x->>'section', 'text', x->>'text', 'kind', x->>'kind',
            'answer', x->'answer', 'note', x->>'note')), '[]'::jsonb) FROM jsonb_array_elements(i.items) x))
        ORDER BY i.completed_at DESC)
      FROM projects.inspections i WHERE i.project_id = p.id AND i.status = 'completed' AND i.client_visible), '[]'::jsonb) ELSE '[]'::jsonb END);
END $$;

-- ============================================================ inspections: checklist helpers
CREATE OR REPLACE FUNCTION projects.inspection_category_label(p_category TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_category WHEN 'quality' THEN 'Quality' WHEN 'safety' THEN 'Safety' WHEN 'handover' THEN 'Handover'
    WHEN 'environmental' THEN 'Environmental' WHEN 'fire' THEN 'Fire' WHEN 'electrical' THEN 'Electrical'
    WHEN 'plumbing' THEN 'Plumbing' WHEN 'structural' THEN 'Structural' ELSE 'Other' END
$$;

-- Checks checklist items and returns them in a fixed shape: {id, section, text, kind, required}. Keeps given ids.
CREATE OR REPLACE FUNCTION projects.inspection_items_clean(p_items JSONB)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE x JSONB; v_out JSONB := '[]'::jsonb; v_kind TEXT; v_id TEXT;
BEGIN
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN RAISE EXCEPTION 'Add the checklist items'; END IF;
  IF jsonb_array_length(p_items) > 150 THEN RAISE EXCEPTION 'Use up to 150 checklist items'; END IF;
  FOR x IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    IF jsonb_typeof(x) <> 'object' OR length(btrim(coalesce(x->>'text', ''))) NOT BETWEEN 1 AND 300 THEN
      RAISE EXCEPTION 'Each checklist item needs text of up to 300 characters';
    END IF;
    IF length(coalesce(x->>'section', '')) > 80 THEN RAISE EXCEPTION 'Keep section names to 80 characters'; END IF;
    v_kind := coalesce(nullif(x->>'kind', ''), 'check');
    IF v_kind NOT IN ('check', 'yes_no', 'number', 'text') THEN RAISE EXCEPTION 'Unknown answer type for "%"', left(x->>'text', 60); END IF;
    v_id := left(coalesce(nullif(x->>'id', ''), gen_random_uuid()::text), 40);
    IF v_out @> jsonb_build_array(jsonb_build_object('id', v_id)) THEN v_id := gen_random_uuid()::text; END IF;
    v_out := v_out || jsonb_build_object('id', v_id, 'section', nullif(btrim(coalesce(x->>'section', '')), ''),
      'text', btrim(x->>'text'), 'kind', v_kind, 'required', coalesce((x->>'required')::boolean, v_kind = 'check'));
  END LOOP;
  RETURN v_out;
END $$;

-- Checks one answer for an item kind. Returns the answer as JSON, or NULL when blank.
CREATE OR REPLACE FUNCTION projects.inspection_answer_clean(p_kind TEXT, p_answer JSONB, p_text TEXT)
RETURNS JSONB LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v TEXT := nullif(btrim(coalesce(p_answer #>> '{}', '')), '');
BEGIN
  IF v IS NULL OR jsonb_typeof(p_answer) = 'null' THEN RETURN NULL; END IF;
  IF p_kind = 'check' THEN
    IF v NOT IN ('pass', 'fail', 'na') THEN RAISE EXCEPTION 'Answer pass, fail or not applicable for "%"', left(p_text, 60); END IF;
    RETURN to_jsonb(v);
  ELSIF p_kind = 'yes_no' THEN
    IF v NOT IN ('yes', 'no', 'na') THEN RAISE EXCEPTION 'Answer yes, no or not applicable for "%"', left(p_text, 60); END IF;
    RETURN to_jsonb(v);
  ELSIF p_kind = 'number' THEN
    IF v !~ '^-?\d{1,12}(\.\d{1,4})?$' THEN RAISE EXCEPTION 'Enter a number for "%"', left(p_text, 60); END IF;
    RETURN to_jsonb(v::numeric);
  ELSE
    IF length(v) > 1000 THEN RAISE EXCEPTION 'Keep the answer for "%" to 1000 characters', left(p_text, 60); END IF;
    RETURN to_jsonb(v);
  END IF;
END $$;

-- Merges new item definitions with the answers already given, by item id.
CREATE OR REPLACE FUNCTION projects.inspection_items_merge(p_items JSONB, p_old JSONB)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(n || coalesce((SELECT jsonb_strip_nulls(jsonb_build_object('answer', CASE WHEN o->>'kind' = n->>'kind' THEN o->'answer' END,
      'note', o->'note', 'snag_id', o->'snag_id'))
    FROM jsonb_array_elements(p_old) o WHERE o->>'id' = n->>'id' LIMIT 1), '{}'::jsonb) ORDER BY i), '[]'::jsonb)
  FROM jsonb_array_elements(p_items) WITH ORDINALITY t(n, i);
$$;

CREATE OR REPLACE FUNCTION projects.inspection_counts(p_items JSONB)
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'total', count(*),
    'answered', count(*) FILTER (WHERE x ? 'answer' AND jsonb_typeof(x->'answer') <> 'null'),
    'failed', count(*) FILTER (WHERE x->>'kind' = 'check' AND x->>'answer' = 'fail'),
    'passed', count(*) FILTER (WHERE x->>'kind' = 'check' AND x->>'answer' = 'pass'),
    'missing_required', count(*) FILTER (WHERE coalesce((x->>'required')::boolean, false) AND NOT (x ? 'answer' AND jsonb_typeof(x->'answer') <> 'null')),
    'snags', count(*) FILTER (WHERE x ? 'snag_id'))
  FROM jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) x;
$$;

CREATE OR REPLACE FUNCTION projects.inspection_json(i projects.inspections, p_full BOOLEAN)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', i.id, 'project_id', i.project_id, 'project_number', p.number, 'project_name', p.name,
    'number', i.number, 'code', projects.inspection_code(i.number), 'template_id', i.template_id,
    'template_name', (SELECT t.name FROM projects.inspection_templates t WHERE t.id = i.template_id),
    'title', i.title, 'category', i.category, 'location', i.location,
    'inspector_id', i.inspector_id, 'inspector_name', CASE WHEN i.inspector_id IS NOT NULL THEN projects.person_name(i.tenant_id, i.inspector_id) END,
    'scheduled_on', i.scheduled_on, 'status', i.status, 'result', i.result,
    'overdue', i.status IN ('scheduled', 'in_progress') AND i.scheduled_on < current_date,
    'counts', projects.inspection_counts(i.items),
    'summary', i.summary, 'signed_name', i.signed_name, 'photos', to_jsonb(i.photos), 'client_visible', i.client_visible,
    'started_at', i.started_at, 'completed_at', i.completed_at,
    'completed_by_name', CASE WHEN i.completed_by IS NOT NULL THEN projects.person_name(i.tenant_id, i.completed_by) END,
    'can_plan', projects.can_plan(i.tenant_id, i.project_id),
    'can_manage', projects.can_plan(i.tenant_id, i.project_id) OR auth.uid() IN (i.inspector_id, i.created_by),
    'updated_at', i.updated_at)
    || CASE WHEN p_full THEN jsonb_build_object('items', (SELECT coalesce(jsonb_agg(x || CASE WHEN x ? 'snag_id' THEN jsonb_build_object(
          'snag_number', (SELECT pi.number FROM projects.punch_items pi WHERE pi.id = (x->>'snag_id')::uuid),
          'snag_status', (SELECT pi.status FROM projects.punch_items pi WHERE pi.id = (x->>'snag_id')::uuid)) ELSE '{}'::jsonb END ORDER BY n), '[]'::jsonb)
        FROM jsonb_array_elements(i.items) WITH ORDINALITY t(x, n))) ELSE '{}'::jsonb END
  FROM projects.projects p WHERE p.id = i.project_id;
$$;

-- ============================================================ inspection templates
CREATE OR REPLACE FUNCTION projects.inspection_template_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cur projects.inspection_templates;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_cat TEXT := coalesce(nullif(p_data->>'category', ''), 'quality');
  v_items JSONB;
  out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Give the template a name of up to 120 characters'; END IF;
  IF v_cat NOT IN ('quality', 'safety', 'handover', 'environmental', 'fire', 'electrical', 'plumbing', 'structural', 'other') THEN
    RAISE EXCEPTION 'Pick the inspection type';
  END IF;
  IF length(coalesce(p_data->>'description', '')) > 2000 THEN RAISE EXCEPTION 'Keep the description to 2000 characters'; END IF;
  v_items := projects.inspection_items_clean(p_data->'items');
  IF jsonb_array_length(v_items) = 0 THEN RAISE EXCEPTION 'Add at least one checklist item'; END IF;
  IF EXISTS (SELECT 1 FROM projects.inspection_templates WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(v_name)
             AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'You already have a template called %', v_name;
  END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.inspection_templates WHERE tenant_id = p_tenant) >= 200 THEN RAISE EXCEPTION 'You can have up to 200 templates'; END IF;
    INSERT INTO projects.inspection_templates (tenant_id, name, category, description, items, created_by)
      VALUES (p_tenant, v_name, v_cat, coalesce(btrim(p_data->>'description'), ''), v_items, auth.uid())
      RETURNING id INTO out_id;
  ELSE
    SELECT * INTO cur FROM projects.inspection_templates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
    UPDATE projects.inspection_templates SET name = v_name, category = v_cat, description = coalesce(btrim(p_data->>'description'), ''),
      items = v_items, archived = coalesce((p_data->>'archived')::boolean, archived), updated_at = now()
      WHERE id = cur.id RETURNING id INTO out_id;
  END IF;
  RETURN out_id;
END $$;

-- Inspections already made from a template keep their own copy of the checklist.
CREATE OR REPLACE FUNCTION projects.inspection_template_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.inspection_templates;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO t FROM projects.inspection_templates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant) OR t.created_by = auth.uid(),
    'Only the person who made this template, owners and admins can delete it');
  DELETE FROM projects.inspection_templates WHERE id = t.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION projects.inspection_starters()
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_array(
    jsonb_build_object('key', 'pre_pour', 'name', 'Pre-pour concrete check', 'category', 'quality',
      'description', 'Formwork, reinforcement and readiness before a concrete pour.',
      'items', jsonb_build_array(
        jsonb_build_object('section', 'Formwork', 'text', 'Formwork lines, levels and dimensions match the drawings', 'kind', 'check'),
        jsonb_build_object('section', 'Formwork', 'text', 'Formwork clean, sealed and release agent applied', 'kind', 'check'),
        jsonb_build_object('section', 'Formwork', 'text', 'Props and back-propping in place', 'kind', 'check'),
        jsonb_build_object('section', 'Reinforcement', 'text', 'Bar sizes and spacing match the drawings', 'kind', 'check'),
        jsonb_build_object('section', 'Reinforcement', 'text', 'Cover spacers fixed at the right cover', 'kind', 'check'),
        jsonb_build_object('section', 'Reinforcement', 'text', 'Laps and anchorage lengths correct', 'kind', 'check'),
        jsonb_build_object('section', 'Reinforcement', 'text', 'Cast-in items, sleeves and ducts in place', 'kind', 'check'),
        jsonb_build_object('section', 'Pour', 'text', 'Concrete mix and supplier', 'kind', 'text', 'required', false),
        jsonb_build_object('section', 'Pour', 'text', 'Test cubes arranged', 'kind', 'yes_no'),
        jsonb_build_object('section', 'Pour', 'text', 'Weather suitable for pouring', 'kind', 'yes_no'))),
    jsonb_build_object('key', 'safety_walk', 'name', 'Weekly site safety walk', 'category', 'safety',
      'description', 'A walk round the site to check access, work at height, hazards and welfare.',
      'items', jsonb_build_array(
        jsonb_build_object('section', 'Access', 'text', 'Site boundary, gates and signs in place', 'kind', 'check'),
        jsonb_build_object('section', 'Access', 'text', 'Walkways clear and lit', 'kind', 'check'),
        jsonb_build_object('section', 'Work at height', 'text', 'Edge protection and guardrails complete', 'kind', 'check'),
        jsonb_build_object('section', 'Work at height', 'text', 'Scaffold tagged and inspected in the last 7 days', 'kind', 'check'),
        jsonb_build_object('section', 'Work at height', 'text', 'Ladders in good condition and tied', 'kind', 'check'),
        jsonb_build_object('section', 'Hazards', 'text', 'Excavations fenced or covered', 'kind', 'check'),
        jsonb_build_object('section', 'Hazards', 'text', 'Electrical leads and tools tested', 'kind', 'check'),
        jsonb_build_object('section', 'Hazards', 'text', 'Fire points and extinguishers in place', 'kind', 'check'),
        jsonb_build_object('section', 'Welfare', 'text', 'Welfare facilities clean and stocked', 'kind', 'check'),
        jsonb_build_object('section', 'Welfare', 'text', 'First aid kit stocked and first aider on site', 'kind', 'yes_no'),
        jsonb_build_object('section', 'Welfare', 'text', 'People on site today', 'kind', 'number', 'required', false))),
    jsonb_build_object('key', 'handover', 'name', 'Handover inspection', 'category', 'handover',
      'description', 'Final walk round with the client before handover.',
      'items', jsonb_build_array(
        jsonb_build_object('section', 'Finishes', 'text', 'Walls and ceilings free of marks and defects', 'kind', 'check'),
        jsonb_build_object('section', 'Finishes', 'text', 'Floors clean and undamaged', 'kind', 'check'),
        jsonb_build_object('section', 'Finishes', 'text', 'Doors, locks and ironmongery working', 'kind', 'check'),
        jsonb_build_object('section', 'Services', 'text', 'Lights and sockets working', 'kind', 'check'),
        jsonb_build_object('section', 'Services', 'text', 'Heating, cooling and ventilation working', 'kind', 'check'),
        jsonb_build_object('section', 'Services', 'text', 'Water supply and drainage tested', 'kind', 'check'),
        jsonb_build_object('section', 'Documents', 'text', 'Operation and maintenance manuals handed over', 'kind', 'yes_no'),
        jsonb_build_object('section', 'Documents', 'text', 'As-built drawings issued', 'kind', 'yes_no'),
        jsonb_build_object('section', 'Documents', 'text', 'Keys handed over', 'kind', 'number', 'required', false))));
$$;

CREATE OR REPLACE FUNCTION projects.inspection_starter_install(p_tenant UUID, p_key TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s JSONB;
BEGIN
  SELECT x INTO s FROM jsonb_array_elements(projects.inspection_starters()) x WHERE x->>'key' = p_key;
  IF s IS NULL THEN RAISE EXCEPTION 'Starter template not found'; END IF;
  RETURN projects.inspection_template_save(p_tenant, NULL, s - 'key');
END $$;

-- ============================================================ inspections
CREATE OR REPLACE FUNCTION projects.inspections_list(p_tenant UUID, p_project UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_project UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_project IS NOT NULL THEN v_project := (projects.get_project(p_tenant, p_project)).id; END IF;
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'is_manager', projects.is_manager(p_tenant),
    'me', auth.uid(),
    'starters', (SELECT jsonb_agg(jsonb_build_object('key', x->>'key', 'name', x->>'name', 'category', x->>'category',
        'description', x->>'description', 'items', jsonb_array_length(x->'items'),
        'installed', EXISTS (SELECT 1 FROM projects.inspection_templates t WHERE t.tenant_id = p_tenant AND lower(t.name) = lower(x->>'name'))))
      FROM jsonb_array_elements(projects.inspection_starters()) x),
    'templates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'category', t.category, 'description', t.description,
        'items', t.items, 'archived', t.archived, 'uses', (SELECT count(*) FROM projects.inspections i WHERE i.template_id = t.id),
        'can_delete', projects.is_manager(p_tenant) OR t.created_by = auth.uid()) ORDER BY t.archived, t.name)
      FROM projects.inspection_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'inspections', coalesce((SELECT jsonb_agg(projects.inspection_json(i, false) ORDER BY
        i.status IN ('completed', 'cancelled'), coalesce(i.scheduled_on, i.created_at::date) DESC, i.number DESC)
      FROM projects.inspections i WHERE i.tenant_id = p_tenant AND (v_project IS NULL OR i.project_id = v_project)), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION projects.inspection_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.inspections;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  RETURN projects.inspection_json(i, true);
END $$;

-- p_data: title, category, location, inspector_id, scheduled_on, template_id (new only), items (checklist, while not
-- completed), photos[], client_visible. A completed inspection only takes client_visible and photos.
CREATE OR REPLACE FUNCTION projects.inspection_save(p_tenant UUID, p_project UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  cur projects.inspections;
  t projects.inspection_templates;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_cat TEXT := nullif(p_data->>'category', '');
  v_inspector UUID := projects.uid(p_data->'inspector_id');
  v_photos TEXT[];
  v_items JSONB;
  out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'This project is cancelled'; END IF;
  v_photos := CASE WHEN jsonb_typeof(p_data->'photos') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(p_data->'photos')) END;
  PERFORM projects.check_project_files(p_tenant, p.id, v_photos);

  IF p_id IS NOT NULL THEN
    SELECT * INTO cur FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
    IF cur.status IN ('completed', 'cancelled') THEN
      UPDATE projects.inspections SET client_visible = coalesce((p_data->>'client_visible')::boolean, client_visible),
        photos = coalesce(v_photos, photos), updated_at = now() WHERE id = cur.id;
      RETURN cur.id;
    END IF;
  END IF;

  IF p_id IS NULL AND projects.uid(p_data->'template_id') IS NOT NULL THEN
    SELECT * INTO t FROM projects.inspection_templates WHERE id = projects.uid(p_data->'template_id') AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
    IF v_title = '' THEN v_title := t.name; END IF;
    v_cat := coalesce(v_cat, t.category);
  END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the inspection a title of up to 200 characters'; END IF;
  v_cat := coalesce(v_cat, cur.category, 'quality');
  IF v_cat NOT IN ('quality', 'safety', 'handover', 'environmental', 'fire', 'electrical', 'plumbing', 'structural', 'other') THEN
    RAISE EXCEPTION 'Pick the inspection type';
  END IF;
  IF v_inspector IS NOT NULL AND NOT projects.is_person(p_tenant, v_inspector) THEN RAISE EXCEPTION 'The inspector must be on your team'; END IF;
  IF length(coalesce(p_data->>'location', '')) > 200 THEN RAISE EXCEPTION 'Keep the location to 200 characters'; END IF;

  IF p_data ? 'items' THEN
    v_items := projects.inspection_items_clean(p_data->'items');
  ELSIF t.id IS NOT NULL THEN
    v_items := projects.inspection_items_clean(t.items);
  END IF;

  IF p_id IS NULL THEN
    IF coalesce(jsonb_array_length(v_items), 0) = 0 THEN RAISE EXCEPTION 'Pick a template or add checklist items'; END IF;
    INSERT INTO projects.inspections (tenant_id, project_id, number, template_id, title, category, location, inspector_id, scheduled_on,
        items, photos, client_visible, created_by)
      VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.inspections WHERE project_id = p.id), t.id, v_title, v_cat,
        coalesce(btrim(p_data->>'location'), ''), v_inspector, projects.day(p_data->'scheduled_on', 'inspection'),
        v_items, coalesce(v_photos, '{}'), coalesce((p_data->>'client_visible')::boolean, false), auth.uid())
      RETURNING * INTO cur;
    out_id := cur.id;
  ELSE
    UPDATE projects.inspections SET title = v_title, category = v_cat, location = coalesce(btrim(p_data->>'location'), location),
      inspector_id = CASE WHEN p_data ? 'inspector_id' THEN v_inspector ELSE inspector_id END,
      scheduled_on = CASE WHEN p_data ? 'scheduled_on' THEN projects.day(p_data->'scheduled_on', 'inspection') ELSE scheduled_on END,
      items = CASE WHEN v_items IS NULL THEN items ELSE projects.inspection_items_merge(v_items, items) END,
      photos = coalesce(v_photos, photos), client_visible = coalesce((p_data->>'client_visible')::boolean, client_visible), updated_at = now()
      WHERE id = cur.id RETURNING id INTO out_id;
    IF jsonb_array_length((SELECT items FROM projects.inspections WHERE id = out_id)) = 0 THEN RAISE EXCEPTION 'Keep at least one checklist item'; END IF;
  END IF;

  IF v_inspector IS NOT NULL AND v_inspector IS DISTINCT FROM cur.inspector_id OR (p_id IS NULL AND v_inspector IS NOT NULL) THEN
    PERFORM projects.ring_people(p_tenant, ARRAY[v_inspector], 'Inspection for you: ' || projects.inspection_code(cur.number) || ' ' || v_title,
      p.number || ' ' || p.name || coalesce(', ' || to_char(projects.day(p_data->'scheduled_on', 'inspection'), 'FMDD Mon YYYY'), ''),
      '/saas/projects/inspections?project=' || p.id || '&inspection=' || out_id, 'inspection-assign:' || out_id);
  END IF;
  RETURN out_id;
END $$;

-- Saves answers as you go. p_answers: {"<item id>": {"answer": ..., "note": "..."}}.
CREATE OR REPLACE FUNCTION projects.inspection_answer(p_tenant UUID, p_id UUID, p_answers JSONB, p_summary TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.inspections; v_items JSONB;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  IF i.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This inspection is closed. Reopen it to change answers.'; END IF;
  IF p_answers IS NOT NULL AND jsonb_typeof(p_answers) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF length(coalesce(p_summary, '')) > 5000 THEN RAISE EXCEPTION 'Keep the summary to 5000 characters'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(coalesce(p_answers, '{}'::jsonb)) k
             WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(i.items) x WHERE x->>'id' = k)) THEN
    RAISE EXCEPTION 'An answer does not match this checklist. Reload and try again.';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each(coalesce(p_answers, '{}'::jsonb)) e WHERE length(coalesce(e.value->>'note', '')) > 1000) THEN
    RAISE EXCEPTION 'Keep each note to 1000 characters';
  END IF;
  SELECT coalesce(jsonb_agg(CASE WHEN p_answers ? (x->>'id') THEN
      (x - 'answer' - 'note') || jsonb_strip_nulls(jsonb_build_object(
        'answer', projects.inspection_answer_clean(x->>'kind', p_answers->(x->>'id')->'answer', x->>'text'),
        'note', to_jsonb(nullif(btrim(coalesce(p_answers->(x->>'id')->>'note', '')), ''))))
    ELSE x END ORDER BY n), '[]'::jsonb)
    INTO v_items FROM jsonb_array_elements(i.items) WITH ORDINALITY t(x, n);
  UPDATE projects.inspections SET items = v_items, summary = coalesce(btrim(p_summary), summary),
    status = 'in_progress', started_at = coalesce(started_at, now()), updated_at = now()
    WHERE id = i.id RETURNING * INTO i;
  RETURN projects.inspection_json(i, true);
END $$;

-- p_data: answers (optional, saved first), summary, signed_name, result (only when items failed: fail or pass_with_actions),
-- raise_snags (bool), snag_assignee, snag_due. Every required item must be answered.
CREATE OR REPLACE FUNCTION projects.inspection_complete(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  i projects.inspections;
  p projects.projects;
  c JSONB;
  v_result TEXT;
  v_signed TEXT := nullif(btrim(coalesce(p_data->>'signed_name', '')), '');
  x JSONB;
  v_snag UUID;
  v_items JSONB := '[]'::jsonb;
  v_made INT := 0;
  v_people UUID[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN p_data := '{}'::jsonb; END IF;
  IF p_data ? 'answers' OR p_data ? 'summary' THEN
    PERFORM projects.inspection_answer(p_tenant, p_id, p_data->'answers', p_data->>'summary');
  END IF;
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  IF i.status IN ('completed', 'cancelled') THEN RAISE EXCEPTION 'This inspection is already closed'; END IF;
  p := projects.get_project(p_tenant, i.project_id);
  c := projects.inspection_counts(i.items);
  IF (c->>'missing_required')::int > 0 THEN
    RAISE EXCEPTION '% required item(s) still need an answer', c->>'missing_required';
  END IF;
  IF v_signed IS NULL THEN RAISE EXCEPTION 'Enter the name of the person signing off'; END IF;
  IF length(v_signed) > 200 THEN RAISE EXCEPTION 'Keep the name to 200 characters'; END IF;
  IF (c->>'failed')::int = 0 THEN
    v_result := 'pass';
  ELSE
    v_result := coalesce(nullif(p_data->>'result', ''), 'fail');
    IF v_result NOT IN ('fail', 'pass_with_actions') THEN RAISE EXCEPTION 'With failed items the result is fail or pass with actions'; END IF;
  END IF;

  IF coalesce((p_data->>'raise_snags')::boolean, false) AND (c->>'failed')::int > 0 THEN
    FOR x IN SELECT value FROM jsonb_array_elements(i.items) LOOP
      IF x->>'kind' = 'check' AND x->>'answer' = 'fail' AND NOT x ? 'snag_id' THEN
        v_snag := projects.save_punch_item(p_tenant, i.project_id, NULL, nullif(i.location, ''), projects.inspection_category_label(i.category),
          left(projects.inspection_code(i.number) || ' ' || (x->>'text') || coalesce(': ' || (x->>'note'), ''), 2000), 'high',
          projects.uid(p_data->'snag_assignee'), projects.day(p_data->'snag_due', 'snag due'), '{}');
        x := x || jsonb_build_object('snag_id', v_snag);
        v_made := v_made + 1;
      END IF;
      v_items := v_items || x;
    END LOOP;
  ELSE
    v_items := i.items;
  END IF;

  UPDATE projects.inspections SET items = v_items, status = 'completed', result = v_result, signed_name = v_signed,
    started_at = coalesce(started_at, now()), completed_at = now(), completed_by = auth.uid(), updated_at = now()
    WHERE id = i.id RETURNING * INTO i;

  IF v_result <> 'pass' THEN
    v_people := ARRAY(SELECT u FROM unnest(ARRAY[p.manager_id, i.created_by]) u WHERE u IS NOT NULL);
    PERFORM projects.ring_people(p_tenant, v_people,
      projects.inspection_code(i.number) || ' ' || i.title || CASE WHEN v_result = 'fail' THEN ' failed' ELSE ' passed with actions' END,
      p.number || ' ' || p.name || ', ' || (c->>'failed') || ' item(s) failed' || CASE WHEN v_made > 0 THEN ', ' || v_made || ' snag(s) raised' ELSE '' END,
      '/saas/projects/inspections?project=' || p.id || '&inspection=' || i.id, 'inspection-result:' || i.id || ':' || to_char(i.completed_at, 'YYYYMMDDHH24MISS'));
  END IF;
  RETURN projects.inspection_json(i, true) || jsonb_build_object('snags_raised', v_made);
END $$;

-- Raise snags for failed items after completion (items that have none yet)
CREATE OR REPLACE FUNCTION projects.inspection_raise_snags(p_tenant UUID, p_id UUID, p_assignee UUID DEFAULT NULL, p_due DATE DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.inspections; x JSONB; v_items JSONB := '[]'::jsonb; v_snag UUID; v_made INT := 0;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  IF i.status = 'cancelled' THEN RAISE EXCEPTION 'This inspection was cancelled'; END IF;
  FOR x IN SELECT value FROM jsonb_array_elements(i.items) LOOP
    IF x->>'kind' = 'check' AND x->>'answer' = 'fail' AND NOT x ? 'snag_id' THEN
      v_snag := projects.save_punch_item(p_tenant, i.project_id, NULL, nullif(i.location, ''), projects.inspection_category_label(i.category),
        left(projects.inspection_code(i.number) || ' ' || (x->>'text') || coalesce(': ' || (x->>'note'), ''), 2000), 'high', p_assignee, p_due, '{}');
      x := x || jsonb_build_object('snag_id', v_snag);
      v_made := v_made + 1;
    END IF;
    v_items := v_items || x;
  END LOOP;
  IF v_made = 0 THEN RAISE EXCEPTION 'No failed items without a snag'; END IF;
  UPDATE projects.inspections SET items = v_items, updated_at = now() WHERE id = i.id RETURNING * INTO i;
  RETURN projects.inspection_json(i, true) || jsonb_build_object('snags_raised', v_made);
END $$;

-- reopen (completed -> in progress), cancel, restore (cancelled -> scheduled)
CREATE OR REPLACE FUNCTION projects.inspection_action(p_tenant UUID, p_id UUID, p_action TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.inspections;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  IF p_action = 'reopen' THEN
    IF i.status <> 'completed' THEN RAISE EXCEPTION 'Only a completed inspection can be reopened'; END IF;
    PERFORM access.check(p_tenant, true, projects.can_plan(p_tenant, i.project_id) OR auth.uid() = i.inspector_id,
      'Only the inspector, the project manager or an admin can reopen an inspection');
    UPDATE projects.inspections SET status = 'in_progress', result = NULL, completed_at = NULL, completed_by = NULL, updated_at = now()
      WHERE id = i.id RETURNING * INTO i;
  ELSIF p_action = 'cancel' THEN
    IF i.status NOT IN ('scheduled', 'in_progress') THEN RAISE EXCEPTION 'Only an open inspection can be cancelled'; END IF;
    PERFORM access.check(p_tenant, true, projects.can_plan(p_tenant, i.project_id) OR auth.uid() IN (i.inspector_id, i.created_by),
      'Only the inspector, the person who booked it, the project manager or an admin can cancel it');
    UPDATE projects.inspections SET status = 'cancelled', updated_at = now() WHERE id = i.id RETURNING * INTO i;
  ELSIF p_action = 'restore' THEN
    IF i.status <> 'cancelled' THEN RAISE EXCEPTION 'Only a cancelled inspection can be restored'; END IF;
    UPDATE projects.inspections SET status = CASE WHEN started_at IS NULL THEN 'scheduled' ELSE 'in_progress' END, updated_at = now()
      WHERE id = i.id RETURNING * INTO i;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN projects.inspection_json(i, true);
END $$;

-- Delete path. Completed inspections are a record: only the project manager or an admin can delete them.
-- Returns the photo paths so the page can remove the files. Snags raised from it stay.
CREATE OR REPLACE FUNCTION projects.inspection_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.inspections;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO i FROM projects.inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inspection not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.can_plan(p_tenant, i.project_id)
      OR (i.status <> 'completed' AND auth.uid() IN (i.created_by, i.inspector_id)),
    CASE WHEN i.status = 'completed' THEN 'Only the project manager or an admin can delete a completed inspection'
      ELSE 'Only the person who booked it, the inspector, the project manager or an admin can delete it' END);
  DELETE FROM projects.inspections WHERE id = i.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true, 'files', to_jsonb(i.photos));
END $$;

-- ============================================================ meetings and minutes
CREATE OR REPLACE FUNCTION projects.meeting_action_done(a projects.meeting_actions)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN a.task_id IS NOT NULL
    THEN coalesce((SELECT s.is_done FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id WHERE k.id = a.task_id), false)
    ELSE a.done_at IS NOT NULL END;
$$;

CREATE OR REPLACE FUNCTION projects.meeting_action_json(a projects.meeting_actions)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', a.id, 'meeting_id', a.meeting_id, 'project_id', a.project_id, 'text', a.text,
    'owner_id', a.owner_id, 'owner_name', coalesce(a.owner_name, CASE WHEN a.owner_id IS NOT NULL THEN projects.person_name(a.tenant_id, a.owner_id) END),
    'outside_owner', a.owner_name, 'due_date', a.due_date, 'task_id', a.task_id,
    'done', projects.meeting_action_done(a),
    'overdue', NOT projects.meeting_action_done(a) AND a.due_date < current_date,
    'meeting_code', projects.meeting_code(m.number), 'meeting_title', m.title, 'meeting_held_on', m.held_on, 'position', a.position)
  FROM projects.meetings m WHERE m.id = a.meeting_id;
$$;

CREATE OR REPLACE FUNCTION projects.meeting_can_manage(m projects.meetings)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT projects.can_plan(m.tenant_id, m.project_id) OR (projects.role_of(m.tenant_id) <> 'viewer' AND auth.uid() IN (m.chair_id, m.created_by));
$$;

CREATE OR REPLACE FUNCTION projects.meetings_list(p_tenant UUID, p_project UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_project UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_project IS NOT NULL THEN v_project := (projects.get_project(p_tenant, p_project)).id; END IF;
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'me', auth.uid(),
    'meetings', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', m.id, 'project_id', m.project_id, 'project_number', p.number, 'project_name', p.name,
        'number', m.number, 'code', projects.meeting_code(m.number), 'title', m.title, 'kind', m.kind, 'held_on', m.held_on,
        'start_time', to_char(m.start_time, 'HH24:MI'), 'location', m.location,
        'chair_name', CASE WHEN m.chair_id IS NOT NULL THEN projects.person_name(p_tenant, m.chair_id) END,
        'status', m.status, 'client_visible', m.client_visible, 'attendees_count', jsonb_array_length(m.attendees),
        'actions_total', (SELECT count(*) FROM projects.meeting_actions a WHERE a.meeting_id = m.id),
        'actions_open', (SELECT count(*) FROM projects.meeting_actions a WHERE a.meeting_id = m.id AND NOT projects.meeting_action_done(a)),
        'next_meeting_on', m.next_meeting_on, 'issued_at', m.issued_at, 'updated_at', m.updated_at)
        ORDER BY m.held_on DESC, m.number DESC)
      FROM projects.meetings m JOIN projects.projects p ON p.id = m.project_id
      WHERE m.tenant_id = p_tenant AND (v_project IS NULL OR m.project_id = v_project)), '[]'::jsonb),
    'open_actions', coalesce((SELECT jsonb_agg(projects.meeting_action_json(a) || jsonb_build_object('project_number', p.number)
        ORDER BY a.due_date NULLS LAST, a.created_at)
      FROM projects.meeting_actions a JOIN projects.projects p ON p.id = a.project_id
      WHERE a.tenant_id = p_tenant AND (v_project IS NULL OR a.project_id = v_project) AND NOT projects.meeting_action_done(a)), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION projects.meeting_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE m projects.meetings; p projects.projects;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO m FROM projects.meetings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
  p := projects.get_project(p_tenant, m.project_id);
  RETURN jsonb_build_object(
    'id', m.id, 'project_id', m.project_id, 'project_number', p.number, 'project_name', p.name,
    'number', m.number, 'code', projects.meeting_code(m.number), 'title', m.title, 'kind', m.kind, 'held_on', m.held_on,
    'start_time', to_char(m.start_time, 'HH24:MI'), 'location', m.location, 'chair_id', m.chair_id,
    'chair_name', CASE WHEN m.chair_id IS NOT NULL THEN projects.person_name(p_tenant, m.chair_id) END,
    'attendees', (SELECT coalesce(jsonb_agg(a || CASE WHEN a ? 'user_id' THEN jsonb_build_object('name', projects.person_name(p_tenant, (a->>'user_id')::uuid)) ELSE '{}'::jsonb END), '[]'::jsonb)
      FROM jsonb_array_elements(m.attendees) a),
    'agenda', m.agenda, 'notes', m.notes, 'next_meeting_on', m.next_meeting_on, 'status', m.status, 'client_visible', m.client_visible,
    'issued_at', m.issued_at, 'issued_by_name', CASE WHEN m.issued_by IS NOT NULL THEN projects.person_name(p_tenant, m.issued_by) END,
    'created_by_name', projects.person_name(p_tenant, m.created_by),
    'can_manage', projects.meeting_can_manage(m),
    'actions', coalesce((SELECT jsonb_agg(projects.meeting_action_json(a) ORDER BY a.position, a.created_at)
      FROM projects.meeting_actions a WHERE a.meeting_id = m.id), '[]'::jsonb),
    -- Open actions from earlier meetings of the same project
    'carried', coalesce((SELECT jsonb_agg(projects.meeting_action_json(a) ORDER BY pm.held_on, pm.number, a.position)
      FROM projects.meeting_actions a JOIN projects.meetings pm ON pm.id = a.meeting_id
      WHERE a.project_id = m.project_id AND pm.id <> m.id AND (pm.held_on, pm.number) < (m.held_on, m.number)
        AND NOT projects.meeting_action_done(a)), '[]'::jsonb),
    'previous_id', (SELECT pm.id FROM projects.meetings pm WHERE pm.project_id = m.project_id AND (pm.held_on, pm.number) < (m.held_on, m.number)
      ORDER BY pm.held_on DESC, pm.number DESC LIMIT 1)
  );
END $$;

-- p_data: title, kind, held_on, start_time (HH:MM), location, chair_id, attendees [{user_id | name, company, present}],
-- agenda [{id, title, notes}], notes, next_meeting_on, client_visible. Issued minutes only take client_visible.
CREATE OR REPLACE FUNCTION projects.meeting_save(p_tenant UUID, p_project UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  cur projects.meetings;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'progress');
  v_chair UUID := projects.uid(p_data->'chair_id');
  v_time TIME;
  v_att JSONB := '[]'::jsonb;
  v_agenda JSONB := '[]'::jsonb;
  x JSONB;
  out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  IF p_id IS NOT NULL THEN
    SELECT * INTO cur FROM projects.meetings WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
    IF cur.status = 'issued' THEN
      IF NOT projects.meeting_can_manage(cur) THEN RAISE EXCEPTION 'Only the chair, the project manager or an admin can change issued minutes'; END IF;
      UPDATE projects.meetings SET client_visible = coalesce((p_data->>'client_visible')::boolean, client_visible), updated_at = now() WHERE id = cur.id;
      RETURN cur.id;
    END IF;
  ELSIF p.status = 'cancelled' THEN
    RAISE EXCEPTION 'This project is cancelled';
  END IF;

  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the meeting a title of up to 200 characters'; END IF;
  IF v_kind NOT IN ('progress', 'site', 'design', 'client', 'safety', 'kickoff', 'handover', 'other') THEN RAISE EXCEPTION 'Pick the meeting type'; END IF;
  IF projects.day(p_data->'held_on', 'meeting') IS NULL THEN RAISE EXCEPTION 'Enter the meeting date'; END IF;
  IF coalesce(p_data->>'start_time', '') <> '' THEN
    IF p_data->>'start_time' !~ '^([01]\d|2[0-3]):[0-5]\d$' THEN RAISE EXCEPTION 'Enter the start time as HH:MM'; END IF;
    v_time := (p_data->>'start_time')::time;
  END IF;
  IF v_chair IS NOT NULL AND NOT projects.is_person(p_tenant, v_chair) THEN RAISE EXCEPTION 'The chair must be on your team'; END IF;
  IF length(coalesce(p_data->>'location', '')) > 200 THEN RAISE EXCEPTION 'Keep the location to 200 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 20000 THEN RAISE EXCEPTION 'Keep the notes to 20000 characters'; END IF;

  IF jsonb_typeof(p_data->'attendees') = 'array' THEN
    IF jsonb_array_length(p_data->'attendees') > 60 THEN RAISE EXCEPTION 'Add up to 60 attendees'; END IF;
    FOR x IN SELECT value FROM jsonb_array_elements(p_data->'attendees') LOOP
      IF projects.uid(x->'user_id') IS NOT NULL THEN
        IF NOT projects.is_person(p_tenant, projects.uid(x->'user_id')) THEN RAISE EXCEPTION 'An attendee is not on your team'; END IF;
        IF v_att @> jsonb_build_array(jsonb_build_object('user_id', x->>'user_id')) THEN CONTINUE; END IF;
        v_att := v_att || jsonb_build_object('user_id', x->>'user_id', 'company', nullif(left(btrim(coalesce(x->>'company', '')), 120), ''),
          'present', coalesce((x->>'present')::boolean, true));
      ELSE
        IF length(btrim(coalesce(x->>'name', ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Each attendee needs a name of up to 120 characters'; END IF;
        v_att := v_att || jsonb_build_object('name', btrim(x->>'name'), 'company', nullif(left(btrim(coalesce(x->>'company', '')), 120), ''),
          'present', coalesce((x->>'present')::boolean, true));
      END IF;
    END LOOP;
  ELSIF cur.id IS NOT NULL THEN
    v_att := cur.attendees;
  END IF;

  IF jsonb_typeof(p_data->'agenda') = 'array' THEN
    IF jsonb_array_length(p_data->'agenda') > 50 THEN RAISE EXCEPTION 'Use up to 50 agenda items'; END IF;
    FOR x IN SELECT value FROM jsonb_array_elements(p_data->'agenda') LOOP
      IF length(btrim(coalesce(x->>'title', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Each agenda item needs a title of up to 200 characters'; END IF;
      IF length(coalesce(x->>'notes', '')) > 5000 THEN RAISE EXCEPTION 'Keep each agenda item''s minutes to 5000 characters'; END IF;
      v_agenda := v_agenda || jsonb_build_object('id', left(coalesce(nullif(x->>'id', ''), gen_random_uuid()::text), 40),
        'title', btrim(x->>'title'), 'notes', coalesce(btrim(x->>'notes'), ''));
    END LOOP;
  ELSIF cur.id IS NOT NULL THEN
    v_agenda := cur.agenda;
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO projects.meetings (tenant_id, project_id, number, title, kind, held_on, start_time, location, chair_id, attendees, agenda, notes,
        next_meeting_on, client_visible, created_by)
      VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.meetings WHERE project_id = p.id), v_title, v_kind,
        projects.day(p_data->'held_on', 'meeting'), v_time, coalesce(btrim(p_data->>'location'), ''), v_chair, v_att, v_agenda,
        coalesce(btrim(p_data->>'notes'), ''), projects.day(p_data->'next_meeting_on', 'next meeting'),
        coalesce((p_data->>'client_visible')::boolean, false), auth.uid())
      RETURNING id INTO out_id;
  ELSE
    UPDATE projects.meetings SET title = v_title, kind = v_kind, held_on = projects.day(p_data->'held_on', 'meeting'), start_time = v_time,
      location = coalesce(btrim(p_data->>'location'), location), chair_id = CASE WHEN p_data ? 'chair_id' THEN v_chair ELSE chair_id END,
      attendees = v_att, agenda = v_agenda, notes = coalesce(btrim(p_data->>'notes'), notes),
      next_meeting_on = CASE WHEN p_data ? 'next_meeting_on' THEN projects.day(p_data->'next_meeting_on', 'next meeting') ELSE next_meeting_on END,
      client_visible = coalesce((p_data->>'client_visible')::boolean, client_visible), updated_at = now()
      WHERE id = cur.id RETURNING id INTO out_id;
  END IF;
  RETURN out_id;
END $$;

-- issue (lock the minutes, bell for team attendees, the chair and action owners) or reopen (back to draft)
CREATE OR REPLACE FUNCTION projects.meeting_set_status(p_tenant UUID, p_id UUID, p_action TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m projects.meetings; p projects.projects; v_people UUID[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO m FROM projects.meetings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
  p := projects.get_project(p_tenant, m.project_id);
  IF p_action = 'issue' THEN
    IF m.status = 'issued' THEN RAISE EXCEPTION 'These minutes are already issued'; END IF;
    PERFORM access.check(p_tenant, true, projects.meeting_can_manage(m), 'Only the chair, the person who made it, the project manager or an admin can issue minutes');
    IF m.held_on > current_date THEN RAISE EXCEPTION 'Minutes can be issued once the meeting has taken place'; END IF;
    UPDATE projects.meetings SET status = 'issued', issued_at = now(), issued_by = auth.uid(), updated_at = now() WHERE id = m.id RETURNING * INTO m;
    v_people := ARRAY(SELECT (a->>'user_id')::uuid FROM jsonb_array_elements(m.attendees) a WHERE a ? 'user_id')
      || ARRAY(SELECT x.owner_id FROM projects.meeting_actions x WHERE x.meeting_id = m.id AND x.owner_id IS NOT NULL)
      || CASE WHEN m.chair_id IS NULL THEN '{}'::uuid[] ELSE ARRAY[m.chair_id] END;
    PERFORM projects.ring_people(p_tenant, v_people, 'Minutes issued: ' || projects.meeting_code(m.number) || ' ' || m.title,
      p.number || ' ' || p.name || ', ' || to_char(m.held_on, 'FMDD Mon YYYY') || ', '
        || (SELECT count(*) FROM projects.meeting_actions x WHERE x.meeting_id = m.id) || ' action(s)',
      '/saas/projects/meetings?project=' || p.id || '&meeting=' || m.id, 'meeting-issued:' || m.id || ':' || to_char(m.issued_at, 'YYYYMMDDHH24MISS'));
  ELSIF p_action = 'reopen' THEN
    IF m.status <> 'issued' THEN RAISE EXCEPTION 'These minutes are still a draft'; END IF;
    PERFORM access.check(p_tenant, true, projects.meeting_can_manage(m), 'Only the chair, the project manager or an admin can reopen minutes');
    UPDATE projects.meetings SET status = 'draft', issued_at = NULL, issued_by = NULL, updated_at = now() WHERE id = m.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN projects.meeting_detail(p_tenant, m.id);
END $$;

-- Delete path. Issued minutes are a record: only the project manager or an admin. Tasks made from actions stay.
CREATE OR REPLACE FUNCTION projects.meeting_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m projects.meetings;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO m FROM projects.meetings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.can_plan(p_tenant, m.project_id) OR (m.status = 'draft' AND projects.meeting_can_manage(m)),
    CASE WHEN m.status = 'issued' THEN 'Only the project manager or an admin can delete issued minutes'
      ELSE 'Only the chair, the person who made it, the project manager or an admin can delete this meeting' END);
  DELETE FROM projects.meetings WHERE id = m.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END $$;

-- p_data: text, owner_id (team) or owner_name (someone outside), due_date. Actions can be added after the minutes are issued.
CREATE OR REPLACE FUNCTION projects.meeting_action_save(p_tenant UUID, p_meeting UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  m projects.meetings;
  p projects.projects;
  cur projects.meeting_actions;
  v_text TEXT := btrim(coalesce(p_data->>'text', ''));
  v_owner UUID := projects.uid(p_data->'owner_id');
  v_owner_name TEXT := nullif(left(btrim(coalesce(p_data->>'owner_name', '')), 120), '');
  v_due DATE := projects.day(p_data->'due_date', 'due');
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO m FROM projects.meetings WHERE id = p_meeting AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
  p := projects.get_project(p_tenant, m.project_id);
  IF length(v_text) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Describe the action in up to 500 characters'; END IF;
  IF v_owner IS NOT NULL AND NOT projects.is_person(p_tenant, v_owner) THEN RAISE EXCEPTION 'The owner must be on your team, or type an outside name'; END IF;
  IF v_owner IS NOT NULL THEN v_owner_name := NULL; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.meeting_actions WHERE meeting_id = m.id) >= 100 THEN RAISE EXCEPTION 'A meeting can have up to 100 actions'; END IF;
    INSERT INTO projects.meeting_actions (tenant_id, meeting_id, project_id, text, owner_id, owner_name, due_date, position, created_by)
      VALUES (p_tenant, m.id, m.project_id, v_text, v_owner, v_owner_name, v_due,
        coalesce((SELECT max(position) + 1 FROM projects.meeting_actions WHERE meeting_id = m.id), 0), auth.uid())
      RETURNING * INTO cur;
    IF v_owner IS NOT NULL AND m.status = 'issued' THEN
      PERFORM projects.ring_people(p_tenant, ARRAY[v_owner], 'Action for you: ' || left(v_text, 120),
        projects.meeting_code(m.number) || ' ' || m.title || ', ' || p.number || coalesce(', due ' || to_char(v_due, 'FMDD Mon YYYY'), ''),
        '/saas/projects/meetings?project=' || p.id || '&meeting=' || m.id, 'meeting-action:' || cur.id);
    END IF;
  ELSE
    SELECT * INTO cur FROM projects.meeting_actions WHERE id = p_id AND tenant_id = p_tenant AND meeting_id = m.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Action not found'; END IF;
    UPDATE projects.meeting_actions SET text = v_text, owner_id = v_owner, owner_name = v_owner_name, due_date = v_due, updated_at = now()
      WHERE id = cur.id RETURNING * INTO cur;
    IF cur.task_id IS NOT NULL THEN
      -- Keep the linked task in step: same title, owner and due date
      PERFORM projects.save_task(p_tenant, cur.task_id, jsonb_build_object('title', left(v_text, 300), 'due_date', v_due,
        'assignees', CASE WHEN v_owner IS NULL THEN '[]'::jsonb ELSE jsonb_build_array(v_owner) END));
    END IF;
  END IF;
  RETURN projects.meeting_action_json(cur);
END $$;

CREATE OR REPLACE FUNCTION projects.meeting_action_set_done(p_tenant UUID, p_id UUID, p_done BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a projects.meeting_actions;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO a FROM projects.meeting_actions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Action not found'; END IF;
  IF a.task_id IS NOT NULL THEN RAISE EXCEPTION 'This action follows its task. Complete or reopen the task instead.'; END IF;
  UPDATE projects.meeting_actions SET done_at = CASE WHEN p_done THEN coalesce(done_at, now()) END, updated_at = now()
    WHERE id = a.id RETURNING * INTO a;
  RETURN projects.meeting_action_json(a);
END $$;

-- Makes a project task from an action (through save_task, so every task rule applies). The action then follows the task.
CREATE OR REPLACE FUNCTION projects.meeting_action_to_task(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a projects.meeting_actions; m projects.meetings; k JSONB;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO a FROM projects.meeting_actions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Action not found'; END IF;
  IF a.task_id IS NOT NULL THEN RAISE EXCEPTION 'This action already has a task'; END IF;
  IF a.done_at IS NOT NULL THEN RAISE EXCEPTION 'This action is done already'; END IF;
  SELECT * INTO m FROM projects.meetings WHERE id = a.meeting_id;
  k := projects.save_task(p_tenant, NULL, jsonb_build_object('project_id', a.project_id, 'title', left(a.text, 300),
    'description', 'Action from ' || projects.meeting_code(m.number) || ' ' || m.title || ' on ' || to_char(m.held_on, 'FMDD Mon YYYY')
      || coalesce('. Owner: ' || a.owner_name, ''),
    'due_date', a.due_date, 'assignees', CASE WHEN a.owner_id IS NULL THEN '[]'::jsonb ELSE jsonb_build_array(a.owner_id) END));
  UPDATE projects.meeting_actions SET task_id = (k->>'id')::uuid, updated_at = now() WHERE id = a.id RETURNING * INTO a;
  RETURN projects.meeting_action_json(a);
END $$;

-- The linked task (if any) stays.
CREATE OR REPLACE FUNCTION projects.meeting_action_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a projects.meeting_actions; m projects.meetings;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO a FROM projects.meeting_actions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Action not found'; END IF;
  SELECT * INTO m FROM projects.meetings WHERE id = a.meeting_id;
  PERFORM access.check(p_tenant, true, m.status = 'draft' OR projects.meeting_can_manage(m) OR a.created_by = auth.uid(),
    'Only the chair, the project manager or an admin can remove an action from issued minutes');
  DELETE FROM projects.meeting_actions WHERE id = a.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END $$;

-- ============================================================ grants
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'projects.task_rules_list(uuid)', 'projects.task_rule_save(uuid,uuid,jsonb)', 'projects.task_rule_set_enabled(uuid,uuid,boolean)',
    'projects.task_rule_delete(uuid,uuid)', 'projects.task_rules_run_now(uuid)',
    'projects.client_share_get(uuid,uuid)', 'projects.client_share_save(uuid,uuid,jsonb)',
    'projects.inspections_list(uuid,uuid)', 'projects.inspection_detail(uuid,uuid)', 'projects.inspection_save(uuid,uuid,uuid,jsonb)',
    'projects.inspection_answer(uuid,uuid,jsonb,text)', 'projects.inspection_complete(uuid,uuid,jsonb)',
    'projects.inspection_raise_snags(uuid,uuid,uuid,date)', 'projects.inspection_action(uuid,uuid,text)', 'projects.inspection_delete(uuid,uuid)',
    'projects.inspection_template_save(uuid,uuid,jsonb)', 'projects.inspection_template_delete(uuid,uuid)',
    'projects.inspection_starter_install(uuid,text)',
    'projects.meetings_list(uuid,uuid)', 'projects.meeting_detail(uuid,uuid)', 'projects.meeting_save(uuid,uuid,uuid,jsonb)',
    'projects.meeting_set_status(uuid,uuid,text)', 'projects.meeting_delete(uuid,uuid)', 'projects.meeting_action_save(uuid,uuid,uuid,jsonb)',
    'projects.meeting_action_set_done(uuid,uuid,boolean)', 'projects.meeting_action_to_task(uuid,uuid)', 'projects.meeting_action_delete(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'projects.ring_people(uuid,uuid[],text,text,text,text,boolean)', 'projects.task_rule_people(projects.tasks,projects.projects,text)',
    'projects.task_rule_apply(projects.task_rules,uuid,uuid)', 'projects.task_rule_run_one(projects.task_rules,uuid,text)',
    'projects.task_rules_fire(uuid,text,text,uuid)', 'projects.task_rules_on_change()', 'projects.task_rules_scheduled(uuid)',
    'projects.task_rule_can_manage(uuid,uuid)', 'projects.share_options_clean(jsonb)',
    'projects.inspection_items_clean(jsonb)', 'projects.inspection_answer_clean(text,jsonb,text)', 'projects.inspection_items_merge(jsonb,jsonb)',
    'projects.inspection_counts(jsonb)', 'projects.inspection_json(projects.inspections,boolean)', 'projects.inspection_starters()',
    'projects.inspection_category_label(text)', 'projects.inspection_code(integer)', 'projects.meeting_code(integer)',
    'projects.meeting_action_done(projects.meeting_actions)', 'projects.meeting_action_json(projects.meeting_actions)',
    'projects.meeting_can_manage(projects.meetings)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;
-- Public share page (anon), same as public.onboarding_shared
REVOKE EXECUTE ON FUNCTION public.project_shared(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.project_shared(TEXT) TO anon, authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

NOTIFY pgrst, 'reload schema';
