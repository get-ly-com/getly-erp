-- 4620: "Orders to check" screen. Company members see and resolve the orders the approval engine
-- (4600/4610) did not auto-approve.
--
-- core_automation is not in pgrst.db_schemas and every function there is service_role only, so the screen
-- talks to three functions in core (already exposed, called with rpc('core', ...)):
--   core.order_checks(p_tenant, p_status)        list, earliest SLA due time first
--   core.order_check(p_tenant, p_id)             one item: order, lines, the engine's checks, override history
--   core.resolve_order_check(p_tenant, p_id, p_resolution, p_note)
--                                                 approve or reject with a note; writes the queue row and a
--                                                 decision_audits row ('overridden') in one transaction
-- All three are SECURITY DEFINER with search_path '' and check membership themselves. Reads: any member
-- (accounting.is_member_of, same rule as the tables' RLS). Resolve: accounting.require_member, so viewers
-- and Access-layer denials are refused like every other write in the app.
-- order_decisions is left as the engine wrote it (its checksum covers the decision); the human outcome lives
-- in exception_queue.resolution and decision_audits. Resolving does not cancel or change the shop order.

-- ---------- list ----------
CREATE OR REPLACE FUNCTION core.order_checks(p_tenant uuid, p_status text DEFAULT 'open')
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_tenant IS NULL OR NOT accounting.is_member_of(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF coalesce(p_status, 'open') NOT IN ('open', 'resolved', 'all') THEN
    RAISE EXCEPTION 'Unknown filter %', p_status;
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(x.row ORDER BY x.done, x.due NULLS LAST, x.created_at)
      FROM (
        SELECT q.status IN ('resolved', 'cancelled') AS done,
               CASE WHEN q.status IN ('resolved', 'cancelled') THEN NULL ELSE q.priority_at END AS due,
               q.created_at,
               jsonb_build_object(
                 'id', q.id,
                 'order_id', q.order_id,
                 'number', o.number,
                 'customer_name', o.customer_name,
                 'total', o.total,
                 'currency', o.currency,
                 'order_status', o.status,
                 'exception_type', q.exception_type,
                 'severity', q.severity,
                 'decision', coalesce(q.details->>'decision', d.decision),
                 'reason', coalesce(q.details->>'reason', d.decision_reason),
                 'status', q.status,
                 'due_at', q.priority_at,
                 'created_at', q.created_at,
                 'resolution', q.resolution,
                 'resolved_at', q.resolved_at) AS row
          FROM core_automation.exception_queue q
          LEFT JOIN core_automation.order_decisions d
                 ON d.tenant_id = q.tenant_id AND d.order_id = q.order_id
          LEFT JOIN commerce.orders o
                 ON o.id = q.order_id AND o.tenant_id = q.tenant_id
         WHERE q.tenant_id = p_tenant
           AND CASE coalesce(p_status, 'open')
                 WHEN 'open' THEN q.status IN ('pending', 'in_review', 'escalated')
                 WHEN 'resolved' THEN q.status IN ('resolved', 'cancelled')
                 ELSE true END
         ORDER BY 1, 2 NULLS LAST, 3
         LIMIT 500) x), '[]'::jsonb);
END;
$$;

-- ---------- one item ----------
CREATE OR REPLACE FUNCTION core.order_check(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_q core_automation.exception_queue%ROWTYPE;
  v_d core_automation.order_decisions%ROWTYPE;
BEGIN
  IF p_tenant IS NULL OR NOT accounting.is_member_of(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO v_q FROM core_automation.exception_queue WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO v_d FROM core_automation.order_decisions WHERE tenant_id = p_tenant AND order_id = v_q.order_id;

  RETURN jsonb_build_object(
    'item', jsonb_build_object(
      'id', v_q.id, 'order_id', v_q.order_id, 'exception_type', v_q.exception_type, 'severity', v_q.severity,
      'status', v_q.status, 'due_at', v_q.priority_at, 'created_at', v_q.created_at,
      'decision', coalesce(v_q.details->>'decision', v_d.decision),
      'reason', coalesce(v_q.details->>'reason', v_d.decision_reason),
      'resolution', v_q.resolution, 'resolution_notes', v_q.resolution_notes, 'resolved_at', v_q.resolved_at,
      'resolved_by', (SELECT u.email FROM auth.users u WHERE u.id = v_q.resolved_by)),
    'decision', CASE WHEN v_d.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_d.id, 'decision', v_d.decision, 'reason', v_d.decision_reason, 'rule_name', v_d.rule_name,
      'decided_at', v_d.decision_time, 'checks', v_d.evaluated_data) END,
    'order', (SELECT jsonb_build_object(
                'id', o.id, 'number', o.number, 'customer_name', o.customer_name, 'email', o.email,
                'channel', o.channel, 'status', o.status, 'country', o.country, 'currency', o.currency,
                'total', o.total, 'paid_amount', o.paid_amount, 'created_at', o.created_at)
                FROM commerce.orders o WHERE o.id = v_q.order_id AND o.tenant_id = p_tenant),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object(
                'name', l.name, 'sku', l.sku, 'quantity', l.quantity, 'unit_price', l.unit_price, 'total', l.total)
                ORDER BY l.position)
                FROM commerce.order_lines l WHERE l.order_id = v_q.order_id AND l.tenant_id = p_tenant), '[]'::jsonb),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object(
                'change_type', a.change_type, 'from', a.change_from, 'to', a.change_to, 'reason', a.change_reason,
                'by', (SELECT u.email FROM auth.users u WHERE u.id = a.changed_by), 'at', a.changed_at)
                ORDER BY a.changed_at DESC)
                FROM core_automation.decision_audits a
               WHERE a.tenant_id = p_tenant AND a.order_decision_id = v_d.id), '[]'::jsonb));
END;
$$;

-- ---------- approve / reject ----------
CREATE OR REPLACE FUNCTION core.resolve_order_check(
  p_tenant uuid, p_id uuid, p_resolution text, p_note text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_note text := btrim(coalesce(p_note, ''));
  v_q core_automation.exception_queue%ROWTYPE;
  v_decision_id uuid;
  v_from text;
  v_now timestamptz := now();
  v_user uuid := auth.uid();
BEGIN
  IF p_tenant IS NULL OR v_user IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM accounting.require_member(p_tenant);

  IF p_resolution NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'Choose approve or reject';
  END IF;
  IF length(v_note) < 3 THEN
    RAISE EXCEPTION 'Add a short note saying why';
  END IF;
  IF length(v_note) > 2000 THEN
    RAISE EXCEPTION 'Keep the note under 2,000 characters';
  END IF;

  SELECT * INTO v_q FROM core_automation.exception_queue
   WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_q.status IN ('resolved', 'cancelled') THEN
    RAISE EXCEPTION 'Someone already dealt with this order';
  END IF;

  SELECT id, decision INTO v_decision_id, v_from
    FROM core_automation.order_decisions WHERE tenant_id = p_tenant AND order_id = v_q.order_id;
  IF v_decision_id IS NULL THEN
    RAISE EXCEPTION 'The engine''s decision for this order is missing, so it can''t be overridden';
  END IF;

  UPDATE core_automation.exception_queue
     SET status = 'resolved', resolution = p_resolution, resolution_notes = v_note,
         resolved_by = v_user, resolved_at = v_now
   WHERE id = v_q.id;

  INSERT INTO core_automation.decision_audits
    (tenant_id, order_decision_id, change_type, change_from, change_to, change_reason, changed_by, changed_at, checksum)
  VALUES
    (p_tenant, v_decision_id, 'overridden', v_from, p_resolution, v_note, v_user, v_now,
     encode(extensions.digest(
       p_tenant::text || '||' || v_decision_id::text || '||overridden||' || coalesce(v_from, 'null') || '||' ||
       p_resolution || '||' || v_user::text || '||' || v_now::text || '||' || v_note, 'sha256'), 'hex'));

  RETURN core.order_check(p_tenant, p_id);
END;
$$;

REVOKE ALL ON FUNCTION core.order_checks(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.order_check(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.resolve_order_check(uuid, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.order_checks(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.order_check(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.resolve_order_check(uuid, uuid, text, text) TO authenticated, service_role;

COMMENT ON FUNCTION core.order_checks(uuid, text) IS 'Orders to check: approval-engine exceptions for one company, earliest SLA first. Members only.';
COMMENT ON FUNCTION core.order_check(uuid, uuid) IS 'One approval-engine exception with order, lines, checks and override history. Members only.';
COMMENT ON FUNCTION core.resolve_order_check(uuid, uuid, text, text) IS 'Approve or reject an approval-engine exception with a note; writes decision_audits. require_member.';
