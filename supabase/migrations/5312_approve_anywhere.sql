-- 5312 Approve Anywhere (wave 2, pain: "approvals get stuck when I'm travelling")
-- Bill approvals (098) only happened inside the app, and nobody was told a bill was waiting. Added:
--   ap_nudge_all   every 30 minutes, emails each person who can approve a waiting bill a link to a one-screen
--                  approve page (/dashboard/approve/bill/<id>?c=<company>). Again after 24 h and 72 h, then stops.
--                  A person who handed their work to someone (access.delegations, active now) is skipped and
--                  their stand-in is told instead.
--   ap_approve_card what that page shows, and whether this person may decide.
-- The link is not a password: the page asks the person to sign in, and the decision still goes through
-- accounting.ap_decide_bill with all its checks (right approver, not your own bill, PO match).

-- Can this user approve under this rule? Same logic as accounting.ap_can_approve, for a given user.
CREATE OR REPLACE FUNCTION accounting.ap_user_can_approve(p_tenant uuid, p_rule uuid, p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_members m
    LEFT JOIN accounting.ap_approval_rules r ON r.id = p_rule
    WHERE m.tenant_id = p_tenant AND m.user_id = p_user AND CASE
      WHEN r.id IS NULL THEN m.role IN ('owner', 'admin')
      WHEN r.approver_user IS NOT NULL THEN r.approver_user = m.user_id OR m.role = 'owner'
      WHEN r.approver_role = 'manager' THEN m.role IN ('owner', 'admin')
      WHEN r.approver_role = 'member' THEN true
      WHEN r.approver_role = 'admin' THEN m.role IN ('owner', 'admin')
      ELSE m.role = r.approver_role END)
$$;

CREATE OR REPLACE FUNCTION accounting.ap_nudge_all()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  a record; u record; v_round int; v_to uuid; v_email text; v_n int := 0; v_id uuid; v_body text;
BEGIN
  FOR a IN
    SELECT ap.*, b.bill_number, b.currency, v.name AS vendor, b.due_date
    FROM accounting.ap_bill_approvals ap
    JOIN accounting.bills b ON b.id = ap.bill_id
    JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE ap.status = 'pending' AND b.status <> 'void'
      AND ap.created_at <= now() - interval '10 minutes'   -- give the creator a moment to fix mistakes
      AND ap.created_at >= greatest(now() - interval '14 days', timestamptz '2026-12-14 00:00+00')  -- no backlog blast on go-live
  LOOP
    -- Rounds: right away, after 24 h, after 72 h
    v_round := CASE WHEN a.created_at <= now() - interval '72 hours' THEN 3
                    WHEN a.created_at <= now() - interval '24 hours' THEN 2 ELSE 1 END;
    FOR u IN SELECT m.user_id FROM public.tenant_members m
             WHERE m.tenant_id = a.tenant_id
               AND accounting.ap_user_can_approve(a.tenant_id, a.rule_id, m.user_id)
               AND m.user_id IS DISTINCT FROM a.created_by
    LOOP
      -- Away? Tell the stand-in instead
      SELECT d.to_user INTO v_to FROM access.delegations d
      WHERE d.tenant_id = a.tenant_id AND d.from_user = u.user_id AND NOT d.revoked
        AND now() BETWEEN d.starts_at AND d.ends_at
      ORDER BY d.starts_at DESC LIMIT 1;
      v_to := coalesce(v_to, u.user_id);
      SELECT email INTO v_email FROM auth.users WHERE id = v_to;
      CONTINUE WHEN v_email IS NULL;
      v_body := format('Bill %s from %s for %s is waiting for your approval%s. Open it and approve or reject in one tap: %s/dashboard/approve/bill/%s?c=%s',
        a.bill_number, a.vendor, accounting.doc_money(a.amount, a.currency),
        CASE WHEN a.due_date IS NOT NULL THEN format(' (due %s)', to_char(a.due_date, 'DD Mon YYYY')) ELSE '' END,
        accounting.app_url(), a.bill_id, a.tenant_id);
      v_id := core.msg_queue(a.tenant_id, NULL, 'approve_nudge', 'email', v_email, NULL,
        format('Approve bill %s (%s)', a.bill_number, accounting.doc_money(a.amount, a.currency)), v_body,
        NULL, NULL, 0, 'accounting.bills', a.bill_id::text, format('approve:%s:%s:%s', a.bill_id, v_to, v_round));
      IF v_id IS NOT NULL THEN v_n := v_n + 1; END IF;
    END LOOP;
  END LOOP;
  RETURN v_n;
END $$;

CREATE OR REPLACE FUNCTION accounting.ap_approve_card(p_tenant uuid, p_bill uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a accounting.ap_bill_approvals; b accounting.bills;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  SELECT * INTO a FROM accounting.ap_bill_approvals WHERE bill_id = p_bill;
  RETURN jsonb_build_object(
    'bill_id', b.id, 'bill_number', b.bill_number, 'vendor_ref', b.vendor_ref, 'bill_date', b.bill_date,
    'due_date', b.due_date, 'amount', b.amount, 'currency', b.currency, 'notes', b.notes,
    'vendor', (SELECT name FROM accounting.vendors WHERE id = b.vendor_id),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('description', l->>'description', 'amount', l->>'amount')), '[]')
              FROM jsonb_array_elements(b.line_items) l),
    'approval_status', coalesce(a.status, 'none'),
    'match_status', a.match_status,
    'match_problem', a.match_exceptions->0->>'message',
    'overridden', a.override_at IS NOT NULL,
    'decided_at', a.decided_at,
    'own_bill', a.created_by IS NOT NULL AND a.created_by = auth.uid(),
    'can_decide', a.status = 'pending' AND accounting.ap_can_approve(p_tenant, a.rule_id)
                  AND NOT (a.created_by IS NOT NULL AND a.created_by = auth.uid()));
END $$;

REVOKE ALL ON FUNCTION accounting.ap_nudge_all(), accounting.ap_user_can_approve(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.ap_approve_card(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ap_approve_card(uuid, uuid) TO authenticated;

SELECT cron.unschedule('ap-approve-nudge') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'ap-approve-nudge');
SELECT cron.schedule('ap-approve-nudge', '*/30 * * * *', $$SELECT accounting.ap_nudge_all()$$);
