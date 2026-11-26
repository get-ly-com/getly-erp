-- 1601: Add affiliate approvals to Today inbox
--      Pending affiliate applications now show up in approvals inbox for owners to approve/reject

-- Update approvals_inbox to include affiliate applications
CREATE OR REPLACE FUNCTION core.approvals_inbox(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me UUID := auth.uid();
  my_role TEXT;
  items JSONB := '[]'::jsonb;
  part JSONB;
  skipped TEXT[] := '{}';
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT role INTO my_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = me;
  IF my_role = 'viewer' THEN RETURN json_build_object('items', '[]'::json, 'skipped', '[]'::json); END IF;

  -- Affiliate applications (owner only)
  IF my_role = 'owner' THEN
    BEGIN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'affiliate:' || a.id, 'kind', 'affiliate',
        'title', 'Approve affiliate: ' || a.name,
        'detail', a.email || CASE WHEN a.phone IS NOT NULL THEN ' · ' || a.phone ELSE '' END,
        'link', '/dashboard/affiliates', 'since', a.applied_at, 'amount', NULL)), '[]'::jsonb) INTO part
      FROM market.affiliates a
      WHERE a.tenant_id = p_tenant AND a.status = 'pending' ORDER BY a.applied_at DESC;
      items := items || part;
    EXCEPTION WHEN OTHERS THEN skipped := skipped || 'affiliate applications'::text;
    END;
  END IF;

  -- Leave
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

  -- Expense claims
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

  -- Bills awaiting approval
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

  -- Purchase orders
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

  -- Purchase requests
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

  -- Contractor timesheets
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

  -- Contractor job requests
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

  -- Project time, one item per person and week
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

  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY (i->>'since')::timestamptz NULLS LAST) FROM jsonb_array_elements(items) i), '[]'::json),
    'skipped', to_json(skipped));
END;
$$;

REVOKE ALL ON FUNCTION core.approvals_inbox(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.approvals_inbox(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
