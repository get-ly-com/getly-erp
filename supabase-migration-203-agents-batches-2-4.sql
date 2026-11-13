-- 203: Twelve more registry agents (see 202 for the registry). Each scan returns (items, total, title, summary);
-- every item has key, title, why, task and link, and approving adds the tasks to the approver's to-do list.

-- helper: "1 thing" / "3 things"
CREATE OR REPLACE FUNCTION planning.n_of(n BIGINT, one TEXT, many TEXT) RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT n || ' ' || CASE WHEN n = 1 THEN one ELSE many END;
$$;

-- Marketing: campaigns stuck sending, and recent sends that failed or bounced at a high rate.
CREATE OR REPLACE FUNCTION planning.scan_mktdeliver(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH c AS (
    SELECT c.id, c.name, c.status, c.started_at, c.scheduled_at,
      count(s.id) AS sends, count(s.id) FILTER (WHERE s.status IN ('failed', 'bounced')) AS bad
    FROM marketing.campaigns c LEFT JOIN marketing.sends s ON s.campaign_id = c.id AND s.created_at > now() - interval '14 days'
    WHERE c.tenant_id = p_tenant AND c.status IN ('scheduled', 'sending', 'sent')
    GROUP BY c.id
  ), f AS (
    SELECT c.*, CASE WHEN c.status = 'sending' AND c.started_at < now() - interval '6 hours' THEN 'stuck'
                     WHEN c.status = 'scheduled' AND c.scheduled_at < now() - interval '1 hour' THEN 'stuck'
                     ELSE 'bouncing' END AS kind
    FROM c WHERE (c.status = 'sending' AND c.started_at < now() - interval '6 hours')
      OR (c.status = 'scheduled' AND c.scheduled_at < now() - interval '1 hour')
      OR (c.sends >= 20 AND c.bad::numeric / c.sends > 0.05)
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'cmp:' || f.id || ':' || f.kind, 'title', f.name, 'kind', f.kind,
      'why', CASE f.kind WHEN 'stuck' THEN 'Still ' || f.status || ' well after it should have gone out.'
                  ELSE f.bad || ' of ' || f.sends || ' messages failed or bounced (' || round(100.0 * f.bad / f.sends) || '%).' END,
      'task', CASE f.kind WHEN 'stuck' THEN 'Check why campaign ' || f.name || ' has not sent' ELSE 'Clean the list behind campaign ' || f.name END,
      'link', '/saas/marketing/campaign/' || f.id)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'campaign needs a look', 'campaigns need a look'),
    'Campaigns stuck in sending or scheduled past their time, and campaigns where over 5% of the last 2 weeks of messages failed or bounced. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Subscriptions: past due, set to cancel at the period end within 14 days, or trials ending within 3 days.
CREATE OR REPLACE FUNCTION planning.scan_subsrisk(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT s.id, s.number, coalesce(c.name, 'Customer') AS customer, s.mrr,
      CASE WHEN s.status = 'past_due' THEN 'past_due' WHEN s.status = 'trial' THEN 'trial' ELSE 'cancelling' END AS kind,
      s.trial_end, s.next_billing_date
    FROM billing.subscriptions s LEFT JOIN accounting.customers c ON c.id = s.customer_id
    WHERE s.tenant_id = p_tenant AND (s.status = 'past_due'
      OR (s.status = 'trial' AND s.trial_end BETWEEN current_date AND current_date + 3)
      OR (s.status = 'active' AND s.cancel_at_period_end AND s.next_billing_date <= current_date + 14))
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'sub:' || f.id || ':' || f.kind, 'title', 'SUB-' || f.number || ' · ' || f.customer,
      'kind', f.kind, 'amount', f.mrr,
      'why', CASE f.kind WHEN 'past_due' THEN 'Payment failed; ' || coalesce(f.mrr, 0) || ' a month at risk.'
                  WHEN 'trial' THEN 'Trial ends ' || to_char(f.trial_end, 'FMDD Mon') || '.'
                  ELSE 'Set to cancel on ' || to_char(f.next_billing_date, 'FMDD Mon') || '.' END,
      'task', CASE f.kind WHEN 'past_due' THEN 'Get payment for ' || f.customer WHEN 'trial' THEN 'Convert trial for ' || f.customer ELSE 'Try to keep ' || f.customer END,
      'link', '/saas/subscriptions/' || f.id)), '[]'::jsonb), coalesce(sum(f.mrr), 0),
    planning.n_of(count(*), 'subscription at risk', 'subscriptions at risk'),
    'Subscriptions with a failed payment, set to cancel in the next 14 days, or trials ending in 3 days. The total is the monthly revenue at risk. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Social: messages, comments and reviews open for over 24 hours with no reply, or whose reply failed.
CREATE OR REPLACE FUNCTION planning.scan_socialreply(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT i.id, i.kind, i.author_name, left(i.body, 120) AS body, i.received_at, i.reply_error
    FROM social.inbox_items i
    WHERE i.tenant_id = p_tenant AND i.status = 'open' AND i.replied_at IS NULL
      AND (i.received_at < now() - interval '24 hours' OR i.reply_error IS NOT NULL)
    ORDER BY i.received_at LIMIT 200
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'soc:' || f.id, 'title', initcap(f.kind) || coalesce(' from ' || f.author_name, ''),
      'why', CASE WHEN f.reply_error IS NOT NULL THEN 'The reply failed: ' || left(f.reply_error, 80)
                  ELSE 'Waiting ' || extract(day FROM now() - f.received_at)::int || ' days: “' || coalesce(f.body, '') || '”' END,
      'task', 'Reply to ' || f.kind || coalesce(' from ' || f.author_name, ''), 'due_in_days', 0,
      'link', '/saas/social/inbox')), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'message waiting for a reply', 'messages waiting for a reply'),
    'Comments, mentions, messages and reviews open for over a day with no reply, or where sending the reply failed. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

-- Shop: paid orders not shipped after 2 days, and orders packed but not shipped after 1 day.
CREATE OR REPLACE FUNCTION planning.scan_shopship(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT o.id, o.number, o.customer_name, o.total, o.status, coalesce(o.packed_at, o.paid_at) AS since
    FROM commerce.orders o
    WHERE o.tenant_id = p_tenant AND o.channel IS DISTINCT FROM 'pos'
      AND ((o.status = 'paid' AND o.paid_at < now() - interval '2 days') OR (o.status = 'packed' AND o.packed_at < now() - interval '1 day'))
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'ord:' || f.id || ':' || f.status, 'title', '#' || f.number || coalesce(' · ' || f.customer_name, ''),
      'amount', f.total,
      'why', initcap(f.status) || ' ' || extract(day FROM now() - f.since)::int || ' days ago and not shipped.',
      'task', CASE f.status WHEN 'paid' THEN 'Pack and ship order #' || f.number ELSE 'Ship packed order #' || f.number END, 'due_in_days', 0,
      'link', '/saas/shop/orders') ORDER BY f.since), '[]'::jsonb), coalesce(sum(f.total), 0),
    planning.n_of(count(*), 'order waiting to ship', 'orders waiting to ship'),
    'Online orders paid over 2 days ago that are not packed, or packed over a day ago and not shipped. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

-- Compensation: current pay outside the band for the person's grade, and pay review cycles past their due date.
CREATE OR REPLACE FUNCTION planning.scan_payband(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH pay AS (
    SELECT DISTINCT ON (h.employee_id) h.employee_id, h.new_amount AS amount
    FROM comp.pay_history h WHERE h.tenant_id = p_tenant AND h.effective_date <= current_date
    ORDER BY h.employee_id, h.effective_date DESC, h.created_at DESC
  ), band AS (
    SELECT e.id, e.first_name || ' ' || e.last_name AS name, pay.amount, b.min_amount, b.max_amount,
      CASE WHEN pay.amount < b.min_amount THEN 'below' ELSE 'above' END AS kind
    FROM hr.employees e JOIN comp.positions p ON p.employee_id = e.id JOIN comp.bands b ON b.grade_id = p.grade_id AND b.tenant_id = e.tenant_id
      JOIN pay ON pay.employee_id = e.id
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
      AND (pay.amount < b.min_amount OR pay.amount > b.max_amount)
  ), cyc AS (
    SELECT c.id, c.name, c.due_date FROM comp.cycles c
    WHERE c.tenant_id = p_tenant AND c.status IN ('planning', 'calibration') AND c.due_date < current_date
  ), f AS (
    SELECT 'band:' || id AS key, name AS title,
      'Paid ' || round(amount) || ', ' || kind || ' the band of ' || round(min_amount) || ' to ' || round(max_amount) || '.' AS why,
      'Review pay for ' || name AS task, '/saas/compensation' AS link FROM band
    UNION ALL SELECT 'cycle:' || id, name, 'Review cycle was due ' || to_char(due_date, 'FMDD Mon') || ' and is not approved.',
      'Finish the ' || name || ' review', '/saas/compensation/reviews' FROM cyc
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'link', f.link)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'pay issue', 'pay issues'),
    'People whose current pay is outside the band for their grade, and pay review cycles past their due date. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Learning: required training past due, and certificates expiring in 30 days with no renewal assigned.
CREATE OR REPLACE FUNCTION planning.scan_training(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'asg:' || a.id AS key, e.first_name || ' ' || e.last_name || ' · ' || c.title AS title,
      'Was due ' || to_char(a.due_date, 'FMDD Mon') || ' and is not finished.' AS why,
      'Chase ' || e.first_name || ' on ' || c.title AS task
    FROM learning.assignments a JOIN learning.courses c ON c.id = a.course_id JOIN hr.employees e ON e.id = a.employee_id
    WHERE a.tenant_id = p_tenant AND a.status = 'assigned' AND a.due_date < current_date
    UNION ALL
    SELECT 'cert:' || ce.id, e.first_name || ' ' || e.last_name || ' · ' || c.title,
      'Certificate expires ' || to_char(ce.expires_on, 'FMDD Mon') || ' and no renewal is assigned.',
      'Assign ' || c.title || ' renewal to ' || e.first_name
    FROM learning.certificates ce JOIN learning.courses c ON c.id = ce.course_id JOIN hr.employees e ON e.id = ce.employee_id
    WHERE ce.tenant_id = p_tenant AND ce.expires_on BETWEEN current_date AND current_date + 30
      AND (e.end_date IS NULL OR e.end_date >= current_date)
      AND NOT EXISTS (SELECT 1 FROM learning.assignments a WHERE a.renews_certificate_id = ce.id AND a.status <> 'cancelled')
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'link', '/saas/hr/learning')), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'training gap', 'training gaps'),
    'Training assignments past their due date, and certificates expiring in the next 30 days with no renewal assigned. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Workforce: contractor engagements ending within 30 days, past their end date but still active, and timesheets waiting over 3 days.
CREATE OR REPLACE FUNCTION planning.scan_contractors(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'eng:' || g.id AS key, coalesce(c.full_name, 'Contractor') || ' · ' || g.title AS title,
      CASE WHEN g.end_date < current_date THEN 'Ended ' || to_char(g.end_date, 'FMDD Mon') || ' but is still active.'
           ELSE 'Ends ' || to_char(g.end_date, 'FMDD Mon') || '.' END AS why,
      CASE WHEN g.end_date < current_date THEN 'Close or extend ' || g.title ELSE 'Decide whether to extend ' || g.title END AS task,
      '/saas/workforce/engagements/' || g.id AS link
    FROM workforce.engagements g LEFT JOIN workforce.contractors c ON c.id = g.contractor_id
    WHERE g.tenant_id = p_tenant AND g.status = 'active' AND g.end_date <= current_date + 30
    UNION ALL
    SELECT 'ts:' || t.id, coalesce(c.full_name, 'Contractor') || ' · week of ' || to_char(t.week_start, 'FMDD Mon'),
      round(t.total_hours, 1) || ' hours submitted ' || extract(day FROM now() - t.submitted_at)::int || ' days ago, not decided.',
      'Approve or reject timesheet for ' || coalesce(c.full_name, 'contractor'), '/saas/workforce/engagements/' || g.id
    FROM workforce.timesheets t JOIN workforce.engagements g ON g.id = t.engagement_id LEFT JOIN workforce.contractors c ON c.id = g.contractor_id
    WHERE t.tenant_id = p_tenant AND t.status = 'submitted' AND t.submitted_at < now() - interval '3 days'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'link', f.link)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'contractor item', 'contractor items'),
    'Contractor engagements ending in 30 days or already past their end date, and timesheets waiting over 3 days for a decision. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Documents: signature requests stalled or about to expire, and document requests past their due date.
CREATE OR REPLACE FUNCTION planning.scan_docchase(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'sign:' || r.id AS key, r.title,
      CASE WHEN r.expires_at < now() + interval '3 days' THEN 'Waiting for signatures; expires ' || to_char(r.expires_at, 'FMDD Mon') || '.'
           ELSE 'Sent ' || extract(day FROM now() - r.sent_at)::int || ' days ago and still not signed.' END AS why,
      'Chase signatures on ' || r.title AS task, '/saas/docs/sign' AS link
    FROM docs.sign_requests r
    WHERE r.tenant_id = p_tenant AND r.status = 'sent' AND (r.sent_at < now() - interval '5 days' OR r.expires_at < now() + interval '3 days')
    UNION ALL
    SELECT 'req:' || q.id, q.title, 'Was due ' || to_char(q.due_date, 'FMDD Mon') || ' and is still open.', 'Follow up on ' || q.title, '/saas/docs/requests'
    FROM docs.requests q WHERE q.tenant_id = p_tenant AND q.status = 'open' AND q.due_date < current_date
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'link', f.link)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'document waiting', 'documents waiting'),
    'Signature requests unsigned after 5 days or expiring in 3, and document requests past their due date. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Governance: risks overdue for review or with no owner, controls that failed or are overdue a test, and audit findings past due.
CREATE OR REPLACE FUNCTION planning.scan_grcdue(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'risk:' || r.id AS key, 'R-' || r.ref || ' · ' || r.title AS title,
      CASE WHEN r.owner_id IS NULL THEN 'Open risk with no owner.' ELSE 'Review was due ' || to_char(r.next_review_on, 'FMDD Mon') || '.' END AS why,
      CASE WHEN r.owner_id IS NULL THEN 'Give risk R-' || r.ref || ' an owner' ELSE 'Review risk R-' || r.ref END AS task, '/saas/governance' AS link
    FROM grc.risks r WHERE r.tenant_id = p_tenant AND r.status = 'open' AND (r.owner_id IS NULL OR r.next_review_on < current_date)
    UNION ALL
    SELECT 'ctl:' || c.id, 'C-' || c.ref || ' · ' || c.title,
      CASE WHEN c.last_result = 'fail' THEN 'Last test failed on ' || to_char(c.last_tested_on, 'FMDD Mon') || '.'
           ELSE 'Not tested since ' || coalesce(to_char(c.last_tested_on, 'FMDD Mon YYYY'), 'it was set up') || '.' END,
      CASE WHEN c.last_result = 'fail' THEN 'Fix failing control C-' || c.ref ELSE 'Test control C-' || c.ref END, '/saas/governance/controls'
    FROM grc.controls c WHERE c.tenant_id = p_tenant AND c.status = 'active'
      AND (c.last_result = 'fail' OR coalesce(c.last_tested_on, c.created_at::date) < current_date -
        CASE c.frequency WHEN 'daily' THEN 2 WHEN 'weekly' THEN 10 WHEN 'monthly' THEN 35 WHEN 'quarterly' THEN 100 ELSE 380 END)
    UNION ALL
    SELECT 'fnd:' || a.id, 'F-' || a.ref || ' · ' || a.title, initcap(coalesce(a.severity, '')) || ' finding due ' || to_char(a.due_on, 'FMDD Mon') || '.',
      'Close audit finding F-' || a.ref, '/saas/governance/audits'
    FROM grc.audit_findings a WHERE a.tenant_id = p_tenant AND a.status <> 'closed' AND a.due_on < current_date
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'link', f.link)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'governance item overdue', 'governance items overdue'),
    'Open risks with no owner or past their review date, controls that failed or are overdue a test for their frequency, and audit findings past due. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- E-invoicing: documents the tax portal rejected or that failed, and signing certificates expiring within 30 days.
CREATE OR REPLACE FUNCTION planning.scan_einvfail(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'einv:' || d.id AS key, coalesce(d.number, 'Invoice') || coalesce(' · ' || d.customer_name, '') AS title, d.total_incl AS amount,
      initcap(d.status) || coalesce(': ' || left(d.errors->0->>'message', 100), '') AS why,
      'Fix and resubmit e-invoice ' || coalesce(d.number, '') AS task
    FROM einvoice.documents d WHERE d.tenant_id = p_tenant AND d.status IN ('rejected', 'failed') AND d.environment IS DISTINCT FROM 'sandbox'
    UNION ALL
    SELECT 'cert:' || p.scheme, upper(p.scheme) || ' signing certificate', NULL,
      'Expires ' || to_char(p.cert_expires_at, 'FMDD Mon YYYY') || '; invoices stop clearing after that.', 'Renew the ' || upper(p.scheme) || ' certificate'
    FROM einvoice.profiles p WHERE p.tenant_id = p_tenant AND p.status = 'active' AND p.cert_expires_at < now() + interval '30 days'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'amount', f.amount, 'due_in_days', 0,
      'link', '/saas/accounting/e-invoicing')), '[]'::jsonb), coalesce(sum(f.amount), 0),
    planning.n_of(count(*), 'e-invoicing problem', 'e-invoicing problems'),
    'E-invoices the tax portal rejected or that failed to submit, and signing certificates expiring in 30 days. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

-- Access: people who have left but can still sign in, roles past their end date still assigned, and access requests waiting over 2 days.
CREATE OR REPLACE FUNCTION planning.scan_accessrisk(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'leaver:' || e.id AS key, e.first_name || ' ' || e.last_name AS title,
      'Left on ' || to_char(e.end_date, 'FMDD Mon') || ' but can still sign in as ' || m.role || '.' AS why,
      'Remove access for ' || e.first_name || ' ' || e.last_name AS task, 0 AS due
    FROM hr.employees e JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id
    WHERE e.tenant_id = p_tenant AND e.end_date < current_date
    UNION ALL
    SELECT 'role:' || mr.user_id || ':' || mr.role_id, coalesce(u.email, 'User') || ' · ' || r.name,
      'Role ended ' || to_char(mr.valid_until, 'FMDD Mon') || ' and is still assigned.', 'Remove expired role ' || r.name || ' from ' || coalesce(u.email, 'user'), 1
    FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id LEFT JOIN auth.users u ON u.id = mr.user_id
    WHERE mr.tenant_id = p_tenant AND mr.valid_until < now()
    UNION ALL
    SELECT 'req:' || q.id, coalesce(u.email, 'User') || ' · ' || q.perm_key, 'Asked ' || extract(day FROM now() - q.created_at)::int || ' days ago: ' || coalesce(left(q.reason, 80), 'no reason given'),
      'Decide access request from ' || coalesce(u.email, 'user'), 1
    FROM access.requests q LEFT JOIN auth.users u ON u.id = q.user_id
    WHERE q.tenant_id = p_tenant AND q.status = 'pending' AND q.created_at < now() - interval '2 days'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'due_in_days', f.due, 'link', '/saas/access')), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'access risk', 'access risks'),
    'People who have left but can still sign in, roles past their end date still assigned, and access requests waiting over 2 days. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- IoT: active devices silent past their offline limit, and alerts open for over an hour with nobody acknowledging them.
CREATE OR REPLACE FUNCTION planning.scan_devices(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'dev:' || d.id AS key, d.name AS title,
      CASE WHEN d.last_seen_at IS NULL THEN 'Has never sent a reading.' ELSE 'Silent since ' || to_char(d.last_seen_at, 'FMDD Mon HH24:MI') || '.' END AS why,
      'Check device ' || d.name AS task, '/saas/iot/' || d.id AS link
    FROM iot.devices d
    WHERE d.tenant_id = p_tenant AND d.active AND NOT d.simulated AND d.key_revoked_at IS NULL
      AND coalesce(d.last_seen_at, d.created_at) < now() - make_interval(mins => coalesce(d.offline_after_minutes, 60))
    UNION ALL
    SELECT 'alert:' || a.id, coalesce(d.name, 'Device') || ' · ' || a.kind, coalesce(a.message, a.metric || ' = ' || a.value) || ' (open since ' || to_char(a.opened_at, 'FMDD Mon HH24:MI') || ')',
      'Deal with ' || a.kind || ' alert on ' || coalesce(d.name, 'device'), '/saas/iot/alerts'
    FROM iot.alerts a LEFT JOIN iot.devices d ON d.id = a.device_id
    WHERE a.tenant_id = p_tenant AND a.status = 'open' AND NOT a.simulated AND a.opened_at < now() - interval '1 hour' AND a.field_job_id IS NULL
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'why', f.why, 'task', f.task, 'due_in_days', 0, 'link', f.link)), '[]'::jsonb), 0::numeric,
    planning.n_of(count(*), 'device problem', 'device problems'),
    'Devices silent past their offline limit, and alerts open over an hour that nobody has acknowledged or sent to a field job. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

REVOKE ALL ON FUNCTION planning.scan_mktdeliver(UUID), planning.scan_subsrisk(UUID), planning.scan_socialreply(UUID), planning.scan_shopship(UUID),
  planning.scan_payband(UUID), planning.scan_training(UUID), planning.scan_contractors(UUID), planning.scan_docchase(UUID),
  planning.scan_grcdue(UUID), planning.scan_einvfail(UUID), planning.scan_accessrisk(UUID), planning.scan_devices(UUID) FROM PUBLIC, anon, authenticated;

INSERT INTO planning.agent_registry (key, module, name) VALUES
  ('mktdeliver', 'Marketing', 'Campaign delivery'),
  ('subsrisk', 'Subscriptions', 'Subscriptions at risk'),
  ('socialreply', 'Social', 'Unanswered messages'),
  ('shopship', 'Shop', 'Orders waiting to ship'),
  ('payband', 'Compensation', 'Pay outside band'),
  ('training', 'Learning', 'Training gaps'),
  ('contractors', 'Workforce', 'Contractor end dates'),
  ('docchase', 'Documents', 'Unsigned documents'),
  ('grcdue', 'Governance', 'Overdue governance'),
  ('einvfail', 'E-invoicing', 'Rejected e-invoices'),
  ('accessrisk', 'Access', 'Access risks'),
  ('devices', 'IoT', 'Device problems')
ON CONFLICT (key) DO UPDATE SET module = EXCLUDED.module, name = EXCLUDED.name;
