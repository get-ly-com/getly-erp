-- 133: Employee goals and check-ins (like BambooHR / Lattice goals)
CREATE TABLE IF NOT EXISTS hr.goals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  measure text,
  start_value numeric NOT NULL DEFAULT 0,
  target_value numeric NOT NULL DEFAULT 100,
  current_value numeric NOT NULL DEFAULT 0,
  unit text,
  due_date date,
  weight integer NOT NULL DEFAULT 1 CHECK (weight BETWEEN 1 AND 100),
  status text NOT NULL DEFAULT 'on_track' CHECK (status IN ('on_track','at_risk','off_track','done')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS goals_employee_idx ON hr.goals (tenant_id, employee_id);

CREATE TABLE IF NOT EXISTS hr.goal_checkins (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  goal_id uuid NOT NULL REFERENCES hr.goals(id) ON DELETE CASCADE,
  value numeric NOT NULL,
  note text,
  confidence integer CHECK (confidence BETWEEN 1 AND 5),
  status text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS goal_checkins_goal_idx ON hr.goal_checkins (goal_id, created_at DESC);

-- Reached only through the functions below
ALTER TABLE hr.goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.goal_checkins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.goals, hr.goal_checkins FROM PUBLIC, anon, authenticated;

-- Progress 0..100 from start toward target (works for goals that go down too)
CREATE OR REPLACE FUNCTION hr.goal_progress(p_start numeric, p_target numeric, p_current numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_target = p_start THEN CASE WHEN p_current >= p_target THEN 100 ELSE 0 END
    ELSE round(greatest(0, least(1, (p_current - p_start) / (p_target - p_start))) * 100, 1) END;
$$;

-- Managers see everyone; an employee sees their own goals
CREATE OR REPLACE FUNCTION hr.goal_access(p_tenant uuid, p_employee uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That person was not found' USING ERRCODE = 'P0002';
  END IF;
  IF hr.is_manager(p_tenant) THEN RETURN; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only managers or the person themself can see these goals' USING ERRCODE = '42501';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION hr.goals_list(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.goal_access(p_tenant, p_employee);
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(g) || jsonb_build_object(
      'progress', hr.goal_progress(g.start_value, g.target_value, g.current_value),
      'checkins', coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.created_at DESC) FROM hr.goal_checkins c WHERE c.goal_id = g.id), '[]'::jsonb))
    ORDER BY (g.status = 'done'), g.due_date NULLS LAST, g.created_at)
    FROM hr.goals g WHERE g.tenant_id = p_tenant AND g.employee_id = p_employee), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.goal_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id','')::uuid; v_emp uuid; v_row hr.goals;
BEGIN
  IF v_id IS NOT NULL THEN
    SELECT employee_id INTO v_emp FROM hr.goals WHERE id = v_id AND tenant_id = p_tenant;
    IF v_emp IS NULL THEN RAISE EXCEPTION 'That goal was not found' USING ERRCODE = 'P0002'; END IF;
  ELSE
    v_emp := nullif(p_data->>'employee_id','')::uuid;
  END IF;
  PERFORM hr.goal_access(p_tenant, v_emp);
  IF coalesce(btrim(p_data->>'title'),'') = '' THEN RAISE EXCEPTION 'Give the goal a title' USING ERRCODE = '22023'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.goals (tenant_id, employee_id, title, measure, start_value, target_value, current_value, unit, due_date, weight, status, created_by)
    VALUES (p_tenant, v_emp, btrim(p_data->>'title'), nullif(btrim(p_data->>'measure'),''),
      coalesce(nullif(p_data->>'start_value','')::numeric, 0), coalesce(nullif(p_data->>'target_value','')::numeric, 100),
      coalesce(nullif(p_data->>'current_value','')::numeric, nullif(p_data->>'start_value','')::numeric, 0),
      nullif(btrim(p_data->>'unit'),''), nullif(p_data->>'due_date','')::date,
      coalesce(nullif(p_data->>'weight','')::int, 1), coalesce(nullif(p_data->>'status',''), 'on_track'), auth.uid())
    RETURNING * INTO v_row;
  ELSE
    UPDATE hr.goals SET title = btrim(p_data->>'title'), measure = nullif(btrim(p_data->>'measure'),''),
      start_value = coalesce(nullif(p_data->>'start_value','')::numeric, start_value),
      target_value = coalesce(nullif(p_data->>'target_value','')::numeric, target_value),
      unit = nullif(btrim(p_data->>'unit'),''), due_date = nullif(p_data->>'due_date','')::date,
      weight = coalesce(nullif(p_data->>'weight','')::int, weight), status = coalesce(nullif(p_data->>'status',''), status),
      updated_at = now()
    WHERE id = v_id RETURNING * INTO v_row;
  END IF;
  RETURN to_jsonb(v_row);
END $$;

-- Records progress; status follows the confidence unless one is given
CREATE OR REPLACE FUNCTION hr.goal_checkin(p_tenant uuid, p_goal uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_goal hr.goals; v_value numeric; v_status text; v_conf int;
BEGIN
  SELECT * INTO v_goal FROM hr.goals WHERE id = p_goal AND tenant_id = p_tenant;
  IF v_goal.id IS NULL THEN RAISE EXCEPTION 'That goal was not found' USING ERRCODE = 'P0002'; END IF;
  PERFORM hr.goal_access(p_tenant, v_goal.employee_id);
  v_value := nullif(p_data->>'value','')::numeric;
  IF v_value IS NULL THEN RAISE EXCEPTION 'Enter the new value' USING ERRCODE = '22023'; END IF;
  v_conf := nullif(p_data->>'confidence','')::int;
  IF v_conf IS NOT NULL AND v_conf NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Confidence goes from 1 to 5' USING ERRCODE = '22023'; END IF;
  v_status := nullif(p_data->>'status','');
  IF v_status IS NULL THEN
    v_status := CASE WHEN hr.goal_progress(v_goal.start_value, v_goal.target_value, v_value) >= 100 THEN 'done'
      WHEN v_conf IS NULL THEN CASE WHEN v_goal.status = 'done' THEN 'on_track' ELSE v_goal.status END
      WHEN v_conf >= 4 THEN 'on_track' WHEN v_conf = 3 THEN 'at_risk' ELSE 'off_track' END;
  END IF;
  INSERT INTO hr.goal_checkins (tenant_id, goal_id, value, note, confidence, status, created_by)
  VALUES (p_tenant, p_goal, v_value, nullif(btrim(p_data->>'note'),''), v_conf, v_status, auth.uid());
  UPDATE hr.goals SET current_value = v_value, status = v_status, updated_at = now() WHERE id = p_goal RETURNING * INTO v_goal;
  RETURN to_jsonb(v_goal) || jsonb_build_object('progress', hr.goal_progress(v_goal.start_value, v_goal.target_value, v_goal.current_value));
END $$;

CREATE OR REPLACE FUNCTION hr.goal_delete(p_tenant uuid, p_goal uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_emp uuid;
BEGIN
  SELECT employee_id INTO v_emp FROM hr.goals WHERE id = p_goal AND tenant_id = p_tenant;
  IF v_emp IS NULL THEN RAISE EXCEPTION 'That goal was not found' USING ERRCODE = 'P0002'; END IF;
  PERFORM hr.goal_access(p_tenant, v_emp);
  DELETE FROM hr.goals WHERE id = p_goal;
END $$;

-- Per person: goals, done, at risk (at risk + off track), weighted average progress
CREATE OR REPLACE FUNCTION hr.goals_team(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only owners and admins can see the team overview' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'name') FROM (
    SELECT jsonb_build_object('employee_id', e.id, 'name', btrim(coalesce(e.first_name,'') || ' ' || coalesce(e.last_name,'')),
      'job_title', e.job_title, 'goals', count(g.id),
      'done', count(g.id) FILTER (WHERE g.status = 'done'),
      'at_risk', count(g.id) FILTER (WHERE g.status IN ('at_risk','off_track')),
      'progress', CASE WHEN count(g.id) = 0 THEN NULL ELSE round(sum(hr.goal_progress(g.start_value, g.target_value, g.current_value) * g.weight) / sum(g.weight), 1) END) AS x
    FROM hr.employees e LEFT JOIN hr.goals g ON g.employee_id = e.id AND g.tenant_id = p_tenant
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
    GROUP BY e.id) t), '[]'::jsonb);
END $$;

REVOKE ALL ON FUNCTION hr.goal_access(uuid, uuid), hr.goals_list(uuid, uuid), hr.goal_save(uuid, jsonb),
  hr.goal_checkin(uuid, uuid, jsonb), hr.goal_delete(uuid, uuid), hr.goals_team(uuid), hr.goal_progress(numeric, numeric, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.goals_list(uuid, uuid), hr.goal_save(uuid, jsonb), hr.goal_checkin(uuid, uuid, jsonb),
  hr.goal_delete(uuid, uuid), hr.goals_team(uuid), hr.goal_progress(numeric, numeric, numeric) TO authenticated;

NOTIFY pgrst, 'reload schema';
