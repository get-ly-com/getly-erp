-- 7002: Workday step 3. Manager team snapshot + calibration meetings.
--
-- Team snapshot (HR > My team): any line manager sees their direct reports on one page: who is off today,
-- leave coming up or waiting for them, goals at risk or overdue, appraisal state in the open cycle,
-- last and next 1:1, and work anniversaries in the next 30 days. A "needs you" list sits on top.
-- HR (hr.is_manager) can open any manager's team.
--
-- Calibration (HR > Calibration): uses the tables from 6426, which were live but had no screen or functions.
-- HR picks a review cycle and sees everyone's manager rating, calibrated rating and potential on a 9-box,
-- with the rating spread. Every change needs a reason and is logged in hr.calibration_adjustments.
-- One session per cycle is opened on the first change; closing it locks the ratings.
-- Rules only: no forced distribution, no automatic ranking, no AI.

-- ============================================================ team snapshot
CREATE OR REPLACE FUNCTION hr.team_snapshot(p_tenant UUID, p_manager UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_me UUID; v_target UUID; v_cycle hr.review_cycles; v_people JSONB;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_hr := hr.is_manager(p_tenant);
  SELECT id INTO v_me FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() AND (end_date IS NULL OR end_date >= current_date) LIMIT 1;
  v_target := coalesce(p_manager, v_me);
  IF p_manager IS NOT NULL AND p_manager IS DISTINCT FROM v_me AND NOT v_hr THEN
    RAISE EXCEPTION 'Only HR can open another manager''s team' USING ERRCODE = '42501';
  END IF;
  IF v_target IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_target AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Manager not found';
  END IF;
  SELECT * INTO v_cycle FROM hr.review_cycles WHERE tenant_id = p_tenant AND status = 'open' ORDER BY period_end DESC LIMIT 1;

  WITH r AS (
    SELECT e.* FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND e.manager_id = v_target AND v_target IS NOT NULL
      AND (e.end_date IS NULL OR e.end_date >= current_date)
  ), x AS (
    SELECT r.id, concat_ws(' ', r.first_name, r.last_name) AS name, r.job_title, r.start_date, r.end_date,
      (SELECT lr.end_date FROM hr.leave_requests lr WHERE lr.employee_id = r.id AND lr.status = 'approved'
         AND current_date BETWEEN lr.start_date AND lr.end_date LIMIT 1) AS off_until,
      (SELECT jsonb_build_object('start', lr.start_date, 'end', lr.end_date, 'days', lr.days, 'status', lr.status)
         FROM hr.leave_requests lr WHERE lr.employee_id = r.id AND lr.status IN ('approved', 'pending')
          AND lr.start_date > current_date AND lr.start_date <= current_date + 30 ORDER BY lr.start_date LIMIT 1) AS next_leave,
      (SELECT count(*) FROM hr.leave_requests lr WHERE lr.employee_id = r.id AND lr.status = 'pending') AS leave_waiting,
      (SELECT count(*) FROM hr.goals g WHERE g.employee_id = r.id AND g.status <> 'done') AS goals_open,
      (SELECT count(*) FROM hr.goals g WHERE g.employee_id = r.id AND g.status IN ('at_risk', 'off_track')) AS goals_at_risk,
      (SELECT count(*) FROM hr.goals g WHERE g.employee_id = r.id AND g.status <> 'done' AND g.due_date < current_date) AS goals_overdue,
      (SELECT a.status FROM hr.appraisals a WHERE a.employee_id = r.id AND a.cycle_id = v_cycle.id LIMIT 1) AS appraisal,
      greatest(
        (SELECT max(m.held_at)::date FROM hr.oo_meetings m JOIN hr.oo_series s ON s.id = m.series_id
          WHERE s.employee_id = r.id AND m.status = 'held'),
        (SELECT max(o.met_on) FROM hr.one_on_ones o WHERE o.employee_id = r.id)) AS last_one_to_one,
      (SELECT min(s.next_on) FROM hr.oo_series s WHERE s.employee_id = r.id AND s.active) AS next_one_to_one,
      CASE WHEN r.start_date IS NOT NULL AND r.start_date < current_date THEN
        (SELECT d FROM (SELECT (r.start_date + make_interval(years => y))::date d
           FROM generate_series(1, 80) y) z WHERE d >= current_date ORDER BY d LIMIT 1) END AS anniversary
    FROM r
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'job_title', coalesce(job_title, ''), 'leaving_on', end_date,
      'off_until', off_until, 'next_leave', next_leave, 'leave_waiting', leave_waiting,
      'goals_open', goals_open, 'goals_at_risk', goals_at_risk, 'goals_overdue', goals_overdue,
      'appraisal', appraisal, 'last_one_to_one', last_one_to_one, 'next_one_to_one', next_one_to_one,
      'anniversary', CASE WHEN anniversary <= current_date + 30 THEN anniversary END,
      'years', CASE WHEN anniversary <= current_date + 30 THEN extract(year FROM age(anniversary, start_date))::int END
    ) ORDER BY name), '[]'::jsonb) INTO v_people FROM x;

  RETURN jsonb_build_object(
    'is_hr', v_hr,
    'me', v_me,
    'manager', (SELECT jsonb_build_object('id', e.id, 'name', concat_ws(' ', e.first_name, e.last_name)) FROM hr.employees e WHERE e.id = v_target),
    'cycle', CASE WHEN v_cycle.id IS NULL THEN NULL ELSE jsonb_build_object('id', v_cycle.id, 'name', v_cycle.name, 'manager_due', v_cycle.manager_due) END,
    'people', v_people,
    'managers', CASE WHEN v_hr THEN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'name', concat_ws(' ', m.first_name, m.last_name),
        'reports', (SELECT count(*) FROM hr.employees c WHERE c.manager_id = m.id AND (c.end_date IS NULL OR c.end_date >= current_date)))
        ORDER BY m.first_name, m.last_name), '[]'::jsonb)
      FROM hr.employees m WHERE m.tenant_id = p_tenant AND (m.end_date IS NULL OR m.end_date >= current_date)
        AND EXISTS (SELECT 1 FROM hr.employees c WHERE c.manager_id = m.id AND (c.end_date IS NULL OR c.end_date >= current_date)))
      ELSE '[]'::jsonb END);
END $$;

-- ============================================================ calibration
CREATE OR REPLACE FUNCTION hr.cal_require_hr(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only HR can run calibration' USING ERRCODE = '42501'; END IF;
END $$;

-- 1-5 rating into the 9-box's three performance bands (same rule as Succession).
CREATE OR REPLACE FUNCTION hr.cal_band(p_rating INT)
RETURNS INT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT CASE WHEN p_rating IS NULL THEN NULL WHEN p_rating <= 2 THEN 1 WHEN p_rating = 3 THEN 2 ELSE 3 END $$;

CREATE OR REPLACE FUNCTION hr.calibration_board(p_tenant UUID, p_cycle UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_cycle UUID := p_cycle; v_session hr.calibration_sessions; v_people JSONB;
BEGIN
  PERFORM hr.cal_require_hr(p_tenant);
  IF v_cycle IS NULL THEN
    SELECT id INTO v_cycle FROM hr.review_cycles WHERE tenant_id = p_tenant AND status <> 'draft'
    ORDER BY (status = 'open') DESC, period_end DESC LIMIT 1;
  ELSIF NOT EXISTS (SELECT 1 FROM hr.review_cycles WHERE id = v_cycle AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Review cycle not found';
  END IF;
  SELECT * INTO v_session FROM hr.calibration_sessions WHERE cycle_id = v_cycle AND tenant_id = p_tenant ORDER BY created_at DESC LIMIT 1;

  WITH p AS (
    SELECT a.employee_id AS id, concat_ws(' ', e.first_name, e.last_name) AS name, e.job_title, d.name AS department,
      a.status AS appraisal, a.manager_rating, a.self_rating,
      concat_ws(' ', rv.first_name, rv.last_name) AS reviewer,
      c.rating AS calibrated, c.potential, c.note,
      (SELECT s.potential FROM hr.successors s WHERE s.employee_id = a.employee_id AND s.potential IS NOT NULL ORDER BY s.updated_at DESC LIMIT 1) AS succession_potential,
      (SELECT count(*) FROM hr.calibration_adjustments x WHERE x.cycle_id = v_cycle AND x.employee_id = a.employee_id) AS changes
    FROM hr.appraisals a
    JOIN hr.employees e ON e.id = a.employee_id
    LEFT JOIN hr.departments d ON d.id = e.department_id
    LEFT JOIN hr.employees rv ON rv.id = coalesce(a.reviewer_id, e.manager_id)
    LEFT JOIN hr.calibration_ratings c ON c.cycle_id = a.cycle_id AND c.employee_id = a.employee_id
    WHERE a.cycle_id = v_cycle AND a.tenant_id = p_tenant
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'job_title', coalesce(job_title, ''), 'department', department, 'reviewer', nullif(reviewer, ''),
      'appraisal', appraisal, 'manager_rating', manager_rating, 'self_rating', self_rating,
      'calibrated', calibrated, 'rating', coalesce(calibrated, manager_rating),
      'potential', coalesce(potential, succession_potential), 'potential_set', potential IS NOT NULL,
      'note', note, 'changes', changes,
      'box', CASE WHEN coalesce(calibrated, manager_rating) IS NOT NULL AND coalesce(potential, succession_potential) IS NOT NULL
                  THEN hr.cal_band(coalesce(calibrated, manager_rating)) || '-' || coalesce(potential, succession_potential) END
    ) ORDER BY name), '[]'::jsonb) INTO v_people FROM p;

  RETURN jsonb_build_object(
    'cycle_id', v_cycle,
    'cycles', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'status', status) ORDER BY period_end DESC), '[]'::jsonb)
               FROM hr.review_cycles WHERE tenant_id = p_tenant AND status <> 'draft'),
    'session', CASE WHEN v_session.id IS NULL THEN NULL ELSE jsonb_build_object('id', v_session.id, 'name', v_session.name,
                 'status', v_session.status, 'closed_at', v_session.closed_at) END,
    'people', v_people,
    'spread', (SELECT jsonb_build_object(
        'before', (SELECT jsonb_object_agg(k, n) FROM (SELECT (x->>'manager_rating') k, count(*) n FROM jsonb_array_elements(v_people) x
                   WHERE x->>'manager_rating' IS NOT NULL GROUP BY 1) z),
        'after', (SELECT jsonb_object_agg(k, n) FROM (SELECT (x->>'rating') k, count(*) n FROM jsonb_array_elements(v_people) x
                   WHERE x->>'rating' IS NOT NULL GROUP BY 1) z))),
    'log', (SELECT coalesce(jsonb_agg(j ORDER BY t DESC), '[]'::jsonb) FROM (
        SELECT x.created_at t, jsonb_build_object('at', x.created_at, 'employee', concat_ws(' ', e.first_name, e.last_name),
          'from_rating', x.previous_rating, 'to_rating', x.new_rating, 'from_potential', x.previous_potential,
          'to_potential', x.new_potential, 'reason', x.reason) j
        FROM hr.calibration_adjustments x JOIN hr.employees e ON e.id = x.employee_id
        WHERE x.cycle_id = v_cycle AND x.tenant_id = p_tenant ORDER BY x.created_at DESC LIMIT 30) l));
END $$;

-- Set one person's calibrated rating and potential. A reason is always required.
CREATE OR REPLACE FUNCTION hr.calibration_set(p_tenant UUID, p_cycle UUID, p_employee UUID, p_rating INT, p_potential INT, p_reason TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_session hr.calibration_sessions; v_old hr.calibration_ratings; v_mgr INT; v_name TEXT;
BEGIN
  PERFORM hr.cal_require_hr(p_tenant);
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Pick a rating from 1 to 5'; END IF;
  IF p_potential IS NULL OR p_potential NOT BETWEEN 1 AND 3 THEN RAISE EXCEPTION 'Pick potential: low, medium or high'; END IF;
  IF nullif(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'Say why you are making this change'; END IF;
  IF length(p_reason) > 500 THEN RAISE EXCEPTION 'Keep the reason under 500 characters'; END IF;
  SELECT name INTO v_name FROM hr.review_cycles WHERE id = p_cycle AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Review cycle not found'; END IF;
  SELECT manager_rating, status INTO v_mgr, v_name FROM hr.appraisals WHERE cycle_id = p_cycle AND employee_id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'This person has no appraisal in this cycle'; END IF;
  IF v_name = 'self_review' THEN RAISE EXCEPTION 'Wait until their manager has reviewed them'; END IF;
  SELECT name INTO v_name FROM hr.review_cycles WHERE id = p_cycle;

  SELECT * INTO v_session FROM hr.calibration_sessions WHERE cycle_id = p_cycle AND tenant_id = p_tenant ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
  IF v_session.id IS NOT NULL AND v_session.status = 'closed' THEN RAISE EXCEPTION 'Calibration for this cycle is closed. Reopen it to make changes.'; END IF;
  IF v_session.id IS NULL THEN
    INSERT INTO hr.calibration_sessions (tenant_id, cycle_id, name) VALUES (p_tenant, p_cycle, left('Calibration: ' || v_name, 200)) RETURNING * INTO v_session;
  END IF;
  INSERT INTO hr.calibration_session_members (session_id, user_id) VALUES (v_session.id, auth.uid()) ON CONFLICT DO NOTHING;
  INSERT INTO hr.calibration_session_employees (session_id, employee_id) VALUES (v_session.id, p_employee) ON CONFLICT DO NOTHING;

  SELECT * INTO v_old FROM hr.calibration_ratings WHERE cycle_id = p_cycle AND employee_id = p_employee FOR UPDATE;
  IF v_old.rating IS NOT DISTINCT FROM p_rating AND v_old.potential IS NOT DISTINCT FROM p_potential THEN RETURN; END IF;
  INSERT INTO hr.calibration_adjustments (session_id, tenant_id, cycle_id, employee_id, previous_rating, new_rating, previous_potential, new_potential, reason)
  VALUES (v_session.id, p_tenant, p_cycle, p_employee, coalesce(v_old.rating, v_mgr), p_rating, v_old.potential, p_potential, btrim(p_reason));
  INSERT INTO hr.calibration_ratings (cycle_id, employee_id, tenant_id, rating, potential, note, updated_by, updated_at)
  VALUES (p_cycle, p_employee, p_tenant, p_rating, p_potential, btrim(p_reason), auth.uid(), now())
  ON CONFLICT (cycle_id, employee_id) DO UPDATE SET rating = EXCLUDED.rating, potential = EXCLUDED.potential,
    note = EXCLUDED.note, updated_by = EXCLUDED.updated_by, updated_at = now();
END $$;

-- Close (lock) or reopen calibration for a cycle.
CREATE OR REPLACE FUNCTION hr.calibration_close(p_tenant UUID, p_cycle UUID, p_close BOOLEAN DEFAULT true)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.cal_require_hr(p_tenant);
  UPDATE hr.calibration_sessions SET status = CASE WHEN p_close THEN 'closed' ELSE 'open' END,
         closed_at = CASE WHEN p_close THEN now() END
  WHERE id = (SELECT id FROM hr.calibration_sessions WHERE cycle_id = p_cycle AND tenant_id = p_tenant ORDER BY created_at DESC LIMIT 1);
  IF NOT FOUND THEN RAISE EXCEPTION 'Nothing has been calibrated in this cycle yet'; END IF;
END $$;

REVOKE ALL ON FUNCTION hr.cal_require_hr(UUID), hr.cal_band(INT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION hr.team_snapshot(UUID, UUID), hr.calibration_board(UUID, UUID),
  hr.calibration_set(UUID, UUID, UUID, INT, INT, TEXT), hr.calibration_close(UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.team_snapshot(UUID, UUID), hr.calibration_board(UUID, UUID),
  hr.calibration_set(UUID, UUID, UUID, INT, INT, TEXT), hr.calibration_close(UUID, UUID, BOOLEAN) TO authenticated;

NOTIFY pgrst, 'reload schema';
