-- 915: Leave policies (/saas/hr/leave-policies).
-- Extends hr.leave_types and hr.leave_balances with:
--   * Accrual. accrual = 'upfront' (default, the old behaviour: the whole year's allowance from day one, pro rata for
--     joiners and leavers, rounded to half days) or 'monthly' (one twelfth of the year's days is earned at the start
--     of each month of the leave year; a month the person only partly works earns that share of days, to 2 decimals).
--     book_ahead (monthly only): when false, people can book only what they will have earned by the leave's first day;
--     when true they can book the whole year's allowance straight away.
--   * Service-based entitlement. service_steps = [{"after_years": 5, "days": 22}, ...]. The step used is the highest one
--     the person has reached in completed years of service at the start of the leave year. No steps = days_per_year.
--   * Custom leave year. hr.settings.leave_year_start_month / leave_year_start_day (1 January by default). Leave year
--     2026 is the leave year that starts in 2026 (for a 1 April start: 1 Apr 2026 to 31 Mar 2027, label "2026/27").
--     hr.leave_year_of(tenant, date) gives the leave year a date falls in. Requests are counted in the leave year of
--     their first day, and a request cannot cross into the next leave year.
--   * Manual adjustments and time in lieu. hr.leave_adjustments: plus or minus days on one person's balance for one
--     type and leave year, with a reason (HR only). Time in lieu credits are adjustments of kind 'time_in_lieu' on a
--     leave type marked time_in_lieu; they can come from approved, unpaid overtime (migration 823): hours divided by the
--     person's hours a day (hours_per_week / 5 from hr.compensation, 8 by default), optionally at the overtime rate
--     (toil_at_overtime_rate). Overtime taken as time in lieu is never paid: hr.overtime_for_payroll leaves it out,
--     hr.overtime_mark_paid refuses it, and it cannot be cancelled or deleted while the credit exists (remove the credit
--     first and it goes back to the payroll queue).
-- Nothing changes for companies that do not switch these on: every new column defaults to the old behaviour and
-- leave_balances returns the same values for the keys it already had (checked against the old function for every
-- employee in every company when this was applied). New keys: accrual, accrued, adjusted, time_in_lieu,
-- entitlement_days, service_years, book_ahead, left_by_year_end, leave_year, leave_year_label, year_start, year_end,
-- as_of. For monthly accrual without book ahead, 'left' is what is left from what has been earned so far.
-- The team calendar (842) and overtime (823) keep working: they read hr.leave_requests / hr.leave_types names and
-- hr.overtime_requests, which keep every column.
-- Follow-up for hr-service (Railway, not changed here): GET /employees/:id and GET /balances/:id pass the calendar
-- year as p_year. For companies with a custom leave year they should call hr.leave_balances_on(p_tenant, p_employee,
-- p_date) with today / the request's first day instead. hr.me already uses the current leave year.

-- 1. Columns -----------------------------------------------------------------------------------------------------------
ALTER TABLE hr.leave_types
  ADD COLUMN IF NOT EXISTS accrual text NOT NULL DEFAULT 'upfront',
  ADD COLUMN IF NOT EXISTS book_ahead boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS service_steps jsonb NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS time_in_lieu boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS toil_at_overtime_rate boolean NOT NULL DEFAULT false;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'leave_types_accrual_check' AND conrelid = 'hr.leave_types'::regclass) THEN
    ALTER TABLE hr.leave_types ADD CONSTRAINT leave_types_accrual_check CHECK (accrual IN ('upfront', 'monthly'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'leave_types_service_steps_check' AND conrelid = 'hr.leave_types'::regclass) THEN
    ALTER TABLE hr.leave_types ADD CONSTRAINT leave_types_service_steps_check CHECK (jsonb_typeof(service_steps) = 'array');
  END IF;
END $$;

ALTER TABLE hr.settings
  ADD COLUMN IF NOT EXISTS leave_year_start_month smallint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS leave_year_start_day smallint NOT NULL DEFAULT 1;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'settings_leave_year_check' AND conrelid = 'hr.settings'::regclass) THEN
    ALTER TABLE hr.settings ADD CONSTRAINT settings_leave_year_check
      CHECK (leave_year_start_month BETWEEN 1 AND 12 AND leave_year_start_day BETWEEN 1 AND 28);
  END IF;
END $$;

-- 2. Adjustments and time in lieu --------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hr.leave_adjustments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  leave_type_id uuid NOT NULL REFERENCES hr.leave_types(id) ON DELETE CASCADE,
  leave_year int NOT NULL CHECK (leave_year BETWEEN 2000 AND 2100),
  kind text NOT NULL DEFAULT 'adjustment' CHECK (kind IN ('adjustment', 'time_in_lieu')),
  days numeric(6,2) NOT NULL CHECK (days <> 0 AND days BETWEEN -366 AND 366),
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  overtime_request_id uuid UNIQUE REFERENCES hr.overtime_requests(id) ON DELETE SET NULL,
  overtime_hours numeric(5,2),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT leave_adjustments_overtime_kind CHECK (kind = 'time_in_lieu' OR overtime_request_id IS NULL)
);
CREATE INDEX IF NOT EXISTS leave_adjustments_person_idx ON hr.leave_adjustments (tenant_id, employee_id, leave_year);
CREATE INDEX IF NOT EXISTS leave_adjustments_type_idx ON hr.leave_adjustments (leave_type_id);

ALTER TABLE hr.leave_adjustments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON hr.leave_adjustments;
CREATE POLICY tenant_rows ON hr.leave_adjustments FOR SELECT TO authenticated USING (
  tenant_id IN (SELECT hr.my_manager_tenant_ids())
  OR (tenant_id, employee_id) IN (SELECT v.tenant_id, v.id FROM hr.my_visible_employees() v(tenant_id, id)));
REVOKE ALL ON hr.leave_adjustments FROM anon, public;
REVOKE INSERT, UPDATE, DELETE ON hr.leave_adjustments FROM authenticated;
GRANT SELECT ON hr.leave_adjustments TO authenticated;

DROP TRIGGER IF EXISTS audit_row ON hr.leave_adjustments;
CREATE TRIGGER audit_row AFTER INSERT OR DELETE OR UPDATE ON hr.leave_adjustments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row('', '');

-- 3. Leave year helpers ------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION hr.leave_year_start(p_tenant uuid, p_year int)
RETURNS date LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT make_date(p_year, coalesce(s.leave_year_start_month, 1)::int, coalesce(s.leave_year_start_day, 1)::int)
  FROM (SELECT 1) x LEFT JOIN hr.settings s ON s.tenant_id = p_tenant;
$$;

CREATE OR REPLACE FUNCTION hr.leave_year_of(p_tenant uuid, p_date date)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN p_date >= hr.leave_year_start(p_tenant, extract(year FROM p_date)::int)
    THEN extract(year FROM p_date)::int ELSE extract(year FROM p_date)::int - 1 END;
$$;

CREATE OR REPLACE FUNCTION hr.leave_year_label(p_tenant uuid, p_year int)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN hr.leave_year_start(p_tenant, p_year) = make_date(p_year, 1, 1) THEN p_year::text
    ELSE p_year::text || '/' || lpad(((p_year + 1) % 100)::text, 2, '0') END;
$$;

-- Days a year for a type after p_years completed years of service
CREATE OR REPLACE FUNCTION hr.leave_service_days(p_steps jsonb, p_base numeric, p_years int)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce((SELECT (s->>'days')::numeric FROM jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) s
    WHERE (s->>'after_years')::int <= coalesce(p_years, 0) ORDER BY (s->>'after_years')::int DESC LIMIT 1), p_base);
$$;

-- Monthly accrual: days earned in a leave year up to p_as_of. Each month of the leave year earns p_days / 12 on its
-- first day (or on the day the person starts), scaled by the share of that month the person is employed.
CREATE OR REPLACE FUNCTION hr.leave_accrued(p_days numeric, p_year_start date, p_year_end date, p_emp_start date, p_emp_end date, p_as_of date)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(round(sum(p_days / 12
      * (least(m.m_end, coalesce(p_emp_end, m.m_end)) - greatest(m.m_start, coalesce(p_emp_start, m.m_start)) + 1)::numeric
      / (m.m_end - m.m_start + 1)), 2), 0)
  FROM (SELECT g::date AS m_start, (g + interval '1 month' - interval '1 day')::date AS m_end
        FROM generate_series(p_year_start::timestamp, p_year_end::timestamp, interval '1 month') g) m
  WHERE greatest(m.m_start, coalesce(p_emp_start, m.m_start)) <= least(m.m_end, coalesce(p_emp_end, m.m_end))
    AND p_as_of >= greatest(m.m_start, coalesce(p_emp_start, m.m_start));
$$;

-- 4. Balances ---------------------------------------------------------------------------------------------------------
-- Internal: no permission check (callers check). p_as_of NULL = today, clamped into the leave year.
CREATE OR REPLACE FUNCTION hr.leave_balance_rows(p_tenant uuid, p_employee uuid, p_year int, p_as_of date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  person hr.employees;
  year_start date := hr.leave_year_start(p_tenant, p_year);
  year_end date := hr.leave_year_start(p_tenant, p_year + 1) - 1;
  last_start date := hr.leave_year_start(p_tenant, p_year - 1);
  last_end date := hr.leave_year_start(p_tenant, p_year) - 1;
  v_as_of date;
  share numeric;
  last_share numeric;
  years int;
  last_years int;
  v_label text := hr.leave_year_label(p_tenant, p_year);
BEGIN
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  v_as_of := least(greatest(coalesce(p_as_of, current_date), year_start), year_end);
  -- Someone who starts or leaves during the year gets that share of the allowance
  share := greatest(0, least(year_end, coalesce(person.end_date, year_end)) - greatest(year_start, person.start_date) + 1)::numeric
    / (year_end - year_start + 1);
  last_share := greatest(0, least(last_end, coalesce(person.end_date, last_end)) - greatest(last_start, person.start_date) + 1)::numeric
    / (last_end - last_start + 1);
  years := CASE WHEN person.start_date IS NULL OR person.start_date >= year_start THEN 0
    ELSE extract(year FROM age(year_start, person.start_date))::int END;
  last_years := CASE WHEN person.start_date IS NULL OR person.start_date >= last_start THEN 0
    ELSE extract(year FROM age(last_start, person.start_date))::int END;

  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'leave_type_id', b.id, 'name', b.name, 'paid', b.paid, 'limited', b.limited,
      'allowance', trim_scale(b.allowance), 'carried_over', trim_scale(b.carried_over),
      'taken', trim_scale(b.taken), 'pending', trim_scale(b.pending),
      'left', CASE WHEN b.limited THEN trim_scale(b.usable + b.carried_over + b.adjusted + b.toil - b.taken - b.pending) END,
      'accrual', b.accrual, 'accrued', trim_scale(b.accrued), 'adjusted', trim_scale(b.adjusted),
      'time_in_lieu', trim_scale(b.toil), 'entitlement_days', trim_scale(b.year_days), 'service_years', years,
      'book_ahead', b.book_ahead,
      'left_by_year_end', CASE WHEN b.limited THEN trim_scale(b.allowance + b.carried_over + b.adjusted + b.toil - b.taken - b.pending) END,
      'leave_year', p_year, 'leave_year_label', v_label, 'year_start', year_start, 'year_end', year_end, 'as_of', v_as_of
    ) ORDER BY b.name)
    FROM (
      SELECT x.*, CASE WHEN x.accrual = 'monthly' AND NOT x.book_ahead THEN x.accrued ELSE x.allowance END AS usable
      FROM (
        SELECT t.id, t.name, t.paid, t.accrual, t.book_ahead, (t.days_per_year > 0 OR t.time_in_lieu) AS limited,
          y.days AS year_days,
          CASE WHEN t.accrual = 'monthly' THEN hr.leave_accrued(y.days, year_start, year_end, person.start_date, person.end_date, year_end)
               ELSE round(y.days * share * 2) / 2 END AS allowance,
          CASE WHEN t.accrual = 'monthly' THEN hr.leave_accrued(y.days, year_start, year_end, person.start_date, person.end_date, v_as_of)
               ELSE round(y.days * share * 2) / 2 END AS accrued,
          CASE WHEN t.days_per_year > 0 OR t.time_in_lieu THEN
            greatest(0, least(t.max_carry_over,
              CASE WHEN t.accrual = 'monthly' THEN hr.leave_accrued(y.last_days, last_start, last_end, person.start_date, person.end_date, last_end)
                   ELSE round(y.last_days * last_share * 2) / 2 END
              + coalesce(last_adj.days, 0) - coalesce(last_year.taken, 0)))
          ELSE 0 END AS carried_over,
          coalesce(used.taken, 0) AS taken, coalesce(used.pending, 0) AS pending,
          coalesce(adj.manual, 0) AS adjusted, coalesce(adj.toil, 0) AS toil
        FROM hr.leave_types t
        CROSS JOIN LATERAL (
          SELECT hr.leave_service_days(t.service_steps, t.days_per_year, years) AS days,
                 hr.leave_service_days(t.service_steps, t.days_per_year, last_years) AS last_days
        ) y
        LEFT JOIN LATERAL (
          SELECT sum(r.days) FILTER (WHERE r.status = 'approved') AS taken,
                 sum(r.days) FILTER (WHERE r.status = 'pending') AS pending
          FROM hr.leave_requests r
          WHERE r.employee_id = p_employee AND r.leave_type_id = t.id AND r.start_date BETWEEN year_start AND year_end
        ) used ON true
        LEFT JOIN LATERAL (
          SELECT sum(a.days) FILTER (WHERE a.kind = 'adjustment') AS manual,
                 sum(a.days) FILTER (WHERE a.kind = 'time_in_lieu') AS toil,
                 count(*) AS n
          FROM hr.leave_adjustments a
          WHERE a.employee_id = p_employee AND a.leave_type_id = t.id AND a.leave_year = p_year
        ) adj ON true
        LEFT JOIN LATERAL (
          -- Only approved leave counts against last year
          SELECT sum(r.days) AS taken
          FROM hr.leave_requests r
          WHERE r.employee_id = p_employee AND r.leave_type_id = t.id AND r.status = 'approved'
            AND r.start_date BETWEEN last_start AND last_end
        ) last_year ON t.max_carry_over > 0
        LEFT JOIN LATERAL (
          SELECT sum(a.days) AS days FROM hr.leave_adjustments a
          WHERE a.employee_id = p_employee AND a.leave_type_id = t.id AND a.leave_year = p_year - 1
        ) last_adj ON t.max_carry_over > 0
        WHERE t.tenant_id = p_tenant AND (t.is_active OR used.taken IS NOT NULL OR used.pending IS NOT NULL OR adj.n > 0)
      ) x
    ) b
  ), '[]'::json);
END;
$$;

-- Same signature and checks as before. p_year is the leave year (the calendar year for a 1 January leave year).
CREATE OR REPLACE FUNCTION hr.leave_balances(p_tenant uuid, p_employee uuid, p_year integer)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.can_see_employee(p_tenant, p_employee) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  RETURN hr.leave_balance_rows(p_tenant, p_employee, p_year, NULL);
END;
$$;

-- Balances for the leave year a date falls in, as at that date
CREATE OR REPLACE FUNCTION hr.leave_balances_on(p_tenant uuid, p_employee uuid, p_date date DEFAULT NULL)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.can_see_employee(p_tenant, p_employee) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  RETURN hr.leave_balance_rows(p_tenant, p_employee, hr.leave_year_of(p_tenant, coalesce(p_date, current_date)), coalesce(p_date, current_date));
END;
$$;

-- Allowance check as at a date (the request's first day). The old 4-argument version checks as at today.
CREATE OR REPLACE FUNCTION hr.check_allowance_on(p_tenant uuid, p_employee uuid, p_type uuid, p_year int, p_as_of date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  balance JSON;
  over NUMERIC;
  extra NUMERIC;
BEGIN
  SELECT b INTO balance FROM json_array_elements(hr.leave_balance_rows(p_tenant, p_employee, p_year, p_as_of)) b
    WHERE (b->>'leave_type_id')::uuid = p_type;
  IF (balance->>'limited')::boolean AND (balance->>'left')::numeric < 0 THEN
    over := trim_scale(-(balance->>'left')::numeric);
    extra := coalesce((balance->>'adjusted')::numeric, 0) + coalesce((balance->>'time_in_lieu')::numeric, 0);
    RAISE EXCEPTION 'That''s % % more % than is left for % (%). An owner or admin can raise it.',
      over, CASE WHEN over = 1 THEN 'day' ELSE 'days' END, lower(balance->>'name'), balance->>'leave_year_label',
      CASE WHEN balance->>'accrual' = 'monthly' AND NOT (balance->>'book_ahead')::boolean
        THEN (balance->>'accrued') || ' days earned by ' || to_char((balance->>'as_of')::date, 'FMDD Mon YYYY')
        ELSE 'the allowance is ' || (balance->>'allowance') || ' days' END
      || CASE WHEN (balance->>'carried_over')::numeric > 0 THEN ' + ' || (balance->>'carried_over') || ' carried over' ELSE '' END
      || CASE WHEN extra > 0 THEN ' + ' || trim_scale(extra) || ' added' WHEN extra < 0 THEN ' - ' || trim_scale(-extra) || ' taken off' ELSE '' END;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION hr.check_allowance(p_tenant uuid, p_employee uuid, p_type uuid, p_year integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.check_allowance_on(p_tenant, p_employee, p_type, p_year, NULL);
END;
$$;

-- 5. Live functions changed to use the leave year (read with pg_get_functiondef first; only the year lines changed) --
CREATE OR REPLACE FUNCTION hr.request_leave(p_tenant uuid, p_employee uuid, p_type uuid, p_start date, p_end date, p_half_day boolean, p_reason text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  person hr.employees;
  kind hr.leave_types;
  v_days NUMERIC;
  new_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO person FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF NOT hr.is_manager(p_tenant) AND person.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'You can only ask for your own leave';
  END IF;
  SELECT * INTO kind FROM hr.leave_types WHERE id = p_type AND tenant_id = p_tenant AND is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Choose a type of leave';
  END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_end < p_start THEN
    RAISE EXCEPTION 'Choose a start and end date';
  END IF;
  IF hr.leave_year_of(p_tenant, p_start) <> hr.leave_year_of(p_tenant, p_end) THEN
    RAISE EXCEPTION 'Leave that crosses into a new year needs one request for each year';
  END IF;
  IF coalesce(p_half_day, false) AND p_start <> p_end THEN
    RAISE EXCEPTION 'A half day is for a single date';
  END IF;
  IF p_start < person.start_date OR p_end > coalesce(person.end_date, p_end) THEN
    RAISE EXCEPTION 'Those dates are outside this person''s employment';
  END IF;
  IF length(p_reason) > 1000 THEN
    RAISE EXCEPTION 'Keep the reason under 1,000 characters';
  END IF;
  v_days := hr.leave_days(p_tenant, p_start, p_end, coalesce(p_half_day, false));
  IF v_days = 0 THEN
    RAISE EXCEPTION 'Those dates are all weekends or holidays';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.leave_requests WHERE employee_id = p_employee AND status IN ('pending', 'approved')
      AND start_date <= p_end AND end_date >= p_start) THEN
    RAISE EXCEPTION 'This overlaps leave that''s already booked or waiting';
  END IF;

  INSERT INTO hr.leave_requests (tenant_id, employee_id, leave_type_id, start_date, end_date, half_day, days, reason, created_by)
    VALUES (p_tenant, p_employee, p_type, p_start, p_end, coalesce(p_half_day, false), v_days, nullif(btrim(p_reason), ''), auth.uid())
    RETURNING id INTO new_id;
  PERFORM hr.check_allowance_on(p_tenant, p_employee, p_type, hr.leave_year_of(p_tenant, p_start), p_start);
  RETURN (SELECT row_to_json(r) FROM hr.leave_requests r WHERE id = new_id);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.decide_leave(p_tenant uuid, p_request uuid, p_status text, p_note text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  request hr.leave_requests;
  person hr.employees;
  my_role TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_status NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'Approve or reject the request';
  END IF;
  SELECT * INTO request FROM hr.leave_requests WHERE id = p_request AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Request not found';
  END IF;
  SELECT * INTO person FROM hr.employees WHERE id = request.employee_id;
  SELECT role INTO my_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();

  IF person.user_id = auth.uid() AND my_role <> 'owner' THEN
    RAISE EXCEPTION 'Someone else needs to decide your own leave';
  END IF;
  IF my_role NOT IN ('owner', 'admin') AND NOT EXISTS (
      SELECT 1 FROM hr.employees m WHERE m.id = person.manager_id AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only this person''s manager, an owner or an admin can decide this';
  END IF;
  IF request.status <> 'pending' THEN
    RAISE EXCEPTION 'This request has already been %', request.status;
  END IF;
  IF length(p_note) > 500 THEN
    RAISE EXCEPTION 'Keep the note under 500 characters';
  END IF;

  IF p_status = 'approved' THEN
    PERFORM hr.check_allowance_on(p_tenant, request.employee_id, request.leave_type_id,
      hr.leave_year_of(p_tenant, request.start_date), request.start_date);
  END IF;
  UPDATE hr.leave_requests SET status = p_status, decided_by = auth.uid(), decided_at = now(),
      decision_note = nullif(btrim(p_note), '')
    WHERE id = p_request;
  RETURN (SELECT row_to_json(r) FROM hr.leave_requests r WHERE id = p_request);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.me(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  person hr.employees;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO person FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF NOT FOUND THEN
    RETURN json_build_object('employee', NULL);
  END IF;
  RETURN json_build_object(
    'employee', row_to_json(person),
    'balances', hr.leave_balances(p_tenant, person.id, hr.leave_year_of(p_tenant, current_date)),
    'payslips', coalesce((
      SELECT json_agg(json_build_object('id', l.id, 'period_start', r.period_start, 'pay_date', r.pay_date,
        'gross', l.gross, 'net', l.net, 'status', r.status) ORDER BY r.period_start DESC)
      FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
      WHERE l.employee_id = person.id AND r.status IN ('approved', 'paid')
    ), '[]'::json)
  );
END;
$function$;

-- Leave type checks: carry over and service steps. Time in lieu types may carry over without a yearly allowance.
CREATE OR REPLACE FUNCTION hr.check_leave_type()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  step jsonb;
  seen int[] := '{}';
  v_years int;
  v_days numeric;
BEGIN
  IF NEW.max_carry_over * 2 <> round(NEW.max_carry_over * 2) THEN
    RAISE EXCEPTION 'Carry over must be whole or half days';
  END IF;
  IF NOT coalesce(NEW.time_in_lieu, false) AND NEW.max_carry_over > NEW.days_per_year THEN
    RAISE EXCEPTION 'Carry over can''t be more than the days a year (%)', trim_scale(NEW.days_per_year);
  END IF;
  IF NEW.max_carry_over > 366 THEN
    RAISE EXCEPTION 'Carry over can be at most 366 days';
  END IF;
  IF jsonb_typeof(coalesce(NEW.service_steps, '[]'::jsonb)) <> 'array' THEN
    RAISE EXCEPTION 'Service steps must be a list';
  END IF;
  IF jsonb_array_length(coalesce(NEW.service_steps, '[]'::jsonb)) > 10 THEN
    RAISE EXCEPTION 'Use at most 10 service steps';
  END IF;
  FOR step IN SELECT * FROM jsonb_array_elements(coalesce(NEW.service_steps, '[]'::jsonb)) LOOP
    IF jsonb_typeof(step) <> 'object' OR NOT (step ? 'after_years' AND step ? 'days') THEN
      RAISE EXCEPTION 'Each service step needs years of service and days a year';
    END IF;
    BEGIN
      v_years := (step->>'after_years')::int;
      v_days := (step->>'days')::numeric;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Service steps need whole years and a number of days';
    END;
    IF v_years IS NULL OR v_years < 1 OR v_years > 60 THEN
      RAISE EXCEPTION 'Years of service must be from 1 to 60';
    END IF;
    IF v_days IS NULL OR v_days < 0 OR v_days > 366 OR v_days * 2 <> round(v_days * 2) THEN
      RAISE EXCEPTION 'Days a year must be whole or half days, up to 366';
    END IF;
    IF v_years = ANY (seen) THEN
      RAISE EXCEPTION 'There are two steps for % years of service', v_years;
    END IF;
    seen := seen || v_years;
  END LOOP;
  -- Stored in order, with only the two fields
  NEW.service_steps := coalesce((SELECT jsonb_agg(jsonb_build_object('after_years', (s->>'after_years')::int, 'days', (s->>'days')::numeric)
    ORDER BY (s->>'after_years')::int) FROM jsonb_array_elements(coalesce(NEW.service_steps, '[]'::jsonb)) s), '[]'::jsonb);
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS check_leave_type ON hr.leave_types;
CREATE TRIGGER check_leave_type BEFORE INSERT OR UPDATE OF days_per_year, max_carry_over, service_steps, time_in_lieu ON hr.leave_types
  FOR EACH ROW EXECUTE FUNCTION hr.check_leave_type();

-- 6. Overtime taken as time in lieu is never paid (823 / 860) ----------------------------------------------------------
CREATE OR REPLACE FUNCTION hr.overtime_for_payroll(p_tenant uuid, p_from date, p_to date)
 RETURNS TABLE(employee_id uuid, employee text, requests integer, hours numeric, weighted_hours numeric, hourly_rate numeric, amount numeric, request_ids uuid[])
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Give a from and to date, with to on or after from'; END IF;
  PERFORM hr.overtime_heal_paid(p_tenant);
  RETURN QUERY
    SELECT t.employee_id, t.employee, t.n, t.hours, t.weighted, t.rate, round(t.weighted * t.rate, 2), t.ids
    FROM (SELECT r.employee_id, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) AS employee, count(*)::int AS n,
        sum(r.hours) AS hours, round(sum(r.hours * r.multiplier), 2) AS weighted, hr.overtime_hourly_rate(r.employee_id) AS rate,
        array_agg(r.id ORDER BY r.work_date, r.start_time) AS ids, e.first_name, e.last_name
      FROM hr.overtime_requests r JOIN hr.employees e ON e.id = r.employee_id
      WHERE r.tenant_id = p_tenant AND r.status = 'approved' AND r.pay_run_id IS NULL AND r.work_date BETWEEN p_from AND p_to
        AND NOT EXISTS (SELECT 1 FROM hr.leave_adjustments a WHERE a.overtime_request_id = r.id)
      GROUP BY r.employee_id, e.first_name, e.last_name) t
    ORDER BY t.first_name, t.last_name;
END $function$;

CREATE OR REPLACE FUNCTION hr.overtime_mark_paid(p_tenant uuid, p_ids uuid[], p_pay_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE run hr.pay_runs; v_found int; v_bad int; v_same int; n int;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_pay_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pay run not found'; END IF;
  IF run.status = 'void' THEN RAISE EXCEPTION 'This pay run is void'; END IF;
  IF coalesce(cardinality(p_ids), 0) = 0 THEN RAISE EXCEPTION 'Choose the overtime requests to mark as paid'; END IF;
  IF cardinality(p_ids) > 5000 THEN RAISE EXCEPTION 'Mark at most 5000 requests at a time'; END IF;
  PERFORM hr.overtime_heal_paid(p_tenant);
  PERFORM 1 FROM hr.overtime_requests WHERE tenant_id = p_tenant AND id = ANY (p_ids) FOR UPDATE;
  SELECT count(*), count(*) FILTER (WHERE status = 'paid' AND pay_run_id = p_pay_run),
      count(*) FILTER (WHERE NOT (status = 'approved' OR (status = 'paid' AND pay_run_id = p_pay_run))
        OR EXISTS (SELECT 1 FROM hr.leave_adjustments a WHERE a.overtime_request_id = o.id))
    INTO v_found, v_same, v_bad FROM hr.overtime_requests o WHERE tenant_id = p_tenant AND id = ANY (p_ids);
  IF v_found < (SELECT count(DISTINCT x) FROM unnest(p_ids) x) THEN RAISE EXCEPTION 'Some of these overtime requests were not found'; END IF;
  IF v_bad > 0 THEN RAISE EXCEPTION '% of these requests are not approved and unpaid, or were taken as time in lieu, so nothing was marked', v_bad; END IF;
  UPDATE hr.overtime_requests SET status = 'paid', pay_run_id = p_pay_run, paid_at = now(), paid_by = auth.uid(), updated_at = now()
    WHERE tenant_id = p_tenant AND id = ANY (p_ids) AND status = 'approved';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('marked', n, 'already', v_same, 'pay_run', run.run_number);
END $function$;

-- Overtime taken as time in lieu cannot be cancelled, changed or deleted while the credit exists. Skipped while a
-- person or a whole company is being deleted.
CREATE OR REPLACE FUNCTION hr.overtime_toil_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM hr.leave_adjustments a WHERE a.overtime_request_id = OLD.id)
     AND EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = OLD.tenant_id)
     AND EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = OLD.employee_id) THEN
    IF TG_OP = 'DELETE' OR NEW.status <> 'approved' OR NEW.hours <> OLD.hours OR NEW.multiplier <> OLD.multiplier
       OR NEW.employee_id <> OLD.employee_id OR NEW.work_date <> OLD.work_date THEN
      RAISE EXCEPTION 'This overtime was taken as time in lieu. Remove the time in lieu on the Leave policies page first';
    END IF;
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

DROP TRIGGER IF EXISTS overtime_toil_guard ON hr.overtime_requests;
CREATE TRIGGER overtime_toil_guard BEFORE UPDATE OR DELETE ON hr.overtime_requests
  FOR EACH ROW EXECUTE FUNCTION hr.overtime_toil_guard();

-- 7. Page RPCs ---------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION hr.leave_type_json(t hr.leave_types)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', t.id, 'name', t.name, 'paid', t.paid, 'is_active', t.is_active,
    'days_per_year', trim_scale(t.days_per_year), 'max_carry_over', trim_scale(t.max_carry_over),
    'accrual', t.accrual, 'book_ahead', t.book_ahead, 'service_steps', t.service_steps,
    'time_in_lieu', t.time_in_lieu, 'toil_at_overtime_rate', t.toil_at_overtime_rate,
    'adjustments', (SELECT count(*) FROM hr.leave_adjustments a WHERE a.leave_type_id = t.id));
$$;

CREATE OR REPLACE FUNCTION hr.leave_hours_per_day(p_employee uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT round(c.hours_per_week / 5, 2) FROM hr.compensation c WHERE c.employee_id = p_employee AND c.hours_per_week > 0), 8);
$$;

CREATE OR REPLACE FUNCTION hr.leave_policy_overview(p_tenant uuid, p_year int DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role text;
  v_me uuid;
  v_year int;
  v_current int;
  v_start date;
  v_end date;
  cfg record;
BEGIN
  v_role := hr.overtime_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot see leave');
  v_me := hr.rota_me(p_tenant);
  v_current := hr.leave_year_of(p_tenant, current_date);
  v_year := coalesce(p_year, v_current);
  IF v_year < 2000 OR v_year > 2100 THEN RAISE EXCEPTION 'Choose a leave year from 2000 to 2100'; END IF;
  v_start := hr.leave_year_start(p_tenant, v_year);
  v_end := hr.leave_year_start(p_tenant, v_year + 1) - 1;
  SELECT coalesce(s.leave_year_start_month, 1) AS m, coalesce(s.leave_year_start_day, 1) AS d INTO cfg
    FROM (SELECT 1) x LEFT JOIN hr.settings s ON s.tenant_id = p_tenant;

  RETURN jsonb_build_object(
    'role', v_role, 'me', v_me, 'can_manage', v_role = 'hr', 'can_toil', v_role IN ('hr', 'lead'),
    'leave_year', jsonb_build_object('year', v_year, 'label', hr.leave_year_label(p_tenant, v_year), 'start', v_start, 'end', v_end,
      'current', v_current, 'start_month', cfg.m, 'start_day', cfg.d),
    'types', coalesce((SELECT jsonb_agg(hr.leave_type_json(t) ORDER BY t.name) FROM hr.leave_types t
      WHERE t.tenant_id = p_tenant AND (t.is_active OR v_role = 'hr')), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id,
        'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
        'start_date', e.start_date, 'end_date', e.end_date, 'is_mine', e.user_id = auth.uid(),
        'hours_per_day', hr.leave_hours_per_day(e.id),
        'balances', hr.leave_balance_rows(p_tenant, e.id, v_year, NULL)) ORDER BY e.first_name, e.last_name)
      FROM (SELECT * FROM hr.employees e WHERE e.tenant_id = p_tenant
          AND (e.end_date IS NULL OR e.end_date >= v_start) AND (e.start_date IS NULL OR e.start_date <= v_end)
          AND (v_role = 'hr' OR e.user_id = auth.uid() OR (v_role = 'lead' AND e.manager_id = v_me))
          ORDER BY e.first_name, e.last_name LIMIT 500) e), '[]'::jsonb),
    'adjustments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'employee_id', a.employee_id,
        'employee', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'leave_type_id', a.leave_type_id,
        'leave_type', t.name, 'kind', a.kind, 'days', trim_scale(a.days), 'reason', a.reason,
        'overtime_request_id', a.overtime_request_id, 'overtime_hours', a.overtime_hours,
        'overtime_date', (SELECT o.work_date FROM hr.overtime_requests o WHERE o.id = a.overtime_request_id),
        'created_by', hr.member_name(a.created_by), 'created_at', a.created_at,
        'can_delete', v_role = 'hr' OR (a.kind = 'time_in_lieu' AND hr.overtime_can_approve(p_tenant, v_role, a.employee_id)))
        ORDER BY a.created_at DESC)
      FROM hr.leave_adjustments a JOIN hr.employees e ON e.id = a.employee_id JOIN hr.leave_types t ON t.id = a.leave_type_id
      WHERE a.tenant_id = p_tenant AND a.leave_year = v_year
        AND (v_role = 'hr' OR e.user_id = auth.uid() OR (v_role = 'lead' AND e.manager_id = v_me))), '[]'::jsonb),
    'overtime', CASE WHEN v_role IN ('hr', 'lead') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id,
        'employee_id', o.employee_id, 'employee', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'work_date', o.work_date, 'hours', o.hours, 'multiplier', o.multiplier, 'reason', o.reason,
        'hours_per_day', hr.leave_hours_per_day(o.employee_id),
        'days_hour_for_hour', round(o.hours / hr.leave_hours_per_day(o.employee_id), 2),
        'days_at_rate', round(o.hours * o.multiplier / hr.leave_hours_per_day(o.employee_id), 2)) ORDER BY o.work_date DESC)
      FROM hr.overtime_requests o JOIN hr.employees e ON e.id = o.employee_id
      WHERE o.tenant_id = p_tenant AND o.status = 'approved' AND o.pay_run_id IS NULL
        AND o.work_date >= current_date - 180
        AND NOT EXISTS (SELECT 1 FROM hr.leave_adjustments a WHERE a.overtime_request_id = o.id)
        AND hr.overtime_can_approve(p_tenant, v_role, o.employee_id)), '[]'::jsonb) ELSE '[]'::jsonb END
  );
END;
$$;

CREATE OR REPLACE FUNCTION hr.leave_policy_save_year(p_tenant uuid, p_month int, p_day int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_year int;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change the leave year');
  IF p_month IS NULL OR p_month < 1 OR p_month > 12 THEN RAISE EXCEPTION 'Choose the month the leave year starts'; END IF;
  IF p_day IS NULL OR p_day < 1 OR p_day > 28 THEN RAISE EXCEPTION 'The leave year can start on day 1 to 28 of a month'; END IF;
  INSERT INTO hr.settings (tenant_id, leave_year_start_month, leave_year_start_day, updated_at)
    VALUES (p_tenant, p_month, p_day, now())
  ON CONFLICT (tenant_id) DO UPDATE SET leave_year_start_month = EXCLUDED.leave_year_start_month,
    leave_year_start_day = EXCLUDED.leave_year_start_day, updated_at = now();
  v_year := hr.leave_year_of(p_tenant, current_date);
  RETURN jsonb_build_object('year', v_year, 'label', hr.leave_year_label(p_tenant, v_year),
    'start', hr.leave_year_start(p_tenant, v_year), 'end', hr.leave_year_start(p_tenant, v_year + 1) - 1);
END;
$$;

-- Create a type (p_type NULL: name, days_per_year, paid) or change a type's policy. Only the keys sent change.
CREATE OR REPLACE FUNCTION hr.leave_policy_save_type(p_tenant uuid, p_type uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t hr.leave_types;
  v_name text;
  v_days numeric;
  v_carry numeric;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change leave policies');
  p_data := coalesce(p_data, '{}'::jsonb);
  IF p_data ? 'accrual' AND p_data->>'accrual' NOT IN ('upfront', 'monthly') THEN
    RAISE EXCEPTION 'Choose all at the start of the year or earned monthly';
  END IF;
  IF p_data ? 'service_steps' AND jsonb_typeof(p_data->'service_steps') <> 'array' THEN
    RAISE EXCEPTION 'Service steps must be a list';
  END IF;
  IF p_type IS NULL THEN
    v_name := btrim(coalesce(p_data->>'name', ''));
    IF v_name = '' OR length(v_name) > 60 THEN RAISE EXCEPTION 'Enter a name of up to 60 characters'; END IF;
    IF EXISTS (SELECT 1 FROM hr.leave_types WHERE tenant_id = p_tenant AND lower(name) = lower(v_name)) THEN
      RAISE EXCEPTION 'There is already a leave type called %', v_name;
    END IF;
    v_days := coalesce(nullif(p_data->>'days_per_year', '')::numeric, 0);
    v_carry := coalesce(nullif(p_data->>'max_carry_over', '')::numeric, 0);
    IF v_days < 0 OR v_days > 366 OR v_days * 2 <> round(v_days * 2) THEN RAISE EXCEPTION 'Days a year must be whole or half days, up to 366'; END IF;
    INSERT INTO hr.leave_types (tenant_id, name, days_per_year, max_carry_over, paid, accrual, book_ahead, service_steps, time_in_lieu, toil_at_overtime_rate)
      VALUES (p_tenant, v_name, v_days, v_carry, coalesce((p_data->>'paid')::boolean, true),
        coalesce(p_data->>'accrual', 'upfront'), coalesce((p_data->>'book_ahead')::boolean, false),
        coalesce(p_data->'service_steps', '[]'::jsonb), coalesce((p_data->>'time_in_lieu')::boolean, false),
        coalesce((p_data->>'toil_at_overtime_rate')::boolean, false))
      RETURNING * INTO t;
  ELSE
    SELECT * INTO t FROM hr.leave_types WHERE id = p_type AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Leave type not found'; END IF;
    UPDATE hr.leave_types SET
      accrual = CASE WHEN p_data ? 'accrual' THEN p_data->>'accrual' ELSE accrual END,
      book_ahead = CASE WHEN p_data ? 'book_ahead' THEN coalesce((p_data->>'book_ahead')::boolean, false) ELSE book_ahead END,
      service_steps = CASE WHEN p_data ? 'service_steps' THEN p_data->'service_steps' ELSE service_steps END,
      time_in_lieu = CASE WHEN p_data ? 'time_in_lieu' THEN coalesce((p_data->>'time_in_lieu')::boolean, false) ELSE time_in_lieu END,
      toil_at_overtime_rate = CASE WHEN p_data ? 'toil_at_overtime_rate' THEN coalesce((p_data->>'toil_at_overtime_rate')::boolean, false) ELSE toil_at_overtime_rate END,
      max_carry_over = CASE WHEN p_data ? 'max_carry_over' THEN coalesce(nullif(p_data->>'max_carry_over', '')::numeric, 0) ELSE max_carry_over END
    WHERE id = p_type AND tenant_id = p_tenant
    RETURNING * INTO t;
  END IF;
  RETURN hr.leave_type_json(t);
END;
$$;

-- A manual adjustment: plus or minus days on one person's balance for one leave type and leave year
CREATE OR REPLACE FUNCTION hr.leave_adjust(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_emp uuid;
  v_type uuid;
  v_year int;
  v_days numeric;
  v_reason text;
  new_id uuid;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can adjust leave balances');
  BEGIN
    v_emp := (p_data->>'employee_id')::uuid;
    v_type := (p_data->>'leave_type_id')::uuid;
    v_year := coalesce(nullif(p_data->>'leave_year', '')::int, hr.leave_year_of(p_tenant, current_date));
    v_days := round((p_data->>'days')::numeric, 2);
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Check the person, type, year and days';
  END;
  v_reason := btrim(coalesce(p_data->>'reason', ''));
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a person'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_types WHERE id = v_type AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a type of leave'; END IF;
  IF v_year IS NULL OR v_year < 2000 OR v_year > 2100 THEN RAISE EXCEPTION 'Choose a leave year'; END IF;
  IF v_days IS NULL OR v_days = 0 OR abs(v_days) > 366 THEN RAISE EXCEPTION 'Enter the days to add or take off (not zero, up to 366)'; END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Give a reason'; END IF;
  IF length(v_reason) > 500 THEN RAISE EXCEPTION 'Keep the reason under 500 characters'; END IF;
  INSERT INTO hr.leave_adjustments (tenant_id, employee_id, leave_type_id, leave_year, kind, days, reason)
    VALUES (p_tenant, v_emp, v_type, v_year, 'adjustment', v_days, v_reason)
    RETURNING id INTO new_id;
  RETURN jsonb_build_object('id', new_id, 'days', trim_scale(v_days),
    'balance', (SELECT b FROM json_array_elements(hr.leave_balance_rows(p_tenant, v_emp, v_year, NULL)) b
      WHERE (b->>'leave_type_id')::uuid = v_type));
END;
$$;

-- Approved, unpaid overtime becomes time in lieu instead of pay
CREATE OR REPLACE FUNCTION hr.leave_toil_from_overtime(p_tenant uuid, p_overtime uuid, p_type uuid DEFAULT NULL, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role text := hr.overtime_role(p_tenant);
  o hr.overtime_requests;
  t hr.leave_types;
  v_hpd numeric;
  v_days numeric;
  v_year int;
  new_id uuid;
BEGIN
  SELECT * INTO o FROM hr.overtime_requests WHERE id = p_overtime AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Overtime not found'; END IF;
  PERFORM access.check(p_tenant, true, v_role IN ('hr', 'lead') AND hr.overtime_can_approve(p_tenant, v_role, o.employee_id),
    'Only the line manager or HR can turn overtime into time in lieu');
  IF o.status <> 'approved' OR o.pay_run_id IS NOT NULL THEN
    RAISE EXCEPTION 'Only approved overtime that has not been paid can become time in lieu';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.leave_adjustments WHERE overtime_request_id = o.id) THEN
    RAISE EXCEPTION 'This overtime is already time in lieu';
  END IF;
  IF p_type IS NULL THEN
    SELECT * INTO t FROM hr.leave_types WHERE tenant_id = p_tenant AND time_in_lieu AND is_active ORDER BY created_at LIMIT 1;
  ELSE
    SELECT * INTO t FROM hr.leave_types WHERE id = p_type AND tenant_id = p_tenant AND time_in_lieu AND is_active;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up a time in lieu leave type first'; END IF;
  IF length(p_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  v_hpd := hr.leave_hours_per_day(o.employee_id);
  v_days := round(o.hours * CASE WHEN t.toil_at_overtime_rate THEN o.multiplier ELSE 1 END / v_hpd, 2);
  IF v_days <= 0 THEN RAISE EXCEPTION 'This overtime is too short to turn into time in lieu'; END IF;
  v_year := hr.leave_year_of(p_tenant, o.work_date);
  INSERT INTO hr.leave_adjustments (tenant_id, employee_id, leave_type_id, leave_year, kind, days, reason, overtime_request_id, overtime_hours)
    VALUES (p_tenant, o.employee_id, t.id, v_year, 'time_in_lieu', v_days,
      coalesce(nullif(btrim(p_note), ''), 'Overtime on ' || to_char(o.work_date, 'FMDD Mon YYYY') || ' (' || trim_scale(o.hours) || ' h'
        || CASE WHEN t.toil_at_overtime_rate AND o.multiplier <> 1 THEN ' at ' || trim_scale(o.multiplier) || 'x' ELSE '' END || ')'),
      o.id, o.hours)
    RETURNING id INTO new_id;
  RETURN jsonb_build_object('id', new_id, 'days', trim_scale(v_days), 'hours_per_day', trim_scale(v_hpd),
    'leave_type', t.name, 'leave_year', v_year);
END;
$$;

-- Delete path for adjustments and time in lieu. Time in lieu from overtime goes back to the payroll queue.
CREATE OR REPLACE FUNCTION hr.leave_adjustment_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_role text := hr.overtime_role(p_tenant);
  a hr.leave_adjustments;
  v_left numeric;
BEGIN
  SELECT * INTO a FROM hr.leave_adjustments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Adjustment not found'; END IF;
  PERFORM access.check(p_tenant, true,
    v_role = 'hr' OR (a.kind = 'time_in_lieu' AND hr.overtime_can_approve(p_tenant, v_role, a.employee_id)),
    'Only owners, admins and HR managers can remove leave adjustments');
  DELETE FROM hr.leave_adjustments WHERE id = p_id AND tenant_id = p_tenant;
  SELECT (b->>'left')::numeric INTO v_left FROM json_array_elements(hr.leave_balance_rows(p_tenant, a.employee_id, a.leave_year, NULL)) b
    WHERE (b->>'leave_type_id')::uuid = a.leave_type_id;
  RETURN jsonb_build_object('deleted', true, 'back_to_payroll', a.overtime_request_id IS NOT NULL, 'left', trim_scale(v_left));
END;
$$;

-- 8. Grants -----------------------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION hr.leave_balance_rows(uuid, uuid, int, date) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.leave_accrued(numeric, date, date, date, date, date) FROM public, anon;
REVOKE ALL ON FUNCTION hr.leave_service_days(jsonb, numeric, int) FROM public, anon;
REVOKE ALL ON FUNCTION hr.check_allowance_on(uuid, uuid, uuid, int, date) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.overtime_toil_guard() FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.leave_type_json(hr.leave_types) FROM public, anon;
REVOKE ALL ON FUNCTION hr.leave_hours_per_day(uuid) FROM public, anon;
REVOKE ALL ON FUNCTION hr.leave_year_start(uuid, int) FROM public, anon;
REVOKE ALL ON FUNCTION hr.leave_year_of(uuid, date) FROM public, anon;
REVOKE ALL ON FUNCTION hr.leave_year_label(uuid, int) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.leave_year_start(uuid, int), hr.leave_year_of(uuid, date), hr.leave_year_label(uuid, int) TO authenticated;
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['hr.leave_balances_on(uuid,uuid,date)', 'hr.leave_policy_overview(uuid,int)',
    'hr.leave_policy_save_year(uuid,int,int)', 'hr.leave_policy_save_type(uuid,uuid,jsonb)', 'hr.leave_adjust(uuid,jsonb)',
    'hr.leave_toil_from_overtime(uuid,uuid,uuid,text)', 'hr.leave_adjustment_delete(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM public, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
