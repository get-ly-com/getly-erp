-- 7003: Journeys (Workday step 4), built on the existing onboarding/offboarding checklists
-- (hr.checklist_templates, hr.employee_tasks, hr.start_checklist, hr.set_task_done, hr.alert_new_tasks).
--
-- 1. Auto-start: a checklist HR marks "start automatically" is put on a person when they are added with a
--    start date (onboarding) or when their last day is first set (offboarding). Off by default, so nothing
--    changes for companies until HR turns it on. Skipped when that person already has steps of that kind.
--    It never blocks saving the staff record.
-- 2. hr.my_journeys: every open step that is mine across people (as the employee, their manager, or HR),
--    grouped by person and journey, with overall progress. Steps are ticked with the existing hr.set_task_done.

ALTER TABLE hr.checklist_templates ADD COLUMN IF NOT EXISTS auto_start BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION hr.journey_autostart(p_tenant UUID, p_employee UUID, p_kind TEXT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE person hr.employees; tpl hr.checklist_templates; base DATE; v_start INT; v_count INT;
BEGIN
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN 0; END IF;
  base := CASE WHEN p_kind = 'onboarding' THEN person.start_date ELSE person.end_date END;
  IF base IS NULL THEN RETURN 0; END IF;
  SELECT * INTO tpl FROM hr.checklist_templates
   WHERE tenant_id = p_tenant AND kind = p_kind AND auto_start AND jsonb_array_length(items) > 0
   ORDER BY created_at LIMIT 1;
  IF NOT FOUND THEN RETURN 0; END IF;
  IF EXISTS (SELECT 1 FROM hr.employee_tasks WHERE employee_id = p_employee AND kind = p_kind) THEN RETURN 0; END IF;
  SELECT coalesce(max(position), 0) INTO v_start FROM hr.employee_tasks WHERE employee_id = p_employee;
  INSERT INTO hr.employee_tasks (tenant_id, employee_id, kind, title, due_date, who, position, created_by)
    SELECT p_tenant, p_employee, tpl.kind, left(i.item->>'title', 200), base + coalesce((i.item->>'days')::int, 0),
           CASE WHEN i.item->>'who' IN ('hr', 'manager', 'employee') THEN i.item->>'who' ELSE 'hr' END, v_start + i.n::int, auth.uid()
    FROM jsonb_array_elements(tpl.items) WITH ORDINALITY AS i(item, n)
    WHERE nullif(btrim(i.item->>'title'), '') IS NOT NULL;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count > 0 THEN
    PERFORM hr.alert_new_tasks(p_tenant, p_employee, p_kind, 'tasks:' || p_employee || ':' || tpl.id || ':' || v_start);
  END IF;
  RETURN v_count;
END $$;

CREATE OR REPLACE FUNCTION hr.journey_on_employee()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  BEGIN
    IF TG_OP = 'INSERT' AND NEW.start_date IS NOT NULL AND NEW.start_date >= current_date - 30 THEN
      PERFORM hr.journey_autostart(NEW.tenant_id, NEW.id, 'onboarding');
    ELSIF TG_OP = 'UPDATE' AND OLD.end_date IS NULL AND NEW.end_date IS NOT NULL AND NEW.end_date >= current_date THEN
      PERFORM hr.journey_autostart(NEW.tenant_id, NEW.id, 'offboarding');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'journey auto-start skipped for %: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS journey_autostart ON hr.employees;
CREATE TRIGGER journey_autostart AFTER INSERT OR UPDATE OF end_date ON hr.employees
  FOR EACH ROW EXECUTE FUNCTION hr.journey_on_employee();

-- HR turns auto-start on or off for one checklist. Only one checklist per kind can auto-start.
CREATE OR REPLACE FUNCTION hr.journey_auto_set(p_tenant UUID, p_template UUID, p_on BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_kind TEXT;
BEGIN
  IF NOT hr.is_member(p_tenant) OR NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only HR can change this' USING ERRCODE = '42501'; END IF;
  SELECT kind INTO v_kind FROM hr.checklist_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Checklist not found'; END IF;
  IF p_on THEN
    UPDATE hr.checklist_templates SET auto_start = false WHERE tenant_id = p_tenant AND kind = v_kind AND id <> p_template;
  END IF;
  UPDATE hr.checklist_templates SET auto_start = p_on WHERE id = p_template;
END $$;

CREATE OR REPLACE FUNCTION hr.my_journeys(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_me UUID; v_journeys JSONB;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_hr := hr.is_manager(p_tenant);
  SELECT id INTO v_me FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;

  WITH mine AS (
    SELECT t.*, CASE WHEN t.who = 'employee' AND e.id = v_me THEN 'you'
                     WHEN t.who = 'manager' AND e.manager_id = v_me THEN 'manager'
                     WHEN t.who = 'hr' AND v_hr THEN 'hr' END AS as_role
    FROM hr.employee_tasks t JOIN hr.employees e ON e.id = t.employee_id
    WHERE t.tenant_id = p_tenant
  ), j AS (
    SELECT m.employee_id, m.kind FROM mine m WHERE m.as_role IS NOT NULL AND m.done_at IS NULL GROUP BY 1, 2
  )
  SELECT coalesce(jsonb_agg(x.o ORDER BY x.next_due NULLS LAST), '[]'::jsonb) INTO v_journeys FROM (
    SELECT (SELECT min(m.due_date) FROM mine m WHERE m.employee_id = j.employee_id AND m.kind = j.kind AND m.as_role IS NOT NULL AND m.done_at IS NULL) AS next_due,
      jsonb_build_object(
        'employee_id', e.id, 'name', concat_ws(' ', e.first_name, e.last_name), 'job_title', coalesce(e.job_title, ''),
        'is_me', e.id = v_me, 'kind', j.kind,
        'date', CASE WHEN j.kind = 'onboarding' THEN e.start_date ELSE e.end_date END,
        'done', (SELECT count(*) FROM hr.employee_tasks t WHERE t.employee_id = e.id AND t.kind = j.kind AND t.done_at IS NOT NULL),
        'total', (SELECT count(*) FROM hr.employee_tasks t WHERE t.employee_id = e.id AND t.kind = j.kind),
        'steps', (SELECT jsonb_agg(jsonb_build_object('id', m.id, 'title', m.title, 'due_date', m.due_date, 'who', m.who,
                    'as', m.as_role, 'done', m.done_at IS NOT NULL) ORDER BY m.done_at IS NOT NULL, m.due_date NULLS LAST, m.position)
                  FROM mine m WHERE m.employee_id = e.id AND m.kind = j.kind AND m.as_role IS NOT NULL)) AS o
    FROM j JOIN hr.employees e ON e.id = j.employee_id
  ) x;

  RETURN jsonb_build_object(
    'is_hr', v_hr,
    'journeys', v_journeys,
    'templates', CASE WHEN v_hr THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind,
        'steps', jsonb_array_length(items), 'auto_start', auto_start) ORDER BY kind, name), '[]'::jsonb)
      FROM hr.checklist_templates WHERE tenant_id = p_tenant) ELSE '[]'::jsonb END);
END $$;

REVOKE ALL ON FUNCTION hr.journey_autostart(UUID, UUID, TEXT), hr.journey_on_employee() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION hr.journey_auto_set(UUID, UUID, BOOLEAN), hr.my_journeys(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.journey_auto_set(UUID, UUID, BOOLEAN), hr.my_journeys(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
