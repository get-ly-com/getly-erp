-- 831: HR can change an approved benefit enrolment (805): its coverage tier (costs re-read from
-- comp.coverage_tiers for that plan), its covered dependants, its coverage end date, or cancel it
-- (status 'cancelled' with a coverage end). Same gate as comp.enrolment_decide (comp.require_hr).
-- Payroll reads approved enrolments through hr.benefit_costs (808/810). After a change the employee's
-- lines in draft pay runs are re-saved, so the existing pay_lines triggers (unchanged) recalculate them.
-- enrolment_admin is re-created with the same output plus employee_id, coverage_end and decided_at.
-- Additive only.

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
        'employee_id', en.employee_id, 'employee', hr.person_name(en.employee_id), 'tier', en.tier, 'status', en.status,
        'coverage_start', en.coverage_start, 'coverage_end', en.coverage_end, 'decided_at', en.decided_at,
        'employee_cost', en.employee_cost, 'employer_cost', en.employer_cost, 'note', en.note, 'created_at', en.created_at,
        'dependants', coalesce((SELECT jsonb_agg(d.name || ' (' || d.relationship || ')') FROM comp.enrollment_dependants ed
          JOIN comp.dependants d ON d.id = ed.dependant_id WHERE ed.enrollment_id = en.id), '[]'::jsonb))
      ORDER BY en.created_at DESC) FROM comp.enrollments en WHERE en.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

-- What HR needs to change one enrolment: the plan's tiers, the employee's dependants, who is covered now
CREATE OR REPLACE FUNCTION comp.enrolment_detail(p_tenant uuid, p_enrolment uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE en comp.enrollments; b comp.benefit_plans;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT * INTO en FROM comp.enrollments WHERE id = p_enrolment AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That enrolment was not found'; END IF;
  SELECT * INTO b FROM comp.benefit_plans WHERE id = en.plan_id;
  RETURN jsonb_build_object('id', en.id, 'status', en.status, 'tier', en.tier, 'coverage_start', en.coverage_start, 'coverage_end', en.coverage_end,
    'employee', hr.person_name(en.employee_id), 'plan', b.name, 'max_dependants', coalesce(nullif(b.max_dependants, 0), 20), 'note', en.note,
    'tiers', coalesce((SELECT jsonb_agg(jsonb_build_object('tier', t.tier, 'employee_cost', t.employee_cost, 'employer_cost', t.employer_cost)
      ORDER BY array_position(ARRAY['employee','employee_spouse','employee_children','family'], t.tier)) FROM comp.coverage_tiers t WHERE t.plan_id = en.plan_id), '[]'::jsonb),
    'dependants', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'relationship', d.relationship) ORDER BY d.name)
      FROM comp.dependants d WHERE d.tenant_id = p_tenant AND d.employee_id = en.employee_id), '[]'::jsonb),
    'covered', coalesce((SELECT jsonb_agg(ed.dependant_id) FROM comp.enrollment_dependants ed WHERE ed.enrollment_id = en.id), '[]'::jsonb));
END $$;

-- Change an approved enrolment. p_data: { tier, dependants: [uuid], coverage_end, cancel: bool, note }
CREATE OR REPLACE FUNCTION comp.enrolment_change(p_tenant uuid, p_enrolment uuid, p_data jsonb)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE en comp.enrollments; b comp.benefit_plans; t comp.coverage_tiers;
  v_cancel boolean := coalesce((p_data->>'cancel')::boolean, false);
  v_tier text := coalesce(nullif(p_data->>'tier', ''), NULL);
  v_end date := nullif(p_data->>'coverage_end', '')::date;
  v_note text := nullif(btrim(left(p_data->>'note', 500)), '');
  v_deps uuid[]; v_n int;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT * INTO en FROM comp.enrollments WHERE id = p_enrolment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That enrolment was not found'; END IF;
  IF en.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved enrolment can be changed'; END IF;
  IF NOT v_cancel AND v_end IS NOT NULL AND en.coverage_start IS NOT NULL AND v_end < en.coverage_start THEN
    RAISE EXCEPTION 'Cover can''t end before it starts (%)', to_char(en.coverage_start, 'DD Mon YYYY');
  END IF;

  IF v_cancel THEN
    -- Ending before cover starts means it never started: end the day before
    v_end := coalesce(v_end, current_date);
    IF en.coverage_start IS NOT NULL AND v_end < en.coverage_start - 1 THEN v_end := en.coverage_start - 1; END IF;
    UPDATE comp.enrollments SET status = 'cancelled', coverage_end = v_end, decided_by = auth.uid(), decided_at = now(),
      note = coalesce(v_note, note) WHERE id = en.id;
  ELSE
    SELECT * INTO b FROM comp.benefit_plans WHERE id = en.plan_id;
    v_tier := coalesce(v_tier, en.tier, 'employee');
    SELECT * INTO t FROM comp.coverage_tiers WHERE plan_id = en.plan_id AND tier = v_tier;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a coverage level this plan offers'; END IF;
    IF p_data ? 'dependants' THEN
      SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_deps FROM jsonb_array_elements_text(coalesce(p_data->'dependants', '[]'::jsonb)) x;
    ELSE
      SELECT coalesce(array_agg(dependant_id), '{}') INTO v_deps FROM comp.enrollment_dependants WHERE enrollment_id = en.id;
    END IF;
    v_n := coalesce(cardinality(v_deps), 0);
    IF v_tier = 'employee' AND v_n > 0 THEN RAISE EXCEPTION 'Employee-only cover does not include dependants'; END IF;
    IF v_tier <> 'employee' AND v_n = 0 THEN RAISE EXCEPTION 'Choose who is covered with the employee'; END IF;
    IF coalesce(nullif(b.max_dependants, 0), 20) < v_n THEN RAISE EXCEPTION 'This plan covers at most % dependants', coalesce(nullif(b.max_dependants, 0), 20); END IF;
    IF v_n > 0 AND (SELECT count(*) FROM comp.dependants WHERE id = ANY (v_deps) AND employee_id = en.employee_id AND tenant_id = p_tenant) <> v_n THEN
      RAISE EXCEPTION 'That dependant is not on this employee''s record';
    END IF;
    UPDATE comp.enrollments SET tier = v_tier, employee_cost = t.employee_cost, employer_cost = t.employer_cost, cost_basis = 'fixed',
      coverage_end = v_end, note = coalesce(v_note, note) WHERE id = en.id;
    DELETE FROM comp.enrollment_dependants WHERE enrollment_id = en.id AND NOT (dependant_id = ANY (v_deps));
    INSERT INTO comp.enrollment_dependants (tenant_id, enrollment_id, dependant_id)
      SELECT p_tenant, en.id, d FROM unnest(v_deps) d
      WHERE NOT EXISTS (SELECT 1 FROM comp.enrollment_dependants WHERE enrollment_id = en.id AND dependant_id = d);
  END IF;

  -- Re-save this employee's draft pay lines so the payroll triggers pick up the new costs
  UPDATE hr.pay_lines l SET gross = l.gross FROM hr.pay_runs r
    WHERE r.id = l.run_id AND r.status = 'draft' AND l.tenant_id = p_tenant AND l.employee_id = en.employee_id;
  RETURN CASE WHEN v_cancel THEN 'cancelled' ELSE 'changed' END;
END $$;

REVOKE ALL ON FUNCTION comp.enrolment_detail(uuid, uuid), comp.enrolment_change(uuid, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION comp.enrolment_detail(uuid, uuid), comp.enrolment_change(uuid, uuid, jsonb) TO authenticated;
