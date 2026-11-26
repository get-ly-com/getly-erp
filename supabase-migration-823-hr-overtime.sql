-- 823: Overtime requests in HR (/saas/hr/overtime).
-- A request is one block of overtime for one employee on one day: start and end times (or just hours), a reason and a
-- type. Pre-approved means asked for before working it (the date is today or later); worked means claimed afterwards.
-- A request can point at the rota shift it extends (hr.rota_shifts).
-- Each request gets a day type (weekday, rest day, public holiday) and a rate multiplier (1.0, 1.25, 1.5 or 2.0). The
-- default multiplier comes from the overtime settings for that day type. Public holidays are the HR holidays list
-- (hr.holidays, the same one payroll uses for working days). Rest days are set in the settings (Saturday and Sunday by
-- default, matching hr.working_days).
-- Approval: the employee's line manager (hr.employees.manager_id) or an HR manager (owner, admin, or anyone Access lets
-- manage HR) approves or rejects, with a note. Statuses: draft, submitted, approved, rejected, cancelled, paid.
-- Settings: default multipliers, rest days, a monthly cap per employee (a warning, not a block), whether worked claims
-- need pre-approval, and a weekly working time warning (48 hours by default, EU Working Time Directive).
-- The weekly total uses attendance when the person clocked in that week (overtime on days with no attendance is
-- added), otherwise the rota plus overtime, otherwise overtime alone. The source is returned with every figure.
-- Reused, not copied: the guarding pay rules (hr.sg_pay_rules.overtime_multiplier) seed the weekday multiplier and the
-- rota limit (hr.rota_settings.max_weekly_hours) seeds the weekly limit until overtime settings are saved. Hourly rates
-- come from hr.compensation (hourly pay, or the annual salary / 52 / hours per week).
-- Payroll hand-off (nothing in payroll is changed here):
--   hr.overtime_for_payroll(p_tenant, p_from, p_to)  approved, unpaid overtime per employee: hours, hours x multiplier,
--                                                     hourly rate, amount and the request ids
--   hr.overtime_mark_paid(p_tenant, p_ids, p_pay_run) marks those requests paid in that pay run
--   hr.overtime_release_run(p_tenant, p_pay_run)      puts them back to approved if the run is redone
-- A request marked paid whose pay run is later deleted or voided goes back to approved automatically.

CREATE TABLE IF NOT EXISTS hr.overtime_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  weekday_multiplier numeric(3,2) NOT NULL DEFAULT 1.5 CHECK (weekday_multiplier IN (1.0, 1.25, 1.5, 2.0)),
  rest_day_multiplier numeric(3,2) NOT NULL DEFAULT 2.0 CHECK (rest_day_multiplier IN (1.0, 1.25, 1.5, 2.0)),
  holiday_multiplier numeric(3,2) NOT NULL DEFAULT 2.0 CHECK (holiday_multiplier IN (1.0, 1.25, 1.5, 2.0)),
  rest_days int[] NOT NULL DEFAULT '{6,7}' CHECK (rest_days <@ '{1,2,3,4,5,6,7}'::int[] AND cardinality(rest_days) <= 6),
  monthly_cap_hours numeric(6,2) CHECK (monthly_cap_hours IS NULL OR monthly_cap_hours BETWEEN 1 AND 300),
  require_pre_approval boolean NOT NULL DEFAULT false,
  weekly_limit_hours numeric(5,2) NOT NULL DEFAULT 48 CHECK (weekly_limit_hours BETWEEN 1 AND 168),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS hr.overtime_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  work_date date NOT NULL,
  start_time time,
  end_time time,
  hours numeric(5,2) NOT NULL CHECK (hours > 0 AND hours <= 16),
  reason text NOT NULL CHECK (btrim(reason) <> ''),
  kind text NOT NULL DEFAULT 'worked' CHECK (kind IN ('pre_approved', 'worked')),
  shift_id uuid REFERENCES hr.rota_shifts(id) ON DELETE SET NULL,
  day_type text NOT NULL DEFAULT 'weekday' CHECK (day_type IN ('weekday', 'rest_day', 'public_holiday')),
  multiplier numeric(3,2) NOT NULL DEFAULT 1.5 CHECK (multiplier IN (1.0, 1.25, 1.5, 2.0)),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'rejected', 'cancelled', 'paid')),
  submitted_at timestamptz,
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  cancelled_by uuid,
  cancelled_at timestamptz,
  pay_run_id uuid REFERENCES hr.pay_runs(id) ON DELETE SET NULL,
  paid_at timestamptz,
  paid_by uuid,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((start_time IS NULL) = (end_time IS NULL)),
  CHECK (status NOT IN ('approved', 'rejected', 'paid') OR decided_at IS NOT NULL),
  CHECK (status <> 'paid' OR paid_at IS NOT NULL),
  CHECK (status <> 'cancelled' OR cancelled_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS overtime_requests_tenant_idx ON hr.overtime_requests (tenant_id, status, work_date);
CREATE INDEX IF NOT EXISTS overtime_requests_employee_idx ON hr.overtime_requests (employee_id, work_date);
CREATE INDEX IF NOT EXISTS overtime_requests_run_idx ON hr.overtime_requests (pay_run_id) WHERE pay_run_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS overtime_requests_shift_idx ON hr.overtime_requests (shift_id) WHERE shift_id IS NOT NULL;

ALTER TABLE hr.overtime_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.overtime_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.overtime_settings, hr.overtime_requests FROM anon, authenticated;

-- 'hr' approves anyone and changes settings; 'lead' approves their direct reports; 'staff' sees their own
CREATE OR REPLACE FUNCTION hr.overtime_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me uuid;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  IF hr.is_manager(p_tenant) THEN RETURN 'hr'; END IF;
  IF access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow' THEN RETURN 'hr'; END IF;
  v_me := hr.rota_me(p_tenant);
  IF v_me IS NOT NULL AND EXISTS (SELECT 1 FROM hr.employees r WHERE r.tenant_id = p_tenant AND r.manager_id = v_me
      AND (r.end_date IS NULL OR r.end_date >= current_date)) THEN RETURN 'lead'; END IF;
  RETURN 'staff';
END $$;

-- The settings in force: the saved row, or defaults seeded from the guarding pay rules and the rota limit
CREATE OR REPLACE FUNCTION hr.overtime_cfg(p_tenant uuid)
RETURNS hr.overtime_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.overtime_settings; v numeric;
BEGIN
  SELECT * INTO s FROM hr.overtime_settings WHERE tenant_id = p_tenant;
  IF FOUND THEN RETURN s; END IF;
  s.tenant_id := p_tenant; s.weekday_multiplier := 1.5; s.rest_day_multiplier := 2.0; s.holiday_multiplier := 2.0;
  s.rest_days := '{6,7}'; s.monthly_cap_hours := NULL; s.require_pre_approval := false; s.weekly_limit_hours := 48;
  SELECT overtime_multiplier INTO v FROM hr.sg_pay_rules WHERE tenant_id = p_tenant;
  IF v IN (1.0, 1.25, 1.5, 2.0) THEN s.weekday_multiplier := v; END IF;
  SELECT max_weekly_hours INTO v FROM hr.rota_settings WHERE tenant_id = p_tenant;
  IF v BETWEEN 1 AND 168 THEN s.weekly_limit_hours := v; END IF;
  RETURN s;
END $$;

CREATE OR REPLACE FUNCTION hr.overtime_day_type(p_tenant uuid, p_date date, p_rest int[])
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN EXISTS (SELECT 1 FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date = p_date) THEN 'public_holiday'
    WHEN extract(isodow FROM p_date)::int = ANY (p_rest) THEN 'rest_day' ELSE 'weekday' END;
$$;

-- Hourly rate from compensation: hourly pay as is, a salary as annual / 52 / hours per week. NULL when not set.
CREATE OR REPLACE FUNCTION hr.overtime_hourly_rate(p_employee uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN c.pay_type = 'hourly' AND c.amount > 0 THEN c.amount
    WHEN c.amount > 0 AND coalesce(c.hours_per_week, 40) > 0 THEN round(c.amount / 52 / coalesce(c.hours_per_week, 40), 4) END
  FROM hr.compensation c WHERE c.employee_id = p_employee;
$$;

-- Hours in the ISO week of p_date and where the figure comes from (attendance, rota or overtime)
CREATE OR REPLACE FUNCTION hr.overtime_week(p_tenant uuid, p_employee uuid, p_date date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_start date := date_trunc('week', p_date)::date; v_end date; v_att numeric; v_days date[]; v_rota numeric;
  v_ot numeric; v_ot_rest numeric; v_total numeric; v_src text; v_limit numeric := (hr.overtime_cfg(p_tenant)).weekly_limit_hours;
BEGIN
  v_end := v_start + 6;
  SELECT sum(a.hours), array_agg(DISTINCT a.work_date) INTO v_att, v_days FROM hr.attendance a
    WHERE a.tenant_id = p_tenant AND a.employee_id = p_employee AND a.work_date BETWEEN v_start AND v_end AND a.hours IS NOT NULL;
  SELECT sum(s.hours) INTO v_rota FROM hr.rota_shifts s
    WHERE s.tenant_id = p_tenant AND s.employee_id = p_employee AND s.shift_date BETWEEN v_start AND v_end;
  SELECT coalesce(sum(r.hours), 0), coalesce(sum(r.hours) FILTER (WHERE NOT (r.work_date = ANY (coalesce(v_days, '{}')))), 0)
    INTO v_ot, v_ot_rest FROM hr.overtime_requests r
    WHERE r.tenant_id = p_tenant AND r.employee_id = p_employee AND r.work_date BETWEEN v_start AND v_end
      AND r.status NOT IN ('rejected', 'cancelled');
  IF v_att IS NOT NULL THEN v_src := 'attendance'; v_total := v_att + v_ot_rest;
  ELSIF v_rota IS NOT NULL THEN v_src := 'rota'; v_total := v_rota + v_ot;
  ELSE v_src := 'overtime'; v_total := v_ot; END IF;
  RETURN jsonb_build_object('week_start', v_start, 'hours', round(v_total, 2), 'overtime', round(v_ot, 2), 'source', v_src,
    'limit', v_limit, 'over', v_total > v_limit);
END $$;

-- Overtime hours in the month of p_date (submitted, approved and paid) against the cap
CREATE OR REPLACE FUNCTION hr.overtime_month(p_tenant uuid, p_employee uuid, p_date date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('month', date_trunc('month', p_date)::date, 'hours', round(coalesce(sum(r.hours), 0), 2),
    'cap', (hr.overtime_cfg(p_tenant)).monthly_cap_hours,
    'over', coalesce(sum(r.hours), 0) > coalesce((hr.overtime_cfg(p_tenant)).monthly_cap_hours, 1e9))
  FROM hr.overtime_requests r
  WHERE r.tenant_id = p_tenant AND r.employee_id = p_employee AND r.status IN ('submitted', 'approved', 'paid')
    AND r.work_date >= date_trunc('month', p_date)::date AND r.work_date < (date_trunc('month', p_date) + interval '1 month')::date;
$$;

-- Requests marked paid whose pay run was deleted (pay_run_id went NULL) or voided go back to approved
CREATE OR REPLACE FUNCTION hr.overtime_heal_paid(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  UPDATE hr.overtime_requests r SET status = 'approved', pay_run_id = NULL, paid_at = NULL, paid_by = NULL, updated_at = now()
    WHERE r.tenant_id = p_tenant AND r.status = 'paid'
      AND (r.pay_run_id IS NULL OR EXISTS (SELECT 1 FROM hr.pay_runs p WHERE p.id = r.pay_run_id AND p.status = 'void'));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Can the caller file overtime for this employee: their own record, their direct report, or anyone for HR
CREATE OR REPLACE FUNCTION hr.overtime_can_file(p_tenant uuid, p_role text, p_employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant
    AND (p_role = 'hr' OR e.user_id = auth.uid() OR (e.manager_id IS NOT NULL AND e.manager_id = hr.rota_me(p_tenant))));
$$;

-- Can the caller approve this employee's overtime: HR, or the line manager. Nobody approves their own overtime except
-- an owner or admin (a one-person company still needs to).
CREATE OR REPLACE FUNCTION hr.overtime_can_approve(p_tenant uuid, p_role text, p_employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant
    AND CASE WHEN e.user_id = auth.uid() THEN hr.is_manager(p_tenant)
      ELSE p_role = 'hr' OR (e.manager_id IS NOT NULL AND e.manager_id = hr.rota_me(p_tenant)) END);
$$;

CREATE OR REPLACE FUNCTION hr.overtime_json(r hr.overtime_requests, p_role text, p_today date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', r.id, 'employee_id', r.employee_id,
    'employee', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
    'manager', (SELECT btrim(m.first_name || ' ' || coalesce(m.last_name, '')) FROM hr.employees m WHERE m.id = e.manager_id),
    'is_mine', e.user_id = auth.uid(), 'work_date', r.work_date, 'start_time', to_char(r.start_time, 'HH24:MI'),
    'end_time', to_char(r.end_time, 'HH24:MI'), 'hours', r.hours, 'reason', r.reason, 'kind', r.kind,
    'shift_id', r.shift_id, 'shift', (SELECT to_char(s.start_time, 'HH24:MI') || '-' || to_char(s.end_time, 'HH24:MI') || coalesce(' ' || s.role, '')
      FROM hr.rota_shifts s WHERE s.id = r.shift_id),
    'day_type', r.day_type, 'multiplier', r.multiplier, 'weighted_hours', round(r.hours * r.multiplier, 2),
    'status', r.status, 'submitted_at', r.submitted_at, 'decided_by', CASE WHEN r.decided_by IS NOT NULL THEN hr.member_name(r.decided_by) END,
    'decided_at', r.decided_at, 'decision_note', r.decision_note, 'cancelled_at', r.cancelled_at,
    'pay_run_id', r.pay_run_id, 'pay_run', (SELECT 'Pay run ' || p.run_number FROM hr.pay_runs p WHERE p.id = r.pay_run_id), 'paid_at', r.paid_at,
    'created_by', hr.member_name(r.created_by), 'created_at', r.created_at,
    'cost', CASE WHEN p_role IN ('hr', 'lead') OR e.user_id = auth.uid() THEN round(r.hours * r.multiplier * hr.overtime_hourly_rate(r.employee_id), 2) END,
    'can_edit', r.status IN ('draft', 'submitted') AND hr.overtime_can_file(r.tenant_id, p_role, r.employee_id),
    'can_submit', r.status = 'draft' AND hr.overtime_can_file(r.tenant_id, p_role, r.employee_id),
    'can_approve', r.status = 'submitted' AND hr.overtime_can_approve(r.tenant_id, p_role, r.employee_id),
    'can_cancel', (r.status IN ('draft', 'submitted') AND hr.overtime_can_file(r.tenant_id, p_role, r.employee_id)) OR (r.status = 'approved' AND p_role = 'hr'),
    'can_delete', (r.status = 'draft' AND hr.overtime_can_file(r.tenant_id, p_role, r.employee_id)) OR (r.status <> 'paid' AND p_role = 'hr'),
    'week', CASE WHEN r.status IN ('draft', 'submitted') THEN hr.overtime_week(r.tenant_id, r.employee_id, r.work_date) END,
    'month_total', CASE WHEN r.status IN ('draft', 'submitted') THEN hr.overtime_month(r.tenant_id, r.employee_id, r.work_date) END)
  FROM hr.employees e WHERE e.id = r.employee_id;
$$;

-- The page: role, settings, stats for the month, requests in scope, report by person and month, people and shifts
CREATE OR REPLACE FUNCTION hr.overtime_overview(p_tenant uuid, p_month date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); v_me uuid := hr.rota_me(p_tenant); v_today date := current_date;
  v_month date := date_trunc('month', coalesce(p_month, current_date))::date; v_next date; cfg hr.overtime_settings;
  v_scope uuid[];
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see overtime');
  PERFORM hr.overtime_heal_paid(p_tenant);
  cfg := hr.overtime_cfg(p_tenant);
  v_next := (v_month + interval '1 month')::date;
  SELECT coalesce(array_agg(e.id), '{}') INTO v_scope FROM hr.employees e WHERE e.tenant_id = p_tenant
    AND (v_role = 'hr' OR e.user_id = auth.uid() OR (v_role = 'lead' AND e.manager_id = v_me));

  RETURN jsonb_build_object(
    'role', v_role, 'me', v_me, 'today', v_today, 'month', v_month,
    'settings', jsonb_build_object('weekday_multiplier', cfg.weekday_multiplier, 'rest_day_multiplier', cfg.rest_day_multiplier,
      'holiday_multiplier', cfg.holiday_multiplier, 'rest_days', to_jsonb(cfg.rest_days), 'monthly_cap_hours', cfg.monthly_cap_hours,
      'require_pre_approval', cfg.require_pre_approval, 'weekly_limit_hours', cfg.weekly_limit_hours,
      'saved', EXISTS (SELECT 1 FROM hr.overtime_settings WHERE tenant_id = p_tenant),
      'seeded_from_guarding', NOT EXISTS (SELECT 1 FROM hr.overtime_settings WHERE tenant_id = p_tenant) AND EXISTS (SELECT 1 FROM hr.sg_pay_rules WHERE tenant_id = p_tenant)),
    'stats', (SELECT jsonb_build_object(
      'pending', (SELECT count(*) FROM hr.overtime_requests r WHERE r.tenant_id = p_tenant AND r.status = 'submitted' AND r.employee_id = ANY (v_scope)
        AND (v_role = 'staff' OR hr.overtime_can_approve(p_tenant, v_role, r.employee_id))),
      'approved_hours', coalesce(sum(x.hours), 0),
      'weighted_hours', coalesce(sum(x.hours * x.multiplier), 0),
      'over_cap_hours', CASE WHEN cfg.monthly_cap_hours IS NULL THEN NULL ELSE (SELECT coalesce(sum(greatest(0, t.h - cfg.monthly_cap_hours)), 0)
        FROM (SELECT sum(y.hours) AS h FROM hr.overtime_requests y WHERE y.tenant_id = p_tenant AND y.employee_id = ANY (v_scope)
          AND y.status IN ('approved', 'paid') AND y.work_date >= v_month AND y.work_date < v_next GROUP BY y.employee_id) t) END,
      'over_cap_people', CASE WHEN cfg.monthly_cap_hours IS NULL THEN 0 ELSE (SELECT count(*)
        FROM (SELECT sum(y.hours) AS h FROM hr.overtime_requests y WHERE y.tenant_id = p_tenant AND y.employee_id = ANY (v_scope)
          AND y.status IN ('approved', 'paid') AND y.work_date >= v_month AND y.work_date < v_next GROUP BY y.employee_id) t WHERE t.h > cfg.monthly_cap_hours) END,
      'cost', round(coalesce(sum(x.hours * x.multiplier * hr.overtime_hourly_rate(x.employee_id)), 0), 2),
      'cost_missing', count(DISTINCT x.employee_id) FILTER (WHERE hr.overtime_hourly_rate(x.employee_id) IS NULL),
      'unpaid_hours', coalesce(sum(x.hours) FILTER (WHERE x.status = 'approved'), 0))
      FROM hr.overtime_requests x WHERE x.tenant_id = p_tenant AND x.employee_id = ANY (v_scope)
        AND x.status IN ('approved', 'paid') AND x.work_date >= v_month AND x.work_date < v_next),
    'requests', coalesce((SELECT jsonb_agg(hr.overtime_json(r, v_role, v_today) ORDER BY r.status <> 'submitted', r.work_date DESC, r.created_at DESC)
      FROM (SELECT r.* FROM hr.overtime_requests r WHERE r.tenant_id = p_tenant AND r.employee_id = ANY (v_scope)
        AND (r.work_date >= (v_month - interval '12 months')::date OR r.status IN ('draft', 'submitted'))
        ORDER BY r.work_date DESC LIMIT 2000) r), '[]'::jsonb),
    'report', coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', t.employee_id, 'employee', t.employee, 'month', t.month,
        'requests', t.n, 'hours', t.hours, 'weighted_hours', t.weighted, 'paid_hours', t.paid, 'pending_hours', t.pending,
        'cost', t.cost, 'over_cap', cfg.monthly_cap_hours IS NOT NULL AND t.hours > cfg.monthly_cap_hours)
        ORDER BY t.month DESC, t.employee)
      FROM (SELECT r.employee_id, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) AS employee, date_trunc('month', r.work_date)::date AS month,
          count(*) FILTER (WHERE r.status IN ('approved', 'paid')) AS n,
          coalesce(sum(r.hours) FILTER (WHERE r.status IN ('approved', 'paid')), 0) AS hours,
          round(coalesce(sum(r.hours * r.multiplier) FILTER (WHERE r.status IN ('approved', 'paid')), 0), 2) AS weighted,
          coalesce(sum(r.hours) FILTER (WHERE r.status = 'paid'), 0) AS paid,
          coalesce(sum(r.hours) FILTER (WHERE r.status = 'submitted'), 0) AS pending,
          round(sum(r.hours * r.multiplier) FILTER (WHERE r.status IN ('approved', 'paid')) * hr.overtime_hourly_rate(r.employee_id), 2) AS cost
        FROM hr.overtime_requests r JOIN hr.employees e ON e.id = r.employee_id
        WHERE r.tenant_id = p_tenant AND r.employee_id = ANY (v_scope) AND r.status IN ('submitted', 'approved', 'paid')
          AND r.work_date >= (v_month - interval '11 months')::date AND r.work_date < v_next
        GROUP BY r.employee_id, e.first_name, e.last_name, date_trunc('month', r.work_date)) t), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'job_title', e.job_title, 'is_me', e.user_id = auth.uid(), 'left', e.end_date IS NOT NULL AND e.end_date < v_today,
        'has_rate', hr.overtime_hourly_rate(e.id) IS NOT NULL) ORDER BY e.user_id = auth.uid() DESC, e.first_name, e.last_name)
      FROM hr.employees e WHERE e.id = ANY (v_scope)), '[]'::jsonb),
    'shifts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'employee_id', s.employee_id, 'date', s.shift_date,
        'start_time', to_char(s.start_time, 'HH24:MI'), 'end_time', to_char(s.end_time, 'HH24:MI'), 'role', s.role, 'location', s.location)
        ORDER BY s.shift_date DESC, s.start_time)
      FROM (SELECT * FROM hr.rota_shifts s WHERE s.tenant_id = p_tenant AND s.employee_id = ANY (v_scope)
        AND s.shift_date BETWEEN v_today - 45 AND v_today + 45 ORDER BY s.shift_date DESC LIMIT 500) s), '[]'::jsonb),
    'holidays', coalesce((SELECT jsonb_agg(jsonb_build_object('date', h.holiday_date, 'name', h.name) ORDER BY h.holiday_date)
      FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date BETWEEN v_today - 120 AND v_today + 365), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND (v_role = 'hr' OR m.user_id = auth.uid())), '[]'::jsonb)
  );
END $$;

-- Add or change a request (draft or submitted). p_data.submit = true sends it for approval. Returns the id, status and
-- warnings (monthly cap, weekly working time).
CREATE OR REPLACE FUNCTION hr.overtime_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); cfg hr.overtime_settings := hr.overtime_cfg(p_tenant);
  v_id uuid := nullif(p_data->>'id', '')::uuid; old hr.overtime_requests;
  v_emp uuid := coalesce(nullif(p_data->>'employee_id', '')::uuid, hr.rota_me(p_tenant));
  v_date date := nullif(p_data->>'work_date', '')::date;
  v_start time := nullif(p_data->>'start_time', '')::time; v_end time := nullif(p_data->>'end_time', '')::time;
  v_hours numeric := nullif(p_data->>'hours', '')::numeric; v_mins numeric;
  v_reason text := btrim(left(coalesce(p_data->>'reason', ''), 1000));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'worked');
  v_shift uuid := nullif(p_data->>'shift_id', '')::uuid;
  v_mult numeric := nullif(p_data->>'multiplier', '')::numeric;
  v_submit boolean := coalesce((p_data->>'submit')::boolean, false);
  v_day text; v_status text; e hr.employees; warn jsonb := '[]'::jsonb; wk jsonb; mo jsonb;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot request overtime');
  IF v_emp IS NULL THEN RAISE EXCEPTION 'You do not have an employee record here yet. Ask HR to add you first'; END IF;
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM hr.overtime_requests WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
    IF old.status NOT IN ('draft', 'submitted') THEN RAISE EXCEPTION 'This request is % and can no longer be changed', old.status; END IF;
    IF NOT hr.overtime_can_file(p_tenant, v_role, old.employee_id) THEN RAISE EXCEPTION 'You can only change your own requests or your team''s' USING ERRCODE = '42501'; END IF;
    v_emp := old.employee_id;
  END IF;
  IF NOT hr.overtime_can_file(p_tenant, v_role, v_emp) THEN
    RAISE EXCEPTION 'You can request overtime for yourself, or for people who report to you' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO e FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant;
  IF v_date IS NULL THEN RAISE EXCEPTION 'Choose the date of the overtime'; END IF;
  IF v_kind NOT IN ('pre_approved', 'worked') THEN RAISE EXCEPTION 'Choose asking before or claiming after'; END IF;
  IF v_kind = 'pre_approved' AND v_date < current_date THEN RAISE EXCEPTION 'Pre-approval is for overtime not yet worked. Claim it as worked instead'; END IF;
  IF v_kind = 'worked' AND v_date > current_date THEN RAISE EXCEPTION 'You can claim overtime only once it is worked. Ask for pre-approval instead'; END IF;
  IF v_date < current_date - 180 THEN RAISE EXCEPTION 'Overtime older than 180 days cannot be claimed here. Ask HR'; END IF;
  IF v_date > current_date + 180 THEN RAISE EXCEPTION 'Ask at most 180 days ahead'; END IF;
  IF e.start_date IS NOT NULL AND v_date < e.start_date THEN RAISE EXCEPTION '% had not started on that date', e.first_name; END IF;
  IF e.end_date IS NOT NULL AND v_date > e.end_date THEN RAISE EXCEPTION '% left on %', e.first_name, to_char(e.end_date, 'DD Mon YYYY'); END IF;
  IF v_kind = 'worked' AND cfg.require_pre_approval AND v_role <> 'hr'
     AND (v_id IS NULL OR old.kind <> 'worked' OR old.status = 'draft') THEN
    RAISE EXCEPTION 'Your company asks for overtime to be approved before it is worked. Ask for pre-approval, or ask HR to record it';
  END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Give a reason, for example month-end close or covering a sick colleague'; END IF;

  IF (v_start IS NULL) <> (v_end IS NULL) THEN RAISE EXCEPTION 'Give both a start and an end time, or just the hours'; END IF;
  IF v_start IS NOT NULL THEN
    v_mins := extract(epoch FROM (v_end - v_start)) / 60;
    IF v_mins <= 0 THEN v_mins := v_mins + 1440; END IF;   -- runs past midnight
    v_hours := round(v_mins / 60, 2);
  END IF;
  IF v_hours IS NULL OR v_hours <= 0 THEN RAISE EXCEPTION 'Give the start and end time, or the number of hours'; END IF;
  IF v_hours > 16 THEN RAISE EXCEPTION 'One request can be at most 16 hours. Split longer overtime over the days it was worked'; END IF;

  IF v_shift IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.rota_shifts s WHERE s.id = v_shift AND s.tenant_id = p_tenant
      AND s.employee_id = v_emp AND s.shift_date = v_date) THEN
    RAISE EXCEPTION 'That shift is not on the rota for % on that date', e.first_name;
  END IF;
  IF v_start IS NOT NULL AND EXISTS (SELECT 1 FROM hr.overtime_requests r WHERE r.tenant_id = p_tenant AND r.employee_id = v_emp
      AND r.work_date = v_date AND r.id IS DISTINCT FROM v_id AND r.status NOT IN ('rejected', 'cancelled') AND r.start_time IS NOT NULL
      AND tsrange(v_date + r.start_time, v_date + r.start_time + make_interval(mins => (r.hours * 60)::int))
        && tsrange(v_date + v_start, v_date + v_start + make_interval(mins => (v_hours * 60)::int))) THEN
    RAISE EXCEPTION 'This overlaps another overtime request for % on that day', e.first_name;
  END IF;

  v_day := hr.overtime_day_type(p_tenant, v_date, cfg.rest_days);
  IF v_mult IS NULL OR v_role <> 'hr' THEN
    v_mult := CASE v_day WHEN 'public_holiday' THEN cfg.holiday_multiplier WHEN 'rest_day' THEN cfg.rest_day_multiplier ELSE cfg.weekday_multiplier END;
  ELSIF v_mult NOT IN (1.0, 1.25, 1.5, 2.0) THEN RAISE EXCEPTION 'The rate must be 1.0, 1.25, 1.5 or 2.0 times';
  END IF;
  v_status := CASE WHEN v_submit OR old.status = 'submitted' THEN 'submitted' ELSE 'draft' END;

  IF v_id IS NULL THEN
    INSERT INTO hr.overtime_requests (tenant_id, employee_id, work_date, start_time, end_time, hours, reason, kind, shift_id, day_type,
        multiplier, status, submitted_at)
      VALUES (p_tenant, v_emp, v_date, v_start, v_end, v_hours, v_reason, v_kind, v_shift, v_day, v_mult, v_status,
        CASE WHEN v_status = 'submitted' THEN now() END)
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.overtime_requests SET work_date = v_date, start_time = v_start, end_time = v_end, hours = v_hours, reason = v_reason,
      kind = v_kind, shift_id = v_shift, day_type = v_day, multiplier = v_mult, status = v_status,
      submitted_at = CASE WHEN v_status = 'submitted' THEN coalesce(submitted_at, now()) END, updated_at = now()
      WHERE id = v_id;
  END IF;

  mo := hr.overtime_month(p_tenant, v_emp, v_date);
  wk := hr.overtime_week(p_tenant, v_emp, v_date);
  IF (mo->>'over')::boolean THEN
    warn := warn || jsonb_build_array(format('%s hours of overtime in %s, over the monthly cap of %s', mo->>'hours', to_char(v_date, 'FMMonth'), mo->>'cap'));
  END IF;
  IF (wk->>'over')::boolean THEN
    warn := warn || jsonb_build_array(format('%s hours in the week of %s (from %s), over the %s hour weekly limit', wk->>'hours',
      to_char((wk->>'week_start')::date, 'FMDD Mon'), CASE wk->>'source' WHEN 'attendance' THEN 'attendance' WHEN 'rota' THEN 'the rota plus overtime' ELSE 'overtime alone' END, wk->>'limit'));
  END IF;
  RETURN jsonb_build_object('id', v_id, 'status', v_status, 'day_type', v_day, 'multiplier', v_mult, 'hours', v_hours, 'warnings', warn);
END $$;

-- Send drafts for approval
CREATE OR REPLACE FUNCTION hr.overtime_submit(p_tenant uuid, p_ids uuid[])
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); r hr.overtime_requests; n int := 0; cfg hr.overtime_settings := hr.overtime_cfg(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot request overtime');
  FOR r IN SELECT * FROM hr.overtime_requests WHERE tenant_id = p_tenant AND id = ANY (coalesce(p_ids, '{}')) FOR UPDATE LOOP
    IF r.status <> 'draft' OR NOT hr.overtime_can_file(p_tenant, v_role, r.employee_id) THEN CONTINUE; END IF;
    IF r.kind = 'worked' AND cfg.require_pre_approval AND v_role <> 'hr' THEN
      RAISE EXCEPTION 'Your company asks for overtime to be approved before it is worked. Ask for pre-approval, or ask HR to record it';
    END IF;
    IF r.kind = 'pre_approved' AND r.work_date < current_date THEN
      RAISE EXCEPTION 'The pre-approval for % has passed. Change it to a worked claim first', to_char(r.work_date, 'DD Mon');
    END IF;
    UPDATE hr.overtime_requests SET status = 'submitted', submitted_at = now(), updated_at = now() WHERE id = r.id;
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'Nothing to send. Only your own drafts, or your team''s, can be sent'; END IF;
  RETURN n;
END $$;

-- Approve or reject submitted requests, one or many. A rejection needs a note. p_multiplier (optional) changes the rate.
CREATE OR REPLACE FUNCTION hr.overtime_decide(p_tenant uuid, p_ids uuid[], p_approve boolean, p_note text DEFAULT NULL, p_multiplier numeric DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); r hr.overtime_requests; n int := 0; skipped int := 0;
  v_note text := nullif(btrim(left(coalesce(p_note, ''), 1000)), '');
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('hr', 'lead'), 'Only line managers and HR can approve overtime');
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Choose approve or reject'; END IF;
  IF NOT p_approve AND v_note IS NULL THEN RAISE EXCEPTION 'Give a reason for the rejection'; END IF;
  IF p_multiplier IS NOT NULL AND p_multiplier NOT IN (1.0, 1.25, 1.5, 2.0) THEN RAISE EXCEPTION 'The rate must be 1.0, 1.25, 1.5 or 2.0 times'; END IF;
  IF coalesce(cardinality(p_ids), 0) = 0 THEN RAISE EXCEPTION 'Choose at least one request'; END IF;
  IF cardinality(p_ids) > 500 THEN RAISE EXCEPTION 'Decide at most 500 requests at a time'; END IF;
  FOR r IN SELECT * FROM hr.overtime_requests WHERE tenant_id = p_tenant AND id = ANY (p_ids) FOR UPDATE LOOP
    IF r.status <> 'submitted' OR NOT hr.overtime_can_approve(p_tenant, v_role, r.employee_id) THEN skipped := skipped + 1; CONTINUE; END IF;
    UPDATE hr.overtime_requests SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      decided_by = auth.uid(), decided_at = now(), decision_note = v_note,
      multiplier = CASE WHEN p_approve AND p_multiplier IS NOT NULL THEN p_multiplier ELSE multiplier END, updated_at = now()
      WHERE id = r.id;
    n := n + 1;
  END LOOP;
  skipped := cardinality(p_ids) - n;   -- includes ids that were not found
  IF n = 0 THEN RAISE EXCEPTION 'None of these could be decided. They may already be decided, or not be yours to approve'; END IF;
  RETURN jsonb_build_object('decided', n, 'skipped', skipped);
END $$;

-- Cancel: the person (or their manager) cancels a draft or submitted request; HR can cancel an approved one before it is paid
CREATE OR REPLACE FUNCTION hr.overtime_cancel(p_tenant uuid, p_id uuid, p_note text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); r hr.overtime_requests;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot change overtime');
  SELECT * INTO r FROM hr.overtime_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF r.status = 'paid' THEN RAISE EXCEPTION 'This overtime has been paid, so it cannot be cancelled'; END IF;
  IF r.status IN ('rejected', 'cancelled') THEN RAISE EXCEPTION 'This request is already %', r.status; END IF;
  IF r.status = 'approved' THEN
    PERFORM access.check(p_tenant, true, v_role = 'hr', 'Only HR can cancel approved overtime');
  ELSIF NOT hr.overtime_can_file(p_tenant, v_role, r.employee_id) THEN
    RAISE EXCEPTION 'You can only cancel your own requests or your team''s' USING ERRCODE = '42501';
  END IF;
  UPDATE hr.overtime_requests SET status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now(),
    decision_note = coalesce(nullif(btrim(left(coalesce(p_note, ''), 1000)), ''), decision_note), updated_at = now() WHERE id = p_id;
  RETURN true;
END $$;

-- Delete: a draft by its owner, or anything not yet paid by HR. Paid overtime stays for the payroll record.
CREATE OR REPLACE FUNCTION hr.overtime_delete(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); r hr.overtime_requests;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot change overtime');
  SELECT * INTO r FROM hr.overtime_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF r.status = 'paid' THEN RAISE EXCEPTION 'This overtime has been paid, so it is kept for the payroll record'; END IF;
  IF NOT ((r.status = 'draft' AND hr.overtime_can_file(p_tenant, v_role, r.employee_id)) OR v_role = 'hr') THEN
    PERFORM access.check(p_tenant, true, false, 'You can delete only your own drafts. Cancel a submitted request instead');
  END IF;
  DELETE FROM hr.overtime_requests WHERE id = p_id;
  RETURN true;
END $$;

CREATE OR REPLACE FUNCTION hr.overtime_settings_save(p_tenant uuid, p_data jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE cfg hr.overtime_settings := hr.overtime_cfg(p_tenant); v_rest int[];
  v_wd numeric := coalesce(nullif(p_data->>'weekday_multiplier', '')::numeric, cfg.weekday_multiplier);
  v_rd numeric := coalesce(nullif(p_data->>'rest_day_multiplier', '')::numeric, cfg.rest_day_multiplier);
  v_hd numeric := coalesce(nullif(p_data->>'holiday_multiplier', '')::numeric, cfg.holiday_multiplier);
  v_cap numeric := CASE WHEN p_data ? 'monthly_cap_hours' THEN nullif(p_data->>'monthly_cap_hours', '')::numeric ELSE cfg.monthly_cap_hours END;
  v_limit numeric := coalesce(nullif(p_data->>'weekly_limit_hours', '')::numeric, cfg.weekly_limit_hours);
  v_pre boolean := coalesce((p_data->>'require_pre_approval')::boolean, cfg.require_pre_approval);
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change the overtime settings');
  IF jsonb_typeof(p_data->'rest_days') = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT x::int ORDER BY x::int), '{}') INTO v_rest FROM jsonb_array_elements_text(p_data->'rest_days') x;
  ELSE v_rest := cfg.rest_days; END IF;
  IF NOT (v_wd IN (1.0, 1.25, 1.5, 2.0) AND v_rd IN (1.0, 1.25, 1.5, 2.0) AND v_hd IN (1.0, 1.25, 1.5, 2.0)) THEN
    RAISE EXCEPTION 'Each rate must be 1.0, 1.25, 1.5 or 2.0 times';
  END IF;
  IF NOT (v_rest <@ '{1,2,3,4,5,6,7}'::int[]) OR cardinality(v_rest) > 6 THEN RAISE EXCEPTION 'Choose up to six rest days'; END IF;
  IF v_cap IS NOT NULL AND (v_cap < 1 OR v_cap > 300) THEN RAISE EXCEPTION 'The monthly cap must be between 1 and 300 hours, or empty for none'; END IF;
  IF v_limit < 1 OR v_limit > 168 THEN RAISE EXCEPTION 'The weekly limit must be between 1 and 168 hours'; END IF;
  INSERT INTO hr.overtime_settings (tenant_id, weekday_multiplier, rest_day_multiplier, holiday_multiplier, rest_days, monthly_cap_hours,
      require_pre_approval, weekly_limit_hours, updated_by, updated_at)
    VALUES (p_tenant, v_wd, v_rd, v_hd, v_rest, v_cap, v_pre, v_limit, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET weekday_multiplier = EXCLUDED.weekday_multiplier, rest_day_multiplier = EXCLUDED.rest_day_multiplier,
      holiday_multiplier = EXCLUDED.holiday_multiplier, rest_days = EXCLUDED.rest_days, monthly_cap_hours = EXCLUDED.monthly_cap_hours,
      require_pre_approval = EXCLUDED.require_pre_approval, weekly_limit_hours = EXCLUDED.weekly_limit_hours,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN true;
END $$;

-- ============================================================ payroll hand-off
-- Approved overtime not yet paid, worked between p_from and p_to, one row per employee. amount = weighted hours x the
-- hourly rate from compensation (NULL when no rate is set). Payroll adds amount to the pay line's additions, then calls
-- hr.overtime_mark_paid with request_ids.
CREATE OR REPLACE FUNCTION hr.overtime_for_payroll(p_tenant uuid, p_from date, p_to date)
RETURNS TABLE (employee_id uuid, employee text, requests int, hours numeric, weighted_hours numeric, hourly_rate numeric,
  amount numeric, request_ids uuid[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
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
      GROUP BY r.employee_id, e.first_name, e.last_name) t
    ORDER BY t.first_name, t.last_name;
END $$;

-- Mark approved requests as paid in a pay run. Requests already paid in the same run are left as they are.
CREATE OR REPLACE FUNCTION hr.overtime_mark_paid(p_tenant uuid, p_ids uuid[], p_pay_run uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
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
      count(*) FILTER (WHERE NOT (status = 'approved' OR (status = 'paid' AND pay_run_id = p_pay_run)))
    INTO v_found, v_same, v_bad FROM hr.overtime_requests WHERE tenant_id = p_tenant AND id = ANY (p_ids);
  IF v_found < (SELECT count(DISTINCT x) FROM unnest(p_ids) x) THEN RAISE EXCEPTION 'Some of these overtime requests were not found'; END IF;
  IF v_bad > 0 THEN RAISE EXCEPTION '% of these requests are not approved and unpaid, so nothing was marked', v_bad; END IF;
  UPDATE hr.overtime_requests SET status = 'paid', pay_run_id = p_pay_run, paid_at = now(), paid_by = auth.uid(), updated_at = now()
    WHERE tenant_id = p_tenant AND id = ANY (p_ids) AND status = 'approved';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('marked', n, 'already', v_same, 'pay_run', run.run_number);
END $$;

-- Put a run's overtime back to approved, for when the run is recalculated or redone
CREATE OR REPLACE FUNCTION hr.overtime_release_run(p_tenant uuid, p_pay_run uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  UPDATE hr.overtime_requests SET status = 'approved', pay_run_id = NULL, paid_at = NULL, paid_by = NULL, updated_at = now()
    WHERE tenant_id = p_tenant AND pay_run_id = p_pay_run AND status = 'paid';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION hr.overtime_role(uuid), hr.overtime_cfg(uuid), hr.overtime_day_type(uuid, date, int[]),
  hr.overtime_hourly_rate(uuid), hr.overtime_week(uuid, uuid, date), hr.overtime_month(uuid, uuid, date), hr.overtime_heal_paid(uuid),
  hr.overtime_can_file(uuid, text, uuid), hr.overtime_can_approve(uuid, text, uuid), hr.overtime_json(hr.overtime_requests, text, date)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.overtime_overview(uuid, date), hr.overtime_save(uuid, jsonb), hr.overtime_submit(uuid, uuid[]),
  hr.overtime_decide(uuid, uuid[], boolean, text, numeric), hr.overtime_cancel(uuid, uuid, text), hr.overtime_delete(uuid, uuid),
  hr.overtime_settings_save(uuid, jsonb), hr.overtime_for_payroll(uuid, date, date), hr.overtime_mark_paid(uuid, uuid[], uuid),
  hr.overtime_release_run(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.overtime_overview(uuid, date), hr.overtime_save(uuid, jsonb), hr.overtime_submit(uuid, uuid[]),
  hr.overtime_decide(uuid, uuid[], boolean, text, numeric), hr.overtime_cancel(uuid, uuid, text), hr.overtime_delete(uuid, uuid),
  hr.overtime_settings_save(uuid, jsonb), hr.overtime_for_payroll(uuid, date, date), hr.overtime_mark_paid(uuid, uuid[], uuid),
  hr.overtime_release_run(uuid, uuid)
  TO authenticated;
