-- 921: School, three additions built on the existing learning schema (same patterns as migration 896).
--   1. Lesson plans: a plan per lesson (class, subject, teacher, date and optional period) with objectives,
--      activities, resources, assessment and homework, a status (draft, ready, taught) and a note after the lesson.
--      The week view lines plans up with the class timetable so empty lessons stand out. Plans can be copied to
--      another date or class. Staff write plans; only the author or an owner/admin can change or delete one.
--   2. Multi-year transcript: every term a student has marks for, grouped by the class they were in, with
--      subjects, percent, grade (the school's own grade scale), attendance and behaviour totals, plus the class
--      history from end-of-year promotion runs. Read-only, built from school_marks, so it keeps working after a
--      student graduates or leaves (school_leavers) or is taken out of every class.
--   3. Library: a catalogue of books with copies, issue to a current student or a staff member, return (or mark
--      lost), renew, overdue list and overdue reminders to guardians through the existing email and text queues
--      (learning.school_send_to_guardians). Loan length, loan limit and renewals are per-school settings.
-- New tables are read only through these functions: RLS is on and no table is granted to anon or authenticated.
-- Every DELETE and UPDATE has a WHERE clause (pg_safeupdate on the live API).

-- Tables -------------------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS learning.school_lesson_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id uuid NOT NULL REFERENCES learning.school_classes(id) ON DELETE CASCADE,
  subject_id uuid REFERENCES learning.school_subjects(id) ON DELETE SET NULL,
  teacher_id uuid REFERENCES learning.school_teachers(id) ON DELETE SET NULL,
  period_id uuid REFERENCES learning.school_periods(id) ON DELETE SET NULL,
  planned_on date NOT NULL,
  title text NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 200),
  objectives text CHECK (objectives IS NULL OR char_length(objectives) <= 4000),
  activities text CHECK (activities IS NULL OR char_length(activities) <= 8000),
  resources text CHECK (resources IS NULL OR char_length(resources) <= 4000),
  assessment text CHECK (assessment IS NULL OR char_length(assessment) <= 4000),
  homework text CHECK (homework IS NULL OR char_length(homework) <= 2000),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'ready', 'taught')),
  reflection text CHECK (reflection IS NULL OR char_length(reflection) <= 4000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_lesson_plans_tenant_idx ON learning.school_lesson_plans (tenant_id, planned_on);
CREATE INDEX IF NOT EXISTS school_lesson_plans_class_idx ON learning.school_lesson_plans (class_id, planned_on);
CREATE INDEX IF NOT EXISTS school_lesson_plans_subject_idx ON learning.school_lesson_plans (subject_id);
CREATE INDEX IF NOT EXISTS school_lesson_plans_teacher_idx ON learning.school_lesson_plans (teacher_id);
CREATE INDEX IF NOT EXISTS school_lesson_plans_period_idx ON learning.school_lesson_plans (period_id);

CREATE TABLE IF NOT EXISTS learning.school_library_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  loan_days int NOT NULL DEFAULT 14 CHECK (loan_days BETWEEN 1 AND 365),
  max_loans int NOT NULL DEFAULT 3 CHECK (max_loans BETWEEN 1 AND 50),
  max_renewals int NOT NULL DEFAULT 2 CHECK (max_renewals BETWEEN 0 AND 20),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS learning.school_library_books (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 300),
  author text CHECK (author IS NULL OR char_length(author) <= 300),
  isbn text CHECK (isbn IS NULL OR char_length(isbn) <= 20),
  category text CHECK (category IS NULL OR char_length(category) <= 80),
  shelf text CHECK (shelf IS NULL OR char_length(shelf) <= 80),
  copies int NOT NULL DEFAULT 1 CHECK (copies BETWEEN 0 AND 10000),
  notes text CHECK (notes IS NULL OR char_length(notes) <= 2000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS school_library_books_tenant_idx ON learning.school_library_books (tenant_id, title);

CREATE TABLE IF NOT EXISTS learning.school_library_loans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  book_id uuid NOT NULL REFERENCES learning.school_library_books(id) ON DELETE CASCADE,
  contact_id uuid REFERENCES crm.contacts(id) ON DELETE CASCADE,
  user_id uuid,
  issued_on date NOT NULL DEFAULT current_date,
  due_on date NOT NULL,
  returned_on date,
  lost boolean NOT NULL DEFAULT false,
  renewals int NOT NULL DEFAULT 0,
  reminded_at timestamptz,
  reminders int NOT NULL DEFAULT 0,
  issued_by uuid DEFAULT auth.uid(),
  returned_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((contact_id IS NULL) <> (user_id IS NULL)),
  CHECK (due_on >= issued_on),
  CHECK (returned_on IS NULL OR returned_on >= issued_on),
  CHECK (NOT lost OR returned_on IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS school_library_loans_tenant_idx ON learning.school_library_loans (tenant_id, due_on) WHERE returned_on IS NULL;
CREATE INDEX IF NOT EXISTS school_library_loans_book_idx ON learning.school_library_loans (book_id);
CREATE INDEX IF NOT EXISTS school_library_loans_contact_idx ON learning.school_library_loans (contact_id);
CREATE INDEX IF NOT EXISTS school_library_loans_user_idx ON learning.school_library_loans (tenant_id, user_id);

ALTER TABLE learning.school_lesson_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_library_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_library_books ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.school_library_loans ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON learning.school_lesson_plans, learning.school_library_settings, learning.school_library_books,
  learning.school_library_loans FROM PUBLIC, anon, authenticated;

-- 1. Lesson plans --------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION learning.school_lesson_plans(p_tenant uuid, p_class uuid DEFAULT NULL, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_today date := learning.school_today(p_tenant);
  v_from date := coalesce(p_from, v_today - (extract(isodow FROM v_today)::int - 1));
  v_to date := coalesce(p_to, coalesce(p_from, v_today - (extract(isodow FROM v_today)::int - 1)) + 6);
  v_admin boolean;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF p_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_to < v_from THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF v_to - v_from > 92 THEN RAISE EXCEPTION 'Choose up to three months at a time'; END IF;
  v_admin := learning.school_role(p_tenant) IN ('owner', 'admin');
  RETURN jsonb_build_object(
    'can_admin', v_admin,
    'from', v_from, 'to', v_to,
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', learning.school_class_label(c)) ORDER BY c.name, c.section)
      FROM learning.school_classes c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) ORDER BY s.position, s.name)
      FROM learning.school_subjects s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'teachers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) ORDER BY t.name)
      FROM learning.school_teachers t WHERE t.tenant_id = p_tenant AND t.is_active), '[]'::jsonb),
    'periods', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'starts_at', to_char(p.starts_at, 'HH24:MI'), 'ends_at', to_char(p.ends_at, 'HH24:MI')) ORDER BY p.starts_at)
      FROM learning.school_periods p WHERE p.tenant_id = p_tenant AND NOT p.is_break), '[]'::jsonb),
    -- The class timetable (weekday 1 = Monday), so the week view can show lessons that have no plan yet
    'slots', CASE WHEN p_class IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object('weekday', x.weekday, 'period_id', x.period_id,
        'subject_id', x.subject_id, 'subject', s.name, 'teacher_id', x.teacher_id, 'teacher', t.name) ORDER BY x.weekday, p.starts_at)
      FROM learning.school_timetable x JOIN learning.school_periods p ON p.id = x.period_id
      LEFT JOIN learning.school_subjects s ON s.id = x.subject_id LEFT JOIN learning.school_teachers t ON t.id = x.teacher_id
      WHERE x.tenant_id = p_tenant AND x.class_id = p_class), '[]'::jsonb) END,
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'class_id', l.class_id,
        'class', (SELECT learning.school_class_label(c) FROM learning.school_classes c WHERE c.id = l.class_id),
        'subject_id', l.subject_id, 'subject', (SELECT s.name FROM learning.school_subjects s WHERE s.id = l.subject_id),
        'teacher_id', l.teacher_id, 'teacher', (SELECT t.name FROM learning.school_teachers t WHERE t.id = l.teacher_id),
        'period_id', l.period_id, 'period', (SELECT p.name FROM learning.school_periods p WHERE p.id = l.period_id),
        'period_start', (SELECT to_char(p.starts_at, 'HH24:MI') FROM learning.school_periods p WHERE p.id = l.period_id),
        'planned_on', l.planned_on, 'title', l.title, 'objectives', l.objectives, 'activities', l.activities, 'resources', l.resources,
        'assessment', l.assessment, 'homework', l.homework, 'status', l.status, 'reflection', l.reflection,
        'by', hr.member_name(l.created_by), 'updated_at', l.updated_at, 'can_edit', v_admin OR l.created_by = auth.uid())
        ORDER BY l.planned_on, (SELECT p.starts_at FROM learning.school_periods p WHERE p.id = l.period_id) NULLS LAST, l.created_at)
      FROM (SELECT * FROM learning.school_lesson_plans x WHERE x.tenant_id = p_tenant AND x.planned_on BETWEEN v_from AND v_to
              AND (p_class IS NULL OR x.class_id = p_class) ORDER BY x.planned_on LIMIT 1000) l), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_lesson_plan_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id uuid := nullif(p_data->>'id', '')::uuid; l learning.school_lesson_plans;
  v_class uuid := nullif(p_data->>'class_id', '')::uuid;
  v_subject uuid := nullif(p_data->>'subject_id', '')::uuid;
  v_teacher uuid := nullif(p_data->>'teacher_id', '')::uuid;
  v_period uuid := nullif(p_data->>'period_id', '')::uuid;
  v_on date := nullif(p_data->>'planned_on', '')::date;
  v_status text := coalesce(nullif(p_data->>'status', ''), 'draft');
  v_title text := btrim(coalesce(p_data->>'title', ''));
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  IF v_title = '' THEN RAISE EXCEPTION 'Give the lesson a title'; END IF;
  IF v_on IS NULL THEN RAISE EXCEPTION 'Choose the date of the lesson'; END IF;
  IF v_status NOT IN ('draft', 'ready', 'taught') THEN RAISE EXCEPTION 'Choose draft, ready or taught'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the class'; END IF;
  IF v_subject IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = v_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_teacher IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_teachers WHERE id = v_teacher AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_period IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_periods WHERE id = v_period AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_lesson_plans (tenant_id, class_id, subject_id, teacher_id, period_id, planned_on, title, objectives, activities,
      resources, assessment, homework, status, reflection)
    VALUES (p_tenant, v_class, v_subject, v_teacher, v_period, v_on, v_title, nullif(btrim(p_data->>'objectives'), ''), nullif(btrim(p_data->>'activities'), ''),
      nullif(btrim(p_data->>'resources'), ''), nullif(btrim(p_data->>'assessment'), ''), nullif(btrim(p_data->>'homework'), ''), v_status,
      nullif(btrim(p_data->>'reflection'), ''))
    RETURNING id INTO v_id;
  ELSE
    SELECT * INTO l FROM learning.school_lesson_plans WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF l.created_by IS DISTINCT FROM auth.uid() AND learning.school_role(p_tenant) NOT IN ('owner', 'admin') THEN
      RAISE EXCEPTION 'Only the person who wrote this plan, or an admin, can change it';
    END IF;
    UPDATE learning.school_lesson_plans SET class_id = v_class, subject_id = v_subject, teacher_id = v_teacher, period_id = v_period, planned_on = v_on,
      title = v_title, objectives = nullif(btrim(p_data->>'objectives'), ''), activities = nullif(btrim(p_data->>'activities'), ''),
      resources = nullif(btrim(p_data->>'resources'), ''), assessment = nullif(btrim(p_data->>'assessment'), ''),
      homework = nullif(btrim(p_data->>'homework'), ''), status = v_status, reflection = nullif(btrim(p_data->>'reflection'), ''), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
  END IF;
  RETURN v_id;
END $$;

-- Copies a plan to another date (and optionally another class or period) as a new draft, without the after-lesson note
CREATE OR REPLACE FUNCTION learning.school_lesson_plan_copy(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l learning.school_lesson_plans; v_id uuid;
  v_class uuid := nullif(p_data->>'class_id', '')::uuid; v_on date := nullif(p_data->>'planned_on', '')::date;
  v_period uuid := nullif(p_data->>'period_id', '')::uuid;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  SELECT * INTO l FROM learning.school_lesson_plans WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_on IS NULL THEN RAISE EXCEPTION 'Choose the date to copy it to'; END IF;
  IF v_class IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = v_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_period IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_periods WHERE id = v_period AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO learning.school_lesson_plans (tenant_id, class_id, subject_id, teacher_id, period_id, planned_on, title, objectives, activities,
    resources, assessment, homework, status)
  VALUES (p_tenant, coalesce(v_class, l.class_id), l.subject_id, l.teacher_id,
    CASE WHEN p_data ? 'period_id' THEN v_period ELSE l.period_id END, v_on, l.title, l.objectives, l.activities,
    l.resources, l.assessment, l.homework, 'draft')
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION learning.school_lesson_plan_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l learning.school_lesson_plans;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  SELECT * INTO l FROM learning.school_lesson_plans WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF l.created_by IS DISTINCT FROM auth.uid() AND learning.school_role(p_tenant) NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only the person who wrote this plan, or an admin, can delete it';
  END IF;
  DELETE FROM learning.school_lesson_plans WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- 2. Multi-year transcript -----------------------------------------------------------------------------------------

-- A student the transcript can open: enrolled now, a recorded leaver, or anyone with marks at this school
CREATE OR REPLACE FUNCTION learning.school_has_record(p_tenant uuid, p_contact uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT learning.school_is_student(p_tenant, p_contact)
      OR EXISTS (SELECT 1 FROM learning.school_marks WHERE tenant_id = p_tenant AND contact_id = p_contact);
$$;

-- Everyone with a school record: current students, graduates, leavers, and students taken out of every class
CREATE OR REPLACE FUNCTION learning.school_transcript_students(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', s.cid, 'name', k.name,
      'status', CASE WHEN s.classes IS NOT NULL THEN 'enrolled' WHEN l.reason = 'graduated' THEN 'graduated' WHEN l.reason = 'left' THEN 'left' ELSE 'no_class' END,
      'classes', s.classes, 'left_on', l.left_on, 'last_class', l.last_class,
      'terms', (SELECT count(DISTINCT m.term_id) FROM learning.school_marks m WHERE m.tenant_id = p_tenant AND m.contact_id = s.cid))
      ORDER BY (s.classes IS NULL), k.name)
    FROM (SELECT x.cid, (SELECT jsonb_agg(learning.school_class_label(c) ORDER BY c.name) FROM learning.school_enrolments e
                         JOIN learning.school_classes c ON c.id = e.class_id WHERE e.tenant_id = p_tenant AND e.contact_id = x.cid) AS classes
          FROM (SELECT contact_id AS cid FROM learning.school_enrolments WHERE tenant_id = p_tenant
                UNION SELECT contact_id FROM learning.school_leavers WHERE tenant_id = p_tenant
                UNION SELECT contact_id FROM learning.school_marks WHERE tenant_id = p_tenant) x) s
    JOIN crm.contacts k ON k.id = s.cid AND k.tenant_id = p_tenant
    LEFT JOIN learning.school_leavers l ON l.tenant_id = p_tenant AND l.contact_id = s.cid
    WHERE v_q IS NULL OR k.name ILIKE '%' || v_q || '%' OR k.email ILIKE '%' || v_q || '%'
      OR coalesce(l.last_class, '') ILIKE '%' || v_q || '%'), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION learning.school_transcript(p_tenant uuid, p_contact uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE k crm.contacts; l learning.school_leavers; v_years jsonb; v_overall jsonb; v_history jsonb;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO k FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT learning.school_has_record(p_tenant, p_contact) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO l FROM learning.school_leavers WHERE tenant_id = p_tenant AND contact_id = p_contact;

  -- Each term with marks, in date order, then runs of terms in the same class grouped into one block (gaps and islands)
  WITH mk AS (
    SELECT m.term_id, m.subject_id, m.class_id, m.marks, m.grade, m.comment, s.name AS subject, s.max_marks, s.position
    FROM learning.school_marks m JOIN learning.school_subjects s ON s.id = m.subject_id
    WHERE m.tenant_id = p_tenant AND m.contact_id = p_contact),
  tm AS (
    SELECT t.id, t.name, t.starts_on, t.ends_on, t.created_at,
      (SELECT x.class_id FROM mk x WHERE x.term_id = t.id AND x.class_id IS NOT NULL GROUP BY x.class_id ORDER BY count(*) DESC, x.class_id LIMIT 1) AS class_id
    FROM learning.school_terms t WHERE t.tenant_id = p_tenant AND t.id IN (SELECT term_id FROM mk)),
  ord AS (
    SELECT tm.*, row_number() OVER (ORDER BY coalesce(tm.starts_on, tm.created_at::date), tm.created_at) AS rn FROM tm),
  isl AS (
    SELECT ord.*, rn - row_number() OVER (PARTITION BY class_id ORDER BY rn) AS grp FROM ord),
  tj AS (
    SELECT i.rn, i.grp, i.class_id, i.starts_on, i.ends_on,
      (SELECT sum(x.marks) FROM mk x WHERE x.term_id = i.id) AS got,
      (SELECT sum(x.max_marks) FROM mk x WHERE x.term_id = i.id AND x.marks IS NOT NULL) AS out_of,
      jsonb_build_object('id', i.id, 'name', i.name, 'starts_on', i.starts_on, 'ends_on', i.ends_on,
        'subjects', (SELECT jsonb_agg(jsonb_build_object('name', x.subject, 'max_marks', x.max_marks, 'marks', x.marks,
            'grade', coalesce(x.grade, learning.school_scale_grade(p_tenant, 100 * x.marks / nullif(x.max_marks, 0))), 'comment', x.comment)
            ORDER BY x.position, x.subject) FROM mk x WHERE x.term_id = i.id),
        'total', (SELECT sum(x.marks) FROM mk x WHERE x.term_id = i.id),
        'out_of', (SELECT sum(x.max_marks) FROM mk x WHERE x.term_id = i.id AND x.marks IS NOT NULL),
        'percent', (SELECT round(100 * sum(x.marks) / nullif(sum(x.max_marks) FILTER (WHERE x.marks IS NOT NULL), 0), 1) FROM mk x WHERE x.term_id = i.id),
        'grade', (SELECT learning.school_scale_grade(p_tenant, 100 * sum(x.marks) / nullif(sum(x.max_marks) FILTER (WHERE x.marks IS NOT NULL), 0)) FROM mk x WHERE x.term_id = i.id),
        -- Attendance only when the term has both dates, so an open-ended term does not count every day on record
        'attendance', CASE WHEN i.starts_on IS NOT NULL AND i.ends_on IS NOT NULL THEN
          (SELECT jsonb_build_object('days', count(*), 'present', count(*) FILTER (WHERE a.status IN ('present', 'late')), 'absent', count(*) FILTER (WHERE a.status = 'absent'))
           FROM learning.school_attendance a WHERE a.tenant_id = p_tenant AND a.contact_id = p_contact AND a.day BETWEEN i.starts_on AND i.ends_on) END,
        'behaviour', CASE WHEN i.starts_on IS NOT NULL AND i.ends_on IS NOT NULL THEN learning.school_behaviour_totals(p_tenant, p_contact, i.starts_on, i.ends_on) END) AS term
    FROM isl i),
  yr AS (
    SELECT min(tj.rn) AS first_rn, tj.class_id, min(tj.starts_on) AS from_on, max(tj.ends_on) AS to_on,
      jsonb_agg(tj.term ORDER BY tj.rn) AS terms, sum(tj.got) AS got, sum(tj.out_of) AS out_of
    FROM tj GROUP BY tj.grp, tj.class_id)
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'class_id', yr.class_id,
      'class', coalesce((SELECT learning.school_class_label(c) FROM learning.school_classes c WHERE c.id = yr.class_id AND c.tenant_id = p_tenant),
                        (SELECT mv.from_class FROM learning.school_promotion_moves mv WHERE mv.tenant_id = p_tenant AND mv.contact_id = p_contact
                           AND mv.from_class_id = yr.class_id ORDER BY mv.id LIMIT 1),
                        'Class not recorded'),
      'year_label', (SELECT c.year_label FROM learning.school_classes c WHERE c.id = yr.class_id AND c.tenant_id = p_tenant),
      'from', yr.from_on, 'to', yr.to_on,
      'percent', round(100 * yr.got / nullif(yr.out_of, 0), 1),
      'grade', learning.school_scale_grade(p_tenant, 100 * yr.got / nullif(yr.out_of, 0)),
      'terms', yr.terms) ORDER BY yr.first_rn), '[]'::jsonb),
    jsonb_build_object('terms', (SELECT count(*) FROM tj),
      'percent', round(100 * sum(yr.got) / nullif(sum(yr.out_of), 0), 1),
      'grade', learning.school_scale_grade(p_tenant, 100 * sum(yr.got) / nullif(sum(yr.out_of), 0)))
  INTO v_years, v_overall
  FROM yr;

  -- Class history from end-of-year runs that were not undone
  SELECT coalesce(jsonb_agg(jsonb_build_object('on', r.created_at, 'run', r.label, 'action', mv.action, 'from_class', mv.from_class, 'to_class', mv.to_class)
      ORDER BY r.created_at), '[]'::jsonb)
  INTO v_history
  FROM learning.school_promotion_moves mv JOIN learning.school_promotion_runs r ON r.id = mv.run_id
  WHERE mv.tenant_id = p_tenant AND mv.contact_id = p_contact AND r.undone_at IS NULL;

  RETURN jsonb_build_object(
    'school', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'student', jsonb_build_object('id', k.id, 'name', k.name),
    'status', CASE WHEN EXISTS (SELECT 1 FROM learning.school_enrolments e WHERE e.tenant_id = p_tenant AND e.contact_id = p_contact) THEN 'enrolled'
                   WHEN l.reason IS NOT NULL THEN l.reason ELSE 'no_class' END,
    'classes', coalesce((SELECT jsonb_agg(learning.school_class_label(c) || coalesce(' · ' || e.roll_no, '') ORDER BY c.name)
       FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.tenant_id = p_tenant AND e.contact_id = p_contact), '[]'::jsonb),
    'first_enrolled', (SELECT min(x.d) FROM (SELECT e.enrolled_on AS d FROM learning.school_enrolments e WHERE e.tenant_id = p_tenant AND e.contact_id = p_contact
                         UNION ALL SELECT mv.enrolled_on FROM learning.school_promotion_moves mv WHERE mv.tenant_id = p_tenant AND mv.contact_id = p_contact) x),
    'leaver', CASE WHEN l.contact_id IS NULL THEN NULL ELSE jsonb_build_object('reason', l.reason, 'left_on', l.left_on, 'last_class', l.last_class) END,
    'years', v_years,
    'overall', v_overall,
    'history', v_history,
    'printed_on', learning.school_today(p_tenant));
END $$;

-- 3. Library -------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION learning.school_library_conf(p_tenant uuid)
RETURNS learning.school_library_settings LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT s FROM learning.school_library_settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, 14, 3, 2, NULL, now())::learning.school_library_settings);
$$;

CREATE OR REPLACE FUNCTION learning.school_library(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s learning.school_library_settings := learning.school_library_conf(p_tenant); v_today date := learning.school_today(p_tenant);
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'today', v_today,
    'settings', jsonb_build_object('loan_days', s.loan_days, 'max_loans', s.max_loans, 'max_renewals', s.max_renewals),
    'counts', jsonb_build_object(
      'titles', (SELECT count(*) FROM learning.school_library_books WHERE tenant_id = p_tenant),
      'copies', (SELECT coalesce(sum(copies), 0) FROM learning.school_library_books WHERE tenant_id = p_tenant),
      'on_loan', (SELECT count(*) FROM learning.school_library_loans WHERE tenant_id = p_tenant AND returned_on IS NULL),
      'overdue', (SELECT count(*) FROM learning.school_library_loans WHERE tenant_id = p_tenant AND returned_on IS NULL AND due_on < v_today)),
    'books', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'author', b.author, 'isbn', b.isbn, 'category', b.category,
        'shelf', b.shelf, 'copies', b.copies, 'notes', b.notes, 'on_loan', b.on_loan, 'available', greatest(b.copies - b.on_loan, 0),
        'loans_ever', b.loans_ever) ORDER BY b.title)
      FROM (SELECT x.*, (SELECT count(*) FROM learning.school_library_loans n WHERE n.book_id = x.id AND n.returned_on IS NULL) AS on_loan,
                   (SELECT count(*) FROM learning.school_library_loans n WHERE n.book_id = x.id) AS loans_ever
            FROM learning.school_library_books x WHERE x.tenant_id = p_tenant
              AND (v_q IS NULL OR x.title ILIKE '%' || v_q || '%' OR x.author ILIKE '%' || v_q || '%' OR x.isbn ILIKE '%' || v_q || '%'
                   OR x.category ILIKE '%' || v_q || '%')
            ORDER BY x.title LIMIT 1000) b), '[]'::jsonb),
    'loans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'book_id', n.book_id, 'title', b.title, 'author', b.author,
        'contact_id', n.contact_id, 'user_id', n.user_id, 'kind', CASE WHEN n.contact_id IS NOT NULL THEN 'student' ELSE 'staff' END,
        'borrower', CASE WHEN n.contact_id IS NOT NULL THEN (SELECT k.name FROM crm.contacts k WHERE k.id = n.contact_id) ELSE hr.member_name(n.user_id) END,
        'class', CASE WHEN n.contact_id IS NOT NULL THEN coalesce(
            (SELECT string_agg(learning.school_class_label(c), ', ' ORDER BY c.name) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
              WHERE e.tenant_id = p_tenant AND e.contact_id = n.contact_id),
            (SELECT CASE lv.reason WHEN 'graduated' THEN 'Graduated' ELSE 'Left school' END FROM learning.school_leavers lv WHERE lv.tenant_id = p_tenant AND lv.contact_id = n.contact_id)) END,
        'issued_on', n.issued_on, 'due_on', n.due_on, 'days_overdue', greatest(v_today - n.due_on, 0), 'renewals', n.renewals,
        'can_renew', n.renewals < s.max_renewals, 'reminded_at', n.reminded_at, 'reminders', n.reminders) ORDER BY n.due_on, b.title)
      FROM learning.school_library_loans n JOIN learning.school_library_books b ON b.id = n.book_id
      WHERE n.tenant_id = p_tenant AND n.returned_on IS NULL), '[]'::jsonb),
    'returned', coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'title', b.title,
        'borrower', CASE WHEN n.contact_id IS NOT NULL THEN (SELECT k.name FROM crm.contacts k WHERE k.id = n.contact_id) ELSE hr.member_name(n.user_id) END,
        'issued_on', n.issued_on, 'due_on', n.due_on, 'returned_on', n.returned_on, 'lost', n.lost, 'late', n.returned_on > n.due_on) ORDER BY n.returned_on DESC, b.title)
      FROM (SELECT * FROM learning.school_library_loans x WHERE x.tenant_id = p_tenant AND x.returned_on >= v_today - 30 ORDER BY x.returned_on DESC LIMIT 100) n
      JOIN learning.school_library_books b ON b.id = n.book_id), '[]'::jsonb),
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', x.contact_id, 'name', k.name, 'class', x.class, 'roll_no', x.roll_no,
        'on_loan', (SELECT count(*) FROM learning.school_library_loans n WHERE n.tenant_id = p_tenant AND n.contact_id = x.contact_id AND n.returned_on IS NULL))
        ORDER BY k.name)
      FROM (SELECT DISTINCT ON (e.contact_id) e.contact_id, learning.school_class_label(c) AS class, e.roll_no
            FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
            WHERE e.tenant_id = p_tenant AND c.is_active ORDER BY e.contact_id, e.enrolled_on DESC) x
      JOIN crm.contacts k ON k.id = x.contact_id), '[]'::jsonb),
    'staff', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', hr.member_name(m.user_id)) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role <> 'viewer'), '[]'::jsonb),
    'categories', coalesce((SELECT jsonb_agg(DISTINCT b.category) FROM learning.school_library_books b WHERE b.tenant_id = p_tenant AND b.category IS NOT NULL), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION learning.school_library_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_days int := coalesce(nullif(p_data->>'loan_days', '')::int, 14); v_max int := coalesce(nullif(p_data->>'max_loans', '')::int, 3);
  v_ren int := coalesce(nullif(p_data->>'max_renewals', '')::int, 2);
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  IF v_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'A loan can be 1 to 365 days'; END IF;
  IF v_max NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'The loan limit can be 1 to 50 books'; END IF;
  IF v_ren NOT BETWEEN 0 AND 20 THEN RAISE EXCEPTION 'Renewals can be 0 to 20'; END IF;
  INSERT INTO learning.school_library_settings (tenant_id, loan_days, max_loans, max_renewals, updated_by, updated_at)
  VALUES (p_tenant, v_days, v_max, v_ren, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET loan_days = excluded.loan_days, max_loans = excluded.max_loans, max_renewals = excluded.max_renewals,
    updated_by = excluded.updated_by, updated_at = now();
  RETURN jsonb_build_object('loan_days', v_days, 'max_loans', v_max, 'max_renewals', v_ren);
END $$;

CREATE OR REPLACE FUNCTION learning.school_library_book_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_copies int := coalesce(nullif(p_data->>'copies', '')::int, 1); v_out int;
  v_isbn text := nullif(regexp_replace(coalesce(p_data->>'isbn', ''), '[\s-]', '', 'g'), '');
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  IF coalesce(btrim(p_data->>'title'), '') = '' THEN RAISE EXCEPTION 'Enter the title'; END IF;
  IF v_copies < 0 OR v_copies > 10000 THEN RAISE EXCEPTION 'Copies must be between 0 and 10000'; END IF;
  IF v_isbn IS NOT NULL AND v_isbn !~ '^[0-9]{9}[0-9Xx]$' AND v_isbn !~ '^[0-9]{13}$' THEN RAISE EXCEPTION 'The ISBN should have 10 or 13 digits'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_library_books (tenant_id, title, author, isbn, category, shelf, copies, notes)
    VALUES (p_tenant, btrim(p_data->>'title'), nullif(btrim(p_data->>'author'), ''), upper(v_isbn), nullif(btrim(p_data->>'category'), ''),
      nullif(btrim(p_data->>'shelf'), ''), v_copies, nullif(btrim(p_data->>'notes'), ''))
    RETURNING id INTO v_id;
  ELSE
    PERFORM 1 FROM learning.school_library_books WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    SELECT count(*) INTO v_out FROM learning.school_library_loans WHERE book_id = v_id AND returned_on IS NULL;
    IF v_copies < v_out THEN RAISE EXCEPTION '% copies are on loan. Return them before lowering the number of copies.', v_out; END IF;
    UPDATE learning.school_library_books SET title = btrim(p_data->>'title'), author = nullif(btrim(p_data->>'author'), ''), isbn = upper(v_isbn),
      category = nullif(btrim(p_data->>'category'), ''), shelf = nullif(btrim(p_data->>'shelf'), ''), copies = v_copies,
      notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
  END IF;
  RETURN v_id;
END $$;

-- Removes a book and its loan history. Not while a copy is out.
CREATE OR REPLACE FUNCTION learning.school_library_book_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_library_books WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_library_loans WHERE book_id = p_id AND returned_on IS NULL) THEN
    RAISE EXCEPTION 'A copy of this book is on loan. Return it first.';
  END IF;
  DELETE FROM learning.school_library_loans WHERE book_id = p_id AND tenant_id = p_tenant;
  DELETE FROM learning.school_library_books WHERE id = p_id AND tenant_id = p_tenant;
END $$;

-- Issue a copy to a current student (contact_id) or a staff member (user_id)
CREATE OR REPLACE FUNCTION learning.school_library_issue(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s learning.school_library_settings := learning.school_library_conf(p_tenant); v_today date := learning.school_today(p_tenant);
  v_book uuid := nullif(p_data->>'book_id', '')::uuid; v_contact uuid := nullif(p_data->>'contact_id', '')::uuid;
  v_user uuid := nullif(p_data->>'user_id', '')::uuid; v_due date; b learning.school_library_books; v_out int; v_id uuid;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  IF (v_contact IS NULL) = (v_user IS NULL) THEN RAISE EXCEPTION 'Choose a student or a member of staff'; END IF;
  SELECT * INTO b FROM learning.school_library_books WHERE id = v_book AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a book'; END IF;
  IF v_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id
                                           WHERE e.tenant_id = p_tenant AND e.contact_id = v_contact AND c.is_active) THEN
    RAISE EXCEPTION 'Books can only be issued to students who are in a class';
  END IF;
  IF v_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_user) THEN
    RAISE EXCEPTION 'Pick a member of this workspace';
  END IF;
  SELECT count(*) INTO v_out FROM learning.school_library_loans WHERE book_id = b.id AND returned_on IS NULL;
  IF v_out >= b.copies THEN RAISE EXCEPTION 'No copies of this book are free right now'; END IF;
  IF EXISTS (SELECT 1 FROM learning.school_library_loans WHERE book_id = b.id AND returned_on IS NULL
             AND (contact_id = v_contact OR user_id = v_user)) THEN
    RAISE EXCEPTION 'They already have a copy of this book';
  END IF;
  IF (SELECT count(*) FROM learning.school_library_loans WHERE tenant_id = p_tenant AND returned_on IS NULL
      AND (contact_id = v_contact OR (user_id = v_user AND tenant_id = p_tenant))) >= s.max_loans THEN
    RAISE EXCEPTION 'They already have % books out, the most allowed. Return one first.', s.max_loans;
  END IF;
  v_due := coalesce(nullif(p_data->>'due_on', '')::date, v_today + s.loan_days);
  IF v_due < v_today THEN RAISE EXCEPTION 'The due date cannot be in the past'; END IF;
  IF v_due > v_today + 365 THEN RAISE EXCEPTION 'The due date can be up to a year away'; END IF;
  INSERT INTO learning.school_library_loans (tenant_id, book_id, contact_id, user_id, issued_on, due_on)
  VALUES (p_tenant, b.id, v_contact, v_user, v_today, v_due) RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'due_on', v_due);
END $$;

-- Return a copy; p_lost marks it lost, which also takes one copy off the catalogue
CREATE OR REPLACE FUNCTION learning.school_library_return(p_tenant uuid, p_loan uuid, p_lost boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n learning.school_library_loans; v_today date := learning.school_today(p_tenant);
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  SELECT * INTO n FROM learning.school_library_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF n.returned_on IS NOT NULL THEN RAISE EXCEPTION 'This book was already returned'; END IF;
  UPDATE learning.school_library_loans SET returned_on = greatest(v_today, issued_on), lost = coalesce(p_lost, false), returned_by = auth.uid()
  WHERE id = p_loan AND tenant_id = p_tenant;
  IF coalesce(p_lost, false) THEN
    UPDATE learning.school_library_books SET copies = greatest(copies - 1, 0), updated_at = now() WHERE id = n.book_id AND tenant_id = p_tenant;
  END IF;
  RETURN jsonb_build_object('late_days', greatest(v_today - n.due_on, 0), 'lost', coalesce(p_lost, false));
END $$;

CREATE OR REPLACE FUNCTION learning.school_library_renew(p_tenant uuid, p_loan uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n learning.school_library_loans; s learning.school_library_settings := learning.school_library_conf(p_tenant);
  v_today date := learning.school_today(p_tenant); v_due date;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  SELECT * INTO n FROM learning.school_library_loans WHERE id = p_loan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF n.returned_on IS NOT NULL THEN RAISE EXCEPTION 'This book was already returned'; END IF;
  IF n.renewals >= s.max_renewals THEN RAISE EXCEPTION 'This loan has been renewed the most times allowed (%)', s.max_renewals; END IF;
  v_due := greatest(v_today, n.due_on) + s.loan_days;
  UPDATE learning.school_library_loans SET due_on = v_due, renewals = renewals + 1 WHERE id = p_loan AND tenant_id = p_tenant;
  RETURN jsonb_build_object('due_on', v_due, 'renewals', n.renewals + 1);
END $$;

-- Removes a loan entered by mistake (owners and admins). Use Return for books that came back.
CREATE OR REPLACE FUNCTION learning.school_library_loan_delete(p_tenant uuid, p_loan uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_gate_admin(p_tenant);
  DELETE FROM learning.school_library_loans WHERE id = p_loan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Overdue reminders to the guardians of students with books past due. One message per student listing every
-- overdue book; a student reminded in the last 3 days is skipped. Staff loans are not messaged.
CREATE OR REPLACE FUNCTION learning.school_library_remind(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_today date := learning.school_today(p_tenant); v_school text; x record; r jsonb;
  v_students int := 0; v_emails int := 0; v_texts int := 0; v_none int := 0; v_text text;
BEGIN
  PERFORM learning.school_gate_staff(p_tenant);
  v_school := coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'School');
  FOR x IN
    SELECT n.contact_id, k.name, string_agg(b.title || ' (due ' || to_char(n.due_on, 'DD Mon YYYY') || ')', ', ' ORDER BY n.due_on) AS books, array_agg(n.id) AS loans
    FROM learning.school_library_loans n JOIN learning.school_library_books b ON b.id = n.book_id JOIN crm.contacts k ON k.id = n.contact_id
    WHERE n.tenant_id = p_tenant AND n.returned_on IS NULL AND n.contact_id IS NOT NULL AND n.due_on < v_today
    GROUP BY n.contact_id, k.name
    HAVING coalesce(max(n.reminded_at), '-infinity'::timestamptz) < now() - interval '3 days'
  LOOP
    v_students := v_students + 1;
    v_text := x.name || ' has library books that are overdue: ' || x.books || '. Please help them bring the books back to the school library.';
    r := learning.school_send_to_guardians(p_tenant, ARRAY[x.contact_id], left('Library: ' || x.name, 120),
      'Library books overdue for ' || x.name, v_text, v_school || ': ' || left(v_text, 400), true, true);
    IF coalesce((r->>'emails')::int, 0) + coalesce((r->>'texts')::int, 0) = 0 THEN
      v_none := v_none + 1;
    ELSE
      v_emails := v_emails + coalesce((r->>'emails')::int, 0);
      v_texts := v_texts + coalesce((r->>'texts')::int, 0);
      UPDATE learning.school_library_loans SET reminded_at = now(), reminders = reminders + 1 WHERE id = ANY (x.loans) AND tenant_id = p_tenant;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('students', v_students, 'emails', v_emails, 'texts', v_texts, 'nobody_to_send_to', v_none);
END $$;

-- Grants -------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION learning.school_has_record(uuid, uuid), learning.school_library_conf(uuid) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION learning.school_lesson_plans(uuid, uuid, date, date), learning.school_lesson_plan_save(uuid, jsonb),
  learning.school_lesson_plan_copy(uuid, uuid, jsonb), learning.school_lesson_plan_delete(uuid, uuid),
  learning.school_transcript_students(uuid, text), learning.school_transcript(uuid, uuid),
  learning.school_library(uuid, text), learning.school_library_settings_save(uuid, jsonb), learning.school_library_book_save(uuid, jsonb),
  learning.school_library_book_delete(uuid, uuid), learning.school_library_issue(uuid, jsonb), learning.school_library_return(uuid, uuid, boolean),
  learning.school_library_renew(uuid, uuid), learning.school_library_loan_delete(uuid, uuid), learning.school_library_remind(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.school_lesson_plans(uuid, uuid, date, date), learning.school_lesson_plan_save(uuid, jsonb),
  learning.school_lesson_plan_copy(uuid, uuid, jsonb), learning.school_lesson_plan_delete(uuid, uuid),
  learning.school_transcript_students(uuid, text), learning.school_transcript(uuid, uuid),
  learning.school_library(uuid, text), learning.school_library_settings_save(uuid, jsonb), learning.school_library_book_save(uuid, jsonb),
  learning.school_library_book_delete(uuid, uuid), learning.school_library_issue(uuid, jsonb), learning.school_library_return(uuid, uuid, boolean),
  learning.school_library_renew(uuid, uuid), learning.school_library_loan_delete(uuid, uuid), learning.school_library_remind(uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

NOTIFY pgrst, 'reload schema';
