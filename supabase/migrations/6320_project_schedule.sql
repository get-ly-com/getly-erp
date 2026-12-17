-- Project scheduling: critical path (FS/SS/FF/SF links with lag), PERT estimates, baselines and levelling inputs
-- Migration 6320. Reuses projects.projects and projects.tasks (the existing project module).
-- What already exists: projects.tasks.blocked_by (UUID[] of finish-to-start predecessors, no lag),
--   start_date, due_date and estimated_hours (hours, not working days). No link types, lags,
--   three-point estimates, resources or baselines exist anywhere, and no critical path code.
-- New: projects.schedule_task_plans, projects.schedule_links, projects.schedule_baselines,
--      projects.schedule_baseline_tasks, and the read function projects.schedule_source.
-- projects.tasks itself is not changed: blocked_by is still read as FS + 0 links when a task has no
-- schedule_links row for that predecessor.
-- The calculation runs in the accounting service (cpm-calc.js); the database only stores inputs and baselines.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Per-task scheduling inputs (one row per task)
CREATE TABLE IF NOT EXISTS projects.schedule_task_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  task_id UUID NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  duration_days NUMERIC(8,2) CHECK (duration_days IS NULL OR duration_days BETWEEN 0 AND 100000),
  optimistic_days NUMERIC(8,2) CHECK (optimistic_days IS NULL OR optimistic_days >= 0),
  most_likely_days NUMERIC(8,2) CHECK (most_likely_days IS NULL OR most_likely_days >= 0),
  pessimistic_days NUMERIC(8,2) CHECK (pessimistic_days IS NULL OR pessimistic_days >= 0),
  resource_name TEXT CHECK (resource_name IS NULL OR length(trim(resource_name)) BETWEEN 1 AND 200),
  resource_units NUMERIC(10,2) NOT NULL DEFAULT 1 CHECK (resource_units >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, task_id),
  CHECK (optimistic_days IS NULL OR most_likely_days IS NULL OR optimistic_days <= most_likely_days),
  CHECK (most_likely_days IS NULL OR pessimistic_days IS NULL OR most_likely_days <= pessimistic_days)
);
CREATE INDEX IF NOT EXISTS idx_schedule_task_plans_project ON projects.schedule_task_plans (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS idx_schedule_task_plans_task ON projects.schedule_task_plans (task_id);

-- 2. Typed dependency links with lag in working days (negative lag = lead)
CREATE TABLE IF NOT EXISTS projects.schedule_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  predecessor_task_id UUID NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  successor_task_id UUID NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  link_type TEXT NOT NULL DEFAULT 'FS' CHECK (link_type IN ('FS', 'SS', 'FF', 'SF')),
  lag_days NUMERIC(8,2) NOT NULL DEFAULT 0 CHECK (lag_days BETWEEN -10000 AND 10000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, predecessor_task_id, successor_task_id),
  CHECK (predecessor_task_id <> successor_task_id)
);
CREATE INDEX IF NOT EXISTS idx_schedule_links_project ON projects.schedule_links (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS idx_schedule_links_pred ON projects.schedule_links (predecessor_task_id);
CREATE INDEX IF NOT EXISTS idx_schedule_links_succ ON projects.schedule_links (successor_task_id);

-- 3. Saved baselines: a snapshot of the schedule and the calendar it was worked out on
CREATE TABLE IF NOT EXISTS projects.schedule_baselines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 200),
  start_date DATE NOT NULL,
  finish_date DATE NOT NULL,
  project_duration_days NUMERIC(10,2) NOT NULL CHECK (project_duration_days >= 0),
  holidays DATE[] NOT NULL DEFAULT '{}',
  weekend_days SMALLINT[] NOT NULL DEFAULT '{0,6}',
  critical_paths JSONB NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(critical_paths) = 'array'),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, project_id, name),
  CHECK (finish_date >= start_date)
);
CREATE INDEX IF NOT EXISTS idx_schedule_baselines_project ON projects.schedule_baselines (tenant_id, project_id, created_at DESC);

-- task_id has no foreign key on purpose: a task deleted after the baseline still shows as "removed" in the variance
CREATE TABLE IF NOT EXISTS projects.schedule_baseline_tasks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  baseline_id UUID NOT NULL REFERENCES projects.schedule_baselines(id) ON DELETE CASCADE,
  task_id UUID NOT NULL,
  name TEXT,
  start_date DATE NOT NULL,
  finish_date DATE NOT NULL,
  duration_days NUMERIC(8,2) NOT NULL CHECK (duration_days >= 0),
  total_float_days NUMERIC(10,2) NOT NULL,
  is_critical BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (baseline_id, task_id),
  CHECK (finish_date >= start_date)
);
CREATE INDEX IF NOT EXISTS idx_schedule_baseline_tasks_baseline ON projects.schedule_baseline_tasks (tenant_id, baseline_id);

-- 4. Row level security (roles from public.tenant_members: owner, admin, accountant, viewer)
ALTER TABLE projects.schedule_task_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.schedule_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.schedule_baselines ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.schedule_baseline_tasks ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['schedule_task_plans', 'schedule_links', 'schedule_baselines', 'schedule_baseline_tasks'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON projects.%I', target || '_view', target);
    EXECUTE format(
      'CREATE POLICY %I ON projects.%I FOR SELECT TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'', ''viewer'')))',
      target || '_view', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON projects.%I', target || '_insert', target);
    EXECUTE format(
      'CREATE POLICY %I ON projects.%I FOR INSERT TO authenticated
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_insert', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON projects.%I', target || '_delete', target);
    EXECUTE format(
      'CREATE POLICY %I ON projects.%I FOR DELETE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_delete', target);
  END LOOP;
END;
$$;

-- Plans and links can be edited (upserts); baselines are a record and are never edited, only deleted
DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['schedule_task_plans', 'schedule_links'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON projects.%I', target || '_update', target);
    EXECUTE format(
      'CREATE POLICY %I ON projects.%I FOR UPDATE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_update', target);
  END LOOP;
END;
$$;

GRANT USAGE ON SCHEMA projects TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON projects.schedule_task_plans TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON projects.schedule_links TO authenticated;
GRANT SELECT, INSERT, DELETE ON projects.schedule_baselines TO authenticated;
GRANT SELECT, INSERT, DELETE ON projects.schedule_baseline_tasks TO authenticated;

-- 5. Same-tenant guard: a plan, link or baseline must point at a project and tasks of its own tenant
CREATE OR REPLACE FUNCTION projects.schedule_same_tenant()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM projects.projects p WHERE p.id = NEW.project_id AND p.tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'That project is not in this company';
  END IF;
  IF TG_TABLE_NAME = 'schedule_task_plans' THEN
    IF NOT EXISTS (SELECT 1 FROM projects.tasks k WHERE k.id = NEW.task_id AND k.tenant_id = NEW.tenant_id AND k.project_id = NEW.project_id) THEN
      RAISE EXCEPTION 'That task is not in this project';
    END IF;
  ELSIF TG_TABLE_NAME = 'schedule_links' THEN
    IF (SELECT count(*) FROM projects.tasks k
         WHERE k.id IN (NEW.predecessor_task_id, NEW.successor_task_id)
           AND k.tenant_id = NEW.tenant_id AND k.project_id = NEW.project_id) <> 2 THEN
      RAISE EXCEPTION 'Both linked tasks must be in this project';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION projects.schedule_same_tenant() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS schedule_task_plans_same_tenant ON projects.schedule_task_plans;
CREATE TRIGGER schedule_task_plans_same_tenant BEFORE INSERT OR UPDATE ON projects.schedule_task_plans
  FOR EACH ROW EXECUTE FUNCTION projects.schedule_same_tenant();
DROP TRIGGER IF EXISTS schedule_links_same_tenant ON projects.schedule_links;
CREATE TRIGGER schedule_links_same_tenant BEFORE INSERT OR UPDATE ON projects.schedule_links
  FOR EACH ROW EXECUTE FUNCTION projects.schedule_same_tenant();
DROP TRIGGER IF EXISTS schedule_baselines_same_tenant ON projects.schedule_baselines;
CREATE TRIGGER schedule_baselines_same_tenant BEFORE INSERT ON projects.schedule_baselines
  FOR EACH ROW EXECUTE FUNCTION projects.schedule_same_tenant();

-- 6. Read access to the existing project and its tasks. projects.projects and projects.tasks are reached
--    through functions only (no table grants), so the schedule reads them here after the same role check.
--    Returns NULL when the project is not in this tenant.
CREATE OR REPLACE FUNCTION projects.schedule_source(p_tenant UUID, p_project UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_project JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                  WHERE m.tenant_id = p_tenant AND m.user_id = (select auth.uid())
                    AND m.role IN ('owner', 'admin', 'accountant', 'viewer')) THEN
    RAISE EXCEPTION 'You don''t have access to that' USING ERRCODE = '42501';
  END IF;

  SELECT jsonb_build_object('id', p.id, 'name', to_jsonb(p)->>'name', 'start_date', p.start_date,
                            'end_date', p.end_date, 'status', p.status)
    INTO v_project
    FROM projects.projects p
   WHERE p.id = p_project AND p.tenant_id = p_tenant;
  IF v_project IS NULL THEN RETURN NULL; END IF;

  RETURN jsonb_build_object(
    'project', v_project,
    'tasks', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'id', k.id, 'title', k.title, 'start_date', k.start_date, 'due_date', k.due_date,
               'estimated_hours', k.estimated_hours,
               'blocked_by', coalesce(to_jsonb(k.blocked_by), '[]'::jsonb))
             ORDER BY k.position, k.id)
        FROM projects.tasks k
       WHERE k.project_id = p_project AND k.tenant_id = p_tenant), '[]'::jsonb));
END;
$$;

REVOKE ALL ON FUNCTION projects.schedule_source(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.schedule_source(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
