-- 721: Performance appraisals. Owners and admins open a review cycle; launching it creates one
-- appraisal per current employee with their manager as reviewer. The employee writes a self review,
-- the manager reviews and rates each of the person's hr.goals, and 1:1 meeting notes are kept per person.

CREATE TABLE IF NOT EXISTS hr.review_cycles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  period_start date NOT NULL,
  period_end date NOT NULL,
  self_due date,
  manager_due date,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'open', 'closed')),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start)
);

CREATE TABLE IF NOT EXISTS hr.appraisals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  cycle_id uuid NOT NULL REFERENCES hr.review_cycles(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  reviewer_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'self_review' CHECK (status IN ('self_review', 'manager_review', 'completed')),
  self_rating int CHECK (self_rating BETWEEN 1 AND 5),
  self_summary text,
  self_submitted_at timestamptz,
  manager_rating int CHECK (manager_rating BETWEEN 1 AND 5),
  manager_summary text,
  strengths text,
  improvements text,
  manager_submitted_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (cycle_id, employee_id)
);

CREATE TABLE IF NOT EXISTS hr.appraisal_goal_ratings (
  appraisal_id uuid NOT NULL REFERENCES hr.appraisals(id) ON DELETE CASCADE,
  goal_id uuid NOT NULL REFERENCES hr.goals(id) ON DELETE CASCADE,
  self_rating int CHECK (self_rating BETWEEN 1 AND 5),
  manager_rating int CHECK (manager_rating BETWEEN 1 AND 5),
  comment text,
  PRIMARY KEY (appraisal_id, goal_id)
);

CREATE TABLE IF NOT EXISTS hr.one_on_ones (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  appraisal_id uuid REFERENCES hr.appraisals(id) ON DELETE SET NULL,
  met_on date NOT NULL,
  notes text NOT NULL,
  actions text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS one_on_ones_employee_idx ON hr.one_on_ones (employee_id, met_on DESC);

ALTER TABLE hr.review_cycles ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.appraisals ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.appraisal_goal_ratings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.one_on_ones ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.review_cycles, hr.appraisals, hr.appraisal_goal_ratings, hr.one_on_ones FROM anon, authenticated;

-- Who may touch an appraisal: 'admin' (owner/admin), 'manager' (the reviewer or line manager), 'self', or an error
CREATE OR REPLACE FUNCTION hr.appraisal_role(p_tenant uuid, p_appraisal uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE a hr.appraisals;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM hr.appraisals WHERE id = p_appraisal AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That appraisal was not found'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'admin'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()
      AND (m.id = a.reviewer_id OR m.id = (SELECT e.manager_id FROM hr.employees e WHERE e.id = a.employee_id))) THEN RETURN 'manager'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = a.employee_id AND e.user_id = auth.uid()) THEN RETURN 'self'; END IF;
  RAISE EXCEPTION 'Only the person, their manager or HR admins can see this appraisal' USING ERRCODE = '42501';
END $$;
REVOKE ALL ON FUNCTION hr.appraisal_role(uuid, uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.appraisal_rating(p_value jsonb)
RETURNS int LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v int;
BEGIN
  IF p_value IS NULL OR p_value = 'null'::jsonb OR p_value #>> '{}' = '' THEN RETURN NULL; END IF;
  v := (p_value #>> '{}')::int;
  IF v NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Ratings go from 1 to 5'; END IF;
  RETURN v;
END $$;
REVOKE ALL ON FUNCTION hr.appraisal_rating(jsonb) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.person_name(p_employee uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT btrim(first_name || ' ' || coalesce(last_name, '')) FROM hr.employees WHERE id = p_employee;
$$;
REVOKE ALL ON FUNCTION hr.person_name(uuid) FROM public, anon, authenticated;

-- The Appraisals page: cycles and the appraisals this person may see
CREATE OR REPLACE FUNCTION hr.appraisals_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean; v_me uuid;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_admin := hr.is_manager(p_tenant);
  SELECT id INTO v_me FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;
  RETURN jsonb_build_object(
    'is_admin', v_admin, 'me', v_me,
    'cycles', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'period_start', c.period_start, 'period_end', c.period_end,
        'self_due', c.self_due, 'manager_due', c.manager_due, 'status', c.status,
        'total', (SELECT count(*) FROM hr.appraisals a WHERE a.cycle_id = c.id),
        'completed', (SELECT count(*) FROM hr.appraisals a WHERE a.cycle_id = c.id AND a.status = 'completed'),
        'average', (SELECT round(avg(a.manager_rating), 1) FROM hr.appraisals a WHERE a.cycle_id = c.id AND a.status = 'completed'))
      ORDER BY c.period_end DESC) FROM hr.review_cycles c WHERE c.tenant_id = p_tenant AND (v_admin OR c.status <> 'draft')), '[]'::jsonb),
    'appraisals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'cycle_id', a.cycle_id, 'employee_id', a.employee_id,
        'employee', hr.person_name(a.employee_id), 'job_title', e.job_title, 'reviewer', hr.person_name(a.reviewer_id),
        'status', a.status, 'self_rating', a.self_rating, 'manager_rating', a.manager_rating,
        'is_me', a.employee_id = v_me, 'i_review', a.reviewer_id = v_me OR e.manager_id = v_me)
      ORDER BY e.first_name) FROM hr.appraisals a JOIN hr.employees e ON e.id = a.employee_id
      WHERE a.tenant_id = p_tenant AND (v_admin OR a.employee_id = v_me OR a.reviewer_id = v_me OR e.manager_id = v_me)), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION hr.review_cycle_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 120));
  v_from date := nullif(p_data->>'period_start', '')::date; v_to date := nullif(p_data->>'period_end', '')::date;
BEGIN
  IF NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can run review cycles' USING ERRCODE = '42501'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Name the review cycle'; END IF;
  IF v_from IS NULL OR v_to IS NULL OR v_to < v_from THEN RAISE EXCEPTION 'Choose the period the review covers'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.review_cycles (tenant_id, name, period_start, period_end, self_due, manager_due)
      VALUES (p_tenant, v_name, v_from, v_to, nullif(p_data->>'self_due', '')::date, nullif(p_data->>'manager_due', '')::date) RETURNING id INTO v_id;
  ELSE
    UPDATE hr.review_cycles SET name = v_name, period_start = v_from, period_end = v_to,
      self_due = nullif(p_data->>'self_due', '')::date, manager_due = nullif(p_data->>'manager_due', '')::date
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That review cycle was not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

-- Launch (draft -> open, creating an appraisal per current employee) or close (open -> closed)
CREATE OR REPLACE FUNCTION hr.review_cycle_status(p_tenant uuid, p_cycle uuid, p_status text)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.review_cycles; n int := 0;
BEGIN
  IF NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can run review cycles' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM hr.review_cycles WHERE id = p_cycle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That review cycle was not found'; END IF;
  IF p_status = 'open' AND c.status = 'draft' THEN
    INSERT INTO hr.appraisals (tenant_id, cycle_id, employee_id, reviewer_id)
      SELECT p_tenant, c.id, e.id, e.manager_id FROM hr.employees e
      WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= c.period_end) AND (e.start_date IS NULL OR e.start_date <= c.period_end)
      ON CONFLICT (cycle_id, employee_id) DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n = 0 AND NOT EXISTS (SELECT 1 FROM hr.appraisals WHERE cycle_id = c.id) THEN RAISE EXCEPTION 'No one was employed in that period'; END IF;
  ELSIF p_status = 'closed' AND c.status = 'open' THEN
    NULL;
  ELSE
    RAISE EXCEPTION 'A cycle goes from draft to open to closed';
  END IF;
  UPDATE hr.review_cycles SET status = p_status WHERE id = c.id;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION hr.appraisal_detail(p_tenant uuid, p_appraisal uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.appraisal_role(p_tenant, p_appraisal); a hr.appraisals; c hr.review_cycles; v_hide boolean;
BEGIN
  SELECT * INTO a FROM hr.appraisals WHERE id = p_appraisal;
  SELECT * INTO c FROM hr.review_cycles WHERE id = a.cycle_id;
  -- The person sees the manager's review only once it is finished
  v_hide := v_role = 'self' AND a.status <> 'completed';
  RETURN jsonb_build_object(
    'role', v_role, 'id', a.id, 'status', a.status, 'employee_id', a.employee_id, 'employee', hr.person_name(a.employee_id),
    'reviewer', hr.person_name(a.reviewer_id), 'cycle', jsonb_build_object('id', c.id, 'name', c.name, 'status', c.status,
      'period_start', c.period_start, 'period_end', c.period_end, 'self_due', c.self_due, 'manager_due', c.manager_due),
    'self_rating', CASE WHEN v_role = 'manager' AND a.self_submitted_at IS NULL THEN NULL ELSE a.self_rating END,
    'self_summary', CASE WHEN v_role = 'manager' AND a.self_submitted_at IS NULL THEN NULL ELSE a.self_summary END,
    'self_submitted_at', a.self_submitted_at,
    'manager_rating', CASE WHEN v_hide THEN NULL ELSE a.manager_rating END,
    'manager_summary', CASE WHEN v_hide THEN NULL ELSE a.manager_summary END,
    'strengths', CASE WHEN v_hide THEN NULL ELSE a.strengths END,
    'improvements', CASE WHEN v_hide THEN NULL ELSE a.improvements END,
    'manager_submitted_at', a.manager_submitted_at,
    'goals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'title', g.title, 'status', g.status, 'due_date', g.due_date, 'weight', g.weight,
        'progress', hr.goal_progress(g.start_value, g.target_value, g.current_value), 'unit', g.unit,
        'target_value', g.target_value, 'current_value', g.current_value,
        'self_rating', r.self_rating, 'manager_rating', CASE WHEN v_hide THEN NULL ELSE r.manager_rating END,
        'comment', CASE WHEN v_hide THEN NULL ELSE r.comment END) ORDER BY g.due_date NULLS LAST, g.title)
      FROM hr.goals g LEFT JOIN hr.appraisal_goal_ratings r ON r.goal_id = g.id AND r.appraisal_id = a.id
      WHERE g.employee_id = a.employee_id AND g.tenant_id = p_tenant
        AND (g.due_date IS NULL OR g.due_date >= c.period_start) AND g.created_at::date <= c.period_end), '[]'::jsonb),
    'one_on_ones', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'met_on', o.met_on, 'notes', o.notes, 'actions', o.actions,
        'by', hr.member_name(o.created_by)) ORDER BY o.met_on DESC, o.created_at DESC)
      FROM hr.one_on_ones o WHERE o.employee_id = a.employee_id AND o.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

-- Self review: the person (or an admin on their behalf). p_submit = true sends it to the manager.
CREATE OR REPLACE FUNCTION hr.appraisal_self_save(p_tenant uuid, p_appraisal uuid, p_data jsonb, p_submit boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.appraisal_role(p_tenant, p_appraisal); a hr.appraisals; g jsonb;
BEGIN
  IF v_role NOT IN ('self', 'admin') THEN RAISE EXCEPTION 'Only the person writes their self review' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM hr.appraisals WHERE id = p_appraisal FOR UPDATE;
  IF (SELECT status FROM hr.review_cycles WHERE id = a.cycle_id) <> 'open' THEN RAISE EXCEPTION 'This review cycle is not open'; END IF;
  IF a.status <> 'self_review' THEN RAISE EXCEPTION 'The self review was already sent to the manager'; END IF;
  UPDATE hr.appraisals SET self_rating = hr.appraisal_rating(p_data->'self_rating'),
    self_summary = nullif(btrim(left(p_data->>'self_summary', 5000)), ''), updated_at = now() WHERE id = a.id;
  FOR g IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'goals', '[]'::jsonb)) LOOP
    IF NOT EXISTS (SELECT 1 FROM hr.goals WHERE id = (g->>'id')::uuid AND employee_id = a.employee_id) THEN RAISE EXCEPTION 'That goal is not on this person'; END IF;
    INSERT INTO hr.appraisal_goal_ratings (appraisal_id, goal_id, self_rating) VALUES (a.id, (g->>'id')::uuid, hr.appraisal_rating(g->'self_rating'))
      ON CONFLICT (appraisal_id, goal_id) DO UPDATE SET self_rating = excluded.self_rating;
  END LOOP;
  IF p_submit THEN
    IF (SELECT self_rating IS NULL OR self_summary IS NULL FROM hr.appraisals WHERE id = a.id) THEN RAISE EXCEPTION 'Give an overall rating and a summary before sending'; END IF;
    UPDATE hr.appraisals SET status = 'manager_review', self_submitted_at = now() WHERE id = a.id;
    RETURN 'manager_review';
  END IF;
  RETURN 'self_review';
END $$;

-- Manager review: the reviewer, line manager or an admin. p_submit = true completes the appraisal.
CREATE OR REPLACE FUNCTION hr.appraisal_manager_save(p_tenant uuid, p_appraisal uuid, p_data jsonb, p_submit boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.appraisal_role(p_tenant, p_appraisal); a hr.appraisals; g jsonb;
BEGIN
  IF v_role NOT IN ('manager', 'admin') THEN RAISE EXCEPTION 'Only the manager or HR admins write the manager review' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM hr.appraisals WHERE id = p_appraisal FOR UPDATE;
  IF (SELECT status FROM hr.review_cycles WHERE id = a.cycle_id) <> 'open' THEN RAISE EXCEPTION 'This review cycle is not open'; END IF;
  IF a.status = 'completed' THEN RAISE EXCEPTION 'This appraisal is already complete'; END IF;
  IF a.status = 'self_review' AND v_role <> 'admin' THEN RAISE EXCEPTION 'Wait for the self review first'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees WHERE id = a.employee_id AND user_id = auth.uid()) THEN RAISE EXCEPTION 'You cannot review yourself'; END IF;
  UPDATE hr.appraisals SET manager_rating = hr.appraisal_rating(p_data->'manager_rating'),
    manager_summary = nullif(btrim(left(p_data->>'manager_summary', 5000)), ''),
    strengths = nullif(btrim(left(p_data->>'strengths', 3000)), ''), improvements = nullif(btrim(left(p_data->>'improvements', 3000)), ''),
    updated_at = now() WHERE id = a.id;
  FOR g IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'goals', '[]'::jsonb)) LOOP
    IF NOT EXISTS (SELECT 1 FROM hr.goals WHERE id = (g->>'id')::uuid AND employee_id = a.employee_id) THEN RAISE EXCEPTION 'That goal is not on this person'; END IF;
    INSERT INTO hr.appraisal_goal_ratings (appraisal_id, goal_id, manager_rating, comment)
      VALUES (a.id, (g->>'id')::uuid, hr.appraisal_rating(g->'manager_rating'), nullif(btrim(left(g->>'comment', 1000)), ''))
      ON CONFLICT (appraisal_id, goal_id) DO UPDATE SET manager_rating = excluded.manager_rating, comment = excluded.comment;
  END LOOP;
  IF p_submit THEN
    IF (SELECT manager_rating IS NULL OR manager_summary IS NULL FROM hr.appraisals WHERE id = a.id) THEN RAISE EXCEPTION 'Give an overall rating and a summary before completing'; END IF;
    UPDATE hr.appraisals SET status = 'completed', manager_submitted_at = now() WHERE id = a.id;
    RETURN 'completed';
  END IF;
  RETURN a.status;
END $$;

-- 1:1 notes: kept by the manager (or an admin) about the person; the person can read them
CREATE OR REPLACE FUNCTION hr.one_on_one_save(p_tenant uuid, p_appraisal uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.appraisal_role(p_tenant, p_appraisal); v_id uuid; v_emp uuid;
  v_notes text := nullif(btrim(left(p_data->>'notes', 5000)), ''); v_date date := coalesce(nullif(p_data->>'met_on', '')::date, current_date);
BEGIN
  IF v_role NOT IN ('manager', 'admin') THEN RAISE EXCEPTION 'Only the manager or HR admins keep 1:1 notes' USING ERRCODE = '42501'; END IF;
  IF v_notes IS NULL THEN RAISE EXCEPTION 'Write what you talked about'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The meeting date cannot be in the future'; END IF;
  SELECT employee_id INTO v_emp FROM hr.appraisals WHERE id = p_appraisal;
  INSERT INTO hr.one_on_ones (tenant_id, employee_id, appraisal_id, met_on, notes, actions)
    VALUES (p_tenant, v_emp, p_appraisal, v_date, v_notes, nullif(btrim(left(p_data->>'actions', 3000)), '')) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION hr.appraisals_overview(uuid), hr.review_cycle_save(uuid, jsonb), hr.review_cycle_status(uuid, uuid, text),
  hr.appraisal_detail(uuid, uuid), hr.appraisal_self_save(uuid, uuid, jsonb, boolean), hr.appraisal_manager_save(uuid, uuid, jsonb, boolean),
  hr.one_on_one_save(uuid, uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.appraisals_overview(uuid), hr.review_cycle_save(uuid, jsonb), hr.review_cycle_status(uuid, uuid, text),
  hr.appraisal_detail(uuid, uuid), hr.appraisal_self_save(uuid, uuid, jsonb, boolean), hr.appraisal_manager_save(uuid, uuid, jsonb, boolean),
  hr.one_on_one_save(uuid, uuid, jsonb) TO authenticated;
