-- Run after supabase-migration-081.
-- Salary review cycles: draft → planning → approved → closed (or cancelled).
--   start_cycle    creates a proposal for everyone with pay, suggesting a merit % from the matrix
--                  (rating × where their pay sits against the band midpoint)
--   update_proposal  owners/admins adjust rating, merit %, bonus and comment while planning
--   approve_cycle  locks the proposals
--   apply_cycle    on or after the effective date: writes the new pay through comp.set_base_pay,
--                  so the HR pay record changes and pay history logs it with reason 'review';
--                  a bonus becomes a one-off earning in comp.pay_items for that month's payroll.
-- Owners and admins only (comp.require_hr).

CREATE FUNCTION comp.default_matrix(p_tenant uuid, p_cycle uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  -- target % by rating (1-5) and zone (1 below 0.9 compa … 4 above 1.1)
  INSERT INTO comp.merit_matrix (cycle_id, tenant_id, rating, zone, min_pct, target_pct, max_pct)
  SELECT p_cycle, p_tenant, r, z, greatest(t - 1, 0), t, t + 1
  FROM (VALUES
    (1, 1, 0), (1, 2, 0), (1, 3, 0), (1, 4, 0),
    (2, 1, 2), (2, 2, 1.5), (2, 3, 1), (2, 4, 0),
    (3, 1, 4), (3, 2, 3), (3, 3, 2.5), (3, 4, 1.5),
    (4, 1, 6), (4, 2, 5), (4, 3, 4), (4, 4, 2.5),
    (5, 1, 8), (5, 2, 7), (5, 3, 5.5), (5, 4, 3.5)
  ) m(r, z, t)
  ON CONFLICT DO NOTHING;
$function$;

CREATE FUNCTION comp.save_cycle(p_tenant uuid, p_cycle uuid, p_name text, p_budget_pct numeric,
  p_bonus_budget_pct numeric, p_effective_date date, p_due_date date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_cycle;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF p_effective_date IS NULL THEN
    RAISE EXCEPTION 'Choose the date the new pay starts';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO comp.cycles (tenant_id, name, status, budget_pct, bonus_budget_pct, effective_date, due_date, rating_source, created_by)
      VALUES (p_tenant, trim(p_name), 'draft', coalesce(p_budget_pct, 3), coalesce(p_bonus_budget_pct, 0), p_effective_date,
        p_due_date, 'manual', auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE comp.cycles SET name = trim(p_name), budget_pct = coalesce(p_budget_pct, budget_pct),
        bonus_budget_pct = coalesce(p_bonus_budget_pct, bonus_budget_pct), effective_date = p_effective_date, due_date = p_due_date
      WHERE id = v_id AND tenant_id = p_tenant AND status IN ('draft', 'planning');
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Only draft or planning cycles can be changed';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

-- Suggested merit % for one proposal, from the cycle's matrix
CREATE FUNCTION comp.suggested_merit(p_cycle uuid, p_rating integer, p_compa numeric)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT target_pct FROM comp.merit_matrix
    WHERE cycle_id = p_cycle AND rating = coalesce(p_rating, 3) AND zone = comp.zone(p_compa)), 0);
$function$;

CREATE FUNCTION comp.start_cycle(p_tenant uuid, p_cycle uuid)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c comp.cycles;
  n INTEGER;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT * INTO c FROM comp.cycles WHERE id = p_cycle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR c.status <> 'draft' THEN
    RAISE EXCEPTION 'Only a draft cycle can be started';
  END IF;
  PERFORM comp.default_matrix(p_tenant, p_cycle);

  INSERT INTO comp.proposals (tenant_id, cycle_id, employee_id, manager_employee_id, pay_type, current_amount,
      hours_per_week, current_annual, grade_id, compa_before, rating, rating_source, merit_pct, new_amount,
      bonus_amount, status, updated_by, updated_at)
  SELECT p_tenant, p_cycle, p.employee_id, p.manager_id, coalesce(p.pay_type, 'salary'), p.amount,
      p.hours_per_week, p.annual, p.grade_id, p.compa, r.rating,
      CASE WHEN p.manual_rating IS NOT NULL THEN 'manual' ELSE 'performance' END,
      comp.suggested_merit(p_cycle, r.rating, p.compa),
      round(p.amount * (1 + comp.suggested_merit(p_cycle, r.rating, p.compa) / 100), 2),
      0, 'draft', auth.uid(), now()
  FROM comp.people(p_tenant) p
  CROSS JOIN LATERAL (SELECT coalesce(p.manual_rating, comp.performance_rating(p_tenant, p.employee_id)) AS rating) r
  WHERE coalesce(p.amount, 0) > 0 AND (p.end_date IS NULL OR p.end_date >= c.effective_date)
  ON CONFLICT (cycle_id, employee_id) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;

  IF n = 0 THEN
    RAISE EXCEPTION 'Nobody has pay set in HR yet, so there is nothing to review';
  END IF;
  UPDATE comp.cycles SET status = 'planning', started_at = now() WHERE id = p_cycle;
  RETURN n;
END;
$function$;

CREATE FUNCTION comp.update_proposal(p_tenant uuid, p_proposal uuid, p_rating integer, p_merit_pct numeric,
  p_bonus numeric, p_comment text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pr comp.proposals;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT p.* INTO pr FROM comp.proposals p JOIN comp.cycles c ON c.id = p.cycle_id
    WHERE p.id = p_proposal AND p.tenant_id = p_tenant AND c.status = 'planning' FOR UPDATE OF p;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Proposals can only be changed while the cycle is planning';
  END IF;
  UPDATE comp.proposals SET
      rating = p_rating,
      rating_source = CASE WHEN p_rating IS DISTINCT FROM pr.rating THEN 'manual' ELSE rating_source END,
      merit_pct = round(coalesce(p_merit_pct, 0), 2),
      new_amount = round(pr.current_amount * (1 + coalesce(p_merit_pct, 0) / 100), 2),
      bonus_amount = round(coalesce(p_bonus, 0), 2),
      comment = nullif(trim(p_comment), ''),
      updated_by = auth.uid(), updated_at = now()
    WHERE id = p_proposal;
END;
$function$;

-- Re-applies the matrix suggestion to every proposal (after ratings were entered)
CREATE FUNCTION comp.resuggest(p_tenant uuid, p_cycle uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM comp.cycles WHERE id = p_cycle AND tenant_id = p_tenant AND status = 'planning') THEN
    RAISE EXCEPTION 'Only a planning cycle can be changed';
  END IF;
  UPDATE comp.proposals SET merit_pct = comp.suggested_merit(p_cycle, rating, compa_before),
      new_amount = round(current_amount * (1 + comp.suggested_merit(p_cycle, rating, compa_before) / 100), 2),
      updated_by = auth.uid(), updated_at = now()
    WHERE cycle_id = p_cycle;
END;
$function$;

CREATE FUNCTION comp.approve_cycle(p_tenant uuid, p_cycle uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  UPDATE comp.cycles SET status = 'approved', approved_by = auth.uid(), approved_at = now()
    WHERE id = p_cycle AND tenant_id = p_tenant AND status = 'planning';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only a planning cycle can be approved';
  END IF;
  UPDATE comp.proposals SET status = 'approved' WHERE cycle_id = p_cycle AND status IN ('draft', 'submitted');
END;
$function$;

CREATE FUNCTION comp.apply_cycle(p_tenant uuid, p_cycle uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c comp.cycles;
  pr RECORD;
  v_applied INT := 0;
  v_failed INT := 0;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  SELECT * INTO c FROM comp.cycles WHERE id = p_cycle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR c.status <> 'approved' THEN
    RAISE EXCEPTION 'Approve the cycle before applying it';
  END IF;
  IF c.effective_date > current_date THEN
    RAISE EXCEPTION 'The new pay starts on %. Apply it on or after that date.', c.effective_date;
  END IF;

  FOR pr IN SELECT * FROM comp.proposals WHERE cycle_id = p_cycle AND status = 'approved' LOOP
    BEGIN
      IF pr.new_amount <> pr.current_amount THEN
        PERFORM comp.set_base_pay(p_tenant, pr.employee_id, pr.new_amount, jsonb_build_object(
          'reason', 'review', 'effective_date', c.effective_date, 'cycle_id', p_cycle, 'proposal_id', pr.id,
          'note', c.name));
      END IF;
      IF coalesce(pr.bonus_amount, 0) > 0 THEN
        INSERT INTO comp.pay_items (tenant_id, employee_id, kind, category, name, amount, one_off, start_month,
            end_month, source, proposal_id, note, created_by)
          VALUES (p_tenant, pr.employee_id, 'earning', 'bonus', left(c.name || ' bonus', 100), pr.bonus_amount, true,
            date_trunc('month', c.effective_date)::date, date_trunc('month', c.effective_date)::date, 'review', pr.id,
            left(c.name, 300), auth.uid());
      END IF;
      UPDATE comp.proposals SET status = 'applied', applied_at = now(), last_error = NULL WHERE id = pr.id;
      v_applied := v_applied + 1;
    EXCEPTION WHEN others THEN
      UPDATE comp.proposals SET last_error = left(SQLERRM, 300) WHERE id = pr.id;
      v_failed := v_failed + 1;
    END;
  END LOOP;

  IF v_failed = 0 THEN
    UPDATE comp.cycles SET status = 'closed' WHERE id = p_cycle;
  END IF;
  RETURN jsonb_build_object('applied', v_applied, 'failed', v_failed);
END;
$function$;

CREATE FUNCTION comp.cancel_cycle(p_tenant uuid, p_cycle uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF EXISTS (SELECT 1 FROM comp.proposals WHERE cycle_id = p_cycle AND status = 'applied') THEN
    RAISE EXCEPTION 'Some pay changes from this cycle are already applied, so it can''t be cancelled';
  END IF;
  UPDATE comp.cycles SET status = 'cancelled' WHERE id = p_cycle AND tenant_id = p_tenant AND status IN ('draft', 'planning', 'approved');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cycle not found or already closed';
  END IF;
END;
$function$;

CREATE FUNCTION comp.cycles_overview(p_tenant uuid, p_cycle uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM comp.require_payroll(p_tenant);
  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'can_edit', hr.is_manager(p_tenant),
    'cycles', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'status', c.status, 'budget_pct', c.budget_pct, 'bonus_budget_pct', c.bonus_budget_pct,
        'effective_date', c.effective_date, 'due_date', c.due_date,
        'people', (SELECT count(*) FROM comp.proposals p WHERE p.cycle_id = c.id)
      ) ORDER BY c.created_at DESC) FROM comp.cycles c WHERE c.tenant_id = p_tenant), '[]'),
    'proposals', CASE WHEN p_cycle IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'employee_id', p.employee_id,
        'name', (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = p.employee_id),
        'pay_type', p.pay_type, 'current_amount', p.current_amount, 'current_annual', p.current_annual,
        'new_annual', comp.annual(p.pay_type, p.new_amount, p.hours_per_week),
        'compa_before', p.compa_before, 'rating', p.rating, 'merit_pct', p.merit_pct,
        'suggested_pct', comp.suggested_merit(p.cycle_id, p.rating, p.compa_before),
        'new_amount', p.new_amount, 'bonus_amount', p.bonus_amount, 'comment', p.comment,
        'status', p.status, 'last_error', p.last_error
      ) ORDER BY (SELECT e.first_name FROM hr.employees e WHERE e.id = p.employee_id)) FROM comp.proposals p WHERE p.cycle_id = p_cycle AND p.tenant_id = p_tenant), '[]') END
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION comp.default_matrix(uuid, uuid), comp.suggested_merit(uuid, integer, numeric)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION comp.save_cycle(uuid, uuid, text, numeric, numeric, date, date), comp.start_cycle(uuid, uuid),
  comp.update_proposal(uuid, uuid, integer, numeric, numeric, text), comp.resuggest(uuid, uuid),
  comp.approve_cycle(uuid, uuid), comp.apply_cycle(uuid, uuid), comp.cancel_cycle(uuid, uuid),
  comp.cycles_overview(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION comp.save_cycle(uuid, uuid, text, numeric, numeric, date, date), comp.start_cycle(uuid, uuid),
  comp.update_proposal(uuid, uuid, integer, numeric, numeric, text), comp.resuggest(uuid, uuid),
  comp.approve_cycle(uuid, uuid), comp.apply_cycle(uuid, uuid), comp.cancel_cycle(uuid, uuid),
  comp.cycles_overview(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
