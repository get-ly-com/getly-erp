-- 888: approvals inbox covers more decisions
--
-- core.approvals_inbox(p_tenant) keeps its output shape: { items: [{key, kind, title, detail, link, since, amount}], skipped: [text] }.
-- New kinds, each using the same rule as the RPC that makes the decision, so nothing shows that the person can't decide:
--   overtime        hr.overtime_requests, status submitted       hr.overtime_role + hr.overtime_can_approve (hr.overtime_decide)
--   staff_loan      hr.staff_loans, status requested           hr.loan_role = 'hr', not your own unless owner/admin (hr.loan_decide)
--   quote_discount  revenue.quote_pricing, approval pending    owner/admin, 'owner' needs an owner, not your own unless owner,
--                   lines unchanged since asked (revenue.decide_quote_approval)
--   contract        revenue.contract_approvals current step    named approver, or owner/admin when the step has none (revenue.decide_contract)
--   access_request  access.requests, status pending            owner/admin, not your own (public.access_decide_request)
--   rota_claim      hr.rota_claims, status pending, shift open rota admin, or the person's lead; not your own unless admin (hr.rota_claim_approve)
--   spend_request   spend.requests: added by builder 877 (877c) as a patch on top of this; included below so the file matches live.

CREATE OR REPLACE FUNCTION core.approvals_inbox(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  me UUID := auth.uid();
  my_role TEXT;
  items JSONB := '[]'::jsonb;
  part JSONB;
  skipped TEXT[] := '{}';
  v_role TEXT;
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT role INTO my_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = me;
  IF my_role = 'viewer' THEN RETURN json_build_object('items', '[]'::json, 'skipped', '[]'::json); END IF;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'leave:' || r.id, 'kind', 'leave',
      'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' wants ' || trim(to_char(r.days, 'FM999990.##')) || CASE WHEN r.days = 1 THEN ' day' ELSE ' days' END || ' off',
      'detail', coalesce(t.name, 'Leave') || ', ' || to_char(r.start_date, 'DD Mon') || CASE WHEN r.end_date <> r.start_date THEN ' to ' || to_char(r.end_date, 'DD Mon') ELSE '' END,
      'link', '/saas/hr/leave', 'since', r.created_at, 'amount', NULL)), '[]'::jsonb) INTO part
    FROM hr.leave_requests r JOIN hr.employees e ON e.id = r.employee_id LEFT JOIN hr.leave_types t ON t.id = r.leave_type_id
    WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND hr.decides_for(p_tenant, r.employee_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'leave'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'expense:' || c.id, 'kind', 'expense',
      'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' claimed an expense',
      'detail', coalesce(c.claim_number || ' · ', '') || left(coalesce(c.description, ''), 120),
      'link', '/saas/hr/expenses', 'since', c.created_at, 'amount', c.amount)), '[]'::jsonb) INTO part
    FROM hr.expense_claims c JOIN hr.employees e ON e.id = c.employee_id
    WHERE c.tenant_id = p_tenant AND c.status = 'submitted' AND hr.decides_for(p_tenant, c.employee_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'expenses'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'bill:' || a.bill_id, 'kind', 'bill',
      'title', 'Approve a bill from ' || coalesce(v.name, 'a supplier'),
      'detail', coalesce(b.bill_number, b.vendor_ref, 'Bill') || CASE WHEN a.match_status = 'exceptions' THEN ' · doesn''t match its order' ELSE '' END,
      'link', '/saas/accounting/bill-approvals', 'since', a.created_at, 'amount', coalesce(a.amount, b.amount))), '[]'::jsonb) INTO part
    FROM accounting.ap_bill_approvals a JOIN accounting.bills b ON b.id = a.bill_id LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE a.tenant_id = p_tenant AND a.status = 'pending' AND a.created_by IS DISTINCT FROM me
      AND accounting.ap_can_approve(p_tenant, a.rule_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'bills'::text;
  END;

  IF my_role IN ('owner', 'admin') THEN
    BEGIN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'po:' || o.id, 'kind', 'purchase_order',
        'title', 'Approve purchase order ' || coalesce(o.po_number, ''),
        'detail', coalesce(v.name, 'Supplier') || coalesce(' · asked by ' || discuss.display_name(p_tenant, o.requested_by), ''),
        'link', '/saas/accounting/purchase-orders', 'since', o.created_at, 'amount', o.amount)), '[]'::jsonb) INTO part
      FROM accounting.purchase_orders o LEFT JOIN accounting.vendors v ON v.id = o.vendor_id
      WHERE o.tenant_id = p_tenant AND o.status = 'pending' AND o.requested_by IS DISTINCT FROM me;
      items := items || part;
    EXCEPTION WHEN OTHERS THEN skipped := skipped || 'purchase orders'::text;
    END;
  END IF;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'request:' || r.id, 'kind', 'purchase_request',
      'title', 'Purchase request: ' || coalesce(nullif(r.title, ''), 'request ' || r.number::text),
      'detail', 'Request ' || r.number::text || coalesce(' · asked by ' || discuss.display_name(p_tenant, r.requested_by), ''),
      'link', '/saas/inventory/requests', 'since', coalesce(r.submitted_at, r.created_at), 'amount', r.total)), '[]'::jsonb) INTO part
    FROM procure.requests r
    WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND r.requested_by IS DISTINCT FROM me
      AND (my_role = 'owner' OR (my_role = 'admin' AND r.needs IS DISTINCT FROM 'owner'));
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'purchase requests'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'timesheet:' || t.id, 'kind', 'timesheet',
      'title', coalesce(c.full_name, 'A contractor') || ' sent a timesheet',
      'detail', trim(to_char(t.total_hours, 'FM99990.##')) || ' hours, week of ' || to_char(t.week_start, 'DD Mon') || ' · ' || coalesce(g.title, ''),
      'link', '/saas/workforce/engagements/' || g.id, 'since', t.submitted_at, 'amount', NULL)), '[]'::jsonb) INTO part
    FROM workforce.timesheets t JOIN workforce.engagements g ON g.id = t.engagement_id LEFT JOIN workforce.contractors c ON c.id = g.contractor_id
    WHERE t.tenant_id = p_tenant AND t.status = 'submitted' AND workforce.can_decide(p_tenant, t.engagement_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'contractor timesheets'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'job:' || j.id, 'kind', 'job_request',
      'title', 'Approve hiring a ' || coalesce(j.role, 'contractor'),
      'detail', coalesce(j.request_number, '') || coalesce(' · asked by ' || discuss.display_name(p_tenant, j.requested_by), ''),
      'link', '/saas/workforce/requests/' || j.id, 'since', j.created_at, 'amount', j.budget)), '[]'::jsonb) INTO part
    FROM workforce.job_requests j
    WHERE j.tenant_id = p_tenant AND j.status = 'submitted' AND j.requested_by IS DISTINCT FROM me AND workforce.can_manage(p_tenant);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'contractor requests'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
      SELECT jsonb_build_object('key', 'time:' || e.user_id || ':' || date_trunc('week', e.entry_date)::date, 'kind', 'project_time',
        'title', coalesce(projects.person_name(p_tenant, e.user_id), 'Someone') || ' sent ' || trim(to_char(sum(e.hours), 'FM99990.##')) || ' hours',
        'detail', 'Week of ' || to_char(date_trunc('week', e.entry_date), 'DD Mon') || ' · ' || string_agg(DISTINCT p.name, ', '),
        'link', '/saas/projects/approvals', 'since', min(e.created_at), 'amount', NULL) AS x
      FROM projects.time_entries e JOIN projects.projects p ON p.id = e.project_id
      WHERE e.tenant_id = p_tenant AND e.status = 'submitted'
        AND (projects.is_manager(p_tenant) OR (p.manager_id = me AND e.user_id <> me AND projects.role_of(p_tenant) <> 'viewer'))
      GROUP BY e.user_id, date_trunc('week', e.entry_date)) q;
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'project time'::text;
  END;

  -- 888: overtime, same rule as hr.overtime_decide
  BEGIN
    v_role := hr.overtime_role(p_tenant);
    IF v_role IN ('hr', 'lead') THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'overtime:' || r.id, 'kind', 'overtime',
        'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' asked for ' || trim(to_char(r.hours, 'FM99990.##'))
          || CASE WHEN r.hours = 1 THEN ' hour' ELSE ' hours' END || ' of overtime',
        'detail', to_char(r.work_date, 'DD Mon') || coalesce(' · ' || nullif(left(btrim(r.reason), 120), ''), ''),
        'link', '/saas/hr/overtime', 'since', coalesce(r.submitted_at, r.created_at), 'amount', NULL)), '[]'::jsonb) INTO part
      FROM hr.overtime_requests r JOIN hr.employees e ON e.id = r.employee_id
      WHERE r.tenant_id = p_tenant AND r.status = 'submitted' AND hr.overtime_can_approve(p_tenant, v_role, r.employee_id);
      items := items || part;
    END IF;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'overtime'::text;
  END;

  -- 888: staff loans, same rule as hr.loan_decide
  BEGIN
    IF hr.loan_role(p_tenant) = 'hr' THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'loan:' || l.id, 'kind', 'staff_loan',
        'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' asked for a ' || CASE WHEN l.kind = 'salary_advance' THEN 'salary advance' ELSE 'staff loan' END,
        'detail', 'Loan ' || l.loan_number::text || coalesce(' · ' || l.instalments::text || ' instalments', '') || coalesce(' · ' || nullif(left(btrim(l.purpose), 100), ''), ''),
        'link', '/saas/hr/loans', 'since', coalesce(l.requested_at, l.created_at), 'amount', l.amount)), '[]'::jsonb) INTO part
      FROM hr.staff_loans l JOIN hr.employees e ON e.id = l.employee_id
      WHERE l.tenant_id = p_tenant AND l.status = 'requested'
        AND (e.user_id IS DISTINCT FROM me OR hr.is_manager(p_tenant));
      items := items || part;
    END IF;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'staff loans'::text;
  END;

  -- 888: quote discounts, same rule as revenue.decide_quote_approval
  IF my_role IN ('owner', 'admin') THEN
    BEGIN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'quote:' || q.id, 'kind', 'quote_discount',
        'title', 'Approve the discount on quote ' || coalesce(q.quote_number, ''),
        'detail', coalesce(co.name || ' · ', '') || coalesce('asked by ' || discuss.display_name(p_tenant, qp.requested_by), 'waiting for a decision')
          || CASE WHEN qp.needs = 'owner' THEN ' · needs an owner' ELSE '' END,
        'link', '/saas/crm/quote/' || q.id, 'since', coalesce(qp.requested_at, qp.updated_at), 'amount', q.total)), '[]'::jsonb) INTO part
      FROM revenue.quote_pricing qp JOIN crm.quotes q ON q.id = qp.quote_id AND q.tenant_id = qp.tenant_id
      LEFT JOIN crm.companies co ON co.id = q.company_id
      WHERE qp.tenant_id = p_tenant AND qp.approval = 'pending'
        AND (qp.needs IS DISTINCT FROM 'owner' OR my_role = 'owner')
        AND (qp.requested_by IS DISTINCT FROM me OR my_role = 'owner')
        AND qp.lines_hash IS NOT DISTINCT FROM md5(q.line_items::text);
      items := items || part;
    EXCEPTION WHEN OTHERS THEN skipped := skipped || 'quote discounts'::text;
    END;
  END IF;

  -- 888: contracts, the current step only, same rule as revenue.decide_contract
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'contract:' || c.id || ':' || s.id, 'kind', 'contract',
      'title', 'Approve contract: ' || c.title,
      'detail', revenue.contract_label(c.number) || coalesce(' with ' || nullif(c.counterparty, ''), '') || ' · step ' || s.position::text,
      'link', '/saas/docs/contracts/' || c.id, 'since', s.created_at, 'amount', c.value)), '[]'::jsonb) INTO part
    FROM revenue.contracts c
    JOIN LATERAL (SELECT a.* FROM revenue.contract_approvals a WHERE a.contract_id = c.id AND a.status = 'pending'
                  ORDER BY a.round DESC, a.position LIMIT 1) s ON true
    WHERE c.tenant_id = p_tenant AND c.status = 'in_review'
      AND (s.approver_id = me OR (s.approver_id IS NULL AND my_role IN ('owner', 'admin')));
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'contracts'::text;
  END;

  -- 888: access requests, same rule as public.access_decide_request
  BEGIN
    IF access.base_role(p_tenant, me) IN ('owner', 'admin') THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'access:' || r.id, 'kind', 'access_request',
        'title', coalesce(discuss.display_name(p_tenant, r.user_id), 'Someone') || ' asked for access',
        'detail', coalesce(pm.label, r.perm_key) || ' for ' || r.hours::text || CASE WHEN r.hours = 1 THEN ' hour' ELSE ' hours' END
          || coalesce(' · ' || nullif(left(btrim(r.reason), 100), ''), ''),
        'link', '/saas/access', 'since', r.created_at, 'amount', NULL)), '[]'::jsonb) INTO part
      FROM access.requests r LEFT JOIN access.permissions pm ON pm.key = r.perm_key
      WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND r.user_id IS DISTINCT FROM me;
      items := items || part;
    END IF;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'access requests'::text;
  END;

  -- 888: open shift claims, same rule as hr.rota_claim_approve
  BEGIN
    v_role := hr.rota_role(p_tenant);
    IF v_role IN ('admin', 'lead') THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'rota:' || c.id, 'kind', 'rota_claim',
        'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' wants to take a shift',
        'detail', to_char(sh.shift_date, 'Dy DD Mon') || ', ' || to_char(sh.start_time, 'HH24:MI') || ' to ' || to_char(sh.end_time, 'HH24:MI')
          || coalesce(' · ' || nullif(sh.role, ''), '') || coalesce(' · ' || nullif(sh.location, ''), ''),
        'link', '/saas/hr/rota', 'since', c.created_at, 'amount', NULL)), '[]'::jsonb) INTO part
      FROM hr.rota_claims c JOIN hr.rota_shifts sh ON sh.id = c.shift_id JOIN hr.employees e ON e.id = c.employee_id
      WHERE c.tenant_id = p_tenant AND c.status = 'pending' AND sh.employee_id IS NULL
        AND (v_role = 'admin' OR hr.rota_can_plan(p_tenant, v_role, c.employee_id))
        AND (v_role = 'admin' OR e.user_id IS DISTINCT FROM me);
      items := items || part;
    END IF;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'shift claims'::text;
  END;

  -- Spend requests: added to the live function by builder 877 (migration 877c) after this one was applied.
  -- Kept here word for word so re-running this file does not drop them.
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'spend_request:' || r.id, 'kind', 'spend_request',
      'title', spend.person_name(r.employee_id) || CASE r.kind WHEN 'card' THEN ' asks for a company card' WHEN 'budget' THEN ' asks for a budget' ELSE ' asks for a higher card limit' END,
      'detail', 'Request ' || r.number::text || ' · ' || left(r.purpose, 120),
      'link', '/saas/spend/requests', 'since', r.created_at, 'amount', r.amount)), '[]'::jsonb) INTO part
    FROM spend.requests r
    WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND r.requested_by IS DISTINCT FROM me
      AND NOT EXISTS (SELECT 1 FROM hr.employees se WHERE se.id = r.employee_id AND se.user_id = me)
      AND hr.handles_expenses(p_tenant);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'spend requests'::text;
  END;

  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY (i->>'since')::timestamptz NULLS LAST) FROM jsonb_array_elements(items) i), '[]'::json),
    'skipped', to_json(skipped));
END;
$function$;
