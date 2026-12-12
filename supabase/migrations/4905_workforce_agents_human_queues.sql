-- 4905: AI workforce agents for the human queues no agent covered yet.
--
-- 68 registry agents + 23 built-in agents already prepare work in 25 modules.
-- These seven cover the waiting-on-a-person queues that had none:
--   timesheet_approve  Projects    submitted hours waiting for the project manager
--   project_paperwork  Projects    RFIs due or overdue, change orders waiting for a decision
--   purchase_request   Purchasing  purchase requests waiting for a decision
--   contract_tasks     Contracts   contract obligations due, contract approvals waiting
--   travel_spend       Travel      trip requests and spend requests waiting for a decision
--   lead_first_touch   Sales       new leads nobody has contacted
--   chat_waiting       Support     chat customers waiting for a reply
--
-- Each agent only prepares: approving its proposal adds one to-do per item, given
-- to the person who has to act (project manager, RFI assignee, contract approver,
-- obligation owner, lead owner, chat owner), else to the approver. They decide
-- nothing and send nothing, so they are added to the auto-pilot list; auto
-- to-dos are undone by planning.undo_auto_proposal (body tail + created_at = executed_at).

-- Shared action: one to-do per item, for the right person ----------------------
CREATE OR REPLACE FUNCTION planning.act_assigned(p_tenant uuid, p_proposal uuid, p_agent text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  p planning.agent_proposals;
  it jsonb; subj text; who uuid;
  made int := 0; open_already int := 0; mine int := 0;
BEGIN
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant;
  IF NOT FOUND OR p.agent <> p_agent THEN RAISE EXCEPTION 'Proposal not found'; END IF;
  FOR it IN SELECT x FROM jsonb_array_elements(p.items) x
            WHERE NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}'))) LOOP
    subj := left(coalesce(nullif(btrim(it->>'task'), ''), it->>'title', 'Follow up'), 200);
    IF EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.kind = 'task'
                 AND a.done_at IS NULL AND a.subject = subj) THEN
      open_already := open_already + 1; CONTINUE;
    END IF;
    who := (SELECT m.user_id FROM public.tenant_members m
             WHERE m.tenant_id = p_tenant AND m.user_id = nullif(it->>'owner_id', '')::uuid);
    IF who IS NULL THEN who := auth.uid(); ELSE mine := mine + 1; END IF;
    INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, lead_id, owner_id, created_by)
    VALUES (p_tenant, 'task', subj,
      coalesce(it->>'why', '') || CASE WHEN it->>'link' IS NOT NULL THEN chr(10) || 'Open: ' || (it->>'link') ELSE '' END
        || chr(10) || 'From the ' || p_agent || ' agent.',   -- undo_auto_proposal matches this tail
      current_date + coalesce((it->>'due_in_days')::int, 0),
      (SELECT l.id FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.id = nullif(it->>'lead_id', '')::uuid),
      who, auth.uid());
    made := made + 1;
  END LOOP;
  RETURN jsonb_build_object('tasks', made, 'assigned_to_owner', mine, 'already_open', open_already,
    'message', planning.n_of(made, 'to-do', 'to-dos') || ' added'
      || CASE WHEN mine > 0 THEN ', ' || mine || ' given to the person who has to act' ELSE '' END
      || CASE WHEN open_already > 0 THEN '; ' || open_already || ' were already on a to-do list' ELSE '' END || '.');
END $$;

-- 1. Timesheets waiting for approval -------------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_timesheet_approve(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH g AS (
    SELECT t.project_id, t.user_id, pr.name AS project, pr.manager_id,
      coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email, 'someone') AS person,
      sum(t.hours) AS hours, count(*) AS entries, min(t.entry_date) AS first_day,
      current_date - min(t.updated_at)::date AS waiting
    FROM projects.time_entries t
    JOIN projects.projects pr ON pr.id = t.project_id AND pr.tenant_id = p_tenant
    LEFT JOIN auth.users u ON u.id = t.user_id
    WHERE t.tenant_id = p_tenant AND t.status = 'submitted' AND t.updated_at < now() - interval '1 day'
    GROUP BY 1, 2, 3, 4, 5
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'ts:' || g.project_id || ':' || g.user_id,
      'title', g.person || ' · ' || g.project,
      'task', left('Approve ' || trim(to_char(g.hours, 'FM999990.##')) || ' h from ' || g.person || ' on ' || g.project, 200),
      'why', planning.n_of(g.entries, 'time entry', 'time entries') || ' from ' || to_char(g.first_day, 'FMDD Mon')
        || ', waiting ' || planning.n_of(g.waiting, 'day', 'days') || '. Unapproved hours can''t be billed or paid.',
      'owner_id', g.manager_id, 'link', '/dashboard/projects/timesheet', 'due_in_days', 0)
    ORDER BY g.waiting DESC), '[]'::jsonb),
    coalesce(sum(g.hours), 0),
    planning.n_of(count(*), 'timesheet waiting for approval', 'timesheets waiting for approval'),
    'Submitted hours waiting more than a day, grouped by person and project. Approving gives each project manager a to-do to approve them; nothing is approved for you.'
  FROM g;
$$;

-- 2. RFIs due and change orders waiting ----------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_project_paperwork(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'rfi:' || r.id AS key, 'RFI ' || r.number || ' · ' || r.subject AS title,
      left('Answer RFI ' || r.number || ' on ' || pr.name || ': ' || r.subject, 200) AS task,
      CASE WHEN r.due_date < current_date THEN 'Overdue since ' || to_char(r.due_date, 'FMDD Mon') || '.'
           ELSE 'Due ' || to_char(r.due_date, 'FMDD Mon') || '.' END
        || CASE WHEN r.cost_impact OR r.schedule_impact THEN ' It affects ' ||
             concat_ws(' and ', CASE WHEN r.cost_impact THEN 'cost' END, CASE WHEN r.schedule_impact THEN 'the schedule' END) || '.' ELSE '' END AS why,
      coalesce(r.assignee_id, pr.manager_id) AS owner_id, '/dashboard/projects/site-issues' AS link, 0::numeric AS amount,
      r.due_date AS sort_date
    FROM projects.rfis r JOIN projects.projects pr ON pr.id = r.project_id AND pr.tenant_id = p_tenant
    WHERE r.tenant_id = p_tenant AND r.status = 'open' AND r.due_date <= current_date + 2
    UNION ALL
    SELECT 'co:' || c.id, 'CO ' || c.number || ' · ' || c.title,
      left('Decide change order ' || c.number || ' on ' || pr.name || ': ' || c.title, 200),
      'Waiting since ' || to_char(c.updated_at, 'FMDD Mon') || coalesce(', worth ' || trim(to_char(c.amount, 'FM999G999G990.00')), '')
        || coalesce(' and ' || planning.n_of(c.days, 'day', 'days') || ' on the schedule', '') || '.',
      pr.manager_id, '/dashboard/projects/change-orders', coalesce(c.amount, 0), c.updated_at::date
    FROM projects.change_orders c JOIN projects.projects pr ON pr.id = c.project_id AND pr.tenant_id = p_tenant
    WHERE c.tenant_id = p_tenant AND c.status = 'submitted' AND c.updated_at < now() - interval '2 days'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'task', f.task, 'why', f.why,
      'owner_id', f.owner_id, 'link', f.link, 'due_in_days', 0) ORDER BY f.sort_date), '[]'::jsonb),
    coalesce(sum(f.amount), 0),
    planning.n_of(count(*), 'project item waiting', 'project items waiting'),
    'Open RFIs due in the next 2 days or overdue, and change orders waiting more than 2 days for a decision. Approving gives the RFI assignee or project manager a to-do.'
  FROM f;
$$;

-- 3. Purchase requests waiting --------------------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_purchase_request(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH r AS (
    SELECT r.*, coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email, 'someone') AS who
    FROM procure.requests r LEFT JOIN auth.users u ON u.id = r.requested_by
    WHERE r.tenant_id = p_tenant AND r.status = 'pending'
      AND coalesce(r.submitted_at, r.updated_at) < now() - interval '1 day'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'pr:' || r.id, 'title', 'PR-' || r.number || ' · ' || r.title,
      'task', left('Decide purchase request PR-' || r.number || ': ' || r.title, 200),
      'why', 'From ' || r.who || ', waiting since ' || to_char(coalesce(r.submitted_at, r.updated_at), 'FMDD Mon')
        || coalesce(', total ' || trim(to_char(r.total, 'FM999G999G990.00')), '')
        || CASE WHEN r.needed_by IS NOT NULL THEN ', needed by ' || to_char(r.needed_by, 'FMDD Mon') ELSE '' END || '.',
      'link', '/dashboard/inventory/requests',
      'due_in_days', CASE WHEN r.needed_by <= current_date + 3 THEN 0 ELSE 1 END)
    ORDER BY r.needed_by NULLS LAST, r.submitted_at), '[]'::jsonb),
    coalesce(sum(r.total), 0),
    planning.n_of(count(*), 'purchase request waiting', 'purchase requests waiting'),
    'Purchase requests waiting more than a day for a decision, soonest needed first. Approving adds a to-do to decide each one; nothing is approved or ordered for you.'
  FROM r;
$$;

-- 4. Contract obligations and approvals -----------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_contract_tasks(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'obl:' || o.id AS key, o.title || ' · ' || c.title AS title,
      left('Do contract obligation: ' || o.title || ' (' || c.title || ')', 200) AS task,
      CASE WHEN o.due_date < current_date THEN 'Overdue since ' ELSE 'Due ' END || to_char(o.due_date, 'FMDD Mon')
        || coalesce(' for ' || nullif(btrim(o.party), ''), '') || '.' AS why,
      coalesce(o.owner_id, c.owner_id) AS owner_id, '/dashboard/docs/contracts/' || c.id AS link,
      o.due_date AS sort_date
    FROM revenue.contract_obligations o JOIN revenue.contracts c ON c.id = o.contract_id AND c.tenant_id = p_tenant
    WHERE o.tenant_id = p_tenant AND o.status = 'open' AND o.due_date <= current_date + 7
    UNION ALL
    SELECT 'cap:' || a.id, 'Approve · ' || c.title,
      left('Approve or reject contract ' || c.number || ': ' || c.title, 200),
      'Your approval was asked for on ' || to_char(a.created_at, 'FMDD Mon')
        || coalesce('; value ' || trim(to_char(c.value, 'FM999G999G990.00')) || ' ' || c.currency, '') || '.',
      a.approver_id, '/dashboard/docs/contracts/' || c.id, a.created_at::date
    FROM revenue.contract_approvals a JOIN revenue.contracts c ON c.id = a.contract_id AND c.tenant_id = p_tenant
    WHERE a.tenant_id = p_tenant AND a.status = 'pending' AND a.created_at < now() - interval '1 day'
      AND NOT EXISTS (SELECT 1 FROM revenue.contract_approvals e WHERE e.contract_id = a.contract_id
                        AND e.round = a.round AND e.position < a.position AND e.status = 'pending')
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'task', f.task, 'why', f.why,
      'owner_id', f.owner_id, 'link', f.link, 'due_in_days', 0) ORDER BY f.sort_date), '[]'::jsonb),
    0::numeric,
    planning.n_of(count(*), 'contract task due', 'contract tasks due'),
    'Contract obligations due in the next 7 days or overdue, and contract approvals waiting more than a day (only the approver whose turn it is). Approving gives the owner or approver a to-do.'
  FROM f;
$$;

-- 5. Trips and spend requests waiting -------------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_travel_spend(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT 'trip:' || t.id AS key, 'Trip ' || t.number || ' · ' || coalesce(t.destination_city, t.destination_country, 'trip') AS title,
      left('Decide trip ' || t.number || ' for ' || btrim(e.first_name || ' ' || e.last_name) || ' to '
        || coalesce(t.destination_city, t.destination_country, 'trip'), 200) AS task,
      'Leaves ' || to_char(t.depart_date, 'FMDD Mon') || coalesce(', estimate ' || trim(to_char(t.est_total, 'FM999G999G990.00')) || ' ' || t.currency, '')
        || CASE WHEN jsonb_typeof(t.policy_flags) = 'array' AND jsonb_array_length(t.policy_flags) > 0
             THEN ', ' || planning.n_of(jsonb_array_length(t.policy_flags), 'policy flag', 'policy flags') ELSE '' END || '.' AS why,
      '/dashboard/travel/trips/' || t.id AS link, coalesce(t.est_total, 0) AS amount,
      CASE WHEN t.depart_date <= current_date + 3 THEN 0 ELSE 1 END AS due, t.depart_date AS sort_date
    FROM revenue.trips t JOIN hr.employees e ON e.id = t.employee_id
    WHERE t.tenant_id = p_tenant AND t.status = 'submitted' AND coalesce(t.submitted_at, t.updated_at) < now() - interval '1 day'
    UNION ALL
    SELECT 'sr:' || s.id, 'Spend request ' || s.number || ' · ' || btrim(e.first_name || ' ' || e.last_name),
      left('Decide spend request ' || s.number || ' from ' || btrim(e.first_name || ' ' || e.last_name), 200),
      trim(to_char(s.amount, 'FM999G999G990.00')) || coalesce(' ' || s.period, '') || coalesce(' for ' || nullif(btrim(s.purpose), ''), '')
        || CASE WHEN s.needed_by IS NOT NULL THEN ', needed by ' || to_char(s.needed_by, 'FMDD Mon') ELSE '' END || '.',
      '/dashboard/spend/requests', coalesce(s.amount, 0),
      CASE WHEN s.needed_by <= current_date + 3 THEN 0 ELSE 1 END, coalesce(s.needed_by, s.created_at::date)
    FROM spend.requests s JOIN hr.employees e ON e.id = s.employee_id
    WHERE s.tenant_id = p_tenant AND s.status = 'pending' AND s.created_at < now() - interval '1 day'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'title', f.title, 'task', f.task, 'why', f.why,
      'link', f.link, 'due_in_days', f.due) ORDER BY f.sort_date), '[]'::jsonb),
    coalesce(sum(f.amount), 0),
    planning.n_of(count(*), 'travel or spend request waiting', 'travel and spend requests waiting'),
    'Trip requests and card or budget requests waiting more than a day, soonest first. Approving adds a to-do to decide each; nothing is approved or booked for you.'
  FROM f;
$$;

-- 6. New leads nobody has contacted ---------------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_lead_first_touch(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH l AS (
    SELECT l.* FROM crm.leads l
    WHERE l.tenant_id = p_tenant AND l.status = 'new' AND l.created_at < now() - interval '1 day'
      AND NOT EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.lead_id = l.id)
    ORDER BY l.score DESC NULLS LAST, l.created_at DESC
    LIMIT 25
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'lead:' || l.id, 'lead_id', l.id,
      'title', l.name || coalesce(' · ' || nullif(btrim(l.company_name), ''), ''),
      'task', left(CASE WHEN nullif(btrim(l.phone), '') IS NOT NULL THEN 'Call new lead ' ELSE 'Email new lead ' END
        || l.name || coalesce(' (' || nullif(btrim(l.company_name), '') || ')', ''), 200),
      'why', 'Came in ' || to_char(l.created_at, 'FMDD Mon') || coalesce(' from ' || nullif(btrim(l.source), ''), '')
        || coalesce(', score ' || l.score, '') || ' and nobody has been in touch yet.'
        || CASE WHEN l.owner_id IS NULL THEN ' It has no owner.' ELSE '' END,
      'owner_id', l.owner_id, 'link', '/dashboard/crm/lead/' || l.id, 'due_in_days', 0)
    ORDER BY l.score DESC NULLS LAST), '[]'::jsonb),
    0::numeric,
    planning.n_of(count(*), 'new lead not contacted', 'new leads not contacted'),
    'New leads older than a day with no call, email, note or to-do, highest score first (at most 25). Approving gives each lead owner a to-do linked to the lead; nothing is sent.'
  FROM l;
$$;

-- 7. Chat customers waiting for a reply -----------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_chat_waiting(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH c AS (
    SELECT c.* FROM chat.conversations c
    WHERE c.tenant_id = p_tenant AND c.status IN ('open', 'waiting') AND c.staff_unread > 0
      AND coalesce(c.last_visitor_at, c.last_message_at) < now() - interval '30 minutes'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'chat:' || c.id || ':' || c.visitor_messages,
      'title', coalesce(nullif(btrim(c.visitor_name), ''), c.visitor_email, 'Visitor') || coalesce(' · ' || c.channel, ''),
      'task', left('Reply to ' || coalesce(nullif(btrim(c.visitor_name), ''), c.visitor_email, 'a chat visitor')
        || ' (waiting since ' || to_char(coalesce(c.last_visitor_at, c.last_message_at), 'FMDD Mon HH24:MI') || ')', 200),
      'why', planning.n_of(c.staff_unread, 'unread message', 'unread messages')
        || coalesce('. Last: "' || left(c.last_message, 120) || '"', '')
        || CASE WHEN c.wants_person THEN '. They asked for a person.' ELSE '.' END
        || CASE WHEN c.assigned_to IS NULL THEN ' Nobody is assigned.' ELSE '' END,
      'owner_id', c.assigned_to, 'link', '/dashboard/chat', 'due_in_days', 0)
    ORDER BY coalesce(c.last_visitor_at, c.last_message_at)), '[]'::jsonb),
    0::numeric,
    planning.n_of(count(*), 'chat waiting for a reply', 'chats waiting for a reply'),
    'Open chats where the customer wrote more than 30 minutes ago and nobody has read it. Approving gives the assigned person, or you, a to-do to reply.'
  FROM c;
$$;

-- Approve hooks: all seven only add to-dos ------------------------------------
DO $do$
DECLARE k text;
BEGIN
  FOREACH k IN ARRAY ARRAY['timesheet_approve', 'project_paperwork', 'purchase_request', 'contract_tasks',
                           'travel_spend', 'lead_first_touch', 'chat_waiting'] LOOP
    EXECUTE format($f$CREATE OR REPLACE FUNCTION planning.%I(p_tenant uuid, p_proposal uuid)
      RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS
      $b$SELECT planning.act_assigned(p_tenant, p_proposal, %L)$b$$f$, 'approve_' || k, k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid, uuid) FROM PUBLIC, anon, authenticated', 'approve_' || k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid) FROM PUBLIC, anon, authenticated', 'scan_' || k);
  END LOOP;
END $do$;
REVOKE ALL ON FUNCTION planning.act_assigned(uuid, uuid, text) FROM PUBLIC, anon, authenticated;

INSERT INTO planning.agent_registry (key, module, name, sensitivity) VALUES
  ('timesheet_approve', 'Projects',   'Timesheets to approve',          'normal'),
  ('project_paperwork', 'Projects',   'RFIs and change orders',         'normal'),
  ('purchase_request',  'Purchasing', 'Purchase requests waiting',      'normal'),
  ('contract_tasks',    'Contracts',  'Contract duties and approvals',  'normal'),
  ('travel_spend',      'Travel',     'Trips and spend requests',       'normal'),
  ('lead_first_touch',  'Sales',      'New leads not contacted',        'normal'),
  ('chat_waiting',      'Support',    'Chats waiting for a reply',      'normal')
ON CONFLICT (key) DO NOTHING;

-- To-do only, so they may run on auto pilot where a company has it on.
CREATE OR REPLACE FUNCTION planning.auto_act_agents()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT ARRAY[
    'accessrisk', 'payband', 'docchase', 'einvfail', 'fieldgaps', 'grcdue', 'devices', 'training',
    'mfglate', 'mktdeliver', 'projburn', 'bookings', 'shopship', 'socialreply', 'subsrisk', 'contractors',
    'budget_overrun', 'dq_fix_list', 'einv_mandate_check', 'filing_calendar_watch', 'close',
    'cert_expiry', 'policy_review_draft',
    'budget_draft_next_year', 'campaign_draft', 'cycle_count', 'onboarding_tasks', 'quote_to_proforma', 'rfq_draft',
    'timesheet_approve', 'project_paperwork', 'purchase_request', 'contract_tasks', 'travel_spend',
    'lead_first_touch', 'chat_waiting'
  ]::text[];
$$;
