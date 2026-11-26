-- 805: Benefits self-enrolment. Admins open an enrolment window for a benefit plan (dates, who is eligible,
-- coverage tiers with what the employee and the company pay each month). Employees see open windows in their
-- own space, enrol (choosing a tier and dependants) or waive, and see their cost per pay period (monthly).
-- Admins see enrolments per plan and approve or reject them. Builds on the existing comp.benefit_plans,
-- comp.enrollment_windows, comp.enrollments, comp.dependants and comp.enrollment_dependants tables (additive only).
-- Payroll: hr.calc_line does not read benefit enrolments yet, so approved employee costs are shown, not deducted.

ALTER TABLE comp.enrollment_windows ADD COLUMN IF NOT EXISTS plan_id uuid REFERENCES comp.benefit_plans(id) ON DELETE CASCADE;
ALTER TABLE comp.enrollment_windows ADD COLUMN IF NOT EXISTS eligible_types text[];
ALTER TABLE comp.enrollment_windows ADD COLUMN IF NOT EXISTS min_tenure_months int CHECK (min_tenure_months BETWEEN 0 AND 600);
ALTER TABLE comp.enrollment_windows ADD COLUMN IF NOT EXISTS created_by uuid DEFAULT auth.uid();
CREATE INDEX IF NOT EXISTS enrollment_windows_plan_idx ON comp.enrollment_windows (plan_id);

CREATE TABLE IF NOT EXISTS comp.coverage_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES comp.benefit_plans(id) ON DELETE CASCADE,
  tier text NOT NULL CHECK (tier IN ('employee', 'employee_spouse', 'employee_children', 'family')),
  employee_cost numeric NOT NULL DEFAULT 0 CHECK (employee_cost >= 0 AND employee_cost < 100000000),
  employer_cost numeric NOT NULL DEFAULT 0 CHECK (employer_cost >= 0 AND employer_cost < 100000000),
  UNIQUE (plan_id, tier)
);
CREATE INDEX IF NOT EXISTS coverage_tiers_tenant_idx ON comp.coverage_tiers (tenant_id);

ALTER TABLE comp.enrollments ADD COLUMN IF NOT EXISTS tier text CHECK (tier IN ('employee', 'employee_spouse', 'employee_children', 'family'));
CREATE UNIQUE INDEX IF NOT EXISTS enrollments_one_live_per_window ON comp.enrollments (window_id, employee_id)
  WHERE window_id IS NOT NULL AND status IN ('pending', 'approved');

CREATE TABLE IF NOT EXISTS comp.benefit_waivers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  window_id uuid NOT NULL REFERENCES comp.enrollment_windows(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  reason text CHECK (length(reason) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (window_id, employee_id)
);
CREATE INDEX IF NOT EXISTS benefit_waivers_employee_idx ON comp.benefit_waivers (employee_id);

ALTER TABLE comp.coverage_tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE comp.benefit_waivers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON comp.coverage_tiers, comp.benefit_waivers FROM anon, authenticated;

-- Is this employee eligible for this window? (employment type and months of service at coverage start)
CREATE OR REPLACE FUNCTION comp.window_eligible(p_window uuid, p_employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM comp.enrollment_windows w JOIN comp.benefit_plans b ON b.id = w.plan_id
    JOIN hr.employees e ON e.id = p_employee AND e.tenant_id = w.tenant_id
    WHERE w.id = p_window AND b.is_active
      AND (e.end_date IS NULL OR e.end_date >= w.coverage_starts)
      AND (coalesce(w.eligible_types, b.eligible_types) IS NULL OR cardinality(coalesce(w.eligible_types, b.eligible_types)) = 0
           OR coalesce(e.employment_type, 'full_time') = ANY (coalesce(w.eligible_types, b.eligible_types)))
      AND (coalesce(w.min_tenure_months, b.min_tenure_months, 0) = 0
           OR (e.start_date IS NOT NULL AND e.start_date + make_interval(months => coalesce(w.min_tenure_months, b.min_tenure_months)) <= w.coverage_starts)));
$$;
REVOKE ALL ON FUNCTION comp.window_eligible(uuid, uuid) FROM public, anon, authenticated;

-- Admin view: windows per plan, tiers, and every enrolment and waiver
CREATE OR REPLACE FUNCTION comp.enrolment_admin(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  RETURN jsonb_build_object(
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'kind', b.kind, 'is_active', b.is_active,
        'max_dependants', b.max_dependants, 'eligible_types', b.eligible_types, 'min_tenure_months', b.min_tenure_months,
        'employee_cost', b.employee_cost, 'employer_cost', b.employer_cost, 'cost_basis', b.cost_basis,
        'tiers', coalesce((SELECT jsonb_agg(jsonb_build_object('tier', t.tier, 'employee_cost', t.employee_cost, 'employer_cost', t.employer_cost)
          ORDER BY array_position(ARRAY['employee','employee_spouse','employee_children','family'], t.tier)) FROM comp.coverage_tiers t WHERE t.plan_id = b.id), '[]'::jsonb))
      ORDER BY b.name) FROM comp.benefit_plans b WHERE b.tenant_id = p_tenant), '[]'::jsonb),
    'windows', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'plan_id', w.plan_id, 'name', w.name, 'opens_on', w.opens_on,
        'closes_on', w.closes_on, 'coverage_starts', w.coverage_starts, 'eligible_types', w.eligible_types, 'min_tenure_months', w.min_tenure_months,
        'state', CASE WHEN current_date < w.opens_on THEN 'upcoming' WHEN current_date > w.closes_on THEN 'closed' ELSE 'open' END,
        'eligible', (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND comp.window_eligible(w.id, e.id)),
        'waived', (SELECT count(*) FROM comp.benefit_waivers v WHERE v.window_id = w.id))
      ORDER BY w.opens_on DESC) FROM comp.enrollment_windows w WHERE w.tenant_id = p_tenant AND w.plan_id IS NOT NULL), '[]'::jsonb),
    'enrolments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', en.id, 'plan_id', en.plan_id, 'window_id', en.window_id,
        'employee', hr.person_name(en.employee_id), 'tier', en.tier, 'status', en.status, 'coverage_start', en.coverage_start,
        'employee_cost', en.employee_cost, 'employer_cost', en.employer_cost, 'note', en.note, 'created_at', en.created_at,
        'dependants', coalesce((SELECT jsonb_agg(d.name || ' (' || d.relationship || ')') FROM comp.enrollment_dependants ed
          JOIN comp.dependants d ON d.id = ed.dependant_id WHERE ed.enrollment_id = en.id), '[]'::jsonb))
      ORDER BY en.created_at DESC) FROM comp.enrollments en WHERE en.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

-- Save a window for a plan, with its coverage tiers (monthly costs)
CREATE OR REPLACE FUNCTION comp.enrolment_window_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_plan uuid := nullif(p_data->>'plan_id', '')::uuid;
  v_name text := btrim(left(coalesce(p_data->>'name', ''), 100)); v_open date := nullif(p_data->>'opens_on', '')::date;
  v_close date := nullif(p_data->>'closes_on', '')::date; v_cover date := nullif(p_data->>'coverage_starts', '')::date;
  v_types text[]; t jsonb;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM comp.benefit_plans WHERE id = v_plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a plan'; END IF;
  IF v_name = '' THEN v_name := 'Enrolment ' || to_char(coalesce(v_open, current_date), 'Mon YYYY'); END IF;
  IF v_open IS NULL OR v_close IS NULL OR v_close < v_open THEN RAISE EXCEPTION 'Choose when enrolment opens and closes'; END IF;
  IF v_cover IS NULL THEN v_cover := v_close + 1; END IF;
  SELECT array_agg(x) INTO v_types FROM jsonb_array_elements_text(coalesce(p_data->'eligible_types', '[]'::jsonb)) x;
  IF v_types IS NOT NULL AND NOT v_types <@ ARRAY['full_time', 'part_time', 'contractor'] THEN RAISE EXCEPTION 'Unknown employment type'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO comp.enrollment_windows (tenant_id, plan_id, name, opens_on, closes_on, coverage_starts, eligible_types, min_tenure_months)
      VALUES (p_tenant, v_plan, v_name, v_open, v_close, v_cover, v_types, nullif(p_data->>'min_tenure_months', '')::int) RETURNING id INTO v_id;
  ELSE
    UPDATE comp.enrollment_windows SET plan_id = v_plan, name = v_name, opens_on = v_open, closes_on = v_close, coverage_starts = v_cover,
      eligible_types = v_types, min_tenure_months = nullif(p_data->>'min_tenure_months', '')::int
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That enrolment window was not found'; END IF;
  END IF;
  FOR t IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'tiers', '[]'::jsonb)) LOOP
    IF coalesce((t->>'offered')::boolean, true) THEN
      INSERT INTO comp.coverage_tiers (tenant_id, plan_id, tier, employee_cost, employer_cost)
        VALUES (p_tenant, v_plan, t->>'tier', coalesce(nullif(t->>'employee_cost', '')::numeric, 0), coalesce(nullif(t->>'employer_cost', '')::numeric, 0))
        ON CONFLICT (plan_id, tier) DO UPDATE SET employee_cost = excluded.employee_cost, employer_cost = excluded.employer_cost;
    ELSE
      DELETE FROM comp.coverage_tiers WHERE plan_id = v_plan AND tier = t->>'tier';
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM comp.coverage_tiers WHERE plan_id = v_plan) THEN RAISE EXCEPTION 'Offer at least one coverage tier'; END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION comp.enrolment_decide(p_tenant uuid, p_enrolment uuid, p_approve boolean, p_note text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE en comp.enrollments;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT * INTO en FROM comp.enrollments WHERE id = p_enrolment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That enrolment was not found'; END IF;
  IF en.status <> 'pending' THEN RAISE EXCEPTION 'This enrolment was already decided'; END IF;
  UPDATE comp.enrollments SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
    note = coalesce(nullif(btrim(left(p_note, 500)), ''), note) WHERE id = en.id;
  RETURN CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
END $$;

-- Employee self service: open windows I can join, my enrolments and my dependants
CREATE OR REPLACE FUNCTION comp.my_benefits(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE emp hr.employees;
BEGIN
  emp := hr.my_employee(p_tenant);
  IF emp.id IS NULL THEN RETURN jsonb_build_object('employee', false); END IF;
  RETURN jsonb_build_object('employee', true, 'currency', comp.base_currency(p_tenant),
    'windows', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'opens_on', w.opens_on, 'closes_on', w.closes_on,
        'coverage_starts', w.coverage_starts, 'plan', jsonb_build_object('id', b.id, 'name', b.name, 'kind', b.kind, 'provider', b.provider,
          'description', b.description, 'max_dependants', b.max_dependants),
        'tiers', coalesce((SELECT jsonb_agg(jsonb_build_object('tier', t.tier, 'employee_cost', t.employee_cost, 'employer_cost', t.employer_cost)
          ORDER BY array_position(ARRAY['employee','employee_spouse','employee_children','family'], t.tier)) FROM comp.coverage_tiers t WHERE t.plan_id = b.id), '[]'::jsonb),
        'waived', EXISTS (SELECT 1 FROM comp.benefit_waivers v WHERE v.window_id = w.id AND v.employee_id = emp.id))
      ORDER BY w.closes_on) FROM comp.enrollment_windows w JOIN comp.benefit_plans b ON b.id = w.plan_id
      WHERE w.tenant_id = p_tenant AND current_date BETWEEN w.opens_on AND w.closes_on AND comp.window_eligible(w.id, emp.id)), '[]'::jsonb),
    'enrolments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', en.id, 'window_id', en.window_id, 'plan', b.name, 'tier', en.tier,
        'status', en.status, 'coverage_start', en.coverage_start, 'coverage_end', en.coverage_end,
        'employee_cost', en.employee_cost, 'cost_basis', en.cost_basis,
        'dependants', coalesce((SELECT jsonb_agg(d.name) FROM comp.enrollment_dependants ed JOIN comp.dependants d ON d.id = ed.dependant_id
          WHERE ed.enrollment_id = en.id), '[]'::jsonb))
      ORDER BY en.created_at DESC) FROM comp.enrollments en JOIN comp.benefit_plans b ON b.id = en.plan_id
      WHERE en.tenant_id = p_tenant AND en.employee_id = emp.id AND en.status IN ('pending', 'approved', 'rejected')), '[]'::jsonb),
    'monthly_cost', (SELECT coalesce(sum(en.employee_cost), 0) FROM comp.enrollments en WHERE en.tenant_id = p_tenant AND en.employee_id = emp.id
      AND en.status = 'approved' AND en.cost_basis = 'fixed' AND (en.coverage_end IS NULL OR en.coverage_end >= current_date)),
    'dependants', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'relationship', d.relationship, 'birth_date', d.birth_date)
      ORDER BY d.name) FROM comp.dependants d WHERE d.tenant_id = p_tenant AND d.employee_id = emp.id), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION comp.my_dependant_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE emp hr.employees := hr.my_employee(p_tenant); v_id uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 100));
BEGIN
  IF emp.id IS NULL THEN RAISE EXCEPTION 'You need an employee record in this company' USING ERRCODE = '42501'; END IF;
  IF v_name = '' THEN RAISE EXCEPTION 'Give the dependant''s name'; END IF;
  INSERT INTO comp.dependants (tenant_id, employee_id, name, relationship, birth_date)
    VALUES (p_tenant, emp.id, v_name, coalesce(nullif(p_data->>'relationship', ''), 'child'), nullif(p_data->>'birth_date', '')::date)
    RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Enrol in an open window: choose a tier and dependants. Replaces an earlier pending choice or waiver.
CREATE OR REPLACE FUNCTION comp.my_enrol(p_tenant uuid, p_window uuid, p_tier text, p_dependants uuid[] DEFAULT '{}')
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE emp hr.employees := hr.my_employee(p_tenant); w comp.enrollment_windows; b comp.benefit_plans; t comp.coverage_tiers;
  v_id uuid; v_n int := coalesce(cardinality(p_dependants), 0);
BEGIN
  IF emp.id IS NULL THEN RAISE EXCEPTION 'You need an employee record in this company' USING ERRCODE = '42501'; END IF;
  SELECT * INTO w FROM comp.enrollment_windows WHERE id = p_window AND tenant_id = p_tenant;
  IF NOT FOUND OR w.plan_id IS NULL THEN RAISE EXCEPTION 'That enrolment window was not found'; END IF;
  IF current_date NOT BETWEEN w.opens_on AND w.closes_on THEN RAISE EXCEPTION 'Enrolment for this plan is not open'; END IF;
  IF NOT comp.window_eligible(w.id, emp.id) THEN RAISE EXCEPTION 'You are not eligible for this plan' USING ERRCODE = '42501'; END IF;
  SELECT * INTO b FROM comp.benefit_plans WHERE id = w.plan_id;
  SELECT * INTO t FROM comp.coverage_tiers WHERE plan_id = b.id AND tier = p_tier;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a coverage level this plan offers'; END IF;
  IF p_tier = 'employee' AND v_n > 0 THEN RAISE EXCEPTION 'Employee-only cover does not include dependants'; END IF;
  IF p_tier <> 'employee' AND v_n = 0 THEN RAISE EXCEPTION 'Choose who is covered with you'; END IF;
  IF coalesce(nullif(b.max_dependants, 0), 20) < v_n THEN RAISE EXCEPTION 'This plan covers at most % dependants', coalesce(nullif(b.max_dependants, 0), 20); END IF;
  IF v_n > 0 AND (SELECT count(*) FROM comp.dependants WHERE id = ANY (p_dependants) AND employee_id = emp.id) <> v_n THEN
    RAISE EXCEPTION 'That dependant is not on your record';
  END IF;
  IF EXISTS (SELECT 1 FROM comp.enrollments WHERE window_id = w.id AND employee_id = emp.id AND status = 'approved') THEN
    RAISE EXCEPTION 'You are already enrolled in this plan. Ask HR to change it.';
  END IF;
  UPDATE comp.enrollments SET status = 'cancelled' WHERE window_id = w.id AND employee_id = emp.id AND status = 'pending';
  DELETE FROM comp.benefit_waivers WHERE window_id = w.id AND employee_id = emp.id;
  INSERT INTO comp.enrollments (tenant_id, employee_id, plan_id, window_id, status, coverage_start, cost_basis, employee_cost, employer_cost, tier, requested_by)
    VALUES (p_tenant, emp.id, b.id, w.id, 'pending', w.coverage_starts, 'fixed', t.employee_cost, t.employer_cost, p_tier, auth.uid())
    RETURNING id INTO v_id;
  INSERT INTO comp.enrollment_dependants (tenant_id, enrollment_id, dependant_id) SELECT p_tenant, v_id, d FROM unnest(p_dependants) d;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION comp.my_waive(p_tenant uuid, p_window uuid, p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE emp hr.employees := hr.my_employee(p_tenant); w comp.enrollment_windows;
BEGIN
  IF emp.id IS NULL THEN RAISE EXCEPTION 'You need an employee record in this company' USING ERRCODE = '42501'; END IF;
  SELECT * INTO w FROM comp.enrollment_windows WHERE id = p_window AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That enrolment window was not found'; END IF;
  IF current_date NOT BETWEEN w.opens_on AND w.closes_on THEN RAISE EXCEPTION 'Enrolment for this plan is not open'; END IF;
  IF EXISTS (SELECT 1 FROM comp.enrollments WHERE window_id = w.id AND employee_id = emp.id AND status = 'approved') THEN
    RAISE EXCEPTION 'You are already enrolled in this plan. Ask HR to change it.';
  END IF;
  UPDATE comp.enrollments SET status = 'cancelled' WHERE window_id = w.id AND employee_id = emp.id AND status = 'pending';
  INSERT INTO comp.benefit_waivers (tenant_id, window_id, employee_id, reason) VALUES (p_tenant, w.id, emp.id, nullif(btrim(left(p_reason, 500)), ''))
    ON CONFLICT (window_id, employee_id) DO UPDATE SET reason = excluded.reason, created_at = now();
END $$;

REVOKE ALL ON FUNCTION comp.enrolment_admin(uuid), comp.enrolment_window_save(uuid, jsonb), comp.enrolment_decide(uuid, uuid, boolean, text),
  comp.my_benefits(uuid), comp.my_dependant_save(uuid, jsonb), comp.my_enrol(uuid, uuid, text, uuid[]), comp.my_waive(uuid, uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION comp.enrolment_admin(uuid), comp.enrolment_window_save(uuid, jsonb), comp.enrolment_decide(uuid, uuid, boolean, text),
  comp.my_benefits(uuid), comp.my_dependant_save(uuid, jsonb), comp.my_enrol(uuid, uuid, text, uuid[]), comp.my_waive(uuid, uuid, text) TO authenticated;
