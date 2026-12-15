-- 4909: AI staff for the 27 core modules. One named AI staff member per module
-- (AI accountant, AI HR officer, ...), each made of that module's agents.
-- Three modules had no agent, so this adds one each (to-do only, like 4905):
--   receipt_chase    Spend      card spend with no receipt
--   partner_queue    Partners   partner leads not answered, MDF requests and claims waiting
--   prospect_review  Discovery  best-scored prospects not yet reviewed
-- Needs 4905 (act_assigned) and 4908 (agent_staff, hours_saved_rows).

-- 1. The three new agents -----------------------------------------------------------
CREATE OR REPLACE FUNCTION planning.scan_receipt_chase(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH t AS (
    SELECT t.*, c.name AS card_name, c.last4, e.user_id AS holder, e.first_name
    FROM spend.card_transactions t
    JOIN spend.cards c ON c.id = t.card_id AND c.tenant_id = p_tenant
    LEFT JOIN hr.employees e ON e.id = c.employee_id AND e.tenant_id = p_tenant
    WHERE t.tenant_id = p_tenant AND t.status IN ('open', 'matched', 'posted')
      AND t.claim_id IS NULL AND t.txn_date < current_date - 3
      AND NOT EXISTS (SELECT 1 FROM spend.receipts r WHERE r.tenant_id = p_tenant AND r.txn_id = t.id)
      AND (t.chased_at IS NULL OR t.chased_at < now() - interval '7 days')
    ORDER BY t.amount DESC
    LIMIT 40
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'rcpt:' || t.id,
      'title', coalesce(nullif(btrim(t.merchant), ''), 'Card payment') || ' · ' || t.amount || ' on ' || to_char(t.txn_date, 'FMDD Mon'),
      'task', left('Add the receipt for ' || coalesce(nullif(btrim(t.merchant), ''), 'a card payment') || ' (' || t.amount || ', '
        || to_char(t.txn_date, 'FMDD Mon') || ')', 200),
      'why', 'Paid on ' || coalesce(t.card_name, 'card') || coalesce(' ending ' || t.last4, '') || ' and no receipt is attached after 3 days.'
        || CASE WHEN t.holder IS NULL THEN ' The card has no holder with a login, so it comes to you.' ELSE '' END,
      'owner_id', t.holder, 'amount', t.amount, 'link', '/dashboard/spend/transactions', 'due_in_days', 2)
    ORDER BY t.amount DESC), '[]'::jsonb),
    coalesce(sum(t.amount), 0),
    planning.n_of(count(*), 'card payment without a receipt', 'card payments without a receipt'),
    'Company card payments older than 3 days with no receipt and no expense claim, largest first (at most 40). Approving gives each card holder a to-do; nothing is sent.'
  FROM t;
$$;

CREATE OR REPLACE FUNCTION planning.scan_partner_queue(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH x AS (
    SELECT 'pl:' || pl.id AS key, pl.offered_at AS at, NULL::numeric AS amount,
      coalesce(p.name, 'A partner') || ' has not answered a lead' AS title,
      left('Chase ' || coalesce(p.name, 'the partner') || ' or offer the lead to someone else', 200) AS task,
      'Offered ' || to_char(pl.offered_at, 'FMDD Mon') || ', answer was due ' || to_char(pl.respond_by, 'FMDD Mon') || '.' AS why,
      pl.offered_by AS owner_id, '/dashboard/partners/leads' AS link
    FROM market.partner_leads pl LEFT JOIN market.partners p ON p.id = pl.partner_id AND p.tenant_id = p_tenant
    WHERE pl.tenant_id = p_tenant AND pl.status = 'offered' AND pl.respond_by < now()
    UNION ALL
    SELECT 'mdf:' || r.id, r.created_at, r.planned_amount,
      'Marketing fund request: ' || left(r.activity, 80),
      left('Decide the marketing fund request for ' || left(r.activity, 80) || ' (' || r.planned_amount || ')', 200),
      'Asked for on ' || to_char(r.created_at, 'FMDD Mon') || CASE WHEN r.by_partner THEN ' by the partner' ELSE '' END || ' and still waiting.',
      NULL, '/dashboard/partners'
    FROM market.mdf_requests r
    WHERE r.tenant_id = p_tenant AND r.status = 'requested' AND r.created_at < now() - interval '2 days'
    UNION ALL
    SELECT 'mdfc:' || c.id, c.created_at, c.claimed_amount,
      'Marketing fund claim of ' || c.claimed_amount,
      left('Check the proof and decide the marketing fund claim of ' || c.claimed_amount, 200),
      'Claimed on ' || to_char(c.created_at, 'FMDD Mon') || CASE WHEN c.proof_url IS NULL THEN ' with no proof attached.' ELSE '.' END,
      NULL, '/dashboard/partners'
    FROM market.mdf_claims c
    WHERE c.tenant_id = p_tenant AND c.status = 'submitted' AND c.created_at < now() - interval '2 days'
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', x.key, 'title', x.title, 'task', x.task, 'why', x.why,
      'owner_id', x.owner_id, 'amount', x.amount, 'link', x.link, 'due_in_days', 1) ORDER BY x.at), '[]'::jsonb),
    coalesce(sum(x.amount), 0),
    planning.n_of(count(*), 'partner item waiting', 'partner items waiting'),
    'Leads a partner has not answered by the due date, and marketing fund requests and claims waiting more than 2 days. Approving adds to-dos; nothing is sent or paid.'
  FROM x;
$$;

CREATE OR REPLACE FUNCTION planning.scan_prospect_review(p_tenant uuid)
RETURNS TABLE(items jsonb, total numeric, title text, summary text)
LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH p AS (
    SELECT p.* FROM discovery.prospects p
    WHERE p.tenant_id = p_tenant AND p.status = 'scored' AND p.lead_id IS NULL AND p.decided_at IS NULL
      AND coalesce(p.score, 0) >= 60
    ORDER BY p.score DESC, p.created_at DESC
    LIMIT 15
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'pros:' || p.id,
      'title', p.company || coalesce(' · ' || nullif(btrim(p.city), ''), '') || ' · score ' || p.score,
      'task', left('Review prospect ' || p.company || ': add as a lead or dismiss', 200),
      'why', coalesce(nullif(btrim(p.reason), ''), nullif(btrim(p.signal), ''), 'Scored ' || p.score || ' and not reviewed yet.'),
      'owner_id', NULL, 'link', '/dashboard/discovery', 'due_in_days', 2)
    ORDER BY p.score DESC), '[]'::jsonb),
    0::numeric,
    planning.n_of(count(*), 'strong prospect to review', 'strong prospects to review'),
    'Prospects scored 60 or more that nobody has added or dismissed, best first (at most 15). Approving adds a to-do per prospect; nothing is sent.'
  FROM p;
$$;

DO $do$
DECLARE k text;
BEGIN
  FOREACH k IN ARRAY ARRAY['receipt_chase', 'partner_queue', 'prospect_review'] LOOP
    EXECUTE format('CREATE OR REPLACE FUNCTION planning.%I(p_tenant uuid, p_proposal uuid) RETURNS jsonb '
      'LANGUAGE sql SECURITY DEFINER SET search_path TO '''' AS $b$SELECT planning.act_assigned(p_tenant, p_proposal, %L)$b$',
      'approve_' || k, k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid, uuid) FROM PUBLIC, anon, authenticated', 'approve_' || k);
    EXECUTE format('REVOKE ALL ON FUNCTION planning.%I(uuid) FROM PUBLIC, anon, authenticated', 'scan_' || k);
  END LOOP;
END $do$;

INSERT INTO planning.agent_registry (key, module, name) VALUES
  ('receipt_chase', 'Spend', 'Card spend without receipts'),
  ('partner_queue', 'Partners', 'Partner leads and fund requests waiting'),
  ('prospect_review', 'Discovery', 'Strong prospects to review')
ON CONFLICT (key) DO NOTHING;

DO $do$
BEGIN
  IF NOT ('receipt_chase' = ANY (planning.auto_act_agents())) THEN
    EXECUTE format('CREATE OR REPLACE FUNCTION planning.auto_act_agents() RETURNS text[] LANGUAGE sql IMMUTABLE '
      'SET search_path TO '''' AS $f$ SELECT %L::text[] $f$',
      planning.auto_act_agents() || ARRAY['receipt_chase', 'partner_queue', 'prospect_review']);
  END IF;
END $do$;

-- 2. The 27 AI staff ----------------------------------------------------------------
CREATE TABLE IF NOT EXISTS planning.ai_staff (
  key   text PRIMARY KEY,
  ord   int NOT NULL,
  title text NOT NULL,
  job   text NOT NULL,
  link  text NOT NULL
);
ALTER TABLE planning.ai_staff ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.ai_staff FROM PUBLIC, anon, authenticated;

INSERT INTO planning.ai_staff (key, ord, title, job, link) VALUES
  ('accounting', 1, 'AI accountant', 'Collections, bank lines, bills, accruals, month-end close and tax preparation', '/dashboard/accounting'),
  ('crm', 2, 'AI sales rep', 'New leads, quiet deals, quotes, renewals and delivered-not-invoiced work', '/dashboard/crm'),
  ('hr', 3, 'AI HR officer', 'Leave, onboarding, certificates, public holidays and pay run checks', '/dashboard/hr'),
  ('inventory', 4, 'AI stock controller', 'Low stock, late deliveries, cycle counts, expiring lots and shipping', '/dashboard/inventory'),
  ('commerce', 5, 'AI shop manager', 'Orders to ship, abandoned carts and markdowns', '/dashboard/shop'),
  ('mfg', 6, 'AI production planner', 'Production at risk, material shortages and reschedules', '/dashboard/manufacturing'),
  ('field', 7, 'AI dispatcher', 'Unassigned and slipping field jobs', '/dashboard/field'),
  ('scheduler', 8, 'AI booking coordinator', 'Booking follow-ups', '/dashboard/scheduler'),
  ('projects', 9, 'AI project coordinator', 'Timesheets, RFIs, change orders and project budgets', '/dashboard/projects'),
  ('grc', 10, 'AI compliance officer', 'Overdue governance tasks, policy reviews and access risks', '/dashboard/governance'),
  ('learning', 11, 'AI training coordinator', 'Training gaps', '/dashboard/hr'),
  ('marketing', 12, 'AI marketing assistant', 'Campaign drafts and delivery problems', '/dashboard/marketing'),
  ('revenue', 13, 'AI contracts and billing clerk', 'Contract duties and approvals, subscriptions at risk and failed payments', '/dashboard/subscriptions'),
  ('procure', 14, 'AI buyer', 'Purchase requests, draft purchase orders, reorders and requests for quotes', '/dashboard/inventory/requests'),
  ('planning', 15, 'AI budget analyst', 'Budget overruns and next year''s budget', '/dashboard/finance'),
  ('market', 16, 'AI partner manager', 'Partner leads not answered and marketing fund requests and claims', '/dashboard/partners'),
  ('chat', 17, 'AI support agent', 'Chats waiting, tickets past their deadline and ticket triage', '/dashboard/chat'),
  ('comp', 18, 'AI pay analyst', 'Pay outside its band', '/dashboard/compensation'),
  ('spend', 19, 'AI expense controller', 'Trips and spend requests, and card spend without receipts', '/dashboard/spend'),
  ('docs', 20, 'AI document clerk', 'Unsigned documents', '/dashboard/docs'),
  ('treasury', 21, 'AI treasurer', 'Cash watch, spare cash, currency exposure and payment runs', '/dashboard/finance'),
  ('analytics', 22, 'AI data steward', 'Data quality fix list', '/dashboard/analytics'),
  ('social', 23, 'AI social media manager', 'Unanswered messages, reply drafts and the next post', '/dashboard/social'),
  ('discovery', 24, 'AI prospect researcher', 'Strong prospects to add or dismiss', '/dashboard/discovery'),
  ('workforce', 25, 'AI workforce coordinator', 'Contractor end dates', '/dashboard/workforce'),
  ('iot', 26, 'AI device monitor', 'Device problems', '/dashboard/iot'),
  ('einvoice', 27, 'AI e-invoicing clerk', 'Rejected e-invoices, resubmits and mandate checks', '/dashboard/accounting')
ON CONFLICT (key) DO UPDATE SET ord = excluded.ord, title = excluded.title, job = excluded.job, link = excluded.link;

ALTER TABLE planning.agent_staff ADD COLUMN IF NOT EXISTS staff text REFERENCES planning.ai_staff(key);

INSERT INTO planning.agent_staff (agent, role, prep_min, done_min) VALUES
  ('receipt_chase', 'bookkeeper', 3, 5), ('partner_queue', 'sales', 4, 8), ('prospect_review', 'sales', 4, 8)
ON CONFLICT (agent) DO NOTHING;

-- Registry agents by module, then built-in agents and the exceptions by name
UPDATE planning.agent_staff s SET staff = CASE r.module
    WHEN 'Accounting' THEN 'accounting' WHEN 'Tax' THEN 'accounting' WHEN 'Sales' THEN 'crm' WHEN 'HR' THEN 'hr'
    WHEN 'Inventory' THEN 'inventory' WHEN 'Shop' THEN 'commerce' WHEN 'Manufacturing' THEN 'mfg'
    WHEN 'Field service' THEN 'field' WHEN 'Scheduler' THEN 'scheduler' WHEN 'Projects' THEN 'projects'
    WHEN 'Governance' THEN 'grc' WHEN 'Access' THEN 'grc' WHEN 'Learning' THEN 'learning' WHEN 'Marketing' THEN 'marketing'
    WHEN 'Contracts' THEN 'revenue' WHEN 'Subscriptions' THEN 'revenue' WHEN 'Purchasing' THEN 'procure'
    WHEN 'Partners' THEN 'market' WHEN 'Support' THEN 'chat' WHEN 'Compensation' THEN 'comp'
    WHEN 'Spend' THEN 'spend' WHEN 'Travel' THEN 'spend' WHEN 'Documents' THEN 'docs' WHEN 'Finance' THEN 'treasury'
    WHEN 'Data quality' THEN 'analytics' WHEN 'Social' THEN 'social' WHEN 'Discovery' THEN 'discovery'
    WHEN 'Workforce' THEN 'workforce' WHEN 'IoT' THEN 'iot' WHEN 'E-invoicing' THEN 'einvoice' END
FROM planning.agent_registry r WHERE r.key = s.agent;

UPDATE planning.agent_staff s SET staff = m.staff FROM (VALUES
  ('collections', 'accounting'), ('close', 'accounting'), ('banking', 'accounting'), ('bills', 'accounting'),
  ('credit', 'accounting'), ('billcheck', 'accounting'), ('prepay', 'accounting'), ('payready', 'accounting'),
  ('margin', 'accounting'), ('expenses', 'hr'), ('payroll', 'hr'),
  ('renewals', 'crm'), ('quotes', 'crm'), ('winback', 'crm'), ('triage', 'chat'),
  ('stock', 'inventory'), ('chase', 'inventory'), ('season', 'inventory'), ('ship', 'inventory'),
  ('markdown', 'commerce'), ('purchasing', 'procure'), ('cash', 'treasury'), ('cashwatch', 'treasury'),
  ('budget_draft_next_year', 'planning'), ('budget_overrun', 'planning'), ('payment_run_prep', 'treasury')
) m(agent, staff) WHERE s.agent = m.agent;

-- 3. The report: all 27 staff, their agents, and the time they saved ------------------
CREATE OR REPLACE FUNCTION planning.ai_staff_report(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_from date := coalesce(p_from, date_trunc('month', current_date)::date);
        v_to date := coalesce(p_to, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_to < v_from OR v_to - v_from > 400 THEN RAISE EXCEPTION 'Choose a range of up to 400 days'; END IF;
  RETURN (
    WITH r AS (SELECT * FROM planning.hours_saved_rows(p_tenant, v_from, v_to)),
    a AS (
      SELECT s.staff, s.agent, coalesce(g.name, initcap(replace(s.agent, '_', ' '))) AS name,
        coalesce((SELECT st.enabled FROM planning.agent_setting(p_tenant, s.agent) st), true) AS enabled,
        coalesce(sum(r.prepared + r.finished), 0) AS tasks, coalesce(sum(r.finished), 0) AS finished,
        coalesce(sum(r.minutes), 0) AS minutes
      FROM planning.agent_staff s
      LEFT JOIN planning.agent_registry g ON g.key = s.agent
      LEFT JOIN r ON r.agent = s.agent
      WHERE s.staff IS NOT NULL
      GROUP BY s.staff, s.agent, g.name
    )
    SELECT jsonb_build_object('from', v_from, 'to', v_to, 'estimate', true,
      'hours', round(coalesce((SELECT sum(minutes) FROM a), 0) / 60.0, 1),
      'staff', jsonb_agg(jsonb_build_object(
        'key', f.key, 'title', f.title, 'job', f.job, 'link', f.link,
        'agents', (SELECT count(*) FROM a WHERE a.staff = f.key),
        'working', (SELECT count(*) FROM a WHERE a.staff = f.key AND a.enabled),
        'tasks', (SELECT coalesce(sum(a.tasks), 0) FROM a WHERE a.staff = f.key),
        'finished', (SELECT coalesce(sum(a.finished), 0) FROM a WHERE a.staff = f.key),
        'hours', round((SELECT coalesce(sum(a.minutes), 0) FROM a WHERE a.staff = f.key) / 60.0, 1),
        'duties', (SELECT jsonb_agg(jsonb_build_object('agent', a.agent, 'name', a.name, 'on', a.enabled, 'tasks', a.tasks)
                    ORDER BY a.minutes DESC, a.name) FROM a WHERE a.staff = f.key))
        ORDER BY f.ord))
    FROM planning.ai_staff f);
END $$;

REVOKE ALL ON FUNCTION planning.ai_staff_report(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.ai_staff_report(uuid, date, date) TO authenticated;
