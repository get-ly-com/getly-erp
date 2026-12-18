-- 7021 Org planning / reorgs.
--
-- HR drafts a scenario: a named sandbox with an effective date and a list of moves. A move is either
--   * a person move: new manager, new department, new position (seat) and/or new pay for one employee, or
--   * a seat move:   new "reports to" seat, new department and/or new budget for one position.
-- Nothing changes while the scenario is a draft. reorg_preview shows each person before and after, the
-- cost per year before and after, and any problem (a reporting loop, a seat given to two people, a
-- person who left). reorg_apply turns every person move into a dated change through
-- hr.employment_change_save (so it lands in job history and applies on its date) and updates
-- hr.positions. An applied scenario is read-only.
--
-- Cost per year: salary amount as is; hourly amount x hours per week x 52 (40 hours if not set).
-- Seat cost: the position's budget amount.
-- Access: everything needs HR (hr.pos_require_hr). Applying also needs owner or admin, because
-- hr.employment_change_save does.

CREATE TABLE IF NOT EXISTS hr.reorg_scenarios (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name           text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  effective_date date NOT NULL,
  note           text CHECK (note IS NULL OR length(note) <= 1000),
  status         text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'applied')),
  created_by     uuid,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  applied_by     uuid,
  applied_at     timestamptz
);
CREATE INDEX IF NOT EXISTS reorg_scenarios_tenant_idx ON hr.reorg_scenarios (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS hr.reorg_moves (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scenario_id       uuid NOT NULL REFERENCES hr.reorg_scenarios(id) ON DELETE CASCADE,
  kind              text NOT NULL CHECK (kind IN ('person', 'seat')),
  employee_id       uuid REFERENCES hr.employees(id) ON DELETE CASCADE,
  position_id       uuid REFERENCES hr.positions(id) ON DELETE CASCADE,
  new_manager_id    uuid REFERENCES hr.employees(id) ON DELETE CASCADE,
  new_department_id uuid REFERENCES hr.departments(id) ON DELETE CASCADE,
  new_position_id   uuid REFERENCES hr.positions(id) ON DELETE CASCADE,
  new_reports_to_id uuid REFERENCES hr.positions(id) ON DELETE CASCADE,
  new_pay_amount    numeric CHECK (new_pay_amount IS NULL OR (new_pay_amount >= 0 AND new_pay_amount < 10000000000)),
  new_budget_amount numeric CHECK (new_budget_amount IS NULL OR (new_budget_amount >= 0 AND new_budget_amount < 10000000000)),
  created_at        timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'person' AND employee_id IS NOT NULL AND position_id IS NULL AND new_reports_to_id IS NULL AND new_budget_amount IS NULL)
      OR (kind = 'seat' AND position_id IS NOT NULL AND employee_id IS NULL AND new_manager_id IS NULL AND new_position_id IS NULL AND new_pay_amount IS NULL)),
  CHECK (new_manager_id IS NULL OR new_manager_id <> employee_id),
  CHECK (new_reports_to_id IS NULL OR new_reports_to_id <> position_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS reorg_moves_person_uq ON hr.reorg_moves (scenario_id, employee_id) WHERE kind = 'person';
CREATE UNIQUE INDEX IF NOT EXISTS reorg_moves_seat_uq ON hr.reorg_moves (scenario_id, position_id) WHERE kind = 'seat';
CREATE INDEX IF NOT EXISTS reorg_moves_tenant_idx ON hr.reorg_moves (tenant_id);

-- Only the RPCs below touch these tables.
ALTER TABLE hr.reorg_scenarios ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.reorg_moves ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.reorg_scenarios, hr.reorg_moves FROM anon, authenticated;

-- Cost per year of one pay record
CREATE OR REPLACE FUNCTION hr.reorg_annual(p_type text, p_amount numeric, p_hours numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_amount IS NULL THEN 0
              WHEN p_type = 'hourly' THEN p_amount * coalesce(p_hours, 40) * 52
              ELSE p_amount END;
$$;

-- A draft scenario of this tenant, locked, or an error
CREATE OR REPLACE FUNCTION hr.reorg_draft(p_tenant uuid, p_id uuid)
RETURNS hr.reorg_scenarios LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.reorg_scenarios;
BEGIN
  SELECT * INTO s FROM hr.reorg_scenarios WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scenario not found'; END IF;
  IF s.status <> 'draft' THEN RAISE EXCEPTION 'This scenario was already applied and cannot be changed'; END IF;
  RETURN s;
END $$;

CREATE OR REPLACE FUNCTION hr.reorg_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'effective_date', s.effective_date, 'note', s.note,
             'status', s.status, 'created_at', s.created_at, 'applied_at', s.applied_at,
             'moves', (SELECT count(*) FROM hr.reorg_moves m WHERE m.scenario_id = s.id)) ORDER BY s.created_at DESC)
    FROM hr.reorg_scenarios s WHERE s.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.reorg_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_date date; v_name text;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  v_name := nullif(btrim(p_data->>'name'), '');
  IF v_name IS NULL OR length(v_name) > 120 THEN RAISE EXCEPTION 'Give the scenario a name (up to 120 characters)'; END IF;
  BEGIN v_date := nullif(p_data->>'effective_date', '')::date;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Check the effective date'; END;
  IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the date the reorg takes effect'; END IF;
  IF length(p_data->>'note') > 1000 THEN RAISE EXCEPTION 'The note is too long (1000 characters at most)'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.reorg_scenarios (tenant_id, name, effective_date, note, created_by)
    VALUES (p_tenant, v_name, v_date, nullif(btrim(p_data->>'note'), ''), auth.uid()) RETURNING id INTO v_id;
  ELSE
    PERFORM hr.reorg_draft(p_tenant, p_id);
    UPDATE hr.reorg_scenarios SET name = v_name, effective_date = v_date, note = nullif(btrim(p_data->>'note'), ''), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION hr.reorg_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  PERFORM hr.reorg_draft(p_tenant, p_id);
  DELETE FROM hr.reorg_scenarios WHERE id = p_id;
END $$;

-- Add or replace the one move for a person (p_data.employee_id) or a seat (p_data.position_id).
-- Empty fields mean "no change". A move with no change at all removes the move.
CREATE OR REPLACE FUNCTION hr.reorg_move_save(p_tenant uuid, p_scenario uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_emp uuid; v_pos uuid; v_mgr uuid; v_dept uuid; v_newpos uuid; v_rep uuid; v_pay numeric; v_budget numeric; v_id uuid;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  PERFORM hr.reorg_draft(p_tenant, p_scenario);
  BEGIN
    v_emp    := nullif(p_data->>'employee_id', '')::uuid;
    v_pos    := nullif(p_data->>'position_id', '')::uuid;
    v_mgr    := nullif(p_data->>'new_manager_id', '')::uuid;
    v_dept   := nullif(p_data->>'new_department_id', '')::uuid;
    v_newpos := nullif(p_data->>'new_position_id', '')::uuid;
    v_rep    := nullif(p_data->>'new_reports_to_id', '')::uuid;
    v_pay    := nullif(p_data->>'new_pay_amount', '')::numeric;
    v_budget := nullif(p_data->>'new_budget_amount', '')::numeric;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Check the values: one of them is not allowed';
  END;
  IF (v_emp IS NULL) = (v_pos IS NULL) THEN RAISE EXCEPTION 'Choose a person or a seat to move'; END IF;
  IF v_dept IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a department from this company';
  END IF;
  IF coalesce(v_pay, 0) < 0 OR coalesce(v_budget, 0) < 0 OR coalesce(v_pay, 0) >= 10000000000 OR coalesce(v_budget, 0) >= 10000000000 THEN
    RAISE EXCEPTION 'Amounts must be zero or more';
  END IF;

  IF v_emp IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant AND (end_date IS NULL OR end_date >= current_date)) THEN
      RAISE EXCEPTION 'That person was not found';
    END IF;
    IF v_mgr = v_emp THEN RAISE EXCEPTION 'Someone cannot be their own manager'; END IF;
    IF v_mgr IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_mgr AND tenant_id = p_tenant AND (end_date IS NULL OR end_date >= current_date)) THEN
      RAISE EXCEPTION 'Choose a manager from this company';
    END IF;
    IF v_newpos IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.positions WHERE id = v_newpos AND tenant_id = p_tenant AND status = 'active') THEN
      RAISE EXCEPTION 'Choose an open position from this company';
    END IF;
    IF v_rep IS NOT NULL OR v_budget IS NOT NULL THEN
      RAISE EXCEPTION 'Reports-to seat and budget belong to a seat move';
    END IF;
    DELETE FROM hr.reorg_moves WHERE scenario_id = p_scenario AND kind = 'person' AND employee_id = v_emp;
    IF coalesce(v_mgr::text, v_dept::text, v_newpos::text, v_pay::text) IS NULL THEN RETURN NULL; END IF;
    INSERT INTO hr.reorg_moves (tenant_id, scenario_id, kind, employee_id, new_manager_id, new_department_id, new_position_id, new_pay_amount)
    VALUES (p_tenant, p_scenario, 'person', v_emp, v_mgr, v_dept, v_newpos, v_pay) RETURNING id INTO v_id;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM hr.positions WHERE id = v_pos AND tenant_id = p_tenant AND status <> 'closed') THEN
      RAISE EXCEPTION 'Position not found';
    END IF;
    IF v_rep = v_pos THEN RAISE EXCEPTION 'A seat cannot report to itself'; END IF;
    IF v_rep IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.positions WHERE id = v_rep AND tenant_id = p_tenant AND status <> 'closed') THEN
      RAISE EXCEPTION 'Choose a seat from this company';
    END IF;
    IF v_mgr IS NOT NULL OR v_newpos IS NOT NULL OR v_pay IS NOT NULL THEN
      RAISE EXCEPTION 'Manager, position and pay belong to a person move';
    END IF;
    DELETE FROM hr.reorg_moves WHERE scenario_id = p_scenario AND kind = 'seat' AND position_id = v_pos;
    IF coalesce(v_rep::text, v_dept::text, v_budget::text) IS NULL THEN RETURN NULL; END IF;
    INSERT INTO hr.reorg_moves (tenant_id, scenario_id, kind, position_id, new_reports_to_id, new_department_id, new_budget_amount)
    VALUES (p_tenant, p_scenario, 'seat', v_pos, v_rep, v_dept, v_budget) RETURNING id INTO v_id;
  END IF;
  UPDATE hr.reorg_scenarios SET updated_at = now() WHERE id = p_scenario;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION hr.reorg_move_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_scenario uuid;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  SELECT scenario_id INTO v_scenario FROM hr.reorg_moves WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Move not found'; END IF;
  PERFORM hr.reorg_draft(p_tenant, v_scenario);
  DELETE FROM hr.reorg_moves WHERE id = p_id;
END $$;

-- Before and after for one scenario.
CREATE OR REPLACE FUNCTION hr.reorg_preview(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.reorg_scenarios; v_people jsonb; v_seats jsonb; v_moves jsonb; v_problems jsonb := '[]'::jsonb; v_cost jsonb;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  SELECT * INTO s FROM hr.reorg_scenarios WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scenario not found'; END IF;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.reorg_people (
    id uuid, name text, job_title text, manager_before uuid, manager_after uuid, dept_before uuid, dept_after uuid,
    seat_before uuid, seat_after uuid, cost_before numeric, cost_after numeric, moved boolean, left_company boolean) ON COMMIT DROP;
  TRUNCATE pg_temp.reorg_people;
  INSERT INTO pg_temp.reorg_people
  SELECT e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), e.job_title,
         e.manager_id, coalesce(m.new_manager_id, e.manager_id),
         e.department_id, coalesce(m.new_department_id, np.department_id, e.department_id),
         cp.id, coalesce(m.new_position_id, cp.id),
         hr.reorg_annual(c.pay_type, c.amount, c.hours_per_week),
         hr.reorg_annual(c.pay_type, coalesce(m.new_pay_amount, c.amount), c.hours_per_week),
         m.id IS NOT NULL, false
  FROM hr.employees e
  LEFT JOIN hr.reorg_moves m ON m.scenario_id = s.id AND m.kind = 'person' AND m.employee_id = e.id
  LEFT JOIN hr.positions np ON np.id = m.new_position_id
  LEFT JOIN LATERAL (SELECT p.id FROM hr.positions p WHERE p.tenant_id = p_tenant AND p.employee_id = e.id LIMIT 1) cp ON true
  LEFT JOIN hr.compensation c ON c.employee_id = e.id AND c.tenant_id = p_tenant
  WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date OR m.id IS NOT NULL);
  UPDATE pg_temp.reorg_people r SET left_company = true
  FROM hr.employees e WHERE e.id = r.id AND e.end_date IS NOT NULL AND e.end_date < current_date;

  -- Problems
  SELECT v_problems || coalesce(jsonb_agg(jsonb_build_object('kind', 'left', 'employee_id', id, 'text', name || ' has left the company')), '[]'::jsonb)
    INTO v_problems FROM pg_temp.reorg_people WHERE moved AND left_company;
  SELECT v_problems || coalesce(jsonb_agg(jsonb_build_object('kind', 'manager_left', 'employee_id', r.id,
           'text', r.name || ' would report to someone who has left')), '[]'::jsonb)
    INTO v_problems FROM pg_temp.reorg_people r
    JOIN hr.employees mg ON mg.id = r.manager_after
    WHERE r.moved AND mg.end_date IS NOT NULL AND mg.end_date < s.effective_date;
  SELECT v_problems || coalesce(jsonb_agg(jsonb_build_object('kind', 'seat_twice', 'position_id', seat_after,
           'text', 'Two or more people would sit in the same position')), '[]'::jsonb)
    INTO v_problems FROM (SELECT seat_after FROM pg_temp.reorg_people WHERE seat_after IS NOT NULL GROUP BY seat_after HAVING count(*) > 1) d;
  WITH RECURSIVE walk(start, cur, depth, path) AS (
    SELECT id, manager_after, 1, ARRAY[id] FROM pg_temp.reorg_people WHERE manager_after IS NOT NULL
    UNION ALL
    SELECT w.start, r.manager_after, w.depth + 1, w.path || w.cur
    FROM walk w JOIN pg_temp.reorg_people r ON r.id = w.cur
    WHERE r.manager_after IS NOT NULL AND NOT (w.cur = ANY (w.path)) AND w.depth < 200
  )
  SELECT v_problems || coalesce(jsonb_agg(DISTINCT jsonb_build_object('kind', 'loop', 'employee_id', r.id,
           'text', r.name || ' would end up reporting to themselves through the chain')), '[]'::jsonb)
    INTO v_problems FROM walk w JOIN pg_temp.reorg_people r ON r.id = w.start WHERE w.cur = w.start;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'job_title', r.job_title, 'moved', r.moved,
           'manager_before', r.manager_before, 'manager_after', r.manager_after,
           'department_before', r.dept_before, 'department_after', r.dept_after,
           'department_before_name', db.name, 'department_after_name', da.name,
           'position_before', r.seat_before, 'position_after', r.seat_after,
           'cost_before', r.cost_before, 'cost_after', r.cost_after) ORDER BY r.name), '[]'::jsonb)
    INTO v_people FROM pg_temp.reorg_people r
    LEFT JOIN hr.departments db ON db.id = r.dept_before LEFT JOIN hr.departments da ON da.id = r.dept_after
    WHERE NOT r.left_company OR r.moved;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'position_number', p.position_number, 'title', rp.title,
           'moved', m.id IS NOT NULL, 'status', p.status, 'employee_id', p.employee_id,
           'reports_to_before', p.reports_to_id, 'reports_to_after', coalesce(m.new_reports_to_id, p.reports_to_id),
           'department_before', p.department_id, 'department_after', coalesce(m.new_department_id, p.department_id),
           'budget_before', p.budget_amount, 'budget_after', coalesce(m.new_budget_amount, p.budget_amount)) ORDER BY p.position_number), '[]'::jsonb)
    INTO v_seats FROM hr.positions p
    LEFT JOIN hr.role_profiles rp ON rp.id = p.role_id
    LEFT JOIN hr.reorg_moves m ON m.scenario_id = s.id AND m.kind = 'seat' AND m.position_id = p.id
    WHERE p.tenant_id = p_tenant AND p.status <> 'closed';

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind, 'employee_id', m.employee_id, 'position_id', m.position_id,
           'new_manager_id', m.new_manager_id, 'new_department_id', m.new_department_id, 'new_position_id', m.new_position_id,
           'new_reports_to_id', m.new_reports_to_id, 'new_pay_amount', m.new_pay_amount, 'new_budget_amount', m.new_budget_amount)
           ORDER BY m.created_at), '[]'::jsonb)
    INTO v_moves FROM hr.reorg_moves m WHERE m.scenario_id = s.id;

  SELECT jsonb_build_object(
      'pay_before', coalesce(sum(cost_before) FILTER (WHERE NOT left_company), 0),
      'pay_after',  coalesce(sum(cost_after) FILTER (WHERE NOT left_company), 0))
    INTO v_cost FROM pg_temp.reorg_people;
  SELECT v_cost || jsonb_build_object(
      'seats_before', coalesce(sum(p.budget_amount), 0),
      'seats_after',  coalesce(sum(coalesce(m.new_budget_amount, p.budget_amount)), 0))
    INTO v_cost FROM hr.positions p
    LEFT JOIN hr.reorg_moves m ON m.scenario_id = s.id AND m.kind = 'seat' AND m.position_id = p.id
    WHERE p.tenant_id = p_tenant AND p.status <> 'closed';
  v_cost := v_cost || jsonb_build_object(
      'pay_change', (v_cost->>'pay_after')::numeric - (v_cost->>'pay_before')::numeric,
      'seat_change', (v_cost->>'seats_after')::numeric - (v_cost->>'seats_before')::numeric);

  RETURN jsonb_build_object('scenario', to_jsonb(s), 'moves', v_moves, 'people', v_people, 'seats', v_seats,
                            'cost', v_cost, 'problems', v_problems,
                            'departments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) ORDER BY d.name)
                                                     FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb));
END $$;

-- Apply the whole scenario on its effective date. All or nothing.
CREATE OR REPLACE FUNCTION hr.reorg_apply(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s hr.reorg_scenarios; v_preview jsonb; m record; v_data jsonb; v_title text; v_people int := 0; v_seats int := 0;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  IF NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can apply a reorg' USING ERRCODE = '42501'; END IF;
  s := hr.reorg_draft(p_tenant, p_id);
  IF NOT EXISTS (SELECT 1 FROM hr.reorg_moves WHERE scenario_id = p_id) THEN RAISE EXCEPTION 'Add at least one move first'; END IF;
  v_preview := hr.reorg_preview(p_tenant, p_id);
  IF jsonb_array_length(v_preview->'problems') > 0 THEN
    RAISE EXCEPTION 'Fix the problems first: %', (v_preview->'problems'->0->>'text');
  END IF;

  -- Seats first, so people land in seats that already have their new shape
  FOR m IN SELECT * FROM hr.reorg_moves WHERE scenario_id = p_id AND kind = 'seat' LOOP
    UPDATE hr.positions SET
      reports_to_id = coalesce(m.new_reports_to_id, reports_to_id),
      department_id = coalesce(m.new_department_id, department_id),
      budget_amount = coalesce(m.new_budget_amount, budget_amount),
      updated_at = now()
    WHERE id = m.position_id AND tenant_id = p_tenant;
    v_seats := v_seats + 1;
  END LOOP;

  FOR m IN SELECT rm.*, np.department_id AS seat_dept, np.role_id AS seat_role
           FROM hr.reorg_moves rm LEFT JOIN hr.positions np ON np.id = rm.new_position_id
           WHERE rm.scenario_id = p_id AND rm.kind = 'person' LOOP
    v_title := NULL;
    IF m.new_position_id IS NOT NULL THEN
      SELECT left(title, 100) INTO v_title FROM hr.role_profiles WHERE id = m.seat_role;
      -- Free the person's old seat and take the new one
      UPDATE hr.positions SET employee_id = NULL, filled_at = NULL, updated_at = now()
      WHERE tenant_id = p_tenant AND employee_id = m.employee_id AND id <> m.new_position_id;
      UPDATE hr.positions SET employee_id = m.employee_id, filled_at = s.effective_date, updated_at = now()
      WHERE id = m.new_position_id AND tenant_id = p_tenant;
    END IF;
    v_data := jsonb_strip_nulls(jsonb_build_object(
      'effective_from', s.effective_date,
      'reason', CASE WHEN m.new_department_id IS NOT NULL OR m.new_position_id IS NOT NULL THEN 'transfer'
                     WHEN m.new_manager_id IS NOT NULL THEN 'manager_change' ELSE 'pay_change' END,
      'manager_id', m.new_manager_id,
      'department_id', coalesce(m.new_department_id, m.seat_dept),
      'job_title', v_title,
      'pay_amount', m.new_pay_amount,
      'pay_type', CASE WHEN m.new_pay_amount IS NOT NULL THEN
                    coalesce((SELECT pay_type FROM hr.compensation WHERE employee_id = m.employee_id AND tenant_id = p_tenant), 'salary') END,
      'note', left('Reorg: ' || s.name, 500)));
    PERFORM hr.employment_change_save(p_tenant, m.employee_id, v_data);
    v_people := v_people + 1;
  END LOOP;

  UPDATE hr.reorg_scenarios SET status = 'applied', applied_by = auth.uid(), applied_at = now(), updated_at = now() WHERE id = p_id;
  RETURN jsonb_build_object('people', v_people, 'seats', v_seats, 'effective_date', s.effective_date);
END $$;

REVOKE ALL ON FUNCTION hr.reorg_annual(text, numeric, numeric), hr.reorg_draft(uuid, uuid), hr.reorg_list(uuid),
  hr.reorg_save(uuid, uuid, jsonb), hr.reorg_delete(uuid, uuid), hr.reorg_move_save(uuid, uuid, jsonb),
  hr.reorg_move_delete(uuid, uuid), hr.reorg_preview(uuid, uuid), hr.reorg_apply(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.reorg_list(uuid), hr.reorg_save(uuid, uuid, jsonb), hr.reorg_delete(uuid, uuid),
  hr.reorg_move_save(uuid, uuid, jsonb), hr.reorg_move_delete(uuid, uuid), hr.reorg_preview(uuid, uuid),
  hr.reorg_apply(uuid, uuid) TO authenticated;
