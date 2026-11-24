-- 1017: everyday staff actions from a phone with no signal, applied once each
--
-- The phone keeps an expense claim, a leave request or an approval decision with an id made on the device,
-- and sends it when the signal is back. These functions remember every id they have applied, so a retry
-- (flaky hotspot, two tabs, background sync and the page at once) never makes a second claim or decision.
--
--   hr.sync_expense(p_tenant, p_op, p_data)        wraps hr.submit_expense (same checks, same receipt rules)
--   hr.sync_leave(p_tenant, p_op, ...)             wraps hr.request_leave
--   hr.sync_decision(p_tenant, p_op, p_kind, p_id, p_status, p_note)
--        kind 'leave' or 'expense'. When someone already decided while the phone was offline it does not fail:
--        it returns { already: true, status, by, at } so the phone can say who decided and what.
--
-- Kept apart from marketing.offline_ops (clock-ins and field jobs, owned by the offline engine) so the two
-- can change without touching each other.

CREATE TABLE IF NOT EXISTS hr.staff_offline_ops (
  id UUID PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('expense', 'leave', 'decision')),
  result JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS staff_offline_ops_tenant_idx ON hr.staff_offline_ops (tenant_id, created_at);
CREATE INDEX IF NOT EXISTS staff_offline_ops_user_idx ON hr.staff_offline_ops (user_id);
ALTER TABLE hr.staff_offline_ops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.staff_offline_ops FROM PUBLIC, anon, authenticated;

-- Waits for any other send of the same id, then returns what it gave last time (or NULL the first time)
CREATE OR REPLACE FUNCTION hr.staff_op_seen(p_op UUID)
 RETURNS JSONB
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o hr.staff_offline_ops;
BEGIN
  IF p_op IS NULL THEN RAISE EXCEPTION 'Each offline action needs its id'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('hr.staff_offline_ops:' || p_op::text, 0));
  SELECT * INTO o FROM hr.staff_offline_ops WHERE id = p_op;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF o.user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN o.result || jsonb_build_object('duplicate', true);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.sync_expense(p_tenant UUID, p_op UUID, p_data JSONB)
 RETURNS JSONB
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  seen JSONB := hr.staff_op_seen(p_op);
  result JSONB;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  result := hr.submit_expense(p_tenant, p_data)::jsonb;
  INSERT INTO hr.staff_offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'expense', result);
  RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION hr.sync_leave(p_tenant UUID, p_op UUID, p_employee UUID, p_type UUID, p_start DATE, p_end DATE,
  p_half_day BOOLEAN, p_reason TEXT)
 RETURNS JSONB
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  seen JSONB := hr.staff_op_seen(p_op);
  result JSONB;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  result := hr.request_leave(p_tenant, p_employee, p_type, p_start, coalesce(p_end, p_start), coalesce(p_half_day, false),
    nullif(btrim(coalesce(p_reason, '')), ''))::jsonb;
  INSERT INTO hr.staff_offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'leave', result);
  RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION hr.sync_decision(p_tenant UUID, p_op UUID, p_kind TEXT, p_id UUID, p_status TEXT, p_note TEXT)
 RETURNS JSONB
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  seen JSONB := hr.staff_op_seen(p_op);
  result JSONB;
  v_employee UUID;
  v_status TEXT;
  v_by UUID;
  v_at TIMESTAMPTZ;
  v_open TEXT;
  v_name TEXT;
BEGIN
  IF seen IS NOT NULL THEN RETURN seen; END IF;
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_kind NOT IN ('leave', 'expense') THEN RAISE EXCEPTION 'Only leave and expense claims can be decided offline'; END IF;
  IF p_status NOT IN ('approved', 'rejected') THEN RAISE EXCEPTION 'Approve or reject it'; END IF;

  IF p_kind = 'leave' THEN
    SELECT employee_id, status, decided_by, decided_at INTO v_employee, v_status, v_by, v_at
      FROM hr.leave_requests WHERE id = p_id AND tenant_id = p_tenant;
    v_open := 'pending';
  ELSE
    SELECT employee_id, status, decided_by, decided_at INTO v_employee, v_status, v_by, v_at
      FROM hr.expense_claims WHERE id = p_id AND tenant_id = p_tenant;
    v_open := 'submitted';
  END IF;
  IF v_employee IS NULL OR NOT (hr.can_see_employee(p_tenant, v_employee) OR (p_kind = 'expense' AND hr.handles_expenses(p_tenant))) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  IF v_status <> v_open THEN
    -- Decided by someone (maybe you, on another device) while this phone was offline
    SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) INTO v_name
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = v_by LIMIT 1;
    result := jsonb_build_object('already', true, 'status', v_status, 'at', v_at,
      'by', CASE WHEN v_by = auth.uid() THEN 'you' ELSE coalesce(v_name, 'someone else') END);
  ELSIF p_kind = 'leave' THEN
    result := hr.decide_leave(p_tenant, p_id, p_status, p_note)::jsonb || jsonb_build_object('already', false);
  ELSE
    result := hr.decide_expense(p_tenant, p_id, p_status, p_note)::jsonb || jsonb_build_object('already', false);
  END IF;
  INSERT INTO hr.staff_offline_ops (id, tenant_id, user_id, kind, result) VALUES (p_op, p_tenant, auth.uid(), 'decision', result);
  RETURN result;
END;
$function$;

REVOKE ALL ON FUNCTION hr.staff_op_seen(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION hr.sync_expense(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.sync_leave(UUID, UUID, UUID, UUID, DATE, DATE, BOOLEAN, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.sync_decision(UUID, UUID, TEXT, UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.sync_expense(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.sync_leave(UUID, UUID, UUID, UUID, DATE, DATE, BOOLEAN, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.sync_decision(UUID, UUID, TEXT, UUID, TEXT, TEXT) TO authenticated;
