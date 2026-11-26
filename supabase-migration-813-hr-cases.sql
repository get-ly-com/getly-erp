-- 813: Grievance and disciplinary cases in HR (/saas/hr/cases), following a fair process as in the ACAS code.
-- A case is a grievance, disciplinary, capability, absence or appeal about one employee (hr.employees). It has an
-- investigator and a hearing manager (different people, the save warns when they are the same), an optional suspension,
-- dated stages (raised, investigation, invitation, hearing, outcome, appeal), an outcome with a warning expiry and an
-- appeal deadline, and a confidential notes thread.
-- Who sees a case: owners and admins (or anyone Access lets manage HR) see every case; the investigator and the hearing
-- manager see the cases they are on. An employee sees only the grievances about themselves (and appeals they raised),
-- in a simple view without stage notes or the confidential notes, and can raise a grievance themselves.
-- Tables are read only through these functions; RLS is on and the tables are not granted to anyone.

CREATE TABLE IF NOT EXISTS hr.cases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  case_type text NOT NULL CHECK (case_type IN ('grievance', 'disciplinary', 'capability', 'absence', 'appeal')),
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  allegation text NOT NULL CHECK (length(btrim(allegation)) BETWEEN 1 AND 10000),
  category text CHECK (category IS NULL OR length(category) <= 120),
  raised_on date NOT NULL DEFAULT current_date,
  self_raised boolean NOT NULL DEFAULT false,
  investigator_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  hearing_manager_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  suspended boolean NOT NULL DEFAULT false,
  suspended_from date,
  suspended_to date,
  hearing_on date,
  outcome text CHECK (outcome IS NULL OR outcome IN ('no_action', 'informal_warning', 'first_written', 'final_written', 'dismissal',
    'upheld', 'partly_upheld', 'not_upheld')),
  outcome_on date,
  outcome_summary text CHECK (outcome_summary IS NULL OR length(outcome_summary) <= 10000),
  warning_expires_on date,
  appeal_deadline date,
  appeal_of uuid REFERENCES hr.cases(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_on date,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (NOT suspended OR suspended_from IS NOT NULL),
  CHECK (suspended_to IS NULL OR suspended_from IS NULL OR suspended_to >= suspended_from)
);
CREATE INDEX IF NOT EXISTS cases_tenant_idx ON hr.cases (tenant_id, status, raised_on DESC);
CREATE INDEX IF NOT EXISTS cases_employee_idx ON hr.cases (employee_id);
CREATE INDEX IF NOT EXISTS cases_investigator_idx ON hr.cases (investigator_id);
CREATE INDEX IF NOT EXISTS cases_hearing_manager_idx ON hr.cases (hearing_manager_id);
CREATE INDEX IF NOT EXISTS cases_appeal_of_idx ON hr.cases (appeal_of);

CREATE TABLE IF NOT EXISTS hr.case_stages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  case_id uuid NOT NULL REFERENCES hr.cases(id) ON DELETE CASCADE,
  stage text NOT NULL CHECK (stage IN ('raised', 'investigation', 'invitation', 'hearing', 'outcome', 'appeal')),
  stage_on date NOT NULL,
  hearing_on date,                 -- invitation: the hearing date the invitation is for
  short_notice_agreed boolean NOT NULL DEFAULT false,
  companion_attended boolean,      -- hearing: did a companion (colleague or union rep) attend
  companion_name text CHECK (companion_name IS NULL OR length(companion_name) <= 200),
  notes text CHECK (notes IS NULL OR length(notes) <= 10000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS case_stages_case_idx ON hr.case_stages (case_id, stage_on);

CREATE TABLE IF NOT EXISTS hr.case_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  case_id uuid NOT NULL REFERENCES hr.cases(id) ON DELETE CASCADE,
  body text NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 10000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS case_notes_case_idx ON hr.case_notes (case_id, created_at);

ALTER TABLE hr.cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.case_stages ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.case_notes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.cases, hr.case_stages, hr.case_notes FROM anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------------

-- The caller's employee record in this workspace
CREATE OR REPLACE FUNCTION hr.case_me(p_tenant uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
$$;

-- HR managers: owners, admins, or anyone Access lets manage HR
CREATE OR REPLACE FUNCTION hr.case_admin(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant)
    OR (access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow');
$$;

CREATE OR REPLACE FUNCTION hr.case_require_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
END $$;

-- How the caller sees one case: 'admin', 'panel' (investigator or hearing manager), 'self' (their own grievance) or null
CREATE OR REPLACE FUNCTION hr.case_role(p_tenant uuid, c hr.cases)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me uuid;
BEGIN
  IF c.id IS NULL OR c.tenant_id <> p_tenant THEN RETURN NULL; END IF;
  IF hr.case_admin(p_tenant) THEN RETURN 'admin'; END IF;
  v_me := hr.case_me(p_tenant);
  IF v_me IS NULL THEN RETURN NULL; END IF;
  IF v_me IN (c.investigator_id, c.hearing_manager_id) AND v_me <> c.employee_id THEN RETURN 'panel'; END IF;
  IF c.employee_id = v_me AND (c.case_type = 'grievance' OR (c.case_type = 'appeal' AND c.self_raised)) THEN RETURN 'self'; END IF;
  RETURN NULL;
END $$;

-- A date n working days (Monday to Friday) after p_from
CREATE OR REPLACE FUNCTION hr.case_add_working_days(p_from date, p_days int)
RETURNS date LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE d date := p_from; n int := 0;
BEGIN
  WHILE n < p_days LOOP
    d := d + 1;
    IF extract(isodow FROM d) < 6 THEN n := n + 1; END IF;
  END LOOP;
  RETURN d;
END $$;

CREATE OR REPLACE FUNCTION hr.case_stage_order(p_stage text)
RETURNS int LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT array_position(ARRAY['raised', 'investigation', 'invitation', 'hearing', 'outcome', 'appeal'], p_stage);
$$;

CREATE OR REPLACE FUNCTION hr.case_outcome_word(p_outcome text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_outcome WHEN 'no_action' THEN 'No action' WHEN 'informal_warning' THEN 'Informal warning'
    WHEN 'first_written' THEN 'First written warning' WHEN 'final_written' THEN 'Final written warning' WHEN 'dismissal' THEN 'Dismissal'
    WHEN 'upheld' THEN 'Upheld' WHEN 'partly_upheld' THEN 'Partly upheld' WHEN 'not_upheld' THEN 'Not upheld' END;
$$;

-- Keeps the case's hearing date in step with its stages: the hearing held, else the hearing invited to
CREATE OR REPLACE FUNCTION hr.case_sync(p_case uuid)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  UPDATE hr.cases c SET updated_at = now(), hearing_on = coalesce(
      (SELECT max(s.stage_on) FROM hr.case_stages s WHERE s.case_id = c.id AND s.stage = 'hearing'),
      (SELECT s.hearing_on FROM hr.case_stages s WHERE s.case_id = c.id AND s.stage = 'invitation' ORDER BY s.stage_on DESC, s.created_at DESC LIMIT 1))
  WHERE c.id = p_case;
$$;

-- One case as JSON for the caller's view. The 'self' view leaves out the people on the panel and anything internal.
CREATE OR REPLACE FUNCTION hr.case_json(c hr.cases, p_role text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH x AS (
    SELECT (SELECT s.stage FROM hr.case_stages s WHERE s.case_id = c.id
              ORDER BY s.stage_on DESC, hr.case_stage_order(s.stage) DESC, s.created_at DESC LIMIT 1) AS stage,
           EXISTS (SELECT 1 FROM hr.case_stages s WHERE s.case_id = c.id AND s.stage = 'appeal')
             OR EXISTS (SELECT 1 FROM hr.cases a WHERE a.appeal_of = c.id) AS appealed,
           (SELECT a.number FROM hr.cases a WHERE a.id = c.appeal_of) AS appeal_of_number
  )
  SELECT CASE WHEN p_role = 'self' THEN jsonb_build_object(
      'id', c.id, 'number', c.number, 'case_type', c.case_type, 'allegation', c.allegation, 'category', c.category,
      'raised_on', c.raised_on, 'self_raised', c.self_raised, 'hearing_on', c.hearing_on, 'outcome', c.outcome, 'outcome_on', c.outcome_on,
      'outcome_summary', c.outcome_summary, 'appeal_deadline', c.appeal_deadline, 'appeal_of', c.appeal_of, 'appeal_of_number', x.appeal_of_number,
      'status', c.status, 'closed_on', c.closed_on, 'stage', x.stage, 'appealed', x.appealed, 'my_role', 'self',
      'employee_id', c.employee_id, 'employee', hr.person_name(c.employee_id))
    ELSE jsonb_build_object(
      'id', c.id, 'number', c.number, 'case_type', c.case_type, 'employee_id', c.employee_id, 'employee', hr.person_name(c.employee_id),
      'job_title', (SELECT e.job_title FROM hr.employees e WHERE e.id = c.employee_id),
      'allegation', c.allegation, 'category', c.category, 'raised_on', c.raised_on, 'self_raised', c.self_raised,
      'investigator_id', c.investigator_id, 'investigator', hr.person_name(c.investigator_id),
      'hearing_manager_id', c.hearing_manager_id, 'hearing_manager', hr.person_name(c.hearing_manager_id),
      'suspended', c.suspended, 'suspended_from', c.suspended_from, 'suspended_to', c.suspended_to, 'hearing_on', c.hearing_on,
      'outcome', c.outcome, 'outcome_on', c.outcome_on, 'outcome_summary', c.outcome_summary, 'warning_expires_on', c.warning_expires_on,
      'appeal_deadline', c.appeal_deadline, 'appeal_of', c.appeal_of, 'appeal_of_number', x.appeal_of_number,
      'status', c.status, 'closed_on', c.closed_on, 'stage', x.stage, 'appealed', x.appealed, 'my_role', p_role,
      'updated_at', c.updated_at)
  END FROM x;
$$;

-- Read --------------------------------------------------------------------------------------------------------------

-- The cases page: the caller's view, the cases they may see, and (for HR) the people list to pick from
CREATE OR REPLACE FUNCTION hr.cases_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean; v_me uuid; v_rows jsonb; v_panel boolean;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  v_admin := hr.case_admin(p_tenant);
  v_me := hr.case_me(p_tenant);
  SELECT coalesce(jsonb_agg(j ORDER BY (j->>'status') = 'closed', (j->>'raised_on') DESC, (j->>'number')::int DESC), '[]'::jsonb) INTO v_rows
    FROM (SELECT hr.case_json(c, r.role) AS j FROM hr.cases c CROSS JOIN LATERAL (SELECT hr.case_role(p_tenant, c) AS role) r
          WHERE c.tenant_id = p_tenant AND r.role IS NOT NULL) q;
  v_panel := NOT v_admin AND v_me IS NOT NULL AND EXISTS (SELECT 1 FROM hr.cases c WHERE c.tenant_id = p_tenant
    AND v_me IN (c.investigator_id, c.hearing_manager_id) AND c.employee_id <> v_me);
  RETURN jsonb_build_object(
    'role', CASE WHEN v_admin THEN 'admin' WHEN v_panel THEN 'panel' ELSE 'staff' END,
    'me', v_me, 'today', current_date, 'min_notice_days', 2,
    'cases', v_rows,
    'people', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id),
        'job_title', e.job_title, 'employee_number', e.employee_number, 'has_login', e.user_id IS NOT NULL, 'is_me', e.id = v_me,
        'active', e.end_date IS NULL OR e.end_date >= current_date)
      ORDER BY (e.end_date IS NOT NULL AND e.end_date < current_date), e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END);
END $$;

-- One case with its stage timeline and notes, shaped for the caller's view
CREATE OR REPLACE FUNCTION hr.get_case(p_tenant uuid, p_case uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.cases; v_role text; v_me uuid;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  SELECT * INTO c FROM hr.cases WHERE id = p_case AND tenant_id = p_tenant;
  v_role := hr.case_role(p_tenant, c);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That case was not found'; END IF;
  v_me := hr.case_me(p_tenant);
  RETURN hr.case_json(c, v_role) || jsonb_build_object(
    'stages', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'stage', s.stage, 'stage_on', s.stage_on, 'hearing_on', s.hearing_on,
        'companion_attended', CASE WHEN v_role = 'self' THEN NULL ELSE s.companion_attended END,
        'companion_name', CASE WHEN v_role = 'self' THEN NULL ELSE s.companion_name END,
        'short_notice_agreed', CASE WHEN v_role = 'self' THEN NULL ELSE s.short_notice_agreed END,
        'notes', CASE WHEN v_role = 'self' THEN NULL ELSE s.notes END,
        'by', CASE WHEN v_role = 'self' THEN NULL ELSE hr.member_name(s.created_by) END, 'created_at', s.created_at)
      ORDER BY s.stage_on, hr.case_stage_order(s.stage), s.created_at)
      FROM hr.case_stages s WHERE s.case_id = c.id), '[]'::jsonb),
    'notes', CASE WHEN v_role = 'self' THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'body', n.body,
        'by', hr.member_name(n.created_by), 'mine', n.created_by = auth.uid(), 'created_at', n.created_at) ORDER BY n.created_at)
      FROM hr.case_notes n WHERE n.case_id = c.id), '[]'::jsonb) END,
    'can', jsonb_build_object(
      'edit', v_role = 'admin', 'delete', v_role = 'admin',
      'stage', v_role IN ('admin', 'panel'), 'note', v_role IN ('admin', 'panel'),
      'outcome', v_role = 'admin' OR (v_role = 'panel' AND v_me = c.hearing_manager_id),
      'appeal', v_role = 'self' AND c.case_type = 'grievance' AND c.outcome IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM hr.cases a WHERE a.appeal_of = c.id)
        AND NOT EXISTS (SELECT 1 FROM hr.case_stages s WHERE s.case_id = c.id AND s.stage = 'appeal')));
END $$;

-- Write -------------------------------------------------------------------------------------------------------------

-- Open or change a case (HR only). Returns the id, number and warnings about fairness.
CREATE OR REPLACE FUNCTION hr.case_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c hr.cases; v_id uuid := p_id; v_number int; v_warn text[] := '{}';
  v_type text := coalesce(nullif(p_data->>'case_type', ''), 'disciplinary');
  v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
  v_inv uuid := nullif(p_data->>'investigator_id', '')::uuid;
  v_hm uuid := nullif(p_data->>'hearing_manager_id', '')::uuid;
  v_allegation text := btrim(coalesce(p_data->>'allegation', ''));
  v_category text := nullif(btrim(coalesce(p_data->>'category', '')), '');
  v_raised date := coalesce(nullif(p_data->>'raised_on', '')::date, current_date);
  v_susp boolean := coalesce((p_data->>'suspended')::boolean, false);
  v_sfrom date := nullif(p_data->>'suspended_from', '')::date;
  v_sto date := nullif(p_data->>'suspended_to', '')::date;
  v_status text := coalesce(nullif(p_data->>'status', ''), 'open');
  v_appeal_of uuid := nullif(p_data->>'appeal_of', '')::uuid;
  o hr.cases;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.case_admin(p_tenant), 'Only HR managers and admins can open or change a case');
  IF v_id IS NOT NULL THEN
    SELECT * INTO c FROM hr.cases WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF c.id IS NULL THEN RAISE EXCEPTION 'That case was not found'; END IF;
  END IF;
  IF v_type NOT IN ('grievance', 'disciplinary', 'capability', 'absence', 'appeal') THEN RAISE EXCEPTION 'Choose a case type'; END IF;
  IF v_emp IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the employee'; END IF;
  IF v_allegation = '' THEN RAISE EXCEPTION 'Describe the allegation or complaint'; END IF;
  IF v_raised > current_date THEN RAISE EXCEPTION 'The date raised cannot be in the future'; END IF;
  IF v_inv IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_inv AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the investigator from the employee list'; END IF;
  IF v_hm IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_hm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the hearing manager from the employee list'; END IF;
  IF v_status NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Status must be open or closed'; END IF;
  IF v_susp THEN
    IF v_sfrom IS NULL THEN RAISE EXCEPTION 'Enter the date the suspension started'; END IF;
    IF v_sto IS NOT NULL AND v_sto < v_sfrom THEN RAISE EXCEPTION 'The suspension cannot end before it starts'; END IF;
  ELSE
    v_sfrom := NULL; v_sto := NULL;
  END IF;
  IF v_appeal_of IS NOT NULL THEN
    SELECT * INTO o FROM hr.cases WHERE id = v_appeal_of AND tenant_id = p_tenant;
    IF o.id IS NULL THEN RAISE EXCEPTION 'The case being appealed was not found'; END IF;
    IF o.id = v_id THEN RAISE EXCEPTION 'A case cannot appeal itself'; END IF;
    IF o.employee_id <> v_emp THEN RAISE EXCEPTION 'An appeal must be about the same employee as the case it appeals'; END IF;
    IF v_type <> 'appeal' THEN v_appeal_of := NULL; END IF;
  END IF;

  -- Fairness warnings: the save goes through, the page shows them
  IF v_inv IS NOT NULL AND v_inv = v_hm THEN
    v_warn := v_warn || 'The investigator and the hearing manager are the same person. Use different people so the hearing is fair.'::text;
  END IF;
  IF v_emp IN (v_inv, v_hm) THEN
    v_warn := v_warn || (hr.person_name(v_emp) || ' is the employee in this case, so they should not investigate or hear it.');
  END IF;
  IF v_inv IS NOT NULL AND v_inv <> v_emp AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_inv AND user_id IS NOT NULL) THEN
    v_warn := v_warn || (hr.person_name(v_inv) || ' has no login, so they cannot see this case in the app.');
  END IF;
  IF v_hm IS NOT NULL AND v_hm <> v_emp AND v_hm IS DISTINCT FROM v_inv AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_hm AND user_id IS NOT NULL) THEN
    v_warn := v_warn || (hr.person_name(v_hm) || ' has no login, so they cannot see this case in the app.');
  END IF;
  IF v_susp AND v_sto IS NULL THEN
    v_warn := v_warn || 'The suspension has no end date. Keep it as short as possible and review it regularly.'::text;
  END IF;
  IF v_type <> 'grievance' AND v_type <> 'appeal' AND v_inv IS NULL THEN
    v_warn := v_warn || 'No investigator yet. Investigate before deciding whether there is a case to answer.'::text;
  END IF;
  IF v_appeal_of IS NOT NULL AND v_hm IS NOT NULL AND v_hm IN (o.hearing_manager_id, o.investigator_id) THEN
    v_warn := v_warn || 'The appeal should be heard by someone who was not involved in the original case.'::text;
  END IF;

  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('hr.cases:' || p_tenant::text));
    SELECT coalesce(max(number), 0) + 1 INTO v_number FROM hr.cases WHERE tenant_id = p_tenant;
    INSERT INTO hr.cases (tenant_id, number, case_type, employee_id, allegation, category, raised_on, investigator_id, hearing_manager_id,
        suspended, suspended_from, suspended_to, appeal_of, status, closed_on)
      VALUES (p_tenant, v_number, v_type, v_emp, v_allegation, v_category, v_raised, v_inv, v_hm,
        v_susp, v_sfrom, v_sto, v_appeal_of, v_status, CASE WHEN v_status = 'closed' THEN current_date END)
      RETURNING id INTO v_id;
    INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on, notes) VALUES (p_tenant, v_id, 'raised', v_raised, NULL);
  ELSE
    v_number := c.number;
    UPDATE hr.cases SET case_type = v_type, employee_id = v_emp, allegation = v_allegation, category = v_category, raised_on = v_raised,
        investigator_id = v_inv, hearing_manager_id = v_hm, suspended = v_susp, suspended_from = v_sfrom, suspended_to = v_sto,
        appeal_of = v_appeal_of, status = v_status,
        closed_on = CASE WHEN v_status = 'closed' THEN coalesce(c.closed_on, current_date) END, updated_at = now()
      WHERE id = v_id;
    UPDATE hr.case_stages SET stage_on = v_raised WHERE case_id = v_id AND stage = 'raised';
    IF NOT FOUND THEN INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on) VALUES (p_tenant, v_id, 'raised', v_raised); END IF;
    IF EXISTS (SELECT 1 FROM hr.case_stages WHERE case_id = v_id AND stage <> 'raised' AND stage_on < v_raised) THEN
      v_warn := v_warn || 'Some stages are dated before the date raised. Check the dates.'::text;
    END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'number', v_number, 'warnings', to_jsonb(v_warn));
END $$;

-- An employee raises a grievance about their own treatment, or appeals the outcome of their own grievance
CREATE OR REPLACE FUNCTION hr.raise_grievance(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_me uuid; v_id uuid; v_number int; v_warn text[] := '{}'; o hr.cases;
  v_text text := btrim(coalesce(p_data->>'allegation', ''));
  v_category text := nullif(btrim(coalesce(p_data->>'category', '')), '');
  v_appeal_of uuid := nullif(p_data->>'appeal_of', '')::uuid;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  v_me := hr.case_me(p_tenant);
  PERFORM access.check(p_tenant, false, v_me IS NOT NULL, 'You need an employee record in HR to raise a grievance. Ask HR to add you.');
  IF v_me IS NULL THEN RAISE EXCEPTION 'You need an employee record in HR to raise a grievance. Ask HR to add you.'; END IF;
  IF v_text = '' THEN RAISE EXCEPTION 'Describe what your grievance is about'; END IF;
  IF v_appeal_of IS NOT NULL THEN
    SELECT * INTO o FROM hr.cases WHERE id = v_appeal_of AND tenant_id = p_tenant;
    IF o.id IS NULL OR o.employee_id <> v_me OR o.case_type <> 'grievance' THEN RAISE EXCEPTION 'That grievance was not found'; END IF;
    IF o.outcome IS NULL THEN RAISE EXCEPTION 'You can appeal once the outcome has been given'; END IF;
    IF EXISTS (SELECT 1 FROM hr.cases WHERE appeal_of = o.id) OR EXISTS (SELECT 1 FROM hr.case_stages WHERE case_id = o.id AND stage = 'appeal') THEN
      RAISE EXCEPTION 'This grievance has already been appealed';
    END IF;
    IF o.appeal_deadline IS NOT NULL AND current_date > o.appeal_deadline THEN
      v_warn := v_warn || ('The appeal deadline was ' || to_char(o.appeal_deadline, 'FMDD Mon YYYY') || '. HR will decide whether it can still be heard.');
    END IF;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('hr.cases:' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM hr.cases WHERE tenant_id = p_tenant;
  INSERT INTO hr.cases (tenant_id, number, case_type, employee_id, allegation, category, raised_on, self_raised, appeal_of)
    VALUES (p_tenant, v_number, CASE WHEN v_appeal_of IS NULL THEN 'grievance' ELSE 'appeal' END, v_me, v_text, coalesce(v_category, o.category),
      current_date, true, v_appeal_of)
    RETURNING id INTO v_id;
  INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on) VALUES (p_tenant, v_id, 'raised', current_date);
  IF v_appeal_of IS NOT NULL THEN
    INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on, notes)
      VALUES (p_tenant, v_appeal_of, 'appeal', current_date, 'Appeal raised by the employee as case ' || v_number);
    UPDATE hr.cases SET status = 'open', closed_on = NULL, updated_at = now() WHERE id = v_appeal_of;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'number', v_number, 'warnings', to_jsonb(v_warn));
END $$;

-- Add a dated stage: investigation, invitation (with the hearing date), hearing (with companion) or appeal
CREATE OR REPLACE FUNCTION hr.add_case_stage(p_tenant uuid, p_case uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c hr.cases; v_role text; v_id uuid; v_warn text[] := '{}';
  v_stage text := coalesce(p_data->>'stage', '');
  v_on date := nullif(p_data->>'stage_on', '')::date;
  v_hearing date := nullif(p_data->>'hearing_on', '')::date;
  v_short boolean := coalesce((p_data->>'short_notice_agreed')::boolean, false);
  v_companion boolean := (p_data->>'companion_attended')::boolean;
  v_companion_name text := nullif(btrim(coalesce(p_data->>'companion_name', '')), '');
  v_notes text := nullif(btrim(coalesce(p_data->>'notes', '')), '');
  v_min date; v_invite date;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  SELECT * INTO c FROM hr.cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.case_role(p_tenant, c);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That case was not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role IN ('admin', 'panel'), 'Only HR, the investigator and the hearing manager can add stages');
  IF v_stage = 'outcome' THEN RAISE EXCEPTION 'Use the outcome form to record the outcome'; END IF;
  IF v_stage NOT IN ('investigation', 'invitation', 'hearing', 'appeal') THEN RAISE EXCEPTION 'Choose a stage'; END IF;
  IF v_on IS NULL THEN RAISE EXCEPTION 'Enter the date of this stage'; END IF;
  IF v_on < c.raised_on THEN RAISE EXCEPTION 'A stage cannot be dated before the case was raised (%)', to_char(c.raised_on, 'FMDD Mon YYYY'); END IF;
  IF c.status = 'closed' AND v_stage <> 'appeal' THEN RAISE EXCEPTION 'This case is closed. Reopen it to add stages.'; END IF;

  IF v_stage = 'invitation' THEN
    IF v_hearing IS NULL THEN RAISE EXCEPTION 'Enter the hearing date the invitation is for'; END IF;
    IF v_hearing <= v_on THEN RAISE EXCEPTION 'The hearing must be after the invitation is sent'; END IF;
    v_min := hr.case_add_working_days(v_on, 2);
    IF v_hearing < v_min AND NOT v_short THEN
      RAISE EXCEPTION 'Give reasonable notice: at least 2 working days, so a hearing on or after %. If the employee agreed to a shorter notice, tick that box.',
        to_char(v_min, 'FMDD Mon YYYY');
    END IF;
    IF v_hearing < v_min THEN v_warn := v_warn || 'Shorter notice than 2 working days. Keep a record that the employee agreed.'::text; END IF;
    IF c.case_type IN ('disciplinary', 'capability', 'absence')
       AND NOT EXISTS (SELECT 1 FROM hr.case_stages WHERE case_id = c.id AND stage = 'investigation') THEN
      v_warn := v_warn || 'There is no investigation stage yet. Investigate before inviting the employee to a hearing.'::text;
    END IF;
    v_warn := v_warn || 'Tell the employee in the invitation that they may bring a companion (a colleague or a trade union representative).'::text;
    v_companion := NULL; v_companion_name := NULL;
  ELSE
    v_hearing := NULL; v_short := false;
  END IF;

  IF v_stage = 'hearing' THEN
    IF v_companion IS NULL THEN RAISE EXCEPTION 'Say whether a companion attended the hearing'; END IF;
    SELECT s.stage_on INTO v_invite FROM hr.case_stages s WHERE s.case_id = c.id AND s.stage = 'invitation' AND s.stage_on <= v_on
      ORDER BY s.stage_on DESC LIMIT 1;
    IF v_invite IS NULL THEN
      v_warn := v_warn || 'No invitation is recorded before this hearing. The employee should be told in writing, with reasonable notice.'::text;
    END IF;
    IF c.hearing_manager_id IS NULL THEN v_warn := v_warn || 'No hearing manager is set on this case.'::text; END IF;
  ELSE
    IF v_stage <> 'invitation' THEN v_companion := NULL; v_companion_name := NULL; END IF;
  END IF;

  IF v_stage = 'appeal' THEN
    IF c.outcome IS NULL THEN RAISE EXCEPTION 'Record the outcome before an appeal'; END IF;
    IF c.appeal_deadline IS NOT NULL AND v_on > c.appeal_deadline THEN
      v_warn := v_warn || ('This appeal is after the deadline of ' || to_char(c.appeal_deadline, 'FMDD Mon YYYY') || '.');
    END IF;
    IF c.status = 'closed' THEN
      UPDATE hr.cases SET status = 'open', closed_on = NULL WHERE id = c.id;
      v_warn := v_warn || 'The case was reopened for the appeal.'::text;
    END IF;
  END IF;

  INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on, hearing_on, short_notice_agreed, companion_attended, companion_name, notes)
    VALUES (p_tenant, c.id, v_stage, v_on, v_hearing, v_short, v_companion, v_companion_name, v_notes)
    RETURNING id INTO v_id;
  PERFORM hr.case_sync(c.id);
  RETURN jsonb_build_object('id', v_id, 'warnings', to_jsonb(v_warn));
END $$;

-- Record (or correct) the outcome. Written warnings get an expiry, and every outcome but no action gets an appeal deadline.
CREATE OR REPLACE FUNCTION hr.record_case_outcome(p_tenant uuid, p_case uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c hr.cases; v_role text; v_warn text[] := '{}';
  v_outcome text := coalesce(p_data->>'outcome', '');
  v_on date := coalesce(nullif(p_data->>'outcome_on', '')::date, current_date);
  v_summary text := nullif(btrim(coalesce(p_data->>'outcome_summary', '')), '');
  v_expires date := nullif(p_data->>'warning_expires_on', '')::date;
  v_deadline date := nullif(p_data->>'appeal_deadline', '')::date;
  v_close boolean := coalesce((p_data->>'close')::boolean, false);
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  SELECT * INTO c FROM hr.cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.case_role(p_tenant, c);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That case was not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role = 'admin' OR (v_role = 'panel' AND hr.case_me(p_tenant) = c.hearing_manager_id),
    'Only HR or the hearing manager can record the outcome');
  IF c.case_type = 'grievance' AND v_outcome NOT IN ('upheld', 'partly_upheld', 'not_upheld') THEN
    RAISE EXCEPTION 'A grievance is upheld, partly upheld or not upheld';
  END IF;
  IF c.case_type IN ('disciplinary', 'capability', 'absence')
     AND v_outcome NOT IN ('no_action', 'informal_warning', 'first_written', 'final_written', 'dismissal') THEN
    RAISE EXCEPTION 'Choose no action, a warning or dismissal';
  END IF;
  IF hr.case_outcome_word(v_outcome) IS NULL THEN RAISE EXCEPTION 'Choose an outcome'; END IF;
  IF v_on < c.raised_on THEN RAISE EXCEPTION 'The outcome cannot be dated before the case was raised'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The outcome date cannot be in the future'; END IF;

  IF v_outcome IN ('first_written', 'final_written') THEN
    v_expires := coalesce(v_expires, (v_on + CASE WHEN v_outcome = 'first_written' THEN interval '6 months' ELSE interval '12 months' END)::date);
    IF v_expires <= v_on THEN RAISE EXCEPTION 'The warning must expire after the outcome date'; END IF;
  ELSE
    v_expires := NULL;
  END IF;
  IF v_outcome = 'no_action' THEN
    v_deadline := NULL;
  ELSE
    v_deadline := coalesce(v_deadline, hr.case_add_working_days(v_on, 5));
    IF v_deadline < v_on THEN RAISE EXCEPTION 'The appeal deadline cannot be before the outcome'; END IF;
  END IF;

  IF v_outcome IN ('first_written', 'final_written', 'dismissal')
     AND NOT EXISTS (SELECT 1 FROM hr.case_stages WHERE case_id = c.id AND stage = 'hearing') THEN
    v_warn := v_warn || 'No hearing is recorded. A formal warning or dismissal should follow a hearing.'::text;
  END IF;
  IF c.case_type = 'grievance' AND NOT EXISTS (SELECT 1 FROM hr.case_stages WHERE case_id = c.id AND stage = 'hearing') THEN
    v_warn := v_warn || 'No grievance meeting is recorded. Hold a meeting with the employee before deciding.'::text;
  END IF;
  IF v_outcome = 'final_written' AND NOT EXISTS (SELECT 1 FROM hr.cases p WHERE p.tenant_id = p_tenant AND p.employee_id = c.employee_id
       AND p.id <> c.id AND p.outcome IN ('first_written', 'final_written') AND p.warning_expires_on >= v_on) THEN
    v_warn := v_warn || 'There is no live earlier warning. A final written warning straight away is for serious misconduct only.'::text;
  END IF;
  IF v_outcome = 'dismissal' THEN
    v_warn := v_warn || 'Confirm the dismissal in writing with the reasons and the right to appeal.'::text;
  END IF;
  IF c.investigator_id IS NOT NULL AND c.investigator_id = c.hearing_manager_id THEN
    v_warn := v_warn || 'The investigator and the hearing manager are the same person.'::text;
  END IF;

  UPDATE hr.cases SET outcome = v_outcome, outcome_on = v_on, outcome_summary = v_summary, warning_expires_on = v_expires,
      appeal_deadline = v_deadline, status = CASE WHEN v_close THEN 'closed' ELSE status END,
      closed_on = CASE WHEN v_close THEN coalesce(closed_on, current_date) ELSE closed_on END, updated_at = now()
    WHERE id = c.id;
  DELETE FROM hr.case_stages WHERE case_id = c.id AND stage = 'outcome';
  INSERT INTO hr.case_stages (tenant_id, case_id, stage, stage_on, notes)
    VALUES (p_tenant, c.id, 'outcome', v_on, hr.case_outcome_word(v_outcome) || coalesce('. ' || v_summary, ''));
  RETURN jsonb_build_object('warnings', to_jsonb(v_warn), 'warning_expires_on', v_expires, 'appeal_deadline', v_deadline);
END $$;

-- Confidential notes: HR and the panel only, never shown to the employee
CREATE OR REPLACE FUNCTION hr.add_case_note(p_tenant uuid, p_case uuid, p_body text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.cases; v_role text; v_id uuid;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  SELECT * INTO c FROM hr.cases WHERE id = p_case AND tenant_id = p_tenant;
  v_role := hr.case_role(p_tenant, c);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That case was not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role IN ('admin', 'panel'), 'Only HR, the investigator and the hearing manager can add notes');
  IF btrim(coalesce(p_body, '')) = '' THEN RAISE EXCEPTION 'Write a note first'; END IF;
  INSERT INTO hr.case_notes (tenant_id, case_id, body) VALUES (p_tenant, c.id, btrim(p_body)) RETURNING id INTO v_id;
  UPDATE hr.cases SET updated_at = now() WHERE id = c.id;
  RETURN v_id;
END $$;

-- Delete paths -------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.delete_case(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.case_admin(p_tenant), 'Only HR managers and admins can delete a case');
  DELETE FROM hr.cases WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That case was not found'; END IF;
END $$;

-- Removes one stage (not the raised stage). Removing the outcome stage clears the outcome.
CREATE OR REPLACE FUNCTION hr.delete_case_stage(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.case_stages;
BEGIN
  PERFORM hr.case_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.case_admin(p_tenant), 'Only HR managers and admins can remove a stage');
  SELECT * INTO s FROM hr.case_stages WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That stage was not found'; END IF;
  IF s.stage = 'raised' THEN RAISE EXCEPTION 'The raised stage stays. Change the date raised on the case instead.'; END IF;
  DELETE FROM hr.case_stages WHERE id = p_id;
  IF s.stage = 'outcome' THEN
    UPDATE hr.cases SET outcome = NULL, outcome_on = NULL, outcome_summary = NULL, warning_expires_on = NULL, appeal_deadline = NULL
      WHERE id = s.case_id;
  END IF;
  PERFORM hr.case_sync(s.case_id);
END $$;

REVOKE ALL ON FUNCTION hr.case_me(uuid), hr.case_admin(uuid), hr.case_require_member(uuid), hr.case_role(uuid, hr.cases),
  hr.case_add_working_days(date, int), hr.case_stage_order(text), hr.case_outcome_word(text), hr.case_sync(uuid), hr.case_json(hr.cases, text)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.cases_overview(uuid), hr.get_case(uuid, uuid), hr.case_save(uuid, uuid, jsonb), hr.raise_grievance(uuid, jsonb),
  hr.add_case_stage(uuid, uuid, jsonb), hr.record_case_outcome(uuid, uuid, jsonb), hr.add_case_note(uuid, uuid, text),
  hr.delete_case(uuid, uuid), hr.delete_case_stage(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.cases_overview(uuid), hr.get_case(uuid, uuid), hr.case_save(uuid, uuid, jsonb), hr.raise_grievance(uuid, jsonb),
  hr.add_case_stage(uuid, uuid, jsonb), hr.record_case_outcome(uuid, uuid, jsonb), hr.add_case_note(uuid, uuid, text),
  hr.delete_case(uuid, uuid), hr.delete_case_stage(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
