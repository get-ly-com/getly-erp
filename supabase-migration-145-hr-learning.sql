-- 145: Offboarding, announcements and learning paths.
-- Offboarding reuses hr.checklist_templates and hr.employee_tasks (steps get an optional named owner).
-- SCORM upload is not included: Storage serves files from another origin, so a package in an iframe
-- cannot reach a SCORM API on the parent page.

-- ===== Offboarding
CREATE TABLE hr.offboardings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  last_day DATE NOT NULL,
  reason TEXT NOT NULL CHECK (reason IN ('resigned', 'dismissed', 'redundancy', 'contract_end', 'retired', 'other')),
  note TEXT CHECK (note IS NULL OR length(note) <= 2000),
  template_id UUID REFERENCES hr.checklist_templates(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'ended', 'cancelled')),
  ended_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_hr_offboardings_open ON hr.offboardings (employee_id) WHERE status = 'open';
CREATE INDEX idx_hr_offboardings_tenant ON hr.offboardings (tenant_id, last_day);
CREATE INDEX idx_hr_offboardings_template ON hr.offboardings (template_id);
CREATE INDEX idx_hr_offboardings_created_by ON hr.offboardings (created_by);
ALTER TABLE hr.offboardings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.offboardings FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
GRANT SELECT ON hr.offboardings TO authenticated;

ALTER TABLE hr.employee_tasks ADD COLUMN IF NOT EXISTS owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_hr_employee_tasks_owner ON hr.employee_tasks (owner_id);

-- Starts offboarding: sets the last day, records the reason and copies the checklist steps
CREATE FUNCTION hr.offboarding_start(p_tenant UUID, p_employee UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.employees;
  v_last DATE := nullif(p_data->>'last_day', '')::date;
  v_reason TEXT := coalesce(nullif(p_data->>'reason', ''), 'resigned');
  v_template UUID := nullif(p_data->>'template_id', '')::uuid;
  v_id UUID;
  added INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF v_last IS NULL THEN
    RAISE EXCEPTION 'Choose their last day';
  END IF;
  IF v_last < person.start_date THEN
    RAISE EXCEPTION 'The last day cannot be before they started';
  END IF;
  IF v_reason NOT IN ('resigned', 'dismissed', 'redundancy', 'contract_end', 'retired', 'other') THEN
    RAISE EXCEPTION 'Choose a reason';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.offboardings WHERE employee_id = p_employee AND status = 'open') THEN
    RAISE EXCEPTION 'Offboarding has already started for this person';
  END IF;
  IF v_template IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.checklist_templates
      WHERE id = v_template AND tenant_id = p_tenant AND kind = 'offboarding') THEN
    RAISE EXCEPTION 'Checklist not found';
  END IF;
  UPDATE hr.employees SET end_date = v_last, updated_at = now() WHERE id = p_employee;
  INSERT INTO hr.offboardings (tenant_id, employee_id, last_day, reason, note, template_id, created_by)
    VALUES (p_tenant, p_employee, v_last, v_reason, nullif(btrim(coalesce(p_data->>'note', '')), ''), v_template, auth.uid())
    RETURNING id INTO v_id;
  IF v_template IS NOT NULL THEN
    added := (hr.start_checklist(p_tenant, p_employee, v_template)->>'added')::int;
  END IF;
  RETURN json_build_object('id', v_id, 'added', added);
END;
$$;

-- Ends one offboarding: the person is marked as left from the last day (or today if earlier)
CREATE FUNCTION hr.offboarding_close(p_offboarding UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o hr.offboardings;
BEGIN
  SELECT * INTO o FROM hr.offboardings WHERE id = p_offboarding AND status = 'open' FOR UPDATE;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  UPDATE hr.employees SET end_date = least(coalesce(end_date, o.last_day), o.last_day, current_date), updated_at = now()
    WHERE id = o.employee_id;
  UPDATE hr.offboardings SET status = 'ended', ended_at = now() WHERE id = o.id;
END;
$$;

CREATE FUNCTION hr.offboarding_end(p_tenant UUID, p_employee UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT id INTO v_id FROM hr.offboardings WHERE employee_id = p_employee AND tenant_id = p_tenant AND status = 'open';
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'There is no offboarding in progress for this person';
  END IF;
  PERFORM hr.offboarding_close(v_id);
  RETURN json_build_object('success', true);
END;
$$;

CREATE FUNCTION hr.offboarding_cancel(p_tenant UUID, p_employee UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o hr.offboardings;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO o FROM hr.offboardings WHERE employee_id = p_employee AND tenant_id = p_tenant AND status = 'open' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'There is no offboarding in progress for this person';
  END IF;
  UPDATE hr.offboardings SET status = 'cancelled', ended_at = now() WHERE id = o.id;
  UPDATE hr.employees SET end_date = NULL, updated_at = now() WHERE id = o.employee_id AND end_date = o.last_day;
  DELETE FROM hr.employee_tasks WHERE employee_id = o.employee_id AND kind = 'offboarding' AND done_at IS NULL;
  RETURN json_build_object('success', true);
END;
$$;

-- Daily: ends offboardings whose last day has come
CREATE FUNCTION hr.offboarding_daily()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  n INT := 0;
BEGIN
  FOR r IN SELECT id FROM hr.offboardings WHERE status = 'open' AND last_day <= current_date LOOP
    PERFORM hr.offboarding_close(r.id);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- The offboarding for one person: record, steps with owners, and the app access to remove
CREATE FUNCTION hr.offboarding_get(p_tenant UUID, p_employee UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.employees;
  o hr.offboardings;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  -- A last day that has come is applied as soon as anyone looks
  SELECT * INTO o FROM hr.offboardings WHERE employee_id = p_employee ORDER BY (status = 'open') DESC, created_at DESC LIMIT 1;
  IF o.id IS NOT NULL AND o.status = 'open' AND o.last_day <= current_date THEN
    PERFORM hr.offboarding_close(o.id);
    SELECT * INTO o FROM hr.offboardings WHERE id = o.id;
  END IF;
  RETURN json_build_object(
    'offboarding', CASE WHEN o.id IS NOT NULL AND o.status <> 'cancelled' THEN row_to_json(o) END,
    'end_date', (SELECT end_date FROM hr.employees WHERE id = p_employee),
    'templates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'steps', jsonb_array_length(t.items)) ORDER BY t.name)
      FROM hr.checklist_templates t WHERE t.tenant_id = p_tenant AND t.kind = 'offboarding'), '[]'::json),
    'steps', coalesce((SELECT json_agg(json_build_object('id', t.id, 'title', t.title, 'due_date', t.due_date, 'who', t.who,
        'owner_id', t.owner_id, 'owner', (SELECT coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email) FROM auth.users u WHERE u.id = t.owner_id),
        'done_at', t.done_at) ORDER BY t.position)
      FROM hr.employee_tasks t WHERE t.employee_id = p_employee AND t.kind = 'offboarding'), '[]'::json),
    'members', coalesce((SELECT json_agg(json_build_object('user_id', m.user_id,
        'name', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email)) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
      WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin', 'member')), '[]'::json),
    'access', coalesce((SELECT json_agg(json_build_object('user_id', m.user_id, 'role', m.role, 'email', u.email,
        'last_sign_in_at', u.last_sign_in_at))
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
      WHERE m.tenant_id = p_tenant AND m.user_id = person.user_id), '[]'::json)
  );
END;
$$;

-- Sets who owns a step and when it is due
CREATE FUNCTION hr.task_set_owner(p_tenant UUID, p_task UUID, p_owner UUID, p_due DATE)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  task hr.employee_tasks;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_owner) THEN
    RAISE EXCEPTION 'Choose someone in this company';
  END IF;
  UPDATE hr.employee_tasks SET owner_id = p_owner, due_date = p_due
    WHERE id = p_task AND tenant_id = p_tenant RETURNING * INTO task;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Step not found';
  END IF;
  IF p_owner IS NOT NULL AND p_owner IS DISTINCT FROM auth.uid() THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      VALUES (p_tenant, p_owner, 'An offboarding step is yours', task.title, '/saas/hr/employee/' || task.employee_id,
        'task-owner:' || task.id || ':' || p_owner)
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
  RETURN row_to_json(task);
END;
$$;

-- ===== Announcements
CREATE TABLE hr.announcements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  body TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 20000),
  department_id UUID REFERENCES hr.departments(id) ON DELETE CASCADE,
  pinned BOOLEAN NOT NULL DEFAULT false,
  publish_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  require_ack BOOLEAN NOT NULL DEFAULT false,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_hr_announcements_tenant ON hr.announcements (tenant_id, publish_at DESC);
CREATE INDEX idx_hr_announcements_department ON hr.announcements (department_id);
CREATE INDEX idx_hr_announcements_created_by ON hr.announcements (created_by);
ALTER TABLE hr.announcements ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.announcements FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
GRANT SELECT ON hr.announcements TO authenticated;

CREATE TABLE hr.announcement_reads (
  announcement_id UUID NOT NULL REFERENCES hr.announcements(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  read_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  acked_at TIMESTAMPTZ,
  PRIMARY KEY (announcement_id, user_id)
);
CREATE INDEX idx_hr_announcement_reads_user ON hr.announcement_reads (user_id);
CREATE INDEX idx_hr_announcement_reads_tenant ON hr.announcement_reads (tenant_id);
ALTER TABLE hr.announcement_reads ENABLE ROW LEVEL SECURITY;
CREATE POLICY own_rows ON hr.announcement_reads FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR hr.is_manager(tenant_id));
GRANT SELECT ON hr.announcement_reads TO authenticated;

-- Who an announcement is for: everyone in the company with a login, or one department
CREATE FUNCTION hr.announcement_audience(p_announcement hr.announcements)
RETURNS TABLE (user_id UUID)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT m.user_id FROM public.tenant_members m
  WHERE m.tenant_id = p_announcement.tenant_id
    AND (p_announcement.department_id IS NULL OR EXISTS (SELECT 1 FROM hr.employees e
      WHERE e.tenant_id = m.tenant_id AND e.user_id = m.user_id AND e.department_id = p_announcement.department_id
        AND (e.end_date IS NULL OR e.end_date >= current_date)));
$$;

CREATE FUNCTION hr.announcements_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  is_mgr BOOLEAN;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  is_mgr := hr.is_manager(p_tenant);
  RETURN json_build_object(
    'is_manager', is_mgr,
    'departments', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM hr.departments WHERE tenant_id = p_tenant), '[]'::json),
    'announcements', coalesce((SELECT json_agg(x ORDER BY x.pinned DESC, x.publish_at DESC) FROM (
      SELECT a.id, a.title, a.body, a.department_id, d.name AS department, a.pinned, a.publish_at, a.require_ack,
        a.publish_at > now() AS scheduled,
        coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email) AS author,
        r.read_at, r.acked_at,
        EXISTS (SELECT 1 FROM hr.announcement_audience(a) au WHERE au.user_id = auth.uid()) AS for_me,
        CASE WHEN is_mgr THEN (SELECT count(*) FROM hr.announcement_audience(a)) END AS audience,
        CASE WHEN is_mgr THEN (SELECT count(*) FROM hr.announcement_reads rr WHERE rr.announcement_id = a.id) END AS reads,
        CASE WHEN is_mgr THEN (SELECT count(*) FROM hr.announcement_reads rr WHERE rr.announcement_id = a.id AND rr.acked_at IS NOT NULL) END AS acks
      FROM hr.announcements a
      LEFT JOIN hr.departments d ON d.id = a.department_id
      LEFT JOIN auth.users u ON u.id = a.created_by
      LEFT JOIN hr.announcement_reads r ON r.announcement_id = a.id AND r.user_id = auth.uid()
      WHERE a.tenant_id = p_tenant
        AND (is_mgr OR (a.publish_at <= now() AND EXISTS (SELECT 1 FROM hr.announcement_audience(a) au WHERE au.user_id = auth.uid())))
    ) x), '[]'::json)
  );
END;
$$;

CREATE FUNCTION hr.announcement_save(p_tenant UUID, p_announcement UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_dept UUID := nullif(p_data->>'department_id', '')::uuid;
  v_publish TIMESTAMPTZ := coalesce(nullif(p_data->>'publish_at', '')::timestamptz, now());
  row_id UUID := p_announcement;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Enter a title of up to 200 characters';
  END IF;
  IF length(coalesce(p_data->>'body', '')) > 20000 THEN
    RAISE EXCEPTION 'The message is too long';
  END IF;
  IF v_dept IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Department not found';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO hr.announcements (tenant_id, title, body, department_id, pinned, publish_at, require_ack, created_by)
      VALUES (p_tenant, v_title, coalesce(p_data->>'body', ''), v_dept, coalesce((p_data->>'pinned')::boolean, false), v_publish,
        coalesce((p_data->>'require_ack')::boolean, false), auth.uid())
      RETURNING id INTO row_id;
  ELSE
    UPDATE hr.announcements SET title = v_title, body = coalesce(p_data->>'body', ''), department_id = v_dept,
        pinned = coalesce((p_data->>'pinned')::boolean, false), publish_at = v_publish,
        require_ack = coalesce((p_data->>'require_ack')::boolean, false), updated_at = now()
      WHERE id = row_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Announcement not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(a) FROM hr.announcements a WHERE id = row_id);
END;
$$;

CREATE FUNCTION hr.announcement_delete(p_tenant UUID, p_announcement UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM hr.announcements WHERE id = p_announcement AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Announcement not found';
  END IF;
  RETURN json_build_object('success', true);
END;
$$;

-- Marks an announcement read, and acknowledged when p_ack is true
CREATE FUNCTION hr.announcement_mark(p_tenant UUID, p_announcement UUID, p_ack BOOLEAN)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a hr.announcements;
  r hr.announcement_reads;
BEGIN
  SELECT * INTO a FROM hr.announcements WHERE id = p_announcement AND tenant_id = p_tenant AND publish_at <= now();
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM hr.announcement_audience(a) au WHERE au.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Announcement not found';
  END IF;
  INSERT INTO hr.announcement_reads (announcement_id, tenant_id, user_id, acked_at)
    VALUES (a.id, p_tenant, auth.uid(), CASE WHEN p_ack THEN now() END)
    ON CONFLICT (announcement_id, user_id) DO UPDATE
      SET acked_at = CASE WHEN p_ack THEN coalesce(hr.announcement_reads.acked_at, now()) ELSE hr.announcement_reads.acked_at END
    RETURNING * INTO r;
  RETURN row_to_json(r);
END;
$$;

-- Who has read and acknowledged, for owners and admins
CREATE FUNCTION hr.announcement_readers(p_tenant UUID, p_announcement UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a hr.announcements;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM hr.announcements WHERE id = p_announcement AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Announcement not found';
  END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('user_id', au.user_id,
      'name', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email), 'read_at', r.read_at, 'acked_at', r.acked_at)
      ORDER BY r.read_at NULLS LAST, u.email)
    FROM hr.announcement_audience(a) au JOIN auth.users u ON u.id = au.user_id
    LEFT JOIN hr.announcement_reads r ON r.announcement_id = a.id AND r.user_id = au.user_id), '[]'::json);
END;
$$;

-- ===== Learning paths: courses taken in order
CREATE TABLE learning.paths (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  summary TEXT CHECK (summary IS NULL OR length(summary) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_learning_paths_tenant ON learning.paths (tenant_id);
CREATE INDEX idx_learning_paths_created_by ON learning.paths (created_by);
ALTER TABLE learning.paths ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON learning.paths FOR SELECT TO authenticated USING (hr.is_member(tenant_id));
GRANT SELECT ON learning.paths TO authenticated;

CREATE TABLE learning.path_courses (
  path_id UUID NOT NULL REFERENCES learning.paths(id) ON DELETE CASCADE,
  course_id UUID NOT NULL REFERENCES learning.courses(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  position INT NOT NULL,
  PRIMARY KEY (path_id, course_id)
);
CREATE INDEX idx_learning_path_courses_course ON learning.path_courses (course_id);
CREATE INDEX idx_learning_path_courses_tenant ON learning.path_courses (tenant_id);
ALTER TABLE learning.path_courses ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON learning.path_courses FOR SELECT TO authenticated USING (hr.is_member(tenant_id));
GRANT SELECT ON learning.path_courses TO authenticated;

CREATE TABLE learning.path_assignments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  path_id UUID NOT NULL REFERENCES learning.paths(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  due_days INT NOT NULL DEFAULT 14 CHECK (due_days BETWEEN 1 AND 365),
  assigned_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ,
  UNIQUE (path_id, employee_id)
);
CREATE INDEX idx_learning_path_assignments_employee ON learning.path_assignments (employee_id);
CREATE INDEX idx_learning_path_assignments_tenant ON learning.path_assignments (tenant_id);
CREATE INDEX idx_learning_path_assignments_by ON learning.path_assignments (assigned_by);
ALTER TABLE learning.path_assignments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON learning.path_assignments FOR SELECT TO authenticated
  USING (hr.can_see_employee(tenant_id, employee_id));
GRANT SELECT ON learning.path_assignments TO authenticated;

ALTER TABLE learning.assignments ADD COLUMN IF NOT EXISTS path_assignment_id UUID REFERENCES learning.path_assignments(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_learning_assignments_path ON learning.assignments (path_assignment_id);

-- Gives the next unfinished course on a path; marks the path done when none are left.
-- A course is unlocked only when every course before it is completed.
CREATE FUNCTION learning.path_advance(p_path_assignment UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pa learning.path_assignments;
  next_course learning.courses;
  a learning.assignments;
BEGIN
  SELECT * INTO pa FROM learning.path_assignments WHERE id = p_path_assignment FOR UPDATE;
  IF NOT FOUND OR pa.completed_at IS NOT NULL THEN
    RETURN;
  END IF;
  -- Already working on a course of this path
  IF EXISTS (SELECT 1 FROM learning.assignments WHERE path_assignment_id = pa.id AND status = 'assigned') THEN
    RETURN;
  END IF;
  SELECT c.* INTO next_course FROM learning.path_courses pc JOIN learning.courses c ON c.id = pc.course_id
    WHERE pc.path_id = pa.path_id AND c.status = 'published'
      AND NOT EXISTS (SELECT 1 FROM learning.assignments x WHERE x.path_assignment_id = pa.id AND x.course_id = c.id AND x.status = 'completed')
    ORDER BY pc.position LIMIT 1;
  IF next_course.id IS NULL THEN
    UPDATE learning.path_assignments SET completed_at = now() WHERE id = pa.id;
    RETURN;
  END IF;
  -- Reuse an open assignment of the same course if they already have one
  UPDATE learning.assignments SET path_assignment_id = pa.id
    WHERE course_id = next_course.id AND employee_id = pa.employee_id AND status = 'assigned'
    RETURNING * INTO a;
  IF NOT FOUND THEN
    INSERT INTO learning.assignments (tenant_id, course_id, employee_id, due_date, assigned_by, path_assignment_id)
      VALUES (pa.tenant_id, next_course.id, pa.employee_id, current_date + pa.due_days, pa.assigned_by, pa.id)
      RETURNING * INTO a;
    PERFORM learning.notify_assigned(a);
  END IF;
END;
$$;

CREATE FUNCTION learning.path_on_complete()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NEW.path_assignment_id IS NOT NULL AND NEW.status IN ('completed', 'cancelled') AND OLD.status IS DISTINCT FROM NEW.status THEN
    IF NEW.status = 'completed' THEN
      PERFORM learning.path_advance(NEW.path_assignment_id);
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER trg_learning_path_advance AFTER UPDATE OF status ON learning.assignments
  FOR EACH ROW EXECUTE FUNCTION learning.path_on_complete();

CREATE FUNCTION learning.path_save(p_tenant UUID, p_path UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_courses JSONB := coalesce(p_data->'course_ids', '[]'::jsonb);
  row_id UUID := p_path;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Enter a name of up to 200 characters';
  END IF;
  IF jsonb_typeof(v_courses) <> 'array' OR jsonb_array_length(v_courses) NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'Add between 1 and 50 courses';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_courses) x(id)
      WHERE NOT EXISTS (SELECT 1 FROM learning.courses c WHERE c.id::text = x.id AND c.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Course not found';
  END IF;
  IF (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(v_courses) x) <> jsonb_array_length(v_courses) THEN
    RAISE EXCEPTION 'Each course can be on a path once';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO learning.paths (tenant_id, title, summary, created_by)
      VALUES (p_tenant, v_title, nullif(btrim(coalesce(p_data->>'summary', '')), ''), auth.uid()) RETURNING id INTO row_id;
  ELSE
    UPDATE learning.paths SET title = v_title, summary = nullif(btrim(coalesce(p_data->>'summary', '')), '')
      WHERE id = row_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Path not found';
    END IF;
    DELETE FROM learning.path_courses WHERE path_id = row_id;
  END IF;
  INSERT INTO learning.path_courses (path_id, course_id, tenant_id, position)
    SELECT row_id, x.id::uuid, p_tenant, x.n FROM jsonb_array_elements_text(v_courses) WITH ORDINALITY x(id, n);
  RETURN json_build_object('id', row_id);
END;
$$;

CREATE FUNCTION learning.path_delete(p_tenant UUID, p_path UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM learning.require_manager(p_tenant);
  DELETE FROM learning.paths WHERE id = p_path AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Path not found';
  END IF;
  RETURN json_build_object('success', true);
END;
$$;

CREATE FUNCTION learning.path_assign(p_tenant UUID, p_path UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_days INT := coalesce(nullif(p_data->>'due_days', '')::int, 14);
  person RECORD;
  pa_id UUID;
  added INT := 0;
  skipped INT := 0;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.paths WHERE id = p_path AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Path not found';
  END IF;
  IF v_days NOT BETWEEN 1 AND 365 THEN
    RAISE EXCEPTION 'Days for each course must be between 1 and 365';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.path_courses pc JOIN learning.courses c ON c.id = pc.course_id
      WHERE pc.path_id = p_path AND c.status = 'published') THEN
    RAISE EXCEPTION 'Publish at least one course on this path first';
  END IF;
  FOR person IN
    SELECT DISTINCT e.id FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
      AND (e.id::text IN (SELECT jsonb_array_elements_text(coalesce(p_data->'employee_ids', '[]'::jsonb)))
        OR e.department_id::text IN (SELECT jsonb_array_elements_text(coalesce(p_data->'department_ids', '[]'::jsonb))))
  LOOP
    INSERT INTO learning.path_assignments (tenant_id, path_id, employee_id, due_days, assigned_by)
      VALUES (p_tenant, p_path, person.id, v_days, auth.uid())
      ON CONFLICT (path_id, employee_id) DO NOTHING
      RETURNING id INTO pa_id;
    IF FOUND THEN
      added := added + 1;
      PERFORM learning.path_advance(pa_id);
    ELSE
      skipped := skipped + 1;
    END IF;
  END LOOP;
  IF added = 0 AND skipped = 0 THEN
    RAISE EXCEPTION 'Choose people or departments with someone in them';
  END IF;
  RETURN json_build_object('added', added, 'skipped', skipped);
END;
$$;

-- Paths with their courses; for managers, everyone on each path; for everyone, their own progress
CREATE FUNCTION learning.paths_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  is_mgr BOOLEAN;
  me UUID;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  is_mgr := hr.is_manager(p_tenant);
  SELECT id INTO me FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;
  RETURN json_build_object(
    'is_manager', is_mgr,
    'courses', CASE WHEN is_mgr THEN coalesce((SELECT json_agg(json_build_object('id', id, 'title', title, 'status', status) ORDER BY title)
      FROM learning.courses WHERE tenant_id = p_tenant AND status <> 'archived'), '[]'::json) END,
    'people', CASE WHEN is_mgr THEN coalesce((SELECT json_agg(json_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || e.last_name)) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::json) END,
    'departments', CASE WHEN is_mgr THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name)
      FROM hr.departments WHERE tenant_id = p_tenant), '[]'::json) END,
    'paths', coalesce((SELECT json_agg(json_build_object('id', p.id, 'title', p.title, 'summary', p.summary,
        'courses', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'title', c.title, 'status', c.status) ORDER BY pc.position), '[]'::json)
          FROM learning.path_courses pc JOIN learning.courses c ON c.id = pc.course_id WHERE pc.path_id = p.id),
        'people', CASE WHEN is_mgr THEN (SELECT coalesce(json_agg(learning.path_progress(pa.id) ORDER BY pa.assigned_at), '[]'::json)
          FROM learning.path_assignments pa WHERE pa.path_id = p.id) END,
        'mine', (SELECT learning.path_progress(pa.id) FROM learning.path_assignments pa WHERE pa.path_id = p.id AND pa.employee_id = me)
      ) ORDER BY p.title)
      FROM learning.paths p WHERE p.tenant_id = p_tenant
        AND (is_mgr OR EXISTS (SELECT 1 FROM learning.path_assignments pa WHERE pa.path_id = p.id AND pa.employee_id = me))), '[]'::json)
  );
END;
$$;

-- One person's progress on a path: each course is done, open (with its assignment), or locked
CREATE FUNCTION learning.path_progress(p_path_assignment UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('id', pa.id, 'employee_id', pa.employee_id,
    'person', btrim(e.first_name || ' ' || e.last_name), 'assigned_at', pa.assigned_at, 'completed_at', pa.completed_at,
    'lessons', (SELECT count(*) FROM learning.path_courses pc JOIN learning.lessons l ON l.course_id = pc.course_id WHERE pc.path_id = pa.path_id),
    'lessons_done', (SELECT count(*) FROM learning.assignments a JOIN learning.lesson_progress lp ON lp.assignment_id = a.id
      WHERE a.path_assignment_id = pa.id),
    'courses', (SELECT coalesce(json_agg(json_build_object('course_id', pc.course_id, 'title', c.title,
        'assignment_id', a.id, 'due_date', a.due_date,
        'state', CASE WHEN a.status = 'completed' THEN 'done' WHEN a.status = 'assigned' THEN 'open' ELSE 'locked' END,
        'lessons', (SELECT count(*) FROM learning.lessons l WHERE l.course_id = pc.course_id),
        'done', (SELECT count(*) FROM learning.lesson_progress lp WHERE lp.assignment_id = a.id)) ORDER BY pc.position), '[]'::json)
      FROM learning.path_courses pc JOIN learning.courses c ON c.id = pc.course_id
      LEFT JOIN LATERAL (SELECT * FROM learning.assignments x WHERE x.path_assignment_id = pa.id AND x.course_id = pc.course_id
        AND x.status IN ('assigned', 'completed') ORDER BY (x.status = 'completed') DESC, x.assigned_at DESC LIMIT 1) a ON true
      WHERE pc.path_id = pa.path_id))
  FROM learning.path_assignments pa JOIN hr.employees e ON e.id = pa.employee_id
  WHERE pa.id = p_path_assignment;
$$;

-- ===== Permissions
DO $$
DECLARE
  fn TEXT;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'hr.offboarding_start(uuid, uuid, jsonb)', 'hr.offboarding_end(uuid, uuid)', 'hr.offboarding_cancel(uuid, uuid)',
    'hr.offboarding_get(uuid, uuid)', 'hr.task_set_owner(uuid, uuid, uuid, date)',
    'hr.announcements_list(uuid)', 'hr.announcement_save(uuid, uuid, jsonb)', 'hr.announcement_delete(uuid, uuid)',
    'hr.announcement_mark(uuid, uuid, boolean)', 'hr.announcement_readers(uuid, uuid)',
    'learning.path_save(uuid, uuid, jsonb)', 'learning.path_delete(uuid, uuid)', 'learning.path_assign(uuid, uuid, jsonb)',
    'learning.paths_overview(uuid)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', fn);
  END LOOP;
  FOREACH fn IN ARRAY ARRAY[
    'hr.offboarding_close(uuid)', 'hr.offboarding_daily()', 'hr.announcement_audience(hr.announcements)',
    'learning.path_advance(uuid)', 'learning.path_on_complete()', 'learning.path_progress(uuid)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn);
  END LOOP;
END $$;

SELECT cron.schedule('hr-offboarding-daily', '30 0 * * *', 'SELECT hr.offboarding_daily()');

NOTIFY pgrst, 'reload schema';
