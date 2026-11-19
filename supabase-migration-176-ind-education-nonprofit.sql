-- 176: Schools (classes, attendance, report cards, parent link) and NGOs (restricted funds, grants).
-- Additive only.
-- Schools: students are crm.contacts; tables live in the learning schema. Fees come from the student's
--   linked accounting customer (crm.contacts.customer_id), so subscriptions and invoices already do billing.
-- NGOs: a fund is backed by an accounting cost center, the existing dimension on journal lines,
--   invoices and bills. New invoices and bills are tagged by picking the fund's cost center. Older entries
--   are tagged with a balanced moving entry (posted journals are never edited).

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION learning.school_role(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
$$;

-- Student records are personal: read-only viewers do not see them. Every other team role
-- (owner, admin, accountant, and any staff role added later) can take registers and enter marks.
CREATE OR REPLACE FUNCTION learning.school_require_staff(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r TEXT := learning.school_role(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r = 'viewer' THEN RAISE EXCEPTION 'Student records are only open to school staff'; END IF;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_require_admin(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(learning.school_role(p_tenant), '') NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can do that';
  END IF;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_grade(p_pct NUMERIC)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_pct IS NULL THEN NULL WHEN p_pct >= 90 THEN 'A' WHEN p_pct >= 80 THEN 'B' WHEN p_pct >= 70 THEN 'C'
              WHEN p_pct >= 60 THEN 'D' WHEN p_pct >= 50 THEN 'E' ELSE 'F' END;
$$;

-- ---------------------------------------------------------------- school tables
CREATE TABLE IF NOT EXISTS learning.school_classes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  section TEXT,
  year_label TEXT,
  teacher TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id)
);

CREATE TABLE IF NOT EXISTS learning.school_enrolments (
  tenant_id UUID NOT NULL,
  class_id UUID NOT NULL,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  roll_no TEXT,
  enrolled_on DATE NOT NULL DEFAULT current_date,
  PRIMARY KEY (class_id, contact_id),
  FOREIGN KEY (tenant_id, class_id) REFERENCES learning.school_classes(tenant_id, id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS school_enrolments_contact ON learning.school_enrolments(tenant_id, contact_id);

CREATE TABLE IF NOT EXISTS learning.school_attendance (
  tenant_id UUID NOT NULL,
  class_id UUID NOT NULL,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  day DATE NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('present', 'absent', 'late', 'excused')),
  note TEXT,
  marked_by UUID,
  marked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (class_id, contact_id, day),
  FOREIGN KEY (tenant_id, class_id) REFERENCES learning.school_classes(tenant_id, id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS school_attendance_day ON learning.school_attendance(tenant_id, day);

CREATE TABLE IF NOT EXISTS learning.school_terms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  starts_on DATE,
  ends_on DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id)
);

CREATE TABLE IF NOT EXISTS learning.school_subjects (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  max_marks NUMERIC NOT NULL DEFAULT 100 CHECK (max_marks > 0),
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id)
);

CREATE TABLE IF NOT EXISTS learning.school_marks (
  tenant_id UUID NOT NULL,
  term_id UUID NOT NULL,
  subject_id UUID NOT NULL,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  class_id UUID,
  marks NUMERIC CHECK (marks IS NULL OR marks >= 0),
  grade TEXT,
  comment TEXT,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (term_id, subject_id, contact_id),
  FOREIGN KEY (tenant_id, term_id) REFERENCES learning.school_terms(tenant_id, id) ON DELETE CASCADE,
  FOREIGN KEY (tenant_id, subject_id) REFERENCES learning.school_subjects(tenant_id, id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS learning.school_guardians (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  portal_token TEXT UNIQUE,
  last_viewed_at TIMESTAMPTZ,
  views INT NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, contact_id),
  UNIQUE (tenant_id, id)
);

CREATE TABLE IF NOT EXISTS learning.school_guardian_students (
  tenant_id UUID NOT NULL,
  guardian_id UUID NOT NULL,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  PRIMARY KEY (guardian_id, contact_id),
  FOREIGN KEY (tenant_id, guardian_id) REFERENCES learning.school_guardians(tenant_id, id) ON DELETE CASCADE
);

DO $$ DECLARE t TEXT; BEGIN
  FOREACH t IN ARRAY ARRAY['school_classes','school_enrolments','school_attendance','school_terms','school_subjects','school_marks','school_guardians','school_guardian_students'] LOOP
    EXECUTE format('ALTER TABLE learning.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON learning.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
-- No direct table access: everything goes through the functions below, which check the role.

-- ---------------------------------------------------------------- school functions
CREATE OR REPLACE FUNCTION learning.school_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN jsonb_build_object(
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'classes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'section', c.section, 'year_label', c.year_label, 'teacher', c.teacher, 'is_active', c.is_active,
        'students', (SELECT count(*) FROM learning.school_enrolments e WHERE e.class_id = c.id),
        'marked_today', (SELECT count(*) FROM learning.school_attendance a WHERE a.class_id = c.id AND a.day = current_date),
        'present_today', (SELECT count(*) FROM learning.school_attendance a WHERE a.class_id = c.id AND a.day = current_date AND a.status IN ('present', 'late'))
      ) ORDER BY c.is_active DESC, c.name, c.section) FROM learning.school_classes c WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'terms', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on, 'ends_on', t.ends_on) ORDER BY t.starts_on DESC NULLS LAST, t.created_at DESC)
      FROM learning.school_terms t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'max_marks', s.max_marks) ORDER BY s.position, s.name)
      FROM learning.school_subjects s WHERE s.tenant_id = p_tenant), '[]'::jsonb)
  );
END; $$;

CREATE OR REPLACE FUNCTION learning.school_save_class(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the class a name'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_classes (tenant_id, name, section, year_label, teacher)
    VALUES (p_tenant, trim(p_data->>'name'), nullif(trim(p_data->>'section'), ''), nullif(trim(p_data->>'year_label'), ''), nullif(trim(p_data->>'teacher'), ''))
    RETURNING id INTO v_id;
  ELSE
    UPDATE learning.school_classes SET name = trim(p_data->>'name'), section = nullif(trim(p_data->>'section'), ''),
      year_label = nullif(trim(p_data->>'year_label'), ''), teacher = nullif(trim(p_data->>'teacher'), ''),
      is_active = coalesce((p_data->>'is_active')::boolean, is_active)
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_class(p_tenant UUID, p_class UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c learning.school_classes;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO c FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('id', c.id, 'name', c.name, 'section', c.section, 'year_label', c.year_label, 'teacher', c.teacher, 'is_active', c.is_active,
    'can_admin', learning.school_role(p_tenant) IN ('owner', 'admin'),
    'students', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'email', k.email, 'phone', k.phone, 'roll_no', e.roll_no,
        'enrolled_on', e.enrolled_on, 'customer_id', k.customer_id, 'customer', (SELECT cu.name FROM accounting.customers cu WHERE cu.id = k.customer_id))
        ORDER BY e.roll_no NULLS LAST, k.name)
      FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id WHERE e.class_id = c.id AND k.tenant_id = p_tenant), '[]'::jsonb));
END; $$;

-- Adds a student: an existing contact (p_data.contact_id) or a new contact (source 'school: student')
CREATE OR REPLACE FUNCTION learning.school_enrol(p_tenant UUID, p_class UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_contact UUID := nullif(p_data->>'contact_id', '')::uuid;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_contact IS NULL THEN
    IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the student’s name'; END IF;
    INSERT INTO crm.contacts (tenant_id, name, email, phone, source)
    VALUES (p_tenant, trim(p_data->>'name'), nullif(trim(p_data->>'email'), ''), nullif(trim(p_data->>'phone'), ''), 'school: student')
    RETURNING id INTO v_contact;
  ELSIF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  INSERT INTO learning.school_enrolments (tenant_id, class_id, contact_id, roll_no)
  VALUES (p_tenant, p_class, v_contact, nullif(trim(p_data->>'roll_no'), ''))
  ON CONFLICT (class_id, contact_id) DO UPDATE SET roll_no = coalesce(EXCLUDED.roll_no, learning.school_enrolments.roll_no);
  RETURN v_contact;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_unenrol(p_tenant UUID, p_class UUID, p_contact UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  DELETE FROM learning.school_enrolments WHERE tenant_id = p_tenant AND class_id = p_class AND contact_id = p_contact;
END; $$;

-- Links a student to the accounting customer that pays their fees (subscriptions and invoices)
CREATE OR REPLACE FUNCTION learning.school_set_fee_account(p_tenant UUID, p_contact UUID, p_customer UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF p_customer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  UPDATE crm.contacts SET customer_id = p_customer WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_customers(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb);
END; $$;

CREATE OR REPLACE FUNCTION learning.school_register(p_tenant UUID, p_class UUID, p_day DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'roll_no', e.roll_no, 'status', a.status, 'note', a.note) ORDER BY e.roll_no NULLS LAST, k.name)
    FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id
    LEFT JOIN learning.school_attendance a ON a.class_id = e.class_id AND a.contact_id = e.contact_id AND a.day = p_day
    WHERE e.class_id = p_class AND e.tenant_id = p_tenant), '[]'::jsonb);
END; $$;

-- p_marks: [{contact_id, status, note}]. p_all_present fills every unmarked student as present.
CREATE OR REPLACE FUNCTION learning.school_mark_attendance(p_tenant UUID, p_class UUID, p_day DATE, p_marks JSONB DEFAULT '[]'::jsonb, p_all_present BOOLEAN DEFAULT false)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT := 0; m INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_day IS NULL OR p_day > current_date THEN RAISE EXCEPTION 'Attendance can’t be marked for a future day'; END IF;
  INSERT INTO learning.school_attendance (tenant_id, class_id, contact_id, day, status, note, marked_by)
  SELECT p_tenant, p_class, e.contact_id, p_day, x.status, nullif(trim(x.note), ''), auth.uid()
  FROM jsonb_to_recordset(coalesce(p_marks, '[]'::jsonb)) AS x(contact_id UUID, status TEXT, note TEXT)
  JOIN learning.school_enrolments e ON e.class_id = p_class AND e.contact_id = x.contact_id
  WHERE x.status IN ('present', 'absent', 'late', 'excused')
  ON CONFLICT (class_id, contact_id, day) DO UPDATE SET status = EXCLUDED.status, note = EXCLUDED.note, marked_by = EXCLUDED.marked_by, marked_at = now();
  GET DIAGNOSTICS n = ROW_COUNT;
  IF p_all_present THEN
    INSERT INTO learning.school_attendance (tenant_id, class_id, contact_id, day, status, marked_by)
    SELECT p_tenant, p_class, e.contact_id, p_day, 'present', auth.uid() FROM learning.school_enrolments e WHERE e.class_id = p_class
    ON CONFLICT (class_id, contact_id, day) DO NOTHING;
    GET DIAGNOSTICS m = ROW_COUNT; n := n + m;
  END IF;
  RETURN n;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_absence_report(p_tenant UUID, p_from DATE, p_to DATE, p_class UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(r ORDER BY (r->>'absent')::int DESC, r->>'name') FROM (
    SELECT jsonb_build_object('contact_id', k.id, 'name', k.name, 'class', c.name || coalesce(' ' || c.section, ''), 'class_id', c.id,
      'days', count(a.*), 'present', count(*) FILTER (WHERE a.status = 'present'), 'late', count(*) FILTER (WHERE a.status = 'late'),
      'absent', count(*) FILTER (WHERE a.status = 'absent'), 'excused', count(*) FILTER (WHERE a.status = 'excused'),
      'rate', CASE WHEN count(a.*) = 0 THEN NULL ELSE round(100.0 * count(*) FILTER (WHERE a.status IN ('present', 'late')) / count(a.*), 1) END,
      'absent_days', coalesce(jsonb_agg(a.day ORDER BY a.day) FILTER (WHERE a.status = 'absent'), '[]'::jsonb)) r
    FROM learning.school_enrolments e
    JOIN learning.school_classes c ON c.id = e.class_id
    JOIN crm.contacts k ON k.id = e.contact_id
    LEFT JOIN learning.school_attendance a ON a.class_id = e.class_id AND a.contact_id = e.contact_id AND a.day BETWEEN p_from AND p_to
    WHERE e.tenant_id = p_tenant AND (p_class IS NULL OR e.class_id = p_class)
    GROUP BY k.id, k.name, c.id, c.name, c.section) s), '[]'::jsonb);
END; $$;

CREATE OR REPLACE FUNCTION learning.school_save_term(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the term a name'; END IF;
  IF nullif(p_data->>'starts_on', '')::date > nullif(p_data->>'ends_on', '')::date THEN RAISE EXCEPTION 'The term ends before it starts'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_terms (tenant_id, name, starts_on, ends_on)
    VALUES (p_tenant, trim(p_data->>'name'), nullif(p_data->>'starts_on', '')::date, nullif(p_data->>'ends_on', '')::date) RETURNING id INTO v_id;
  ELSE
    UPDATE learning.school_terms SET name = trim(p_data->>'name'), starts_on = nullif(p_data->>'starts_on', '')::date, ends_on = nullif(p_data->>'ends_on', '')::date
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_save_subject(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the subject a name'; END IF;
  IF coalesce(nullif(p_data->>'max_marks', '')::numeric, 100) <= 0 THEN RAISE EXCEPTION 'Full marks must be more than zero'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO learning.school_subjects (tenant_id, name, max_marks, position)
    VALUES (p_tenant, trim(p_data->>'name'), coalesce(nullif(p_data->>'max_marks', '')::numeric, 100),
            (SELECT coalesce(max(position), 0) + 1 FROM learning.school_subjects WHERE tenant_id = p_tenant)) RETURNING id INTO v_id;
  ELSE
    UPDATE learning.school_subjects SET name = trim(p_data->>'name'), max_marks = coalesce(nullif(p_data->>'max_marks', '')::numeric, max_marks)
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION learning.school_marksheet(p_tenant UUID, p_class UUID, p_term UUID, p_subject UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_subjects WHERE id = p_subject AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', k.id, 'name', k.name, 'roll_no', e.roll_no, 'marks', m.marks, 'grade', m.grade, 'comment', m.comment) ORDER BY e.roll_no NULLS LAST, k.name)
    FROM learning.school_enrolments e JOIN crm.contacts k ON k.id = e.contact_id
    LEFT JOIN learning.school_marks m ON m.term_id = p_term AND m.subject_id = p_subject AND m.contact_id = e.contact_id
    WHERE e.class_id = p_class), '[]'::jsonb);
END; $$;

-- p_marks: [{contact_id, marks, grade, comment}]. A blank grade is worked out from the percentage.
CREATE OR REPLACE FUNCTION learning.school_save_marks(p_tenant UUID, p_class UUID, p_term UUID, p_subject UUID, p_marks JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_max NUMERIC; n INT;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT max_marks INTO v_max FROM learning.school_subjects WHERE id = p_subject AND tenant_id = p_tenant;
  IF v_max IS NULL OR NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant)
     OR NOT EXISTS (SELECT 1 FROM learning.school_classes WHERE id = p_class AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_to_recordset(coalesce(p_marks, '[]'::jsonb)) AS x(marks NUMERIC) WHERE x.marks < 0 OR x.marks > v_max) THEN
    RAISE EXCEPTION 'Marks must be between 0 and %', v_max;
  END IF;
  INSERT INTO learning.school_marks (tenant_id, term_id, subject_id, contact_id, class_id, marks, grade, comment, updated_by)
  SELECT p_tenant, p_term, p_subject, e.contact_id, p_class, x.marks,
         coalesce(nullif(trim(x.grade), ''), learning.school_grade(100 * x.marks / v_max)), nullif(trim(x.comment), ''), auth.uid()
  FROM jsonb_to_recordset(coalesce(p_marks, '[]'::jsonb)) AS x(contact_id UUID, marks NUMERIC, grade TEXT, comment TEXT)
  JOIN learning.school_enrolments e ON e.class_id = p_class AND e.contact_id = x.contact_id
  ON CONFLICT (term_id, subject_id, contact_id) DO UPDATE SET marks = EXCLUDED.marks, grade = EXCLUDED.grade, comment = EXCLUDED.comment,
    class_id = EXCLUDED.class_id, updated_by = EXCLUDED.updated_by, updated_at = now();
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END; $$;

-- Shared builder for a report card (staff page and parent link). Internal: not granted to anyone.
CREATE OR REPLACE FUNCTION learning.school_card_json(p_tenant UUID, p_contact UUID, p_term UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH t AS (SELECT * FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant),
  sub AS (
    SELECT s.name, s.max_marks, s.position, m.marks, m.grade, m.comment
    FROM learning.school_subjects s JOIN learning.school_marks m ON m.subject_id = s.id AND m.term_id = p_term AND m.contact_id = p_contact
    WHERE s.tenant_id = p_tenant),
  att AS (
    SELECT count(*) AS days, count(*) FILTER (WHERE a.status IN ('present', 'late')) AS present, count(*) FILTER (WHERE a.status = 'absent') AS absent
    FROM learning.school_attendance a, t
    WHERE a.tenant_id = p_tenant AND a.contact_id = p_contact
      AND a.day >= coalesce(t.starts_on, '-infinity'::date) AND a.day <= coalesce(t.ends_on, 'infinity'::date))
  SELECT jsonb_build_object(
    'term', (SELECT jsonb_build_object('id', id, 'name', name, 'starts_on', starts_on, 'ends_on', ends_on) FROM t),
    'subjects', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'max_marks', max_marks, 'marks', marks, 'grade', grade, 'comment', comment) ORDER BY position, name) FROM sub), '[]'::jsonb),
    'total', (SELECT sum(marks) FROM sub), 'out_of', (SELECT sum(max_marks) FROM sub WHERE marks IS NOT NULL),
    'percent', (SELECT round(100 * sum(marks) / nullif(sum(max_marks) FILTER (WHERE marks IS NOT NULL), 0), 1) FROM sub),
    'grade', (SELECT learning.school_grade(100 * sum(marks) / nullif(sum(max_marks) FILTER (WHERE marks IS NOT NULL), 0)) FROM sub),
    'attendance', (SELECT jsonb_build_object('days', days, 'present', present, 'absent', absent) FROM att));
$$;

CREATE OR REPLACE FUNCTION learning.school_report_card(p_tenant UUID, p_contact UUID, p_term UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE k crm.contacts;
BEGIN
  PERFORM learning.school_require_staff(p_tenant);
  SELECT * INTO k FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM learning.school_enrolments WHERE contact_id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.school_terms WHERE id = p_term AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN learning.school_card_json(p_tenant, p_contact, p_term) || jsonb_build_object(
    'school', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'student', jsonb_build_object('id', k.id, 'name', k.name),
    'classes', (SELECT jsonb_agg(c.name || coalesce(' ' || c.section, '') || coalesce(' · ' || e.roll_no, '')) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.contact_id = p_contact AND e.tenant_id = p_tenant),
    'teacher', (SELECT string_agg(DISTINCT c.teacher, ', ') FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.contact_id = p_contact AND e.tenant_id = p_tenant));
END; $$;

CREATE OR REPLACE FUNCTION learning.school_fee_balance(p_tenant UUID, p_contact UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN k.customer_id IS NULL THEN NULL ELSE jsonb_build_object(
    'account', (SELECT name FROM accounting.customers WHERE id = k.customer_id),
    'balance', coalesce((SELECT sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) FROM accounting.invoices i
                WHERE i.tenant_id = p_tenant AND i.customer_id = k.customer_id AND i.status IN ('sent', 'partial')), 0),
    'currency', (SELECT i.currency FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = k.customer_id ORDER BY i.created_at DESC LIMIT 1),
    'open_invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('number', i.invoice_number, 'due_date', i.due_date,
                'due', i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) ORDER BY i.due_date)
                FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = k.customer_id AND i.status IN ('sent', 'partial')), '[]'::jsonb),
    'plans', (SELECT count(*) FROM billing.subscriptions s WHERE s.tenant_id = p_tenant AND s.customer_id = k.customer_id AND s.status IN ('active', 'trialing', 'past_due'))
  ) END
  FROM crm.contacts k WHERE k.id = p_contact AND k.tenant_id = p_tenant;
$$;

CREATE OR REPLACE FUNCTION learning.school_guardians_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'contact_id', g.contact_id, 'name', k.name, 'email', k.email, 'phone', k.phone,
      'token', g.portal_token, 'views', g.views, 'last_viewed_at', g.last_viewed_at,
      'children', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', s.id, 'name', s.name) ORDER BY s.name)
         FROM learning.school_guardian_students gs JOIN crm.contacts s ON s.id = gs.contact_id WHERE gs.guardian_id = g.id), '[]'::jsonb)) ORDER BY k.name)
    FROM learning.school_guardians g JOIN crm.contacts k ON k.id = g.contact_id WHERE g.tenant_id = p_tenant), '[]'::jsonb);
END; $$;

-- p_data: {contact_id | name,email,phone, children: [contact ids]}
CREATE OR REPLACE FUNCTION learning.school_save_guardian(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_contact UUID := nullif(p_data->>'contact_id', '')::uuid; v_id UUID;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  IF v_contact IS NULL THEN
    IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the parent’s name'; END IF;
    INSERT INTO crm.contacts (tenant_id, name, email, phone, source)
    VALUES (p_tenant, trim(p_data->>'name'), nullif(trim(p_data->>'email'), ''), nullif(trim(p_data->>'phone'), ''), 'school: parent')
    RETURNING id INTO v_contact;
  ELSIF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(p_data->'children', '[]'::jsonb)) c
             WHERE NOT EXISTS (SELECT 1 FROM learning.school_enrolments e WHERE e.tenant_id = p_tenant AND e.contact_id = c::uuid)) THEN
    RAISE EXCEPTION 'Pick children who are enrolled in a class';
  END IF;
  INSERT INTO learning.school_guardians (tenant_id, contact_id, portal_token, created_by)
  VALUES (p_tenant, v_contact, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''), auth.uid())
  ON CONFLICT (tenant_id, contact_id) DO UPDATE SET contact_id = EXCLUDED.contact_id
  RETURNING id INTO v_id;
  DELETE FROM learning.school_guardian_students WHERE guardian_id = v_id;
  INSERT INTO learning.school_guardian_students (tenant_id, guardian_id, contact_id)
  SELECT DISTINCT p_tenant, v_id, c::uuid FROM jsonb_array_elements_text(coalesce(p_data->'children', '[]'::jsonb)) c;
  RETURN v_id;
END; $$;

-- p_off true switches the link off; otherwise a new link replaces the old one
CREATE OR REPLACE FUNCTION learning.school_guardian_link(p_tenant UUID, p_guardian UUID, p_off BOOLEAN DEFAULT false)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_token TEXT := CASE WHEN p_off THEN NULL ELSE replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '') END;
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  UPDATE learning.school_guardians SET portal_token = v_token WHERE id = p_guardian AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_token;
END; $$;

-- Public: the parent's private link. Shows only that parent's own children.
CREATE OR REPLACE FUNCTION learning.portal_guardian(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g learning.school_guardians;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO g FROM learning.school_guardians WHERE portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  UPDATE learning.school_guardians SET views = views + 1, last_viewed_at = now() WHERE id = g.id;
  RETURN jsonb_build_object(
    'school', (SELECT name FROM public.tenants WHERE id = g.tenant_id),
    'parent', (SELECT name FROM crm.contacts WHERE id = g.contact_id),
    'children', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'name', s.name,
        'classes', (SELECT jsonb_agg(c.name || coalesce(' ' || c.section, '')) FROM learning.school_enrolments e JOIN learning.school_classes c ON c.id = e.class_id WHERE e.contact_id = s.id),
        'attendance', (SELECT jsonb_build_object('days', count(*), 'present', count(*) FILTER (WHERE a.status IN ('present', 'late')),
             'absent', count(*) FILTER (WHERE a.status = 'absent'), 'late', count(*) FILTER (WHERE a.status = 'late'),
             'recent_absences', coalesce(jsonb_agg(a.day ORDER BY a.day DESC) FILTER (WHERE a.status = 'absent'), '[]'::jsonb))
           FROM learning.school_attendance a WHERE a.contact_id = s.id AND a.tenant_id = g.tenant_id AND a.day >= current_date - 90),
        'report_cards', coalesce((SELECT jsonb_agg(learning.school_card_json(g.tenant_id, s.id, t.id) ORDER BY t.starts_on DESC NULLS LAST)
           FROM learning.school_terms t WHERE t.tenant_id = g.tenant_id AND EXISTS (SELECT 1 FROM learning.school_marks m WHERE m.term_id = t.id AND m.contact_id = s.id)), '[]'::jsonb),
        'fees', learning.school_fee_balance(g.tenant_id, s.id)) ORDER BY s.name)
      FROM learning.school_guardian_students gs JOIN crm.contacts s ON s.id = gs.contact_id AND s.tenant_id = g.tenant_id WHERE gs.guardian_id = g.id), '[]'::jsonb));
END; $$;

-- Staff see the same fee figure on the class page
CREATE OR REPLACE FUNCTION learning.school_student_fees(p_tenant UUID, p_contact UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM learning.school_require_admin(p_tenant);
  RETURN learning.school_fee_balance(p_tenant, p_contact);
END; $$;

-- ---------------------------------------------------------------- funds and grants (accounting)
CREATE TABLE IF NOT EXISTS accounting.funds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'restricted' CHECK (kind IN ('restricted', 'unrestricted')),
  purpose TEXT,
  donor TEXT,
  cost_center_id UUID NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id),
  UNIQUE (cost_center_id),
  FOREIGN KEY (tenant_id, cost_center_id) REFERENCES accounting.cost_centers(tenant_id, id)
);

CREATE TABLE IF NOT EXISTS accounting.grants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  fund_id UUID NOT NULL,
  name TEXT NOT NULL,
  funder TEXT,
  reference TEXT,
  awarded NUMERIC NOT NULL DEFAULT 0 CHECK (awarded >= 0),
  starts_on DATE,
  ends_on DATE,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id),
  FOREIGN KEY (tenant_id, fund_id) REFERENCES accounting.funds(tenant_id, id)
);

CREATE TABLE IF NOT EXISTS accounting.grant_budget_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  grant_id UUID NOT NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  label TEXT,
  budget NUMERIC NOT NULL DEFAULT 0 CHECK (budget >= 0),
  position INT NOT NULL DEFAULT 0,
  FOREIGN KEY (tenant_id, grant_id) REFERENCES accounting.grants(tenant_id, id) ON DELETE CASCADE,
  UNIQUE (grant_id, account_id)
);

DO $$ DECLARE t TEXT; BEGIN
  FOREACH t IN ARRAY ARRAY['funds','grants','grant_budget_lines'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Which entries were moved onto a fund, and by which moving entry
CREATE TABLE IF NOT EXISTS accounting.fund_tags (
  entry_id UUID PRIMARY KEY REFERENCES accounting.journal_entries(id),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  move_entry_id UUID NOT NULL UNIQUE REFERENCES accounting.journal_entries(id),
  fund_id UUID NOT NULL REFERENCES accounting.funds(id),
  tagged_by UUID,
  tagged_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE accounting.fund_tags ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.fund_tags FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION accounting.fund_require_read(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
END; $$;

CREATE OR REPLACE FUNCTION accounting.fund_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid; v_cc UUID; v_code TEXT; n INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the fund a name'; END IF;
  IF coalesce(p_data->>'kind', 'restricted') NOT IN ('restricted', 'unrestricted') THEN RAISE EXCEPTION 'Pick restricted or unrestricted'; END IF;
  IF v_id IS NULL THEN
    LOOP
      n := n + 1;
      v_code := 'FUND-' || lpad(((SELECT count(*) FROM accounting.funds WHERE tenant_id = p_tenant) + n)::text, 3, '0');
      EXIT WHEN NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE tenant_id = p_tenant AND code = v_code);
    END LOOP;
    INSERT INTO accounting.cost_centers (tenant_id, code, name) VALUES (p_tenant, v_code, 'Fund: ' || trim(p_data->>'name')) RETURNING id INTO v_cc;
    INSERT INTO accounting.funds (tenant_id, name, kind, purpose, donor, cost_center_id, created_by)
    VALUES (p_tenant, trim(p_data->>'name'), coalesce(p_data->>'kind', 'restricted'), nullif(trim(p_data->>'purpose'), ''), nullif(trim(p_data->>'donor'), ''), v_cc, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.funds SET name = trim(p_data->>'name'), kind = coalesce(p_data->>'kind', kind), purpose = nullif(trim(p_data->>'purpose'), ''),
      donor = nullif(trim(p_data->>'donor'), ''), is_active = coalesce((p_data->>'is_active')::boolean, is_active)
    WHERE id = v_id AND tenant_id = p_tenant RETURNING cost_center_id INTO v_cc;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    UPDATE accounting.cost_centers SET name = 'Fund: ' || trim(p_data->>'name') WHERE id = v_cc;
  END IF;
  RETURN v_id;
END; $$;

-- Income = revenue credits less debits; costs = expense debits less credits; balance carries forward.
CREATE OR REPLACE FUNCTION accounting.fund_report(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'funds', coalesce((SELECT jsonb_agg(row_to_json(r)::jsonb ORDER BY r.kind, r.name) FROM (
      SELECT f.id, f.name, f.kind, f.purpose, f.donor, f.is_active, cc.code,
        coalesce(sum(CASE WHEN e.entry_date < p_from AND a.type = 'revenue' THEN l.credit - l.debit WHEN e.entry_date < p_from AND a.type = 'expense' THEN l.credit - l.debit END), 0) AS opening,
        coalesce(sum(l.credit - l.debit) FILTER (WHERE e.entry_date BETWEEN p_from AND p_to AND a.type = 'revenue'), 0) AS income,
        coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date BETWEEN p_from AND p_to AND a.type = 'expense'), 0) AS costs,
        coalesce(sum(l.credit - l.debit) FILTER (WHERE e.entry_date <= p_to AND a.type IN ('revenue', 'expense')), 0) AS closing,
        (SELECT count(*) FROM accounting.grants g WHERE g.fund_id = f.id) AS grants
      FROM accounting.funds f JOIN accounting.cost_centers cc ON cc.id = f.cost_center_id
      LEFT JOIN accounting.journal_lines l ON l.tenant_id = p_tenant AND l.cost_center_id = f.cost_center_id
      LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
      LEFT JOIN accounting.accounts a ON a.id = l.account_id
      WHERE f.tenant_id = p_tenant GROUP BY f.id, cc.code) r), '[]'::jsonb),
    'untagged', (SELECT jsonb_build_object(
        'income', coalesce(sum(l.credit - l.debit) FILTER (WHERE a.type = 'revenue'), 0),
        'costs', coalesce(sum(l.debit - l.credit) FILTER (WHERE a.type = 'expense'), 0))
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.tenant_id = p_tenant AND l.cost_center_id IS NULL AND e.entry_date BETWEEN p_from AND p_to));
END; $$;

-- Recent entries with income or cost lines not yet tagged to any cost center or fund.
-- Entries already moved to a fund (and the moving entries themselves) are left out.
CREATE OR REPLACE FUNCTION accounting.fund_untagged(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(row_to_json(r)::jsonb ORDER BY r.entry_date DESC, r.entry_number DESC) FROM (
    SELECT e.id, e.entry_number, e.entry_date, e.memo, e.source_type,
      sum(l.credit - l.debit) FILTER (WHERE a.type = 'revenue') AS income,
      sum(l.debit - l.credit) FILTER (WHERE a.type = 'expense') AS costs,
      string_agg(DISTINCT a.name, ', ') AS accounts
    FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id JOIN accounting.accounts a ON a.id = l.account_id
    WHERE e.tenant_id = p_tenant AND e.entry_date BETWEEN p_from AND p_to AND l.cost_center_id IS NULL AND a.type IN ('revenue', 'expense')
      AND e.reversal_of IS NULL
      AND NOT EXISTS (SELECT 1 FROM accounting.fund_tags x WHERE x.entry_id = e.id OR x.move_entry_id = e.id)
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries x WHERE x.tenant_id = p_tenant AND x.reversal_of = e.id)
    GROUP BY e.id LIMIT 200) r), '[]'::jsonb);
END; $$;

-- Posted journals can't be edited, so tagging posts a small moving entry on the same date: each untagged
-- income or cost line is reversed without a fund and posted again on the fund, account by account.
-- It nets to zero on every account, so profit, balances and the original entry stay exactly as they were.
CREATE OR REPLACE FUNCTION accounting.fund_tag_entry(p_tenant UUID, p_entry UUID, p_fund UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_cc UUID; v_fund TEXT; e accounting.journal_entries; v_lines JSONB; v_move UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT cost_center_id, name INTO v_cc, v_fund FROM accounting.funds WHERE id = p_fund AND tenant_id = p_tenant AND is_active;
  IF v_cc IS NULL THEN RAISE EXCEPTION 'Pick an active fund'; END IF;
  SELECT * INTO e FROM accounting.journal_entries WHERE id = p_entry AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.fund_tags WHERE entry_id = p_entry OR move_entry_id = p_entry) THEN
    RAISE EXCEPTION 'This entry is already tagged to a fund';
  END IF;
  SELECT jsonb_agg(x) INTO v_lines FROM (
    SELECT jsonb_build_object('account_id', l.account_id, 'debit', sum(l.credit), 'credit', sum(l.debit)) AS x
      FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.entry_id = p_entry AND l.cost_center_id IS NULL AND a.type IN ('revenue', 'expense') GROUP BY l.account_id
    UNION ALL
    SELECT jsonb_build_object('account_id', l.account_id, 'debit', sum(l.debit), 'credit', sum(l.credit), 'cost_center_id', v_cc)
      FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.entry_id = p_entry AND l.cost_center_id IS NULL AND a.type IN ('revenue', 'expense') GROUP BY l.account_id) s;
  IF v_lines IS NULL THEN RAISE EXCEPTION 'This entry has no untagged income or costs'; END IF;
  v_move := accounting.insert_entry(p_tenant, e.entry_date, 'Tag entry ' || e.entry_number || ' to fund ' || v_fund, 'manual', NULL, NULL, v_lines);
  INSERT INTO accounting.fund_tags (tenant_id, entry_id, move_entry_id, fund_id, tagged_by) VALUES (p_tenant, p_entry, v_move, p_fund, auth.uid());
  RETURN v_move;
END; $$;

CREATE OR REPLACE FUNCTION accounting.grants_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'expense' AND is_active), '[]'::jsonb),
    'grants', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'funder', g.funder, 'reference', g.reference, 'awarded', g.awarded,
        'starts_on', g.starts_on, 'ends_on', g.ends_on, 'status', g.status, 'notes', g.notes, 'fund_id', g.fund_id, 'fund', f.name,
        'budget', (SELECT coalesce(sum(budget), 0) FROM accounting.grant_budget_lines b WHERE b.grant_id = g.id),
        'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', b.account_id, 'label', b.label, 'budget', b.budget) ORDER BY b.position) FROM accounting.grant_budget_lines b WHERE b.grant_id = g.id), '[]'::jsonb),
        'spent', (SELECT coalesce(sum(l.debit - l.credit), 0) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
                  WHERE l.tenant_id = p_tenant AND l.cost_center_id = f.cost_center_id AND a.type = 'expense'
                    AND e.entry_date >= coalesce(g.starts_on, '-infinity'::date) AND e.entry_date <= coalesce(g.ends_on, 'infinity'::date)))
      ORDER BY g.status, g.ends_on NULLS LAST) FROM accounting.grants g JOIN accounting.funds f ON f.id = g.fund_id WHERE g.tenant_id = p_tenant), '[]'::jsonb));
END; $$;

-- p_data: {id?, fund_id, name, funder, reference, awarded, starts_on, ends_on, status, notes, lines: [{account_id, label, budget}]}
CREATE OR REPLACE FUNCTION accounting.grant_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the grant a name'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = nullif(p_data->>'fund_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick the fund this grant pays into'; END IF;
  IF nullif(p_data->>'starts_on', '')::date > nullif(p_data->>'ends_on', '')::date THEN RAISE EXCEPTION 'The grant ends before it starts'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_to_recordset(coalesce(p_data->'lines', '[]'::jsonb)) x(account_id UUID)
             WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = x.account_id AND a.tenant_id = p_tenant AND a.type = 'expense')) THEN
    RAISE EXCEPTION 'Budget lines must use expense accounts';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.grants (tenant_id, fund_id, name, funder, reference, awarded, starts_on, ends_on, notes, created_by)
    VALUES (p_tenant, (p_data->>'fund_id')::uuid, trim(p_data->>'name'), nullif(trim(p_data->>'funder'), ''), nullif(trim(p_data->>'reference'), ''),
      coalesce(nullif(p_data->>'awarded', '')::numeric, 0), nullif(p_data->>'starts_on', '')::date, nullif(p_data->>'ends_on', '')::date, nullif(trim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.grants SET fund_id = (p_data->>'fund_id')::uuid, name = trim(p_data->>'name'), funder = nullif(trim(p_data->>'funder'), ''),
      reference = nullif(trim(p_data->>'reference'), ''), awarded = coalesce(nullif(p_data->>'awarded', '')::numeric, 0),
      starts_on = nullif(p_data->>'starts_on', '')::date, ends_on = nullif(p_data->>'ends_on', '')::date,
      status = coalesce(nullif(p_data->>'status', ''), status), notes = nullif(trim(p_data->>'notes'), '')
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  IF p_data ? 'lines' THEN
    DELETE FROM accounting.grant_budget_lines WHERE grant_id = v_id;
    INSERT INTO accounting.grant_budget_lines (tenant_id, grant_id, account_id, label, budget, position)
    SELECT p_tenant, v_id, (x.l->>'account_id')::uuid, min(nullif(trim(x.l->>'label'), '')), sum(coalesce(nullif(x.l->>'budget', '')::numeric, 0)), min(x.ord)
    FROM jsonb_array_elements(p_data->'lines') WITH ORDINALITY AS x(l, ord)
    GROUP BY (x.l->>'account_id')::uuid;
  END IF;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION accounting.grant_report(p_tenant UUID, p_grant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g accounting.grants; f accounting.funds;
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  SELECT * INTO g FROM accounting.grants WHERE id = p_grant AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO f FROM accounting.funds WHERE id = g.fund_id;
  RETURN (WITH spend AS (
      SELECT l.account_id, sum(l.debit - l.credit) AS spent
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.tenant_id = p_tenant AND l.cost_center_id = f.cost_center_id AND a.type = 'expense'
        AND e.entry_date >= coalesce(g.starts_on, '-infinity'::date) AND e.entry_date <= coalesce(g.ends_on, 'infinity'::date)
      GROUP BY l.account_id),
    income AS (
      SELECT coalesce(sum(l.credit - l.debit), 0) AS received
      FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
      WHERE l.tenant_id = p_tenant AND l.cost_center_id = f.cost_center_id AND a.type = 'revenue'
        AND e.entry_date >= coalesce(g.starts_on, '-infinity'::date) AND e.entry_date <= coalesce(g.ends_on, 'infinity'::date))
    SELECT jsonb_build_object(
      'organisation', (SELECT name FROM public.tenants WHERE id = p_tenant),
      'grant', jsonb_build_object('id', g.id, 'name', g.name, 'funder', g.funder, 'reference', g.reference, 'awarded', g.awarded, 'starts_on', g.starts_on,
               'ends_on', g.ends_on, 'status', g.status, 'notes', g.notes),
      'fund', jsonb_build_object('name', f.name, 'kind', f.kind),
      'received', (SELECT received FROM income),
      'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('account', a.code || ' ' || a.name, 'label', b.label, 'budget', b.budget,
                  'spent', coalesce(s.spent, 0), 'remaining', b.budget - coalesce(s.spent, 0)) ORDER BY b.position)
                FROM accounting.grant_budget_lines b JOIN accounting.accounts a ON a.id = b.account_id LEFT JOIN spend s ON s.account_id = b.account_id WHERE b.grant_id = g.id), '[]'::jsonb),
      'unbudgeted', coalesce((SELECT jsonb_agg(jsonb_build_object('account', a.code || ' ' || a.name, 'spent', s.spent) ORDER BY a.code)
                FROM spend s JOIN accounting.accounts a ON a.id = s.account_id
                WHERE NOT EXISTS (SELECT 1 FROM accounting.grant_budget_lines b WHERE b.grant_id = g.id AND b.account_id = s.account_id)), '[]'::jsonb),
      'budget', (SELECT coalesce(sum(budget), 0) FROM accounting.grant_budget_lines WHERE grant_id = g.id),
      'spent', (SELECT coalesce(sum(spent), 0) FROM spend)));
END; $$;

-- ---------------------------------------------------------------- grants
DO $$ DECLARE r RECORD; BEGIN
  FOR r IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'learning' AND (p.proname LIKE 'school\_%' OR p.proname = 'portal_guardian'))
       OR (n.nspname = 'accounting' AND (p.proname LIKE 'fund\_%' OR p.proname LIKE 'grant\_%' OR p.proname = 'grants_list')) LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', r.sig);
    IF r.proname NOT IN ('school_card_json', 'school_fee_balance', 'school_role', 'school_grade') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.sig);
    END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION learning.school_card_json(UUID, UUID, UUID) FROM authenticated;
REVOKE ALL ON FUNCTION learning.school_fee_balance(UUID, UUID) FROM authenticated;
GRANT EXECUTE ON FUNCTION learning.portal_guardian(TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
