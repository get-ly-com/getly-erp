-- Person-level resource matching: a person-aware layer on top of project-schedule.js's existing
-- capacity-based resource LEVELLING (migration 6320, POST /project-schedule/projects/:id/level), which
-- only ever knew anonymous "resource" units (e.g. { "crane": 1 }) and nothing about real people.
-- migration 6389. Gap register items: "AI resource matching" and "Resource optimization" (Resource
-- Planning, HIGH) -- built as deterministic rules, not AI/ML.
--
-- Already live and reused as-is, nothing new needed for them:
--   hr.competencies / hr.competency_assessments  -- the 1-5 skill scale and who was assessed at what level
--   hr.employees (id, user_id, job_title, department_id)  -- maps an assessed employee to the auth user
--     that projects.tasks.assignees (UUID[]) actually stores
--   projects.tasks (assignees, estimated_hours, done_at)  -- an open task (done_at IS NULL) is "workload"
--
-- New here: which skills a TASK itself needs, at what level -- nothing in the schema said this before.
-- projects.tasks and projects.projects are reached through SECURITY DEFINER functions only (no direct
-- table grants: see migration 6320's note), so a same-tenant read function is added for this table too.
CREATE TABLE IF NOT EXISTS projects.task_skill_requirements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  task_id UUID NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  competency_id UUID NOT NULL REFERENCES hr.competencies(id) ON DELETE CASCADE,
  min_level SMALLINT NOT NULL CHECK (min_level BETWEEN 1 AND 5),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, task_id, competency_id)
);
CREATE INDEX IF NOT EXISTS idx_task_skill_requirements_project ON projects.task_skill_requirements (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS idx_task_skill_requirements_task ON projects.task_skill_requirements (task_id);

ALTER TABLE projects.task_skill_requirements ENABLE ROW LEVEL SECURITY;

-- Same four roles as the rest of the project-schedule RLS (migration 6320): owner, admin, accountant, viewer
DROP POLICY IF EXISTS task_skill_requirements_view ON projects.task_skill_requirements;
CREATE POLICY task_skill_requirements_view ON projects.task_skill_requirements FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS task_skill_requirements_insert ON projects.task_skill_requirements;
CREATE POLICY task_skill_requirements_insert ON projects.task_skill_requirements FOR INSERT TO authenticated
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

DROP POLICY IF EXISTS task_skill_requirements_delete ON projects.task_skill_requirements;
CREATE POLICY task_skill_requirements_delete ON projects.task_skill_requirements FOR DELETE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

GRANT USAGE ON SCHEMA projects TO authenticated;
GRANT SELECT, INSERT, DELETE ON projects.task_skill_requirements TO authenticated;

-- Same-tenant guard, same pattern as projects.schedule_same_tenant() in migration 6320
CREATE OR REPLACE FUNCTION projects.task_skill_requirements_same_tenant()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM projects.tasks k
                  WHERE k.id = NEW.task_id AND k.tenant_id = NEW.tenant_id AND k.project_id = NEW.project_id) THEN
    RAISE EXCEPTION 'That task is not in this project';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.competencies c WHERE c.id = NEW.competency_id AND c.tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'That competency is not in this company';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION projects.task_skill_requirements_same_tenant() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS task_skill_requirements_same_tenant ON projects.task_skill_requirements;
CREATE TRIGGER task_skill_requirements_same_tenant BEFORE INSERT ON projects.task_skill_requirements
  FOR EACH ROW EXECUTE FUNCTION projects.task_skill_requirements_same_tenant();

-- One task plus its project, for the candidates/requirements routes to confirm it is this tenant's own.
-- Mirrors projects.schedule_source's role check and NULL-if-not-found shape (migration 6320).
CREATE OR REPLACE FUNCTION projects.resource_match_task_source(p_tenant UUID, p_task UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_task JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                  WHERE m.tenant_id = p_tenant AND m.user_id = (select auth.uid())
                    AND m.role IN ('owner', 'admin', 'accountant', 'viewer')) THEN
    RAISE EXCEPTION 'You don''t have access to that' USING ERRCODE = '42501';
  END IF;

  SELECT jsonb_build_object(
           'id', k.id, 'project_id', k.project_id, 'title', k.title, 'due_date', k.due_date,
           'estimated_hours', k.estimated_hours, 'assignees', coalesce(to_jsonb(k.assignees), '[]'::jsonb),
           'project_status', p.status)
    INTO v_task
    FROM projects.tasks k JOIN projects.projects p ON p.id = k.project_id AND p.tenant_id = k.tenant_id
   WHERE k.id = p_task AND k.tenant_id = p_tenant;
  RETURN v_task;
END;
$$;
REVOKE ALL ON FUNCTION projects.resource_match_task_source(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.resource_match_task_source(UUID, UUID) TO authenticated;

-- Every open task (done_at IS NULL) in an active project of this tenant, for workload / utilization.
-- "Active" excludes a project already marked done so a finished project's old tasks never count as load.
CREATE OR REPLACE FUNCTION projects.resource_open_workload(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m
                  WHERE m.tenant_id = p_tenant AND m.user_id = (select auth.uid())
                    AND m.role IN ('owner', 'admin', 'accountant', 'viewer')) THEN
    RAISE EXCEPTION 'You don''t have access to that' USING ERRCODE = '42501';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id', k.id, 'project_id', k.project_id, 'estimated_hours', k.estimated_hours,
             'assignees', coalesce(to_jsonb(k.assignees), '[]'::jsonb)))
      FROM projects.tasks k JOIN projects.projects p ON p.id = k.project_id AND p.tenant_id = k.tenant_id
     WHERE k.tenant_id = p_tenant AND k.done_at IS NULL AND p.done_at IS NULL), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION projects.resource_open_workload(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.resource_open_workload(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
