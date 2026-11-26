-- 762: School assignments / homework per class + gradebook with weighted grades.
-- Set an assignment (subject, category, weight, max marks, due date), record submissions,
-- mark them, and get each student's weighted percentage per subject and overall.

CREATE TABLE IF NOT EXISTS learning.school_assignments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id UUID NOT NULL REFERENCES learning.school_classes(id) ON DELETE CASCADE,
  subject_id UUID REFERENCES learning.school_subjects(id) ON DELETE SET NULL,
  title TEXT NOT NULL,
  details TEXT,
  category TEXT NOT NULL DEFAULT 'homework' CHECK (category IN ('homework', 'classwork', 'project', 'quiz', 'test')),
  set_on DATE NOT NULL DEFAULT current_date,
  due_on DATE,
  max_marks NUMERIC(8,2) NOT NULL DEFAULT 10 CHECK (max_marks > 0),
  weight NUMERIC(6,2) NOT NULL DEFAULT 1 CHECK (weight >= 0),
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_assignments_class ON learning.school_assignments (class_id, due_on);

CREATE TABLE IF NOT EXISTS learning.school_submissions (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assignment_id UUID NOT NULL REFERENCES learning.school_assignments(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL,
  submitted_on DATE,
  status TEXT NOT NULL DEFAULT 'missing' CHECK (status IN ('missing', 'submitted', 'late', 'excused', 'marked')),
  marks NUMERIC(8,2),
  feedback TEXT,
  updated_by UUID, updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (assignment_id, contact_id)
);

ALTER TABLE learning.school_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_submissions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.school_assignments, learning.school_submissions FROM anon, authenticated;

CREATE OR REPLACE FUNCTION learning.school_gradebook(p_tenant UUID, p_class UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c learning.school_classes;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO c FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'class', jsonb_build_object('id', c.id, 'name', c.name, 'section', c.section, 'teacher', c.teacher),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) ORDER BY s.position, s.name) FROM learning.school_subjects s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'roll_no', e.roll_no) ORDER BY e.roll_no NULLS LAST, k.name)
       FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id WHERE e.class_id = c.id), '[]'::jsonb),
    'assignments', coalesce((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('subject', s.name,
        'submitted', (SELECT count(*) FROM learning.school_submissions x WHERE x.assignment_id = a.id AND x.status IN ('submitted', 'late', 'marked')),
        'marked', (SELECT count(*) FROM learning.school_submissions x WHERE x.assignment_id = a.id AND x.marks IS NOT NULL),
        'work', (SELECT coalesce(jsonb_agg(to_jsonb(x) - 'tenant_id' - 'assignment_id'), '[]'::jsonb) FROM learning.school_submissions x WHERE x.assignment_id = a.id)
      ) ORDER BY a.due_on DESC NULLS LAST, a.created_at DESC)
      FROM learning.school_assignments a LEFT JOIN learning.school_subjects s ON s.id = a.subject_id WHERE a.class_id = c.id), '[]'::jsonb),
    -- Weighted grade: sum(marks/max * weight) / sum(weight) over marked work, excused work left out
    'grades', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', g.contact_id, 'subject_id', g.subject_id, 'overall', g.overall, 'percent', g.pct, 'pieces', g.n,
        'grade', learning.school_scale_grade(p_tenant, g.pct))) FROM (
      SELECT x.contact_id, a.subject_id, grouping(a.subject_id) = 1 AS overall, count(*) n,
        round(100 * sum(x.marks / a.max_marks * a.weight) / nullif(sum(a.weight), 0), 1) pct
      FROM learning.school_submissions x JOIN learning.school_assignments a ON a.id = x.assignment_id
      WHERE a.class_id = c.id AND x.marks IS NOT NULL AND x.status <> 'excused' AND a.weight > 0
      GROUP BY GROUPING SETS ((x.contact_id, a.subject_id), (x.contact_id))) g), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION learning.school_assignment_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data ->> 'id', '')::uuid; v_class UUID := nullif(p_data ->> 'class_id', '')::uuid; v_subject UUID := nullif(p_data ->> 'subject_id', '')::uuid;
  v_title TEXT := nullif(left(btrim(p_data ->> 'title'), 200), ''); v_cat TEXT := coalesce(nullif(p_data ->> 'category', ''), 'homework');
  v_max NUMERIC := coalesce(nullif(p_data ->> 'max_marks', '')::numeric, 10); v_weight NUMERIC := coalesce(nullif(p_data ->> 'weight', '')::numeric, 1);
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_subject IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = v_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_title IS NULL THEN RAISE EXCEPTION 'Give the assignment a title'; END IF;
  IF v_cat NOT IN ('homework', 'classwork', 'project', 'quiz', 'test') THEN RAISE EXCEPTION 'Choose the type of work'; END IF;
  IF v_max <= 0 THEN RAISE EXCEPTION 'Out of must be more than 0'; END IF;
  IF v_weight < 0 THEN RAISE EXCEPTION 'Weight cannot be negative'; END IF;
  IF nullif(p_data ->> 'due_on', '')::date < coalesce(nullif(p_data ->> 'set_on', '')::date, current_date) THEN RAISE EXCEPTION 'The due date is before the day it was set'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_assignments (tenant_id, class_id, title, created_by) VALUES (p_tenant, v_class, v_title, auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM learning.school_assignments WHERE id = v_id AND tenant_id = p_tenant AND class_id = v_class) THEN RAISE EXCEPTION 'Not found';
  END IF;
  IF v_max < coalesce((SELECT max(marks) FROM learning.school_submissions WHERE assignment_id = v_id), 0) THEN RAISE EXCEPTION 'A student already has more marks than that'; END IF;
  UPDATE learning.school_assignments SET subject_id = v_subject, title = v_title, details = nullif(left(btrim(p_data ->> 'details'), 4000), ''), category = v_cat,
    set_on = coalesce(nullif(p_data ->> 'set_on', '')::date, current_date), due_on = nullif(p_data ->> 'due_on', '')::date, max_marks = v_max, weight = v_weight
  WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_assignment_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  DELETE FROM learning.school_assignments WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Record hand-ins and marks for many students at once: [{contact_id, status, submitted_on, marks, feedback}]
CREATE OR REPLACE FUNCTION learning.school_submissions_save(p_tenant UUID, p_assignment UUID, p_rows JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a learning.school_assignments; r JSONB; v_marks NUMERIC; v_status TEXT; n INT := 0;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO a FROM learning.school_assignments WHERE id = p_assignment AND tenant_id = p_tenant;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) LOOP
    IF NOT EXISTS (SELECT 1 FROM learning.school_enrolments WHERE class_id = a.class_id AND contact_id = nullif(r ->> 'contact_id', '')::uuid) THEN RAISE EXCEPTION 'That student is not in this class'; END IF;
    v_marks := nullif(r ->> 'marks', '')::numeric;
    IF v_marks IS NOT NULL AND (v_marks < 0 OR v_marks > a.max_marks) THEN RAISE EXCEPTION 'Marks must be between 0 and %', a.max_marks; END IF;
    v_status := coalesce(nullif(r ->> 'status', ''), CASE WHEN v_marks IS NOT NULL THEN 'marked' ELSE 'submitted' END);
    IF v_status NOT IN ('missing', 'submitted', 'late', 'excused', 'marked') THEN RAISE EXCEPTION 'Choose a hand-in status'; END IF;
    IF v_marks IS NOT NULL AND v_status IN ('missing', 'submitted') THEN v_status := 'marked'; END IF;
    INSERT INTO learning.school_submissions (tenant_id, assignment_id, contact_id, submitted_on, status, marks, feedback, updated_by)
    VALUES (p_tenant, a.id, (r ->> 'contact_id')::uuid,
      CASE WHEN v_status IN ('missing', 'excused') THEN NULL ELSE coalesce(nullif(r ->> 'submitted_on', '')::date, current_date) END,
      v_status, CASE WHEN v_status = 'excused' THEN NULL ELSE v_marks END, nullif(left(btrim(r ->> 'feedback'), 1000), ''), auth.uid())
    ON CONFLICT (assignment_id, contact_id) DO UPDATE SET submitted_on = EXCLUDED.submitted_on, status = EXCLUDED.status, marks = EXCLUDED.marks,
      feedback = EXCLUDED.feedback, updated_by = auth.uid(), updated_at = now();
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION learning.school_gradebook(UUID, UUID), learning.school_assignment_save(UUID, JSONB), learning.school_assignment_delete(UUID, UUID),
  learning.school_submissions_save(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.school_gradebook(UUID, UUID), learning.school_assignment_save(UUID, JSONB), learning.school_assignment_delete(UUID, UUID),
  learning.school_submissions_save(UUID, UUID, JSONB) TO authenticated;
