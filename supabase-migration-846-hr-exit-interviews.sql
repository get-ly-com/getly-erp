-- 846 (formerly 831): Exit interviews in HR (/saas/hr/exit-interviews), hooked into offboarding (hr.offboardings).
-- When an offboarding starts, HR can send the leaver an exit survey (hr.exit_interview_send) which they fill in
-- themselves in the app while their login is still active, or HR records an interview held in person.
-- Each interview records the leaving date and type, a primary and secondary reason from a standard list, 1 to 5 ratings
-- (manager, team, pay, growth, workload, culture), would they return, would they recommend, comments, who interviewed
-- them, a status (sent, completed, declined) and HR's regrettable flag.
-- Privacy: only HR managers (owners, admins, or anyone Access lets manage HR) see individual answers, and never the
-- leaver's own line manager, even when that manager is an admin. Analytics hide every cut with fewer than 5 leavers,
-- plus the next smallest cut when the hidden ones could be worked out by subtraction.
-- The table is read only through these functions; RLS is on and the table is not granted to anyone.

CREATE TABLE IF NOT EXISTS hr.exit_interviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  offboarding_id uuid REFERENCES hr.offboardings(id) ON DELETE SET NULL,
  department_id uuid REFERENCES hr.departments(id) ON DELETE SET NULL,   -- department when they left
  manager_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,        -- line manager when they left, never shown the answers
  method text NOT NULL DEFAULT 'in_person' CHECK (method IN ('survey', 'in_person')),
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent', 'completed', 'declined')),
  leaving_date date,
  leaving_type text CHECK (leaving_type IS NULL OR leaving_type IN ('resigned', 'dismissed', 'redundancy', 'retired', 'contract_end', 'mutual')),
  primary_reason text CHECK (primary_reason IS NULL OR primary_reason IN ('pay', 'career_growth', 'manager', 'workload', 'culture',
    'flexibility', 'relocation', 'personal', 'better_offer', 'other')),
  secondary_reason text CHECK (secondary_reason IS NULL OR secondary_reason IN ('pay', 'career_growth', 'manager', 'workload', 'culture',
    'flexibility', 'relocation', 'personal', 'better_offer', 'other')),
  rating_manager smallint CHECK (rating_manager BETWEEN 1 AND 5),
  rating_team smallint CHECK (rating_team BETWEEN 1 AND 5),
  rating_pay smallint CHECK (rating_pay BETWEEN 1 AND 5),
  rating_growth smallint CHECK (rating_growth BETWEEN 1 AND 5),
  rating_workload smallint CHECK (rating_workload BETWEEN 1 AND 5),
  rating_culture smallint CHECK (rating_culture BETWEEN 1 AND 5),
  would_return boolean,
  would_recommend boolean,
  comments text CHECK (comments IS NULL OR length(comments) <= 10000),
  interviewer_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  interviewed_on date,
  regrettable boolean,                                                   -- HR's flag; null means not decided
  self_completed boolean NOT NULL DEFAULT false,
  sent_at timestamptz,
  completed_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (secondary_reason IS NULL OR secondary_reason IS DISTINCT FROM primary_reason)
);
CREATE INDEX IF NOT EXISTS exit_interviews_tenant_idx ON hr.exit_interviews (tenant_id, leaving_date DESC);
CREATE INDEX IF NOT EXISTS exit_interviews_employee_idx ON hr.exit_interviews (employee_id);
CREATE INDEX IF NOT EXISTS exit_interviews_manager_idx ON hr.exit_interviews (manager_id);
CREATE INDEX IF NOT EXISTS exit_interviews_interviewer_idx ON hr.exit_interviews (interviewer_id);
CREATE INDEX IF NOT EXISTS exit_interviews_department_idx ON hr.exit_interviews (department_id);
CREATE UNIQUE INDEX IF NOT EXISTS exit_interviews_offboarding_uq ON hr.exit_interviews (offboarding_id) WHERE offboarding_id IS NOT NULL;

ALTER TABLE hr.exit_interviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.exit_interviews FROM anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.exit_k() RETURNS int LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 5 $$;

CREATE OR REPLACE FUNCTION hr.exit_me(p_tenant uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY end_date NULLS FIRST LIMIT 1;
$$;

-- HR managers: owners, admins, or anyone Access lets manage HR
CREATE OR REPLACE FUNCTION hr.exit_admin(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant)
    OR (access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow');
$$;

CREATE OR REPLACE FUNCTION hr.exit_require_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
END $$;

-- True when the caller is the leaver's line manager (then the answers stay hidden from them)
CREATE OR REPLACE FUNCTION hr.exit_is_their_manager(p_tenant uuid, x hr.exit_interviews)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(hr.exit_me(p_tenant) IS NOT NULL AND hr.exit_me(p_tenant) <> x.employee_id AND hr.exit_me(p_tenant) IN (
    x.manager_id, (SELECT e.manager_id FROM hr.employees e WHERE e.id = x.employee_id)), false);
$$;

CREATE OR REPLACE FUNCTION hr.exit_type_from_offboarding(p_reason text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_reason IN ('resigned', 'dismissed', 'redundancy', 'retired', 'contract_end') THEN p_reason END;
$$;

-- One interview as JSON. p_answers false leaves out every answer (for the leaver's manager).
CREATE OR REPLACE FUNCTION hr.exit_json(x hr.exit_interviews, p_answers boolean)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', x.id, 'employee_id', x.employee_id, 'employee', hr.person_name(x.employee_id),
    'job_title', (SELECT e.job_title FROM hr.employees e WHERE e.id = x.employee_id),
    'has_login', (SELECT e.user_id IS NOT NULL FROM hr.employees e WHERE e.id = x.employee_id),
    'department_id', x.department_id, 'department', (SELECT d.name FROM hr.departments d WHERE d.id = x.department_id),
    'offboarding_id', x.offboarding_id, 'method', x.method, 'status', x.status,
    'leaving_date', x.leaving_date, 'leaving_type', x.leaving_type,
    'interviewer_id', x.interviewer_id, 'interviewer', hr.person_name(x.interviewer_id), 'interviewed_on', x.interviewed_on,
    'self_completed', x.self_completed, 'sent_at', x.sent_at, 'completed_at', x.completed_at, 'updated_at', x.updated_at,
    'answers_hidden', NOT p_answers)
  || CASE WHEN p_answers THEN jsonb_build_object(
    'primary_reason', x.primary_reason, 'secondary_reason', x.secondary_reason,
    'rating_manager', x.rating_manager, 'rating_team', x.rating_team, 'rating_pay', x.rating_pay,
    'rating_growth', x.rating_growth, 'rating_workload', x.rating_workload, 'rating_culture', x.rating_culture,
    'would_return', x.would_return, 'would_recommend', x.would_recommend, 'comments', x.comments,
    'regrettable', x.regrettable) ELSE '{}'::jsonb END;
$$;

-- Small-number suppression for one cut. Each row carries n (leavers in it). Rows with 1 to 4 are hidden; when the
-- hidden rows add up to 1 to 4 and could be worked out from the total, the smallest shown row is hidden too.
-- A hidden row keeps only key, label and hidden.
CREATE OR REPLACE FUNCTION hr.exit_suppress(p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v_hidden_sum int; v_extra int; v_out jsonb := '[]'::jsonb; r jsonb; i int := 0; v_k int := hr.exit_k();
BEGIN
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN RETURN '[]'::jsonb; END IF;
  SELECT coalesce(sum((e->>'n')::int), 0) INTO v_hidden_sum FROM jsonb_array_elements(p_rows) e
    WHERE (e->>'n')::int BETWEEN 1 AND v_k - 1;
  IF v_hidden_sum BETWEEN 1 AND v_k - 1 THEN
    SELECT o - 1 INTO v_extra FROM jsonb_array_elements(p_rows) WITH ORDINALITY t(e, o)
      WHERE (e->>'n')::int >= v_k ORDER BY (e->>'n')::int, o LIMIT 1;
  END IF;
  FOR r IN SELECT e FROM jsonb_array_elements(p_rows) e LOOP
    IF ((r->>'n')::int BETWEEN 1 AND v_k - 1) OR i = v_extra THEN
      v_out := v_out || jsonb_build_array(jsonb_build_object('key', r->'key', 'label', r->'label', 'hidden', true));
    ELSE
      v_out := v_out || jsonb_build_array(r || jsonb_build_object('hidden', false));
    END IF;
    i := i + 1;
  END LOOP;
  RETURN v_out;
END $$;

-- Bell alert to the leaver (skipped for the person acting)
CREATE OR REPLACE FUNCTION hr.exit_notify(x hr.exit_interviews, p_user uuid, p_title text, p_body text, p_key text)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT x.tenant_id, p_user, left(p_title, 200), left(p_body, 1000), '/saas/hr/exit-interviews?take=' || x.id, p_key
  WHERE p_user IS NOT NULL AND p_user IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Checks and applies the answer fields of p_data to an interview row
CREATE OR REPLACE FUNCTION hr.exit_apply_answers(x hr.exit_interviews, p_data jsonb)
RETURNS hr.exit_interviews LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE k text; v int;
BEGIN
  IF p_data ? 'primary_reason' THEN x.primary_reason := nullif(p_data->>'primary_reason', ''); END IF;
  IF p_data ? 'secondary_reason' THEN x.secondary_reason := nullif(p_data->>'secondary_reason', ''); END IF;
  IF x.primary_reason IS NOT NULL AND x.primary_reason NOT IN ('pay', 'career_growth', 'manager', 'workload', 'culture',
      'flexibility', 'relocation', 'personal', 'better_offer', 'other') THEN RAISE EXCEPTION 'Choose a main reason from the list'; END IF;
  IF x.secondary_reason IS NOT NULL AND x.secondary_reason NOT IN ('pay', 'career_growth', 'manager', 'workload', 'culture',
      'flexibility', 'relocation', 'personal', 'better_offer', 'other') THEN RAISE EXCEPTION 'Choose a second reason from the list'; END IF;
  IF x.secondary_reason IS NOT NULL AND x.primary_reason IS NULL THEN RAISE EXCEPTION 'Choose the main reason first'; END IF;
  IF x.secondary_reason = x.primary_reason THEN x.secondary_reason := NULL; END IF;
  FOREACH k IN ARRAY ARRAY['manager', 'team', 'pay', 'growth', 'workload', 'culture'] LOOP
    IF p_data ? ('rating_' || k) THEN
      v := nullif(p_data->>('rating_' || k), '')::int;
      IF v IS NOT NULL AND (v < 1 OR v > 5) THEN RAISE EXCEPTION 'Ratings go from 1 to 5'; END IF;
      CASE k
        WHEN 'manager' THEN x.rating_manager := v; WHEN 'team' THEN x.rating_team := v; WHEN 'pay' THEN x.rating_pay := v;
        WHEN 'growth' THEN x.rating_growth := v; WHEN 'workload' THEN x.rating_workload := v; ELSE x.rating_culture := v;
      END CASE;
    END IF;
  END LOOP;
  IF p_data ? 'would_return' THEN x.would_return := CASE WHEN p_data->>'would_return' IN ('true', 'false') THEN (p_data->>'would_return')::boolean END; END IF;
  IF p_data ? 'would_recommend' THEN x.would_recommend := CASE WHEN p_data->>'would_recommend' IN ('true', 'false') THEN (p_data->>'would_recommend')::boolean END; END IF;
  IF p_data ? 'comments' THEN x.comments := nullif(btrim(coalesce(p_data->>'comments', '')), ''); END IF;
  IF length(x.comments) > 10000 THEN RAISE EXCEPTION 'Comments can be up to 10,000 characters'; END IF;
  RETURN x;
END $$;

-- Read --------------------------------------------------------------------------------------------------------------

-- The page: the caller's role, their own survey to fill in, and for HR the interviews, leavers still to ask, and people
CREATE OR REPLACE FUNCTION hr.exit_interviews_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean; v_me uuid;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  v_admin := hr.exit_admin(p_tenant);
  v_me := hr.exit_me(p_tenant);
  RETURN jsonb_build_object(
    'role', CASE WHEN v_admin THEN 'admin' ELSE 'staff' END, 'me', v_me, 'today', current_date, 'min_group', hr.exit_k(),
    -- The caller's own surveys (never anyone else's)
    'mine', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'status', x.status, 'leaving_date', x.leaving_date,
        'sent_at', x.sent_at, 'completed_at', x.completed_at) ORDER BY x.created_at DESC)
      FROM hr.exit_interviews x WHERE x.tenant_id = p_tenant AND x.employee_id = v_me AND x.method = 'survey'), '[]'::jsonb),
    'interviews', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(hr.exit_json(x, NOT hr.exit_is_their_manager(p_tenant, x))
        ORDER BY coalesce(x.leaving_date, x.created_at::date) DESC, x.created_at DESC)
      FROM hr.exit_interviews x WHERE x.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    -- Leavers in offboarding (open, or left in the last 120 days) with no interview yet
    'to_ask', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('offboarding_id', o.id, 'employee_id', o.employee_id,
        'employee', hr.person_name(o.employee_id), 'job_title', e.job_title, 'last_day', o.last_day, 'reason', o.reason,
        'status', o.status, 'has_login', e.user_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members m
          WHERE m.tenant_id = p_tenant AND m.user_id = e.user_id)) ORDER BY o.last_day)
      FROM hr.offboardings o JOIN hr.employees e ON e.id = o.employee_id
      WHERE o.tenant_id = p_tenant AND (o.status = 'open' OR (o.status = 'ended' AND o.last_day >= current_date - 120))
        AND NOT EXISTS (SELECT 1 FROM hr.exit_interviews x WHERE x.employee_id = o.employee_id
          AND (x.offboarding_id = o.id OR x.leaving_date = o.last_day))), '[]'::jsonb) ELSE '[]'::jsonb END,
    'people', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id),
        'job_title', e.job_title, 'end_date', e.end_date, 'is_me', e.id = v_me,
        'active', e.end_date IS NULL OR e.end_date >= current_date)
      ORDER BY (e.end_date IS NOT NULL AND e.end_date < current_date), e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END
  );
END $$;

-- One survey for the leaver to fill in (only their own, only while it is waiting for them)
CREATE OR REPLACE FUNCTION hr.exit_interview_take(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  SELECT * INTO x FROM hr.exit_interviews WHERE id = p_id AND tenant_id = p_tenant;
  IF x.id IS NULL OR x.employee_id IS DISTINCT FROM hr.exit_me(p_tenant) THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  RETURN jsonb_build_object('id', x.id, 'status', x.status, 'leaving_date', x.leaving_date, 'company',
    (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant), 'name', hr.person_name(x.employee_id));
END $$;

-- What the offboarding screen needs: the latest interview for this person, and whether a survey can be sent
CREATE OR REPLACE FUNCTION hr.exit_interview_for_employee(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews; e hr.employees;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  IF NOT hr.exit_admin(p_tenant) THEN RETURN jsonb_build_object('can', false); END IF;
  SELECT * INTO e FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Employee not found'; END IF;
  SELECT * INTO x FROM hr.exit_interviews WHERE employee_id = p_employee AND tenant_id = p_tenant ORDER BY created_at DESC LIMIT 1;
  RETURN jsonb_build_object('can', true,
    'has_login', e.user_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = e.user_id),
    'interview', CASE WHEN x.id IS NOT NULL THEN jsonb_build_object('id', x.id, 'status', x.status, 'method', x.method,
      'sent_at', x.sent_at, 'completed_at', x.completed_at) END);
END $$;

-- Analytics for HR: turnover from hr.employees, and reasons, ratings and regrettable leavers from the interviews.
-- Every cut with fewer than 5 leavers is hidden.
CREATE OR REPLACE FUNCTION hr.exit_interview_analytics(p_tenant uuid, p_months int DEFAULT 12)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_months int := least(greatest(coalesce(p_months, 12), 3), 36);
  v_from date := (date_trunc('month', current_date) - make_interval(months => least(greatest(coalesce(p_months, 12), 3), 36) - 1))::date;
  v_k int := hr.exit_k();
  v_monthly jsonb; v_depts jsonb; v_reasons jsonb; v_any jsonb; v_ratings jsonb; v_trend jsonb; v_reg jsonb; v_status jsonb;
  v_leavers int; v_hc numeric; v_done int; v_flagged int;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.exit_admin(p_tenant), 'Only HR managers can see exit interview analytics');

  -- Turnover by month: leavers whose end date falls in the month (and has passed), over the average headcount
  WITH m AS (
    SELECT g::date AS m_start, least((g + interval '1 month - 1 day')::date, current_date) AS m_end
    FROM generate_series(v_from, date_trunc('month', current_date)::date, interval '1 month') g
  ), r AS (
    SELECT m.m_start,
      (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.end_date BETWEEN m.m_start AND m.m_end)::int AS n,
      ((SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.start_date <= m.m_start AND (e.end_date IS NULL OR e.end_date >= m.m_start))
       + (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.start_date <= m.m_end AND (e.end_date IS NULL OR e.end_date >= m.m_end))
      ) / 2.0 AS hc
    FROM m
  )
  SELECT jsonb_agg(jsonb_build_object('key', to_char(m_start, 'YYYY-MM'), 'label', to_char(m_start, 'Mon YYYY'), 'n', n,
      'headcount', round(hc, 1), 'turnover_pct', CASE WHEN hc > 0 THEN round(n * 100.0 / hc, 1) END) ORDER BY m_start),
    sum(n), avg(hc)
    INTO v_monthly, v_leavers, v_hc FROM r;

  -- Turnover by department over the whole period (current department of each person)
  WITH d AS (
    SELECT e.department_id,
      count(*) FILTER (WHERE e.end_date BETWEEN v_from AND current_date)::int AS n,
      (count(*) FILTER (WHERE e.start_date <= v_from AND (e.end_date IS NULL OR e.end_date >= v_from))
       + count(*) FILTER (WHERE e.start_date <= current_date AND (e.end_date IS NULL OR e.end_date >= current_date))) / 2.0 AS hc
    FROM hr.employees e WHERE e.tenant_id = p_tenant GROUP BY e.department_id
  ), di AS (
    SELECT x.department_id, count(*)::int AS done,
      round(avg((coalesce(x.rating_manager, 0) + coalesce(x.rating_team, 0) + coalesce(x.rating_pay, 0) + coalesce(x.rating_growth, 0)
        + coalesce(x.rating_workload, 0) + coalesce(x.rating_culture, 0))::numeric
        / nullif((x.rating_manager IS NOT NULL)::int + (x.rating_team IS NOT NULL)::int + (x.rating_pay IS NOT NULL)::int
        + (x.rating_growth IS NOT NULL)::int + (x.rating_workload IS NOT NULL)::int + (x.rating_culture IS NOT NULL)::int, 0)), 2) AS avg_rating,
      mode() WITHIN GROUP (ORDER BY x.primary_reason) AS top_reason,
      count(*) FILTER (WHERE x.regrettable)::int AS regrettable
    FROM hr.exit_interviews x WHERE x.tenant_id = p_tenant AND x.status = 'completed'
      AND coalesce(x.leaving_date, x.completed_at::date) BETWEEN v_from AND current_date
    GROUP BY x.department_id
  )
  SELECT jsonb_agg(jsonb_build_object('key', coalesce(d.department_id::text, 'none'),
      'label', coalesce((SELECT dp.name FROM hr.departments dp WHERE dp.id = d.department_id), 'No department'),
      'n', d.n, 'headcount', round(d.hc, 1), 'turnover_pct', CASE WHEN d.hc > 0 THEN round(d.n * 100.0 / d.hc, 1) END,
      'interviews', coalesce(di.done, 0),
      -- interview answers in a department are shown only when 5 or more interviews back them
      'avg_rating', CASE WHEN coalesce(di.done, 0) >= v_k THEN di.avg_rating END,
      'top_reason', CASE WHEN coalesce(di.done, 0) >= v_k THEN di.top_reason END)
    ORDER BY d.n DESC)
    INTO v_depts FROM d LEFT JOIN di ON di.department_id IS NOT DISTINCT FROM d.department_id WHERE d.n > 0 OR d.hc > 0;

  -- Interviews in the period
  SELECT count(*) FILTER (WHERE status = 'completed')::int,
    jsonb_build_object('sent', count(*) FILTER (WHERE status = 'sent'), 'completed', count(*) FILTER (WHERE status = 'completed'),
      'declined', count(*) FILTER (WHERE status = 'declined'))
    INTO v_done, v_status
    FROM hr.exit_interviews WHERE tenant_id = p_tenant AND coalesce(leaving_date, created_at::date) BETWEEN v_from AND current_date + 120;

  -- Reasons as a share of completed interviews (main reason, and main or second reason)
  IF v_done >= v_k THEN
    WITH c AS (SELECT * FROM hr.exit_interviews WHERE tenant_id = p_tenant AND status = 'completed'
                 AND coalesce(leaving_date, created_at::date) BETWEEN v_from AND current_date + 120),
    k AS (SELECT unnest(ARRAY['pay', 'career_growth', 'manager', 'workload', 'culture', 'flexibility', 'relocation', 'personal', 'better_offer', 'other']) AS reason)
    SELECT jsonb_agg(jsonb_build_object('key', k.reason, 'count', (SELECT count(*) FROM c WHERE c.primary_reason = k.reason),
        'pct', round((SELECT count(*) FROM c WHERE c.primary_reason = k.reason) * 100.0 / nullif((SELECT count(*) FROM c WHERE c.primary_reason IS NOT NULL), 0), 1))
        ORDER BY (SELECT count(*) FROM c WHERE c.primary_reason = k.reason) DESC),
      jsonb_agg(jsonb_build_object('key', k.reason, 'count', (SELECT count(*) FROM c WHERE k.reason IN (c.primary_reason, c.secondary_reason)),
        'pct', round((SELECT count(*) FROM c WHERE k.reason IN (c.primary_reason, c.secondary_reason)) * 100.0 / nullif((SELECT count(*) FROM c WHERE c.primary_reason IS NOT NULL), 0), 1))
        ORDER BY (SELECT count(*) FROM c WHERE k.reason IN (c.primary_reason, c.secondary_reason)) DESC)
      INTO v_reasons, v_any FROM k;

    SELECT jsonb_build_object('n', count(*), 'manager', round(avg(rating_manager), 2), 'team', round(avg(rating_team), 2),
        'pay', round(avg(rating_pay), 2), 'growth', round(avg(rating_growth), 2), 'workload', round(avg(rating_workload), 2),
        'culture', round(avg(rating_culture), 2),
        'would_return_pct', round(count(*) FILTER (WHERE would_return) * 100.0 / nullif(count(would_return), 0), 1),
        'would_recommend_pct', round(count(*) FILTER (WHERE would_recommend) * 100.0 / nullif(count(would_recommend), 0), 1))
      INTO v_ratings
      FROM hr.exit_interviews WHERE tenant_id = p_tenant AND status = 'completed'
        AND coalesce(leaving_date, created_at::date) BETWEEN v_from AND current_date + 120;
  END IF;

  -- Rating trend by quarter of leaving
  WITH q AS (
    SELECT date_trunc('quarter', coalesce(leaving_date, completed_at::date))::date AS qs, count(*)::int AS n,
      round(avg(rating_manager), 2) AS manager, round(avg(rating_team), 2) AS team, round(avg(rating_pay), 2) AS pay,
      round(avg(rating_growth), 2) AS growth, round(avg(rating_workload), 2) AS workload, round(avg(rating_culture), 2) AS culture
    FROM hr.exit_interviews WHERE tenant_id = p_tenant AND status = 'completed'
      AND coalesce(leaving_date, completed_at::date) >= date_trunc('quarter', v_from)::date
    GROUP BY 1
  )
  SELECT jsonb_agg(jsonb_build_object('key', to_char(qs, 'YYYY-"Q"Q'), 'label', 'Q' || to_char(qs, 'Q YYYY'), 'n', n,
      'manager', manager, 'team', team, 'pay', pay, 'growth', growth, 'workload', workload, 'culture', culture) ORDER BY qs)
    INTO v_trend FROM q;

  -- Regrettable leavers (HR's flag on the interview record)
  SELECT count(*) FILTER (WHERE regrettable IS NOT NULL)::int,
    jsonb_build_object('regrettable', count(*) FILTER (WHERE regrettable), 'not_regrettable', count(*) FILTER (WHERE regrettable = false),
      'not_flagged', count(*) FILTER (WHERE regrettable IS NULL))
    INTO v_flagged, v_reg
    FROM hr.exit_interviews WHERE tenant_id = p_tenant AND coalesce(leaving_date, created_at::date) BETWEEN v_from AND current_date + 120;

  RETURN jsonb_build_object(
    'from', v_from, 'to', current_date, 'months', v_months, 'min_group', v_k,
    'leavers', CASE WHEN coalesce(v_leavers, 0) = 0 OR v_leavers >= v_k THEN coalesce(v_leavers, 0) END,
    'avg_headcount', round(coalesce(v_hc, 0), 1),
    'turnover_pct', CASE WHEN coalesce(v_leavers, 0) >= v_k AND v_hc > 0 THEN round(v_leavers * 100.0 / v_hc, 1)
                         WHEN coalesce(v_leavers, 0) = 0 THEN 0 END,
    'monthly', hr.exit_suppress(coalesce(v_monthly, '[]'::jsonb)),
    'departments', hr.exit_suppress(coalesce(v_depts, '[]'::jsonb)),
    'status', v_status, 'completed', v_done,
    'reasons', CASE WHEN v_done >= v_k THEN v_reasons END,
    'reasons_any', CASE WHEN v_done >= v_k THEN v_any END,
    'ratings', CASE WHEN v_done >= v_k THEN v_ratings END,
    'trend', hr.exit_suppress(coalesce(v_trend, '[]'::jsonb)),
    'regrettable', CASE WHEN v_flagged >= v_k THEN v_reg || jsonb_build_object('pct', round((v_reg->>'regrettable')::int * 100.0 / v_flagged, 1)) END,
    'flagged', v_flagged
  );
END $$;

-- Write -------------------------------------------------------------------------------------------------------------

-- From offboarding: send the leaver an exit survey they fill in themselves
CREATE OR REPLACE FUNCTION hr.exit_interview_send(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e hr.employees; o hr.offboardings; x hr.exit_interviews;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.exit_admin(p_tenant), 'Only HR managers can send exit surveys');
  SELECT * INTO e FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Employee not found'; END IF;
  IF e.id = hr.exit_me(p_tenant) THEN RAISE EXCEPTION 'You cannot send yourself an exit survey. Ask another HR manager.'; END IF;
  IF e.manager_id IS NOT NULL AND e.manager_id = hr.exit_me(p_tenant) THEN
    RAISE EXCEPTION 'You are their line manager, so another HR manager has to send this survey';
  END IF;
  IF e.user_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = e.user_id) THEN
    RAISE EXCEPTION 'They have no login to this company, so record the interview in person instead';
  END IF;
  SELECT * INTO o FROM hr.offboardings WHERE employee_id = p_employee AND tenant_id = p_tenant AND status <> 'cancelled'
    ORDER BY (status = 'open') DESC, created_at DESC LIMIT 1;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Start offboarding for them first'; END IF;
  IF EXISTS (SELECT 1 FROM hr.exit_interviews WHERE offboarding_id = o.id) THEN
    RAISE EXCEPTION 'An exit interview already exists for this offboarding';
  END IF;
  INSERT INTO hr.exit_interviews (tenant_id, employee_id, offboarding_id, department_id, manager_id, method, status,
      leaving_date, leaving_type, sent_at)
    VALUES (p_tenant, e.id, o.id, e.department_id, e.manager_id, 'survey', 'sent', o.last_day,
      hr.exit_type_from_offboarding(o.reason), now())
    RETURNING * INTO x;
  PERFORM hr.exit_notify(x, e.user_id, 'Your exit survey',
    'Please tell us about your time here. It takes about five minutes. Only HR sees your answers, not your manager.', 'exit-' || x.id);
  RETURN jsonb_build_object('id', x.id, 'status', x.status);
END $$;

-- HR creates or edits an interview (an in-person interview, or corrections to a survey)
CREATE OR REPLACE FUNCTION hr.exit_interview_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews; e hr.employees; o hr.offboardings; v_new boolean := p_id IS NULL; v_status text; v_type text;
  v_interviewer uuid; v_warnings text[] := '{}';
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.exit_admin(p_tenant), 'Only HR managers can record exit interviews');
  p_data := coalesce(p_data, '{}'::jsonb);
  IF v_new THEN
    SELECT * INTO e FROM hr.employees WHERE id = nullif(p_data->>'employee_id', '')::uuid AND tenant_id = p_tenant;
    IF e.id IS NULL THEN RAISE EXCEPTION 'Choose who is leaving'; END IF;
    SELECT * INTO o FROM hr.offboardings WHERE employee_id = e.id AND tenant_id = p_tenant AND status <> 'cancelled'
      ORDER BY (status = 'open') DESC, created_at DESC LIMIT 1;
    IF o.id IS NOT NULL AND EXISTS (SELECT 1 FROM hr.exit_interviews WHERE offboarding_id = o.id) THEN o := NULL; END IF;
    x.id := gen_random_uuid(); x.tenant_id := p_tenant; x.employee_id := e.id; x.offboarding_id := o.id;
    x.department_id := e.department_id; x.manager_id := e.manager_id; x.method := 'in_person'; x.status := 'completed';
    x.leaving_date := coalesce(o.last_day, e.end_date); x.leaving_type := hr.exit_type_from_offboarding(o.reason);
    x.self_completed := false; x.created_by := auth.uid(); x.created_at := now();
  ELSE
    SELECT * INTO x FROM hr.exit_interviews WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF x.id IS NULL THEN RAISE EXCEPTION 'That exit interview was not found'; END IF;
    SELECT * INTO e FROM hr.employees WHERE id = x.employee_id;
  END IF;
  IF hr.exit_is_their_manager(p_tenant, x) THEN
    RAISE EXCEPTION 'You are their line manager, so another HR manager has to handle this interview';
  END IF;
  IF e.id = hr.exit_me(p_tenant) THEN RAISE EXCEPTION 'Another HR manager has to record your own exit interview'; END IF;

  IF p_data ? 'leaving_date' THEN x.leaving_date := nullif(p_data->>'leaving_date', '')::date; END IF;
  IF p_data ? 'leaving_type' THEN
    v_type := nullif(p_data->>'leaving_type', '');
    IF v_type IS NOT NULL AND v_type NOT IN ('resigned', 'dismissed', 'redundancy', 'retired', 'contract_end', 'mutual') THEN
      RAISE EXCEPTION 'Choose how they are leaving';
    END IF;
    x.leaving_type := v_type;
  END IF;
  IF x.leaving_date IS NOT NULL AND x.leaving_date < e.start_date THEN RAISE EXCEPTION 'The leaving date cannot be before they started'; END IF;
  IF p_data ? 'interviewer_id' THEN
    v_interviewer := nullif(p_data->>'interviewer_id', '')::uuid;
    IF v_interviewer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_interviewer AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Choose who held the interview';
    END IF;
    IF v_interviewer = x.employee_id THEN RAISE EXCEPTION 'The interviewer cannot be the person leaving'; END IF;
    x.interviewer_id := v_interviewer;
  END IF;
  IF p_data ? 'interviewed_on' THEN x.interviewed_on := nullif(p_data->>'interviewed_on', '')::date; END IF;
  IF p_data ? 'regrettable' THEN
    x.regrettable := CASE WHEN p_data->>'regrettable' IN ('true', 'false') THEN (p_data->>'regrettable')::boolean END;
  END IF;
  IF p_data ? 'status' THEN
    v_status := p_data->>'status';
    IF v_status NOT IN ('sent', 'completed', 'declined') THEN RAISE EXCEPTION 'Choose a status'; END IF;
    IF v_status = 'sent' AND x.method <> 'survey' THEN RAISE EXCEPTION 'Only a survey can be waiting for the leaver'; END IF;
    x.status := v_status;
  END IF;
  x := hr.exit_apply_answers(x, p_data);
  IF x.status = 'completed' THEN
    x.completed_at := coalesce(x.completed_at, now());
    IF x.method = 'in_person' AND x.interviewed_on IS NULL THEN x.interviewed_on := current_date; END IF;
    IF x.primary_reason IS NULL THEN v_warnings := array_append(v_warnings, 'No main reason is recorded, so this interview is left out of the reasons chart.'); END IF;
  ELSIF x.status = 'declined' THEN
    x.completed_at := coalesce(x.completed_at, now());
  ELSE
    x.completed_at := NULL;
  END IF;
  IF x.method = 'in_person' AND x.interviewer_id IS NULL AND x.status = 'completed' THEN
    v_warnings := array_append(v_warnings, 'Say who held the interview.');
  END IF;
  IF x.interviewer_id IS NOT NULL AND x.interviewer_id IN (x.manager_id, e.manager_id) THEN
    v_warnings := array_append(v_warnings, 'The interviewer is their line manager. People tend to be more open with someone outside their team.');
  END IF;
  x.updated_at := now();

  IF v_new THEN
    INSERT INTO hr.exit_interviews SELECT x.*;
  ELSE
    UPDATE hr.exit_interviews SET leaving_date = x.leaving_date, leaving_type = x.leaving_type, status = x.status,
      primary_reason = x.primary_reason, secondary_reason = x.secondary_reason, rating_manager = x.rating_manager,
      rating_team = x.rating_team, rating_pay = x.rating_pay, rating_growth = x.rating_growth, rating_workload = x.rating_workload,
      rating_culture = x.rating_culture, would_return = x.would_return, would_recommend = x.would_recommend, comments = x.comments,
      interviewer_id = x.interviewer_id, interviewed_on = x.interviewed_on, regrettable = x.regrettable,
      completed_at = x.completed_at, updated_at = x.updated_at
    WHERE id = x.id;
  END IF;
  IF x.status <> 'sent' THEN
    UPDATE crm.notifications SET read_at = coalesce(read_at, now())
      WHERE tenant_id = p_tenant AND link = '/saas/hr/exit-interviews?take=' || x.id;
  END IF;
  RETURN jsonb_build_object('id', x.id, 'warnings', to_jsonb(v_warnings));
END $$;

-- HR's regrettable flag, from the list
CREATE OR REPLACE FUNCTION hr.exit_interview_flag(p_tenant uuid, p_id uuid, p_regrettable boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.exit_admin(p_tenant), 'Only HR managers can flag leavers');
  SELECT * INTO x FROM hr.exit_interviews WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF x.id IS NULL THEN RAISE EXCEPTION 'That exit interview was not found'; END IF;
  IF hr.exit_is_their_manager(p_tenant, x) THEN RAISE EXCEPTION 'You are their line manager, so another HR manager has to flag this leaver'; END IF;
  UPDATE hr.exit_interviews SET regrettable = p_regrettable, updated_at = now() WHERE id = x.id;
END $$;

-- The leaver fills in or declines their own survey, while their login is still active
CREATE OR REPLACE FUNCTION hr.exit_interview_submit(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews; v_me uuid; v_decline boolean := coalesce((p_data->>'decline')::boolean, false);
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  v_me := hr.exit_me(p_tenant);
  SELECT * INTO x FROM hr.exit_interviews WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  PERFORM access.check(p_tenant, false, x.id IS NOT NULL AND v_me IS NOT NULL AND x.employee_id = v_me,
    'That survey was not found');
  IF x.method <> 'survey' THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  IF x.status <> 'sent' THEN RAISE EXCEPTION 'This survey is already %', CASE x.status WHEN 'completed' THEN 'done. Thank you.' ELSE 'declined' END; END IF;
  IF v_decline THEN
    UPDATE hr.exit_interviews SET status = 'declined', completed_at = now(), updated_at = now() WHERE id = x.id;
  ELSE
    -- The leaver can answer the survey questions only; HR fields stay as they are
    x := hr.exit_apply_answers(x, coalesce(p_data, '{}'::jsonb) - 'regrettable');
    IF x.primary_reason IS NULL THEN RAISE EXCEPTION 'Choose the main reason you are leaving'; END IF;
    UPDATE hr.exit_interviews SET status = 'completed', self_completed = true, completed_at = now(), updated_at = now(),
      primary_reason = x.primary_reason, secondary_reason = x.secondary_reason, rating_manager = x.rating_manager,
      rating_team = x.rating_team, rating_pay = x.rating_pay, rating_growth = x.rating_growth, rating_workload = x.rating_workload,
      rating_culture = x.rating_culture, would_return = x.would_return, would_recommend = x.would_recommend, comments = x.comments
    WHERE id = x.id;
  END IF;
  UPDATE crm.notifications SET read_at = coalesce(read_at, now())
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND link = '/saas/hr/exit-interviews?take=' || x.id;
  RETURN jsonb_build_object('id', x.id, 'status', CASE WHEN v_decline THEN 'declined' ELSE 'completed' END);
END $$;

CREATE OR REPLACE FUNCTION hr.exit_interview_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x hr.exit_interviews;
BEGIN
  PERFORM hr.exit_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.exit_admin(p_tenant), 'Only HR managers can delete an exit interview');
  SELECT * INTO x FROM hr.exit_interviews WHERE id = p_id AND tenant_id = p_tenant;
  IF x.id IS NULL THEN RAISE EXCEPTION 'That exit interview was not found'; END IF;
  IF hr.exit_is_their_manager(p_tenant, x) THEN RAISE EXCEPTION 'You are their line manager, so another HR manager has to delete this'; END IF;
  DELETE FROM crm.notifications WHERE tenant_id = p_tenant AND link = '/saas/hr/exit-interviews?take=' || p_id;
  DELETE FROM hr.exit_interviews WHERE id = p_id;
END $$;

REVOKE ALL ON FUNCTION hr.exit_k(), hr.exit_me(uuid), hr.exit_admin(uuid), hr.exit_require_member(uuid),
  hr.exit_is_their_manager(uuid, hr.exit_interviews), hr.exit_type_from_offboarding(text), hr.exit_json(hr.exit_interviews, boolean),
  hr.exit_suppress(jsonb), hr.exit_notify(hr.exit_interviews, uuid, text, text, text), hr.exit_apply_answers(hr.exit_interviews, jsonb)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.exit_interviews_overview(uuid), hr.exit_interview_take(uuid, uuid), hr.exit_interview_for_employee(uuid, uuid),
  hr.exit_interview_analytics(uuid, int), hr.exit_interview_send(uuid, uuid), hr.exit_interview_save(uuid, uuid, jsonb),
  hr.exit_interview_flag(uuid, uuid, boolean), hr.exit_interview_submit(uuid, uuid, jsonb), hr.exit_interview_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.exit_interviews_overview(uuid), hr.exit_interview_take(uuid, uuid), hr.exit_interview_for_employee(uuid, uuid),
  hr.exit_interview_analytics(uuid, int), hr.exit_interview_send(uuid, uuid), hr.exit_interview_save(uuid, uuid, jsonb),
  hr.exit_interview_flag(uuid, uuid, boolean), hr.exit_interview_submit(uuid, uuid, jsonb), hr.exit_interview_delete(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

NOTIFY pgrst, 'reload schema';
