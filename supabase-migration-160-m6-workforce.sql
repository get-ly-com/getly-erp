-- Migration 160: the AI workforce (Mission 6)
-- Seven specialised agents (CFO, sales ops, support, inventory, HR, tax/compliance, CEO) that read
-- the company's own data with plain SQL and only ever create proposals, drafts and reminders.
-- Anything that changes a record goes through a human: either the Brain approval path
-- (brain.add_proposal + its action catalogue) or core.ai_decide_output, which runs the existing
-- module function as the approving person, so that module's own permission checks apply.
-- Builds alongside the Brain autonomy work (brain.*, planning.run_agent); it does not change it.
-- Additive only.

-- ---------------------------------------------------------------------------
-- Registry: what each agent is for, what it reads, which functions it may call
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.ai_agents (
  code TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  responsibility TEXT NOT NULL,
  data_scope TEXT[] NOT NULL DEFAULT '{}',
  tools TEXT[] NOT NULL DEFAULT '{}',
  approval_rule TEXT NOT NULL,
  cadence TEXT NOT NULL CHECK (cadence IN ('daily', 'weekly')),
  run_order INT NOT NULL,
  category TEXT NOT NULL CHECK (category IN ('cash', 'sales', 'stock', 'people', 'marketing', 'operations', 'risk'))
);
ALTER TABLE core.ai_agents ENABLE ROW LEVEL SECURITY;

INSERT INTO core.ai_agents (code, name, responsibility, data_scope, tools, approval_rule, cadence, run_order, category) VALUES
('cfo', 'CFO agent',
 'Checks the two-week cash outlook each week, flags customers whose overdue balance is a risk, and raises unusual entries and margin drops.',
 ARRAY['accounting.journal_lines', 'accounting.invoices', 'accounting.bills', 'accounting.customers', 'accounting.anomaly_findings'],
 ARRAY['accounting.run_anomaly_scan', 'brain.agent_stopped'],
 'Only makes proposals with the numbers behind them. It never posts, pays or sends anything.', 'weekly', 10, 'cash'),
('sales_ops', 'Sales ops agent',
 'Finds deals that have gone quiet, quotes about to expire and contacts with open deals who aren''t in any sequence.',
 ARRAY['crm.deals', 'crm.stages', 'crm.activities', 'crm.quotes', 'crm.sequences', 'crm.sequence_enrollments', 'crm.contacts'],
 ARRAY['core.next_actions', 'brain.add_proposal (create_follow_up)', 'crm.enroll_in_sequence (only after a person approves)'],
 'Follow-up tasks go to Brain for approval. Adding someone to a sequence only happens when a person approves it here.', 'daily', 20, 'sales'),
('support', 'Support agent',
 'Finds tickets with no reply yet and tickets past their SLA, writes a draft reply and suggests who should take unassigned ones.',
 ARRAY['chat.tickets', 'public.tenant_members'],
 ARRAY['chat.save_ticket (assignment, only after a person approves)'],
 'Replies are drafts and are never sent. Assignment only happens when a person approves it.', 'daily', 30, 'operations'),
('inventory', 'Inventory agent',
 'Finds items below their reorder level and lots close to expiry, and drafts purchase orders for them.',
 ARRAY['inventory.items', 'inventory.stock_levels', 'inventory.lots'],
 ARRAY['inventory.reorder_suggestions', 'brain.add_proposal (create_draft_reorder)'],
 'Purchase orders are only drafted after Brain approval, and are never placed. Someone still sends them.', 'daily', 40, 'stock'),
('hr', 'HR agent',
 'Spots leave that clashes within a team, certificates about to expire and onboarding or offboarding steps that are due.',
 ARRAY['hr.leave_requests', 'hr.employees', 'learning.certificates', 'hr.employee_tasks', 'hr.offboardings'],
 ARRAY[]::text[],
 'Reminders only. Nothing is approved, changed or sent.', 'daily', 50, 'people'),
('tax', 'Tax and compliance agent',
 'Reminds you of tax and filing dates, privacy request deadlines and loose ends to clear before a filing.',
 ARRAY['grc.key_dates', 'grc.dsar_requests', 'accounting.bank_lines', 'accounting.bills', 'accounting.invoices'],
 ARRAY[]::text[],
 'Reminders only. Nothing is filed or changed.', 'daily', 60, 'risk'),
('ceo', 'CEO agent',
 'Reads the business pulse and what the other agents found today, and writes one short daily brief.',
 ARRAY['core.business_pulse', 'core.ai_agent_outputs', 'core.ai_agent_runs'],
 ARRAY['core.business_pulse'],
 'Writes the brief only. It makes no proposals of its own.', 'daily', 99, 'operations')
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, responsibility = EXCLUDED.responsibility, data_scope = EXCLUDED.data_scope,
  tools = EXCLUDED.tools, approval_rule = EXCLUDED.approval_rule, cadence = EXCLUDED.cadence, run_order = EXCLUDED.run_order,
  category = EXCLUDED.category;

-- Per company limits (autonomy: agents here can never act on their own, so the modes are off and suggest)
CREATE TABLE IF NOT EXISTS core.ai_agent_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL REFERENCES core.ai_agents(code),
  mode TEXT NOT NULL DEFAULT 'suggest' CHECK (mode IN ('off', 'suggest')),
  paused BOOLEAN NOT NULL DEFAULT false,
  max_per_run INT NOT NULL DEFAULT 8 CHECK (max_per_run BETWEEN 1 AND 25),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, agent)
);
ALTER TABLE core.ai_agent_settings ENABLE ROW LEVEL SECURITY;

-- Scheduling switch per company, with the owner/admin the schedule runs as
CREATE TABLE IF NOT EXISTS core.ai_workforce (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheduled BOOLEAN NOT NULL DEFAULT false,
  run_as UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE core.ai_workforce ENABLE ROW LEVEL SECURITY;

-- Run log
CREATE TABLE IF NOT EXISTS core.ai_agent_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL REFERENCES core.ai_agents(code),
  trigger TEXT NOT NULL CHECK (trigger IN ('manual', 'schedule')),
  run_by UUID,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'done', 'skipped', 'failed')),
  inputs JSONB NOT NULL DEFAULT '{}',
  made INT NOT NULL DEFAULT 0,
  sent_to_brain INT NOT NULL DEFAULT 0,
  duplicates INT NOT NULL DEFAULT 0,
  capped INT NOT NULL DEFAULT 0,
  errors JSONB NOT NULL DEFAULT '[]',
  message TEXT,
  ms INT
);
CREATE INDEX IF NOT EXISTS ai_agent_runs_tenant_idx ON core.ai_agent_runs (tenant_id, agent, started_at DESC);
ALTER TABLE core.ai_agent_runs ENABLE ROW LEVEL SECURITY;

-- What agents produce
CREATE TABLE IF NOT EXISTS core.ai_agent_outputs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL REFERENCES core.ai_agents(code),
  run_id UUID REFERENCES core.ai_agent_runs(id) ON DELETE SET NULL,
  kind TEXT NOT NULL CHECK (kind IN ('proposal', 'draft', 'reminder')),
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  body TEXT CHECK (length(body) <= 4000),
  evidence JSONB NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(evidence) = 'array'),
  value NUMERIC,
  currency TEXT,
  ref_type TEXT,
  ref_id UUID,
  link TEXT,
  action JSONB,
  brain_proposal_id UUID,
  dedupe_key TEXT NOT NULL CHECK (length(dedupe_key) <= 200),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'accepted', 'dismissed', 'expired', 'failed')),
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  decision_note TEXT CHECK (length(decision_note) <= 1000),
  result JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS ai_agent_outputs_open_key ON core.ai_agent_outputs (tenant_id, dedupe_key) WHERE status = 'open';
CREATE INDEX IF NOT EXISTS ai_agent_outputs_tenant_idx ON core.ai_agent_outputs (tenant_id, agent, created_at DESC);
ALTER TABLE core.ai_agent_outputs ENABLE ROW LEVEL SECURITY;

-- The CEO agent's daily brief
CREATE TABLE IF NOT EXISTS core.ai_ceo_briefs (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  brief_date DATE NOT NULL,
  headline TEXT NOT NULL,
  points JSONB NOT NULL DEFAULT '[]',
  pulse JSONB,
  run_id UUID REFERENCES core.ai_agent_runs(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, brief_date)
);
ALTER TABLE core.ai_ceo_briefs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON core.ai_agents, core.ai_agent_settings, core.ai_workforce, core.ai_agent_runs, core.ai_agent_outputs, core.ai_ceo_briefs FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers (internal: no grants)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.ai_role(p_tenant UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
$$;

-- Records one output. Returns 'made', 'brain', 'duplicate' or 'capped'.
CREATE OR REPLACE FUNCTION core.ai_emit(p_tenant UUID, p_agent TEXT, p_run UUID, p_kind TEXT, p_title TEXT, p_body TEXT,
  p_evidence JSONB, p_value NUMERIC, p_ref_type TEXT, p_ref_id UUID, p_link TEXT, p_action JSONB, p_dedupe TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_key TEXT := left(p_agent || ':' || p_dedupe, 200);
  v_cap INT;
  v_done INT;
  v_brain JSON;
  v_brain_id UUID;
  v_cat TEXT;
BEGIN
  -- Same thing still open, or turned down in the last 14 days: don't raise it again
  IF EXISTS (SELECT 1 FROM core.ai_agent_outputs o WHERE o.tenant_id = p_tenant AND o.dedupe_key = v_key
      AND (o.status = 'open' OR (o.status = 'dismissed' AND o.decided_at > now() - interval '14 days'))) THEN
    UPDATE core.ai_agent_runs SET duplicates = duplicates + 1 WHERE id = p_run;
    RETURN 'duplicate';
  END IF;
  SELECT coalesce((SELECT s.max_per_run FROM core.ai_agent_settings s WHERE s.tenant_id = p_tenant AND s.agent = p_agent), 8) INTO v_cap;
  SELECT made INTO v_done FROM core.ai_agent_runs WHERE id = p_run;
  IF v_done >= v_cap THEN
    UPDATE core.ai_agent_runs SET capped = capped + 1 WHERE id = p_run;
    RETURN 'capped';
  END IF;

  IF p_action IS NOT NULL THEN
    SELECT category INTO v_cat FROM core.ai_agents WHERE code = p_agent;
    v_brain := brain.add_proposal(p_tenant, jsonb_build_object(
      'title', left(p_title, 200), 'category', v_cat, 'summary', left(coalesce(p_body, ''), 2000),
      'evidence', coalesce(p_evidence, '[]'), 'actions', jsonb_build_array(p_action), 'effort', 'S',
      'source', 'workforce:' || p_agent, 'dedupe_key', 'wf:' || v_key,
      'expected_impact', CASE WHEN p_value IS NOT NULL THEN jsonb_build_object('amount', p_value, 'currency', accounting.base_currency(p_tenant)) ELSE '{}'::jsonb END));
    IF (v_brain->>'created')::boolean THEN
      v_brain_id := (v_brain->>'id')::uuid;
    ELSE
      -- Brain already has it, or its inbox is full: keep it here as a plain proposal, without the action
      UPDATE core.ai_agent_runs SET errors = errors || jsonb_build_array(jsonb_build_object('title', p_title, 'brain', v_brain->>'reason'))
        WHERE id = p_run;
      IF v_brain->>'reason' = 'duplicate' THEN
        UPDATE core.ai_agent_runs SET duplicates = duplicates + 1 WHERE id = p_run;
        RETURN 'duplicate';
      END IF;
    END IF;
  END IF;

  INSERT INTO core.ai_agent_outputs (tenant_id, agent, run_id, kind, title, body, evidence, value, currency, ref_type, ref_id, link,
      action, brain_proposal_id, dedupe_key)
    VALUES (p_tenant, p_agent, p_run, p_kind, left(p_title, 200), left(p_body, 4000), coalesce(p_evidence, '[]'), round(p_value, 2),
      CASE WHEN p_value IS NOT NULL THEN accounting.base_currency(p_tenant) END, p_ref_type, p_ref_id, p_link,
      CASE WHEN v_brain_id IS NULL THEN p_action END, v_brain_id, v_key);
  UPDATE core.ai_agent_runs SET made = made + 1, sent_to_brain = sent_to_brain + CASE WHEN v_brain_id IS NULL THEN 0 ELSE 1 END WHERE id = p_run;
  RETURN CASE WHEN v_brain_id IS NULL THEN 'made' ELSE 'brain' END;
END;
$$;

-- Keeps outputs that went to Brain in step with what was decided there
CREATE OR REPLACE FUNCTION core.ai_sync_brain(p_tenant UUID)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  UPDATE core.ai_agent_outputs o SET
    status = CASE WHEN b.status IN ('approved', 'executing', 'done') THEN 'accepted' WHEN b.status = 'failed' THEN 'failed'
                  WHEN b.status = 'rejected' THEN 'dismissed' ELSE 'expired' END,
    decided_by = b.decided_by, decided_at = coalesce(b.decided_at, now()), result = jsonb_build_object('brain_status', b.status, 'summary', b.result_summary)
  FROM brain.proposals b
  WHERE o.tenant_id = p_tenant AND o.status = 'open' AND b.id = o.brain_proposal_id
    AND b.status IN ('approved', 'executing', 'done', 'failed', 'rejected', 'expired');
  UPDATE core.ai_agent_outputs SET status = 'expired'
  WHERE tenant_id = p_tenant AND status = 'open' AND created_at < now() - interval '21 days';
$$;

-- ---------------------------------------------------------------------------
-- The agents. Each returns the counts it looked at.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.ai_agent_cfo(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  v_cash NUMERIC; v_ar14 NUMERIC; v_ap14 NUMERIC; v_ap_late NUMERIC; v_proj NUMERIC;
  v_rev_now NUMERIC; v_exp_now NUMERIC; v_rev_then NUMERIC; v_exp_then NUMERIC;
  v_m_now NUMERIC; v_m_then NUMERIC;
  v_day INT := extract(day FROM current_date)::int;
  v_month DATE := date_trunc('month', current_date)::date;
  v_last DATE := (date_trunc('month', current_date) - interval '1 month')::date;
  v_risk INT := 0; v_anom INT := 0; v_scan TEXT;
  r RECORD;
BEGIN
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_cash
    FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id WHERE l.tenant_id = p_tenant AND a.is_cash;
  SELECT coalesce(sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)), 0) INTO v_ar14
    FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date <= current_date + 14;
  SELECT coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date <= current_date + 14), 0),
         coalesce(sum(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0)) FILTER (WHERE b.due_date < current_date), 0)
    INTO v_ap14, v_ap_late
    FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial');
  -- Prudent outlook: only half of what customers owe is assumed to arrive in two weeks
  v_proj := v_cash + v_ar14 * 0.5 - v_ap14;

  IF v_proj < 0 OR (v_ap14 > 0 AND v_proj < v_ap14 * 0.25) THEN
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
      'Cash could run tight in the next two weeks',
      'Cash today plus half of what customers owe in the next 14 days, minus bills due in that time, leaves about '
        || to_char(round(v_proj), 'FM999G999G999G990') || ' ' || base || '. Chase the biggest overdue invoices and agree dates for the bills that can wait.',
      jsonb_build_array(
        jsonb_build_object('fact', 'Cash in the bank', 'number', round(v_cash, 2), 'source', 'Ledger'),
        jsonb_build_object('fact', 'Customers owe, due in 14 days or overdue', 'number', round(v_ar14, 2), 'source', 'Invoices'),
        jsonb_build_object('fact', 'Bills due in 14 days or overdue', 'number', round(v_ap14, 2), 'source', 'Bills'),
        jsonb_build_object('fact', 'Two-week outlook', 'number', round(v_proj, 2), 'source', 'Workforce')),
      v_ap14, NULL, NULL, '/saas/finance', NULL, 'cash-outlook:' || to_char(current_date, 'IYYY-IW'));
  END IF;

  -- Customers whose overdue balance is a risk: over 30 days late, biggest first
  FOR r IN
    SELECT i.customer_id, coalesce(c.name, max(i.customer_name)) AS name, count(*) AS n,
      sum(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0)) AS owed, max(current_date - i.due_date) AS days
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 30
      AND i.amount - i.amount_paid - i.amount_credited > 0
    GROUP BY i.customer_id, c.name ORDER BY 4 DESC LIMIT 5
  LOOP
    v_risk := v_risk + 1;
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
      left(coalesce(r.name, 'A customer') || ' is ' || r.days || ' days late on ' || to_char(round(r.owed), 'FM999G999G990') || ' ' || base, 200),
      'This balance is past 30 days. Call them, agree a payment date, and think about holding new orders until it is paid. The collections agent handles the reminder emails.',
      jsonb_build_array(jsonb_build_object('fact', 'Overdue invoices', 'number', r.n, 'source', 'Invoices'),
        jsonb_build_object('fact', 'Owed', 'number', round(r.owed, 2), 'source', 'Invoices'),
        jsonb_build_object('fact', 'Oldest, days late', 'number', r.days, 'source', 'Invoices')),
      r.owed, 'customer', r.customer_id, '/saas/accounting/receivables', NULL, 'ar-risk:' || coalesce(r.customer_id::text, r.name));
  END LOOP;

  -- Margin this month against the same days last month
  SELECT
    coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_month THEN l.credit - l.debit END), 0),
    coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_month THEN l.debit - l.credit END), 0),
    coalesce(sum(CASE WHEN a.type = 'revenue' AND e.entry_date >= v_last AND e.entry_date < v_last + v_day THEN l.credit - l.debit END), 0),
    coalesce(sum(CASE WHEN a.type = 'expense' AND e.entry_date >= v_last AND e.entry_date < v_last + v_day THEN l.debit - l.credit END), 0)
    INTO v_rev_now, v_exp_now, v_rev_then, v_exp_then
  FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id JOIN accounting.journal_entries e ON e.id = l.entry_id
  WHERE l.tenant_id = p_tenant AND e.entry_date >= v_last;
  IF v_rev_now > 0 AND v_rev_then > 0 THEN
    v_m_now := round(100 * (v_rev_now - v_exp_now) / v_rev_now, 1);
    v_m_then := round(100 * (v_rev_then - v_exp_then) / v_rev_then, 1);
    IF v_m_then - v_m_now >= 10 THEN
      PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'proposal',
        CASE WHEN v_m_now < 0 THEN 'Costs are running ahead of sales this month'
             ELSE 'Margin is down ' || round(v_m_then - v_m_now) || ' points on last month' END,
        CASE WHEN v_m_now < 0 THEN 'So far this month costs are ' || to_char(round(v_exp_now), 'FM999G999G990') || ' against sales of ' || to_char(round(v_rev_now), 'FM999G999G990')
               || ', while by the same day last month you kept ' || v_m_then || '% of sales. Look at the biggest new costs in the profit and loss report.'
             ELSE 'So far this month you keep ' || v_m_now || '% of sales after costs, against ' || v_m_then || '% by the same day last month. Look at the biggest new costs in the profit and loss report.' END,
        jsonb_build_array(jsonb_build_object('fact', 'Margin this month', 'number', v_m_now, 'source', 'Ledger'),
          jsonb_build_object('fact', 'Margin same days last month', 'number', v_m_then, 'source', 'Ledger'),
          jsonb_build_object('fact', 'Costs this month', 'number', round(v_exp_now, 2), 'source', 'Ledger')),
        v_exp_now - v_exp_then, NULL, NULL, '/saas/accounting/reports', NULL, 'margin:' || to_char(current_date, 'YYYY-MM'));
    END IF;
  END IF;

  -- Unusual entries: refresh the anomaly scan if it is older than a week, then raise new high and medium findings
  IF NOT EXISTS (SELECT 1 FROM accounting.anomaly_runs ar WHERE ar.tenant_id = p_tenant AND ar.started_at > now() - interval '7 days') THEN
    BEGIN
      PERFORM accounting.run_anomaly_scan(p_tenant, current_date - 90, current_date);
      v_scan := 'ran';
    EXCEPTION WHEN OTHERS THEN
      v_scan := SQLERRM;
      UPDATE core.ai_agent_runs SET errors = errors || jsonb_build_array(jsonb_build_object('step', 'anomaly scan', 'error', SQLERRM)) WHERE id = p_run;
    END;
  ELSE
    v_scan := 'recent';
  END IF;
  FOR r IN
    SELECT f.* FROM accounting.anomaly_findings f
    WHERE f.tenant_id = p_tenant AND f.status = 'new' AND f.severity IN ('high', 'medium')
    ORDER BY (f.severity = 'high') DESC, f.score DESC LIMIT 5
  LOOP
    v_anom := v_anom + 1;
    PERFORM core.ai_emit(p_tenant, 'cfo', p_run, 'reminder',
      left('Check: ' || r.title || coalesce(', ' || to_char(r.amount, 'FM999G999G990D00'), '') || coalesce(' on ' || to_char(r.record_date, 'FMDD Mon'), ''), 200), r.reason,
      jsonb_build_array(jsonb_build_object('fact', 'Score out of 100', 'number', r.score, 'source', 'Anomaly scan'),
        jsonb_build_object('fact', 'Amount', 'number', r.amount, 'source', r.record_type)),
      r.amount, r.record_type, r.record_id, '/saas/accounting/anomalies', NULL, 'anomaly:' || r.id);
  END LOOP;

  RETURN jsonb_build_object('cash', round(v_cash, 2), 'receivable_14d', round(v_ar14, 2), 'payable_14d', round(v_ap14, 2),
    'payable_late', round(v_ap_late, 2), 'outlook_14d', round(v_proj, 2), 'customers_at_risk', v_risk,
    'margin_now', v_m_now, 'margin_then', v_m_then, 'anomalies', v_anom, 'anomaly_scan', v_scan);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_sales_ops(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD; v_stalled INT := 0; v_quotes INT := 0; v_enrol INT := 0; v_open INT; v_seq UUID; v_seq_name TEXT; v_hint TEXT;
BEGIN
  SELECT count(*) INTO v_open FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id WHERE d.tenant_id = p_tenant AND s.kind = 'open';

  -- Deals that have sat in the same stage too long with nothing planned
  FOR r IN
    SELECT d.id, d.title, d.value, d.contact_id, s.name AS stage,
      current_date - coalesce(d.stage_changed_at, d.updated_at, d.created_at)::date AS idle, coalesce(s.rot_days, 14) AS limit_days
    FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
    WHERE d.tenant_id = p_tenant AND s.kind = 'open'
      AND coalesce(d.stage_changed_at, d.updated_at, d.created_at) < now() - make_interval(days => coalesce(s.rot_days, 14))
      AND NOT EXISTS (SELECT 1 FROM crm.activities a WHERE a.deal_id = d.id AND a.done_at IS NULL)
    ORDER BY d.value DESC NULLS LAST LIMIT 10
  LOOP
    v_stalled := v_stalled + 1;
    SELECT string_agg(x->>'title', '; ') INTO v_hint FROM jsonb_array_elements(CASE WHEN r.contact_id IS NOT NULL THEN core.next_actions(p_tenant, 'contact', r.contact_id) END) x;
    PERFORM core.ai_emit(p_tenant, 'sales_ops', p_run, 'proposal',
      left('Follow up on ' || r.title, 200),
      'This deal has been in ' || r.stage || ' for ' || r.idle || ' days with nothing planned.' || coalesce(' Also worth doing: ' || v_hint || '.', ''),
      jsonb_build_array(jsonb_build_object('fact', 'Days in this stage', 'number', r.idle, 'source', 'CRM'),
        jsonb_build_object('fact', 'Stage limit, days', 'number', r.limit_days, 'source', 'CRM'),
        jsonb_build_object('fact', 'Deal value', 'number', r.value, 'source', 'CRM')),
      r.value, 'deal', r.id, '/saas/crm/deal/' || r.id,
      jsonb_build_object('type', 'create_follow_up', 'label', 'Add a follow-up task',
        'params', jsonb_build_object('target_type', 'deal', 'target_id', r.id, 'subject', left('Check in on ' || r.title, 200), 'due_in_days', 1, 'kind', 'call')),
      'stalled:' || r.id);
  END LOOP;

  -- Sent quotes that expire in the next 7 days
  FOR r IN
    SELECT q.id, q.quote_number, q.total, q.valid_until, q.deal_id, q.contact_id, coalesce(ct.name, 'the customer') AS who
    FROM crm.quotes q LEFT JOIN crm.contacts ct ON ct.id = q.contact_id
    WHERE q.tenant_id = p_tenant AND q.status = 'sent' AND q.valid_until BETWEEN current_date AND current_date + 7
    ORDER BY q.valid_until LIMIT 10
  LOOP
    v_quotes := v_quotes + 1;
    PERFORM core.ai_emit(p_tenant, 'sales_ops', p_run, CASE WHEN coalesce(r.deal_id, r.contact_id) IS NULL THEN 'reminder' ELSE 'proposal' END,
      left('Quote ' || r.quote_number || ' expires ' || CASE WHEN r.valid_until = current_date THEN 'today' ELSE 'on ' || to_char(r.valid_until, 'FMDD Mon') END, 200),
      'Ask ' || r.who || ' if they have any questions before the quote runs out, or send a fresh one.',
      jsonb_build_array(jsonb_build_object('fact', 'Quote total', 'number', r.total, 'source', 'Quotes'),
        jsonb_build_object('fact', 'Days left', 'number', r.valid_until - current_date, 'source', 'Quotes')),
      r.total, 'quote', r.id, '/saas/crm/quotes',
      CASE WHEN coalesce(r.deal_id, r.contact_id) IS NOT NULL THEN jsonb_build_object('type', 'create_follow_up', 'label', 'Add a follow-up task',
        'params', jsonb_build_object('target_type', CASE WHEN r.deal_id IS NOT NULL THEN 'deal' ELSE 'contact' END,
          'target_id', coalesce(r.deal_id, r.contact_id), 'subject', left('Quote ' || r.quote_number || ' runs out soon', 200), 'due_in_days', 0, 'kind', 'task')) END,
      'quote:' || r.id);
  END LOOP;

  -- Contacts on open deals who aren't in any sequence: suggest the most used active sequence
  SELECT s.id, s.name INTO v_seq, v_seq_name FROM crm.sequences s
    WHERE s.tenant_id = p_tenant AND s.active
    ORDER BY (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id) DESC, s.created_at LIMIT 1;
  IF v_seq IS NOT NULL THEN
    FOR r IN
      SELECT DISTINCT ON (ct.id) ct.id, ct.name, d.title, d.value
      FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id JOIN crm.contacts ct ON ct.id = d.contact_id
      WHERE d.tenant_id = p_tenant AND s.kind = 'open' AND nullif(btrim(ct.email), '') IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM crm.sequence_enrollments e WHERE e.contact_id = ct.id AND e.status IN ('active', 'paused'))
      ORDER BY ct.id, d.value DESC NULLS LAST LIMIT 10
    LOOP
      v_enrol := v_enrol + 1;
      PERFORM core.ai_emit(p_tenant, 'sales_ops', p_run, 'proposal',
        left('Add ' || coalesce(r.name, 'a contact') || ' to “' || v_seq_name || '”', 200),
        'They are on the open deal “' || r.title || '” but aren''t getting any follow-up emails. Approving adds them to the sequence; its emails then go out on its own schedule.',
        jsonb_build_array(jsonb_build_object('fact', 'Deal value', 'number', r.value, 'source', 'CRM')),
        r.value, 'contact', r.id, '/saas/crm/contact/' || r.id,
        NULL, 'enrol:' || r.id || ':' || v_seq);
      -- the step to run on approval, stored on the output (not sent to Brain: its catalogue has no sequence step)
      UPDATE core.ai_agent_outputs SET action = jsonb_build_object('type', 'enroll_in_sequence', 'sequence_id', v_seq, 'contact_id', r.id)
        WHERE tenant_id = p_tenant AND dedupe_key = left('sales_ops:enrol:' || r.id || ':' || v_seq, 200) AND status = 'open' AND action IS NULL;
    END LOOP;
  END IF;

  RETURN jsonb_build_object('open_deals', v_open, 'stalled_deals', v_stalled, 'expiring_quotes', v_quotes,
    'contacts_without_sequence', v_enrol, 'sequence', v_seq_name);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_support(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD; v_open INT; v_flagged INT := 0; v_assign INT := 0; v_who UUID; v_who_name TEXT; v_why TEXT;
BEGIN
  SELECT count(*) INTO v_open FROM chat.tickets t WHERE t.tenant_id = p_tenant AND t.status IN ('new', 'in_progress', 'waiting') AND t.merged_into IS NULL;
  FOR r IN
    SELECT t.* FROM chat.tickets t
    WHERE t.tenant_id = p_tenant AND t.status IN ('new', 'in_progress') AND t.merged_into IS NULL AND t.paused_at IS NULL
      AND ((t.first_responded_at IS NULL AND (t.first_response_due_at < now() + interval '1 hour' OR (t.first_response_due_at IS NULL AND t.created_at < now() - interval '24 hours')))
        OR (t.due_at < now() AND t.solved_at IS NULL)
        OR (t.last_customer_at IS NOT NULL AND t.last_customer_at > coalesce(t.last_agent_at, '-infinity') AND t.last_customer_at < now() - interval '24 hours'))
    ORDER BY CASE t.priority WHEN 'urgent' THEN 0 WHEN 'high' THEN 1 WHEN 'normal' THEN 2 ELSE 3 END, coalesce(t.first_response_due_at, t.due_at, t.created_at)
    LIMIT 10
  LOOP
    v_flagged := v_flagged + 1;
    v_why := CASE WHEN r.due_at < now() THEN 'past its resolution time'
                  WHEN r.first_responded_at IS NULL AND r.first_response_due_at < now() THEN 'past its first-reply time'
                  WHEN r.first_responded_at IS NULL AND r.first_response_due_at IS NOT NULL THEN 'due a first reply within the hour'
                  WHEN r.first_responded_at IS NULL THEN 'waiting over a day for a first reply'
                  ELSE 'waiting over a day for our answer' END;
    PERFORM core.ai_emit(p_tenant, 'support', p_run, 'draft',
      left('Reply to #' || r.number || ': ' || r.subject, 200),
      'Hi ' || coalesce(nullif(split_part(btrim(r.customer_name), ' ', 1), ''), 'there') || E',\n\n'
        || 'Thanks for getting in touch about "' || r.subject || '", and sorry for the wait. '
        || 'I''m looking into this now and will come back to you with an update by '
        || to_char(now() + interval '1 day', 'FMDay') || E'.\n\nIf there''s anything you can add in the meantime, just reply here.\n\nBest regards',
      jsonb_build_array(jsonb_build_object('fact', 'Ticket is ' || v_why, 'source', 'Help desk'),
        jsonb_build_object('fact', 'Priority: ' || r.priority, 'source', 'Help desk'),
        jsonb_build_object('fact', 'Hours open', 'number', round(extract(epoch FROM now() - r.created_at) / 3600), 'source', 'Help desk')),
      NULL, 'ticket', r.id, '/saas/chat/tickets/' || r.id, NULL, 'reply:' || r.id || ':' || coalesce(r.last_customer_at, r.created_at)::date);

    IF r.assigned_to IS NULL THEN
      -- The teammate with the fewest open tickets
      SELECT m.user_id, coalesce(u.raw_user_meta_data->>'full_name', u.email) INTO v_who, v_who_name
        FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id
        WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin', 'member')
        ORDER BY (SELECT count(*) FROM chat.tickets t2 WHERE t2.tenant_id = p_tenant AND t2.assigned_to = m.user_id AND t2.status IN ('new', 'in_progress', 'waiting')),
          (m.role = 'owner'), m.user_id LIMIT 1;
      IF v_who IS NOT NULL THEN
        v_assign := v_assign + 1;
        PERFORM core.ai_emit(p_tenant, 'support', p_run, 'proposal',
          left('Give #' || r.number || ' to ' || coalesce(v_who_name, 'a teammate'), 200),
          'Nobody owns this ticket yet. ' || coalesce(v_who_name, 'This teammate') || ' has the fewest open tickets right now.',
          jsonb_build_array(jsonb_build_object('fact', 'Unassigned and ' || v_why, 'source', 'Help desk')),
          NULL, 'ticket', r.id, '/saas/chat/tickets/' || r.id, NULL, 'assign:' || r.id);
        UPDATE core.ai_agent_outputs SET action = jsonb_build_object('type', 'assign_ticket', 'ticket_id', r.id, 'user_id', v_who)
          WHERE tenant_id = p_tenant AND dedupe_key = 'support:assign:' || r.id AND status = 'open' AND action IS NULL;
      END IF;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('open_tickets', v_open, 'needing_reply', v_flagged, 'unassigned', v_assign);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_inventory(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD; v_low INT := 0; v_lines JSONB; v_total NUMERIC; v_no_vendor INT := 0; v_lots INT := 0; v_names TEXT;
BEGIN
  SELECT count(*),
    coalesce(jsonb_agg(jsonb_build_object('item_id', s->>'item_id', 'vendor_id', s->>'vendor_id', 'quantity', (s->>'suggested')::int,
      'unit_price', round(coalesce((s->>'unit_cost')::numeric, 0), 4))) FILTER (WHERE s->>'vendor_id' IS NOT NULL AND (s->>'suggested')::int > 0), '[]'),
    coalesce(sum((s->>'suggested')::numeric * coalesce((s->>'unit_cost')::numeric, 0)) FILTER (WHERE s->>'vendor_id' IS NOT NULL), 0),
    count(*) FILTER (WHERE s->>'vendor_id' IS NULL),
    string_agg(s->>'name', ', ') FILTER (WHERE s->>'vendor_id' IS NOT NULL)
    INTO v_low, v_lines, v_total, v_no_vendor, v_names
  FROM json_array_elements(inventory.reorder_suggestions(p_tenant)) s;

  IF jsonb_array_length(v_lines) > 0 THEN
    PERFORM core.ai_emit(p_tenant, 'inventory', p_run, 'proposal',
      'Draft purchase orders for ' || jsonb_array_length(v_lines) || CASE WHEN jsonb_array_length(v_lines) = 1 THEN ' item' ELSE ' items' END,
      'Below their reorder level: ' || left(v_names, 600) || '. Approving drafts the orders, one per supplier. Nothing is placed until someone sends them.',
      jsonb_build_array(jsonb_build_object('fact', 'Items below reorder level', 'number', v_low, 'source', 'Stock'),
        jsonb_build_object('fact', 'Estimated cost at last price', 'number', round(v_total, 2), 'source', 'Stock')),
      v_total, NULL, NULL, '/saas/inventory',
      jsonb_build_object('type', 'create_draft_reorder', 'label', 'Draft purchase orders', 'params', jsonb_build_object('lines', (SELECT jsonb_agg(x) FROM (SELECT x FROM jsonb_array_elements(v_lines) x LIMIT 50) q), 'expected_in_days', 7)),
      'reorder:' || md5(v_lines::text));
  END IF;
  IF v_no_vendor > 0 THEN
    PERFORM core.ai_emit(p_tenant, 'inventory', p_run, 'reminder',
      v_no_vendor || CASE WHEN v_no_vendor = 1 THEN ' low item has' ELSE ' low items have' END || ' no supplier',
      'These are below their reorder level but can''t be drafted on a purchase order until a supplier is set: '
        || (SELECT left(string_agg(s->>'name', ', '), 800) FROM json_array_elements(inventory.reorder_suggestions(p_tenant)) s WHERE s->>'vendor_id' IS NULL) || '.',
      jsonb_build_array(jsonb_build_object('fact', 'Items without a supplier', 'number', v_no_vendor, 'source', 'Stock')),
      NULL, NULL, NULL, '/saas/inventory', NULL, 'no-vendor:' || current_date);
  END IF;

  FOR r IN
    SELECT l.id, l.lot_number, l.expiry_date, l.quantity, i.name, i.id AS item_id
    FROM inventory.lots l JOIN inventory.items i ON i.id = l.item_id
    WHERE l.tenant_id = p_tenant AND l.quantity > 0 AND l.expiry_date IS NOT NULL AND l.expiry_date <= current_date + 30
    ORDER BY l.expiry_date LIMIT 10
  LOOP
    v_lots := v_lots + 1;
    PERFORM core.ai_emit(p_tenant, 'inventory', p_run, 'reminder',
      left(r.name || ' lot ' || r.lot_number || CASE WHEN r.expiry_date < current_date THEN ' has expired' ELSE ' expires on ' || to_char(r.expiry_date, 'FMDD Mon') END, 200),
      r.quantity || ' left in this lot. Sell or use it first, move it to a discount, or arrange a return with the supplier.',
      jsonb_build_array(jsonb_build_object('fact', 'Quantity in lot', 'number', r.quantity, 'source', 'Lots'),
        jsonb_build_object('fact', 'Days to expiry', 'number', r.expiry_date - current_date, 'source', 'Lots')),
      NULL, 'lot', r.id, '/saas/inventory/lots', NULL, 'lot:' || r.id);
  END LOOP;
  RETURN jsonb_build_object('low_stock', v_low, 'orderable_lines', jsonb_array_length(v_lines), 'without_supplier', v_no_vendor,
    'draft_value', round(v_total, 2), 'lots_expiring', v_lots);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_hr(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; v_clash INT := 0; v_cert INT := 0; v_task INT := 0; v_off INT := 0; v_pending INT;
BEGIN
  SELECT count(*) INTO v_pending FROM hr.leave_requests WHERE tenant_id = p_tenant AND status = 'pending';
  -- Pending leave that overlaps someone else's leave in the same team
  FOR r IN
    SELECT a.id, a.start_date, a.end_date, ea.first_name || ' ' || ea.last_name AS who,
      string_agg(DISTINCT eb.first_name || ' ' || eb.last_name, ', ') AS others, count(DISTINCT b.id) AS n
    FROM hr.leave_requests a JOIN hr.employees ea ON ea.id = a.employee_id
    JOIN hr.leave_requests b ON b.tenant_id = a.tenant_id AND b.id <> a.id AND b.employee_id <> a.employee_id
      AND b.status IN ('approved', 'pending') AND b.start_date <= a.end_date AND b.end_date >= a.start_date
    JOIN hr.employees eb ON eb.id = b.employee_id
    WHERE a.tenant_id = p_tenant AND a.status = 'pending' AND a.end_date >= current_date
      AND (ea.department_id IS NOT DISTINCT FROM eb.department_id)
    GROUP BY a.id, a.start_date, a.end_date, ea.first_name, ea.last_name
    LIMIT 10
  LOOP
    v_clash := v_clash + 1;
    PERFORM core.ai_emit(p_tenant, 'hr', p_run, 'reminder',
      left('Leave clash: ' || r.who || ', ' || to_char(r.start_date, 'FMDD Mon') || ' to ' || to_char(r.end_date, 'FMDD Mon'), 200),
      r.who || ' has asked for time off when ' || r.others || ' will also be away from the same team. Check cover before you approve it.',
      jsonb_build_array(jsonb_build_object('fact', 'Others away at the same time', 'number', r.n, 'source', 'Leave')),
      NULL, 'leave_request', r.id, '/saas/hr/leave', NULL, 'leave-clash:' || r.id);
  END LOOP;

  FOR r IN
    SELECT c.id, c.expires_on, e.first_name || ' ' || e.last_name AS who, c.number
    FROM learning.certificates c JOIN hr.employees e ON e.id = c.employee_id
    WHERE c.tenant_id = p_tenant AND c.expires_on IS NOT NULL AND c.expires_on <= current_date + 30 AND c.expires_on >= current_date - 30
      AND (e.end_date IS NULL OR e.end_date >= current_date)
    ORDER BY c.expires_on LIMIT 10
  LOOP
    v_cert := v_cert + 1;
    PERFORM core.ai_emit(p_tenant, 'hr', p_run, 'reminder',
      left(r.who || '''s certificate ' || CASE WHEN r.expires_on < current_date THEN 'has expired' ELSE 'expires on ' || to_char(r.expires_on, 'FMDD Mon') END, 200),
      'Book a refresher so ' || r.who || ' stays certified.' || coalesce(' Certificate ' || r.number || '.', ''),
      jsonb_build_array(jsonb_build_object('fact', 'Days to expiry', 'number', r.expires_on - current_date, 'source', 'Learning')),
      NULL, 'certificate', r.id, '/saas/hr/learning', NULL, 'cert:' || r.id);
  END LOOP;

  FOR r IN
    SELECT t.employee_id, t.kind, e.first_name || ' ' || e.last_name AS who, count(*) AS n, min(t.due_date) AS due,
      string_agg(t.title, ', ' ORDER BY t.position) AS titles
    FROM hr.employee_tasks t JOIN hr.employees e ON e.id = t.employee_id
    WHERE t.tenant_id = p_tenant AND t.done_at IS NULL AND t.due_date IS NOT NULL AND t.due_date <= current_date + 3
    GROUP BY t.employee_id, t.kind, e.first_name, e.last_name LIMIT 10
  LOOP
    v_task := v_task + 1;
    PERFORM core.ai_emit(p_tenant, 'hr', p_run, 'reminder',
      left(r.n || ' ' || r.kind || CASE WHEN r.n = 1 THEN ' step' ELSE ' steps' END || ' due for ' || r.who, 200),
      left('Due by ' || to_char(r.due, 'FMDD Mon') || ': ' || r.titles || '.', 2000),
      jsonb_build_array(jsonb_build_object('fact', 'Open steps', 'number', r.n, 'source', initcap(r.kind))),
      NULL, 'employee', r.employee_id, '/saas/hr/employee/' || r.employee_id, NULL, r.kind || ':' || r.employee_id || ':' || r.due);
  END LOOP;

  FOR r IN
    SELECT o.id, o.last_day, o.employee_id, e.first_name || ' ' || e.last_name AS who
    FROM hr.offboardings o JOIN hr.employees e ON e.id = o.employee_id
    WHERE o.tenant_id = p_tenant AND o.status = 'open' AND o.last_day <= current_date + 7
    ORDER BY o.last_day LIMIT 10
  LOOP
    v_off := v_off + 1;
    PERFORM core.ai_emit(p_tenant, 'hr', p_run, 'reminder',
      left(r.who || '''s last day is ' || CASE WHEN r.last_day < current_date THEN 'past' ELSE to_char(r.last_day, 'FMDD Mon') END, 200),
      'Their offboarding is still open. Check equipment, access and the final pay before you close it.',
      jsonb_build_array(jsonb_build_object('fact', 'Days to last day', 'number', r.last_day - current_date, 'source', 'Offboarding')),
      NULL, 'employee', r.employee_id, '/saas/hr/offboarding', NULL, 'offboard:' || r.id);
  END LOOP;
  RETURN jsonb_build_object('pending_leave', v_pending, 'leave_clashes', v_clash, 'certificates_expiring', v_cert,
    'onboarding_offboarding_due', v_task, 'offboardings_soon', v_off);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_tax(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; v_dates INT := 0; v_dsar INT := 0; v_loose INT := 0; v_bank INT; v_drafts INT; v_next RECORD;
BEGIN
  FOR r IN
    SELECT k.* FROM grc.key_dates k
    WHERE k.tenant_id = p_tenant AND k.done_on IS NULL AND k.due_on <= current_date + coalesce(k.remind_days, 30)
    ORDER BY k.due_on LIMIT 10
  LOOP
    v_dates := v_dates + 1;
    PERFORM core.ai_emit(p_tenant, 'tax', p_run, 'reminder',
      left(r.title || CASE WHEN r.due_on < current_date THEN ' is overdue' WHEN r.due_on = current_date THEN ' is due today' ELSE ' is due on ' || to_char(r.due_on, 'FMDD Mon YYYY') END, 200),
      CASE WHEN r.due_on < current_date THEN 'This was due ' || (current_date - r.due_on) || ' days ago. File it as soon as you can to limit penalties, then mark it done.'
           ELSE (r.due_on - current_date) || ' days left. Get the figures ready and mark it done once filed.' END,
      jsonb_build_array(jsonb_build_object('fact', 'Days left', 'number', r.due_on - current_date, 'source', 'Key dates'),
        jsonb_build_object('fact', 'Type: ' || r.kind, 'source', 'Key dates')),
      NULL, 'key_date', r.id, '/saas/governance/entities', NULL, 'keydate:' || r.id || ':' || r.due_on);
  END LOOP;

  FOR r IN
    SELECT d.*, d.due_on + coalesce(d.extended_days, 0) AS deadline FROM grc.dsar_requests d
    WHERE d.tenant_id = p_tenant AND d.status NOT IN ('completed', 'refused') AND d.due_on + coalesce(d.extended_days, 0) <= current_date + 7
    ORDER BY d.due_on + coalesce(d.extended_days, 0) LIMIT 10
  LOOP
    v_dsar := v_dsar + 1;
    PERFORM core.ai_emit(p_tenant, 'tax', p_run, 'reminder',
      left('Privacy request #' || r.number || CASE WHEN r.deadline < current_date THEN ' is past its deadline' ELSE ' is due on ' || to_char(r.deadline, 'FMDD Mon') END, 200),
      'A ' || r.request_type || ' request from ' || coalesce(r.person_name, r.person_email, 'someone') || ' under ' || upper(replace(r.law, '_', ' '))
        || ' must be answered by ' || to_char(r.deadline, 'FMDD Mon') || '. Reply or record an extension with a reason.',
      jsonb_build_array(jsonb_build_object('fact', 'Days left', 'number', r.deadline - current_date, 'source', 'Privacy requests')),
      NULL, 'dsar', r.id, '/saas/governance/privacy', NULL, 'dsar:' || r.id || ':' || r.deadline);
  END LOOP;

  -- Loose ends before the next tax filing
  SELECT k.id, k.title, k.due_on INTO v_next FROM grc.key_dates k
    WHERE k.tenant_id = p_tenant AND k.done_on IS NULL AND k.kind = 'tax' AND k.due_on BETWEEN current_date AND current_date + 21
    ORDER BY k.due_on LIMIT 1;
  SELECT count(*) INTO v_bank FROM accounting.bank_lines WHERE tenant_id = p_tenant AND status = 'unmatched';
  SELECT (SELECT count(*) FROM accounting.bills WHERE tenant_id = p_tenant AND status = 'draft')
       + (SELECT count(*) FROM accounting.invoices WHERE tenant_id = p_tenant AND status = 'draft') INTO v_drafts;
  IF v_next.id IS NOT NULL AND (v_bank > 0 OR v_drafts > 0) THEN
    v_loose := v_bank + v_drafts;
    PERFORM core.ai_emit(p_tenant, 'tax', p_run, 'reminder',
      left('Clear ' || v_loose || ' loose ends before ' || v_next.title, 200),
      v_bank || ' bank lines aren''t matched and ' || v_drafts || ' invoices or bills are still drafts. Sort them out before ' || to_char(v_next.due_on, 'FMDD Mon') || ' so the return uses complete figures.',
      jsonb_build_array(jsonb_build_object('fact', 'Unmatched bank lines', 'number', v_bank, 'source', 'Banking'),
        jsonb_build_object('fact', 'Drafts not posted', 'number', v_drafts, 'source', 'Invoices and bills')),
      NULL, 'key_date', v_next.id, '/saas/accounting/banking', NULL, 'prefiling:' || v_next.id);
  END IF;
  RETURN jsonb_build_object('key_dates_due', v_dates, 'privacy_requests_due', v_dsar, 'unmatched_bank_lines', v_bank,
    'drafts_open', v_drafts, 'next_tax_date', v_next.due_on);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_agent_ceo(p_tenant UUID, p_run UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_pulse JSONB; v_points JSONB := '[]'; v_head TEXT; v_cur TEXT; v_open INT; v_today INT; r RECORD;
  v_sales NUMERIC; v_last NUMERIC;
BEGIN
  v_pulse := core.business_pulse(p_tenant);
  v_cur := coalesce(v_pulse->>'currency', 'USD');
  v_sales := coalesce((v_pulse->>'sales_mtd')::numeric, 0);
  v_last := coalesce((v_pulse->>'sales_last_mtd')::numeric, 0);

  IF (v_pulse->>'money_visible')::boolean THEN
    v_points := v_points || jsonb_build_array(jsonb_build_object('area', 'Money',
      'text', 'Cash is ' || to_char(coalesce((v_pulse->>'cash')::numeric, 0), 'FM999G999G990') || ' ' || v_cur
        || '. Sales this month are ' || to_char(v_sales, 'FM999G999G990')
        || CASE WHEN v_last > 0 THEN ' (' || CASE WHEN v_sales >= v_last THEN 'up ' ELSE 'down ' END || abs(round(100 * (v_sales - v_last) / v_last)) || '% on the same days last month)' ELSE '' END
        || '. Customers owe ' || to_char(coalesce((v_pulse->>'overdue')::numeric, 0), 'FM999G999G990') || ' overdue across '
        || coalesce(v_pulse->>'overdue_count', '0') || ' invoices.'));
  END IF;
  IF coalesce((v_pulse->>'pipeline_count')::int, 0) > 0 THEN
    v_points := v_points || jsonb_build_array(jsonb_build_object('area', 'Sales',
      'text', (v_pulse->>'pipeline_count') || ' open deals worth ' || to_char(coalesce((v_pulse->>'pipeline')::numeric, 0), 'FM999G999G990') || ' ' || v_cur
        || '; ' || coalesce(v_pulse->>'won_mtd_count', '0') || ' won this month.'));
  END IF;
  IF coalesce((v_pulse->>'tickets_open')::int, 0) > 0 THEN
    v_points := v_points || jsonb_build_array(jsonb_build_object('area', 'Customers',
      'text', (v_pulse->>'tickets_open') || ' open tickets, ' || coalesce(v_pulse->>'tickets_unanswered', '0') || ' without a reply and '
        || coalesce(v_pulse->>'tickets_breached', '0') || ' past their SLA.'));
  END IF;

  -- What the team found today
  FOR r IN
    SELECT a.name, a.code, count(o.id) AS n, (array_agg(o.title ORDER BY o.value DESC NULLS LAST, o.created_at))[1] AS top
    FROM core.ai_agents a JOIN core.ai_agent_outputs o ON o.agent = a.code AND o.tenant_id = p_tenant AND o.status = 'open'
    WHERE a.code <> 'ceo' AND ((v_pulse->>'money_visible')::boolean OR a.code <> 'cfo')
    GROUP BY a.name, a.code, a.run_order ORDER BY a.run_order
  LOOP
    v_points := v_points || jsonb_build_array(jsonb_build_object('area', r.name, 'agent', r.code,
      'text', r.n || CASE WHEN r.n = 1 THEN ' thing' ELSE ' things' END || ' waiting. Top: ' || r.top || '.'));
  END LOOP;
  SELECT count(*), count(*) FILTER (WHERE created_at >= current_date) INTO v_open, v_today
    FROM core.ai_agent_outputs WHERE tenant_id = p_tenant AND status = 'open' AND agent <> 'ceo';

  v_head := CASE
    WHEN v_open = 0 THEN 'Nothing needs you today. The team found no loose ends.'
    WHEN v_today > 0 THEN v_open || ' things are waiting for a decision, ' || v_today || ' of them new today.'
    ELSE v_open || ' things are still waiting for a decision.' END;

  INSERT INTO core.ai_ceo_briefs (tenant_id, brief_date, headline, points, pulse, run_id)
    VALUES (p_tenant, current_date, v_head, v_points, v_pulse, p_run)
    ON CONFLICT (tenant_id, brief_date) DO UPDATE SET headline = EXCLUDED.headline, points = EXCLUDED.points,
      pulse = EXCLUDED.pulse, run_id = EXCLUDED.run_id, created_at = now();
  RETURN jsonb_build_object('pulse_keys', (SELECT count(*) FROM jsonb_object_keys(v_pulse)), 'open_outputs', v_open, 'new_today', v_today,
    'points', jsonb_array_length(v_points));
END;
$$;

-- ---------------------------------------------------------------------------
-- Running agents
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.ai_run_one(p_tenant UUID, p_agent TEXT, p_trigger TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_run UUID; v_inputs JSONB; v_set core.ai_agent_settings; v_t0 TIMESTAMPTZ := clock_timestamp(); v_row core.ai_agent_runs;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.ai_agents WHERE code = p_agent) THEN RAISE EXCEPTION 'There is no agent called %', p_agent; END IF;
  SELECT * INTO v_set FROM core.ai_agent_settings WHERE tenant_id = p_tenant AND agent = p_agent;

  -- One run per company and agent at a time
  IF NOT pg_try_advisory_xact_lock(hashtextextended('workforce:' || p_tenant::text || ':' || p_agent, 160)) THEN
    RETURN jsonb_build_object('agent', p_agent, 'status', 'skipped', 'message', 'This agent is already running');
  END IF;

  INSERT INTO core.ai_agent_runs (tenant_id, agent, trigger, run_by) VALUES (p_tenant, p_agent, p_trigger, auth.uid()) RETURNING id INTO v_run;

  IF coalesce(v_set.paused, false) OR coalesce(v_set.mode, 'suggest') = 'off' OR brain.agent_stopped(p_tenant, p_agent, NULL) THEN
    UPDATE core.ai_agent_runs SET status = 'skipped', finished_at = clock_timestamp(),
      message = CASE WHEN v_set.paused THEN 'Didn''t run because the agent is paused' ELSE 'Didn''t run because the agent is set to off' END,
      ms = (extract(epoch FROM clock_timestamp() - v_t0) * 1000)::int
      WHERE id = v_run RETURNING * INTO v_row;
    RETURN to_jsonb(v_row);
  END IF;

  PERFORM core.ai_sync_brain(p_tenant);
  BEGIN
    v_inputs := CASE p_agent
      WHEN 'cfo' THEN core.ai_agent_cfo(p_tenant, v_run)
      WHEN 'sales_ops' THEN core.ai_agent_sales_ops(p_tenant, v_run)
      WHEN 'support' THEN core.ai_agent_support(p_tenant, v_run)
      WHEN 'inventory' THEN core.ai_agent_inventory(p_tenant, v_run)
      WHEN 'hr' THEN core.ai_agent_hr(p_tenant, v_run)
      WHEN 'tax' THEN core.ai_agent_tax(p_tenant, v_run)
      WHEN 'ceo' THEN core.ai_agent_ceo(p_tenant, v_run) END;
    UPDATE core.ai_agent_runs SET status = 'done', inputs = coalesce(v_inputs, '{}'), finished_at = clock_timestamp(),
      message = CASE WHEN p_agent = 'ceo' THEN 'Wrote today''s brief' WHEN made = 0 THEN 'Nothing new to raise' ELSE made || ' new for you to look at' END,
      ms = (extract(epoch FROM clock_timestamp() - v_t0) * 1000)::int
      WHERE id = v_run RETURNING * INTO v_row;
  EXCEPTION WHEN OTHERS THEN
    -- the agent's own writes are rolled back; the run row records why
    UPDATE core.ai_agent_runs SET status = 'failed', finished_at = clock_timestamp(), made = 0, sent_to_brain = 0,
      errors = errors || jsonb_build_array(jsonb_build_object('error', SQLERRM)), message = 'Stopped with a problem: ' || SQLERRM,
      ms = (extract(epoch FROM clock_timestamp() - v_t0) * 1000)::int
      WHERE id = v_run RETURNING * INTO v_row;
  END;
  RETURN to_jsonb(v_row);
END;
$$;

-- Run one agent now (manager)
CREATE OR REPLACE FUNCTION core.ai_run_agent(p_tenant UUID, p_agent TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN core.ai_run_one(p_tenant, p_agent, 'manual')::json;
END;
$$;

-- Run every agent for one company in order, CEO last. p_due_only skips agents that ran within their cadence.
CREATE OR REPLACE FUNCTION core.ai_run_workforce(p_tenant UUID, p_due_only BOOLEAN DEFAULT false, p_trigger TEXT DEFAULT 'manual')
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a RECORD; v_out JSONB := '[]';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_trigger NOT IN ('manual', 'schedule') THEN RAISE EXCEPTION 'Unknown trigger'; END IF;
  IF NOT pg_try_advisory_xact_lock(hashtextextended('workforce:' || p_tenant::text, 160)) THEN
    RETURN json_build_object('status', 'skipped', 'message', 'The team is already running for this company');
  END IF;
  FOR a IN SELECT * FROM core.ai_agents ORDER BY run_order LOOP
    CONTINUE WHEN p_due_only AND EXISTS (SELECT 1 FROM core.ai_agent_runs r WHERE r.tenant_id = p_tenant AND r.agent = a.code
      AND r.status = 'done' AND r.started_at > CASE a.cadence WHEN 'weekly' THEN now() - interval '7 days' + interval '1 hour' ELSE now() - interval '20 hours' END);
    v_out := v_out || jsonb_build_array(core.ai_run_one(p_tenant, a.code, p_trigger));
  END LOOP;
  RETURN json_build_object('status', 'done', 'runs', v_out);
END;
$$;

-- pg_cron entry point: every scheduled company, as the owner/admin who switched the schedule on
CREATE OR REPLACE FUNCTION core.ai_run_due()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE w RECORD; n INT := 0;
BEGIN
  FOR w IN
    SELECT f.tenant_id, f.run_as FROM core.ai_workforce f
    WHERE f.scheduled AND f.run_as IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(f.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = f.tenant_id AND m.user_id = f.run_as AND m.role IN ('owner', 'admin'))
  LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', json_build_object('sub', w.run_as, 'role', 'authenticated',
        'email', (SELECT email FROM auth.users WHERE id = w.run_as))::text, true);
      PERFORM core.ai_run_workforce(w.tenant_id, true, 'schedule');
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Workforce for % failed: %', w.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  RETURN n;
END;
$$;

-- ---------------------------------------------------------------------------
-- Human decisions and settings
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION core.ai_decide_output(p_tenant UUID, p_output UUID, p_accept BOOLEAN, p_note TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o core.ai_agent_outputs; v_res JSONB; t chat.tickets;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(p_note) > 1000 THEN RAISE EXCEPTION 'Keep the note under 1000 characters'; END IF;
  SELECT * INTO o FROM core.ai_agent_outputs WHERE id = p_output AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status <> 'open' THEN RAISE EXCEPTION 'This was already %', o.status; END IF;
  IF o.brain_proposal_id IS NOT NULL THEN RAISE EXCEPTION 'This one is waiting in Brain. Approve or turn it down there.'; END IF;

  IF NOT p_accept THEN
    UPDATE core.ai_agent_outputs SET status = 'dismissed', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(coalesce(p_note, '')), '')
      WHERE id = o.id;
    RETURN json_build_object('status', 'dismissed');
  END IF;

  -- Steps run as the person approving, through the module's own function and its permission checks
  IF o.action->>'type' = 'enroll_in_sequence' THEN
    v_res := crm.enroll_in_sequence(p_tenant, (o.action->>'sequence_id')::uuid, ARRAY[(o.action->>'contact_id')::uuid])::jsonb;
  ELSIF o.action->>'type' = 'assign_ticket' THEN
    SELECT * INTO t FROM chat.tickets WHERE id = (o.action->>'ticket_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That ticket is gone'; END IF;
    IF t.assigned_to IS NOT NULL THEN
      v_res := jsonb_build_object('message', 'Someone already took this ticket, so nothing changed.');
    ELSE
      PERFORM chat.save_ticket(p_tenant, t.id, to_jsonb(t) || jsonb_build_object('assigned_to', o.action->>'user_id'));
      v_res := jsonb_build_object('message', 'Ticket assigned.');
    END IF;
  ELSE
    v_res := jsonb_build_object('message', CASE o.kind WHEN 'draft' THEN 'Marked as used. Nothing was sent; send it from the ticket yourself.' ELSE 'Noted.' END);
  END IF;
  UPDATE core.ai_agent_outputs SET status = 'accepted', decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), result = v_res WHERE id = o.id;
  RETURN json_build_object('status', 'accepted', 'result', v_res);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_save_agent_setting(p_tenant UUID, p_agent TEXT, p_mode TEXT, p_paused BOOLEAN, p_max INT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(core.ai_role(p_tenant), '') NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only an owner or admin can change the team''s limits'; END IF;
  IF NOT EXISTS (SELECT 1 FROM core.ai_agents WHERE code = p_agent) THEN RAISE EXCEPTION 'There is no agent called %', p_agent; END IF;
  IF coalesce(p_mode, 'suggest') NOT IN ('off', 'suggest') THEN RAISE EXCEPTION 'These agents can only be off or suggest. They never act on their own.'; END IF;
  IF p_max IS NOT NULL AND (p_max < 1 OR p_max > 25) THEN RAISE EXCEPTION 'Pick between 1 and 25 per run'; END IF;
  INSERT INTO core.ai_agent_settings (tenant_id, agent, mode, paused, max_per_run, updated_by, updated_at)
    VALUES (p_tenant, p_agent, coalesce(p_mode, 'suggest'), coalesce(p_paused, false), coalesce(p_max, 8), auth.uid(), now())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET mode = EXCLUDED.mode, paused = EXCLUDED.paused, max_per_run = EXCLUDED.max_per_run,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN json_build_object('ok', true);
END;
$$;

CREATE OR REPLACE FUNCTION core.ai_set_schedule(p_tenant UUID, p_on BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(core.ai_role(p_tenant), '') NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only an owner or admin can schedule the team'; END IF;
  INSERT INTO core.ai_workforce (tenant_id, scheduled, run_as, updated_at) VALUES (p_tenant, coalesce(p_on, false), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET scheduled = EXCLUDED.scheduled, run_as = EXCLUDED.run_as, updated_at = now();
  RETURN json_build_object('scheduled', coalesce(p_on, false));
END;
$$;

-- Everything the page needs in one call
CREATE OR REPLACE FUNCTION core.ai_workforce_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT := core.ai_role(p_tenant); v_money BOOLEAN; v_out JSON;
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  v_money := v_role IN ('owner', 'admin');
  PERFORM core.ai_sync_brain(p_tenant);
  SELECT json_build_object(
    'role', v_role, 'money_visible', v_money, 'currency', accounting.base_currency(p_tenant),
    'scheduled', coalesce((SELECT scheduled FROM core.ai_workforce WHERE tenant_id = p_tenant), false),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'agents', (SELECT json_agg(json_build_object(
        'code', a.code, 'name', a.name, 'responsibility', a.responsibility, 'data_scope', a.data_scope, 'tools', a.tools,
        'approval_rule', a.approval_rule, 'cadence', a.cadence,
        'mode', coalesce(s.mode, 'suggest'), 'paused', coalesce(s.paused, false), 'max_per_run', coalesce(s.max_per_run, 8),
        'last_run', (SELECT json_build_object('id', r.id, 'at', r.started_at, 'status', r.status, 'message', r.message, 'made', r.made,
            'sent_to_brain', r.sent_to_brain, 'duplicates', r.duplicates, 'capped', r.capped, 'ms', r.ms, 'inputs', CASE WHEN v_money OR a.code NOT IN ('cfo') THEN r.inputs END,
            'errors', r.errors)
          FROM core.ai_agent_runs r WHERE r.tenant_id = p_tenant AND r.agent = a.code ORDER BY r.started_at DESC LIMIT 1),
        'stats', (SELECT json_build_object('made', count(*), 'open', count(*) FILTER (WHERE o.status = 'open'),
            'accepted', count(*) FILTER (WHERE o.status = 'accepted'), 'dismissed', count(*) FILTER (WHERE o.status = 'dismissed'),
            'accepted_rate', CASE WHEN count(*) FILTER (WHERE o.status IN ('accepted', 'dismissed')) = 0 THEN NULL
              ELSE round(100.0 * count(*) FILTER (WHERE o.status = 'accepted') / count(*) FILTER (WHERE o.status IN ('accepted', 'dismissed'))) END,
            'value_raised', CASE WHEN v_money THEN round(coalesce(sum(o.value), 0), 2) END,
            'value_accepted', CASE WHEN v_money THEN round(coalesce(sum(o.value) FILTER (WHERE o.status = 'accepted'), 0), 2) END,
            'runs', (SELECT count(*) FROM core.ai_agent_runs r WHERE r.tenant_id = p_tenant AND r.agent = a.code AND r.started_at > now() - interval '30 days'))
          FROM core.ai_agent_outputs o WHERE o.tenant_id = p_tenant AND o.agent = a.code AND o.created_at > now() - interval '30 days')
      ) ORDER BY a.run_order)
      FROM core.ai_agents a LEFT JOIN core.ai_agent_settings s ON s.tenant_id = p_tenant AND s.agent = a.code),
    'outputs', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
        SELECT o.id, o.agent, o.kind, o.title, o.body, o.evidence, CASE WHEN v_money THEN o.value END AS value, o.currency,
          o.ref_type, o.ref_id, o.link, o.brain_proposal_id, o.action->>'type' AS step, o.status, o.created_at
        FROM core.ai_agent_outputs o
        WHERE o.tenant_id = p_tenant AND o.status = 'open' AND (v_money OR o.agent <> 'cfo')
        ORDER BY o.created_at DESC LIMIT 80) x), '[]'::json),
    'brief', CASE WHEN v_money THEN (SELECT json_build_object('date', b.brief_date, 'headline', b.headline, 'points', b.points, 'at', b.created_at)
        FROM core.ai_ceo_briefs b WHERE b.tenant_id = p_tenant ORDER BY b.brief_date DESC LIMIT 1) END,
    'runs', coalesce((SELECT json_agg(x ORDER BY x.started_at DESC) FROM (
        SELECT r.id, r.agent, r.trigger, r.started_at, r.status, r.made, r.sent_to_brain, r.duplicates, r.capped, r.ms, r.message,
          jsonb_array_length(r.errors) AS error_count
        FROM core.ai_agent_runs r WHERE r.tenant_id = p_tenant ORDER BY r.started_at DESC LIMIT 30) x), '[]'::json)
  ) INTO v_out;
  RETURN v_out;
END;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION core.ai_role(UUID), core.ai_emit(UUID, TEXT, UUID, TEXT, TEXT, TEXT, JSONB, NUMERIC, TEXT, UUID, TEXT, JSONB, TEXT),
  core.ai_sync_brain(UUID), core.ai_agent_cfo(UUID, UUID), core.ai_agent_sales_ops(UUID, UUID), core.ai_agent_support(UUID, UUID),
  core.ai_agent_inventory(UUID, UUID), core.ai_agent_hr(UUID, UUID), core.ai_agent_tax(UUID, UUID), core.ai_agent_ceo(UUID, UUID),
  core.ai_run_one(UUID, TEXT, TEXT), core.ai_run_due(),
  core.ai_run_agent(UUID, TEXT), core.ai_run_workforce(UUID, BOOLEAN, TEXT), core.ai_decide_output(UUID, UUID, BOOLEAN, TEXT),
  core.ai_save_agent_setting(UUID, TEXT, TEXT, BOOLEAN, INT), core.ai_set_schedule(UUID, BOOLEAN), core.ai_workforce_overview(UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION core.ai_run_agent(UUID, TEXT), core.ai_run_workforce(UUID, BOOLEAN, TEXT), core.ai_decide_output(UUID, UUID, BOOLEAN, TEXT),
  core.ai_save_agent_setting(UUID, TEXT, TEXT, BOOLEAN, INT), core.ai_set_schedule(UUID, BOOLEAN), core.ai_workforce_overview(UUID)
  TO authenticated;

-- Daily at 06:45 UTC, after the planning agents (06:15)
SELECT cron.unschedule('workforce-agents-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'workforce-agents-daily');
SELECT cron.schedule('workforce-agents-daily', '45 6 * * *', 'SELECT core.ai_run_due()');

NOTIFY pgrst, 'reload schema';
