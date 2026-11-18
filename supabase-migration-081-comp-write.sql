-- Run after supabase-migration-080.
-- Compensation: the write side for pay grades and bands, employee grade placement, equity grants
-- and benefit plans. The comp tables and helpers (comp.people, comp.vested_units, ...) already exist.
-- Pay is sensitive: reads need payroll access (hr.can_run_payroll), writes need an owner or admin.
-- Review cycles, merit matrices and recurring pay items are left for a later migration because
-- they feed payroll.

CREATE FUNCTION comp.require_payroll(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT hr.can_run_payroll(p_tenant) THEN
    RAISE EXCEPTION 'Only people who run payroll can see compensation';
  END IF;
END;
$function$;

-- 1. Grades with their pay band in the base currency
CREATE FUNCTION comp.save_grade(p_tenant uuid, p_grade uuid, p_code text, p_name text, p_rank integer,
  p_min numeric, p_mid numeric, p_max numeric)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_grade;
  v_cur TEXT := accounting.base_currency(p_tenant);
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF nullif(trim(p_code), '') IS NULL THEN
    RAISE EXCEPTION 'Give the grade a code, such as G3';
  END IF;
  IF p_min IS NULL OR p_mid IS NULL OR p_max IS NULL OR NOT (p_min <= p_mid AND p_mid <= p_max AND p_max > 0) THEN
    RAISE EXCEPTION 'The band needs minimum ≤ midpoint ≤ maximum';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO comp.grades (tenant_id, code, name, rank)
      VALUES (p_tenant, trim(p_code), nullif(trim(p_name), ''), coalesce(p_rank, 0)) RETURNING id INTO v_id;
  ELSE
    UPDATE comp.grades SET code = trim(p_code), name = nullif(trim(p_name), ''), rank = coalesce(p_rank, rank)
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Grade not found';
    END IF;
  END IF;
  INSERT INTO comp.bands (tenant_id, grade_id, currency, min_amount, mid_amount, max_amount)
    VALUES (p_tenant, v_id, v_cur, round(p_min, 2), round(p_mid, 2), round(p_max, 2))
    ON CONFLICT (grade_id, currency) DO UPDATE
      SET min_amount = excluded.min_amount, mid_amount = excluded.mid_amount, max_amount = excluded.max_amount;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION comp.delete_grade(p_tenant uuid, p_grade uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF EXISTS (SELECT 1 FROM comp.positions WHERE grade_id = p_grade)
     OR EXISTS (SELECT 1 FROM comp.job_levels WHERE grade_id = p_grade)
     OR EXISTS (SELECT 1 FROM comp.proposals WHERE grade_id = p_grade OR new_grade_id = p_grade) THEN
    RAISE EXCEPTION 'People or job levels use this grade. Move them first.';
  END IF;
  DELETE FROM comp.bands WHERE grade_id = p_grade AND tenant_id = p_tenant;
  DELETE FROM comp.grades WHERE id = p_grade AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Grade not found';
  END IF;
END;
$function$;

-- 2. Placing an employee in a grade (NULL takes them out)
CREATE FUNCTION comp.set_position(p_tenant uuid, p_employee uuid, p_grade uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF p_grade IS NOT NULL AND NOT EXISTS (SELECT 1 FROM comp.grades WHERE id = p_grade AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Grade not found';
  END IF;
  INSERT INTO comp.positions (employee_id, tenant_id, grade_id, updated_at)
    VALUES (p_employee, p_tenant, p_grade, now())
    ON CONFLICT (employee_id) DO UPDATE SET grade_id = excluded.grade_id, updated_at = now();
END;
$function$;

-- 3. Equity
CREATE FUNCTION comp.save_grant(p_tenant uuid, p_employee uuid, p_kind text, p_units numeric, p_strike numeric,
  p_grant_date date, p_vesting_start date, p_cliff integer, p_months integer, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF p_kind = 'options' AND p_strike IS NULL THEN
    RAISE EXCEPTION 'Options need a strike price';
  END IF;
  INSERT INTO comp.equity_grants (tenant_id, employee_id, kind, units, strike_price, grant_date, vesting_start,
      cliff_months, vesting_months, status, note, created_by)
    VALUES (p_tenant, p_employee, p_kind, p_units, CASE WHEN p_kind = 'options' THEN p_strike END, p_grant_date,
      coalesce(p_vesting_start, p_grant_date), coalesce(p_cliff, 12), coalesce(p_months, 48), 'active',
      nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION comp.cancel_grant(p_tenant uuid, p_grant uuid, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  UPDATE comp.equity_grants SET status = 'cancelled', cancelled_on = coalesce(p_date, current_date)
    WHERE id = p_grant AND tenant_id = p_tenant AND status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active grant not found';
  END IF;
END;
$function$;

CREATE FUNCTION comp.save_share_price(p_tenant uuid, p_price numeric, p_date date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  INSERT INTO comp.settings (tenant_id, share_price, share_price_date, updated_at)
    VALUES (p_tenant, p_price, coalesce(p_date, current_date), now())
    ON CONFLICT (tenant_id) DO UPDATE SET share_price = excluded.share_price,
      share_price_date = excluded.share_price_date, updated_at = now();
END;
$function$;

-- 4. Benefit plans
CREATE FUNCTION comp.save_benefit_plan(p_tenant uuid, p_plan uuid, p_name text, p_kind text, p_provider text,
  p_cost_basis text, p_employee_cost numeric, p_employer_cost numeric, p_active boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_plan;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF v_id IS NULL THEN
    INSERT INTO comp.benefit_plans (tenant_id, name, kind, provider, cost_basis, employee_cost, employer_cost, is_active)
      VALUES (p_tenant, trim(p_name), p_kind, nullif(trim(p_provider), ''), coalesce(p_cost_basis, 'fixed'),
        coalesce(p_employee_cost, 0), coalesce(p_employer_cost, 0), coalesce(p_active, true))
      RETURNING id INTO v_id;
  ELSE
    UPDATE comp.benefit_plans SET name = trim(p_name), kind = p_kind, provider = nullif(trim(p_provider), ''),
        cost_basis = coalesce(p_cost_basis, cost_basis), employee_cost = coalesce(p_employee_cost, 0),
        employer_cost = coalesce(p_employer_cost, 0), is_active = coalesce(p_active, is_active)
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Plan not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

-- 5. One read for the Compensation screens
CREATE FUNCTION comp.overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_price NUMERIC;
BEGIN
  PERFORM comp.require_payroll(p_tenant);
  SELECT share_price INTO v_price FROM comp.settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'can_edit', hr.is_manager(p_tenant),
    'share_price', v_price,
    'share_price_date', (SELECT share_price_date FROM comp.settings WHERE tenant_id = p_tenant),
    'people', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.name) FROM comp.people(p_tenant) p
      WHERE p.end_date IS NULL OR p.end_date >= current_date), '[]'),
    'grades', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', g.id, 'code', g.code, 'name', g.name, 'rank', g.rank,
        'min', b.min_amount, 'mid', b.mid_amount, 'max', b.max_amount,
        'people', (SELECT count(*) FROM comp.positions p WHERE p.grade_id = g.id)
      ) ORDER BY g.rank, g.code) FROM comp.grades g
      LEFT JOIN comp.bands b ON b.grade_id = g.id AND b.currency = accounting.base_currency(p_tenant)
      WHERE g.tenant_id = p_tenant), '[]'),
    'grants', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', q.id, 'employee_id', q.employee_id,
        'person', (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = q.employee_id),
        'kind', q.kind, 'units', q.units, 'strike_price', q.strike_price, 'grant_date', q.grant_date,
        'vesting_start', q.vesting_start, 'cliff_months', q.cliff_months, 'vesting_months', q.vesting_months,
        'status', q.status, 'cancelled_on', q.cancelled_on, 'note', q.note,
        'vested', comp.vested_units(q.units, q.vesting_start, q.cliff_months, q.vesting_months,
          CASE WHEN q.status = 'cancelled' THEN least(q.cancelled_on, current_date) ELSE current_date END),
        'value', CASE WHEN v_price IS NULL THEN NULL
          WHEN q.kind = 'options' THEN round(greatest(v_price - coalesce(q.strike_price, 0), 0) * q.units, 2)
          ELSE round(v_price * q.units, 2) END
      ) ORDER BY q.grant_date DESC) FROM comp.equity_grants q WHERE q.tenant_id = p_tenant), '[]'),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', b.id, 'name', b.name, 'kind', b.kind, 'provider', b.provider, 'cost_basis', b.cost_basis,
        'employee_cost', b.employee_cost, 'employer_cost', b.employer_cost, 'is_active', b.is_active,
        'enrolled', (SELECT count(*) FROM comp.enrollments x WHERE x.plan_id = b.id AND x.status = 'approved'
          AND (x.coverage_end IS NULL OR x.coverage_end >= current_date))
      ) ORDER BY b.is_active DESC, b.name) FROM comp.benefit_plans b WHERE b.tenant_id = p_tenant), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION comp.require_payroll(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION comp.save_grade(uuid, uuid, text, text, integer, numeric, numeric, numeric),
  comp.delete_grade(uuid, uuid), comp.set_position(uuid, uuid, uuid),
  comp.save_grant(uuid, uuid, text, numeric, numeric, date, date, integer, integer, text),
  comp.cancel_grant(uuid, uuid, date), comp.save_share_price(uuid, numeric, date),
  comp.save_benefit_plan(uuid, uuid, text, text, text, text, numeric, numeric, boolean), comp.overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION comp.save_grade(uuid, uuid, text, text, integer, numeric, numeric, numeric),
  comp.delete_grade(uuid, uuid), comp.set_position(uuid, uuid, uuid),
  comp.save_grant(uuid, uuid, text, numeric, numeric, date, date, integer, integer, text),
  comp.cancel_grant(uuid, uuid, date), comp.save_share_price(uuid, numeric, date),
  comp.save_benefit_plan(uuid, uuid, text, text, text, text, numeric, numeric, boolean), comp.overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
