-- 185: Professional practices and farms
--   accounting firm: practice view across the companies a user already belongs to
--   legal: client trust accounting, conflict checks, court dates (built on projects = matters, crm contacts = parties)
--   agriculture: crop cycles with costs and yield, livestock register with events
-- Additive only.

-- ---------------------------------------------------------------------------------------------
-- Practice view (no p_tenant: lists only companies where auth.uid() is already a member)
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.practice_companies()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY row->>'name')
    FROM (
      SELECT jsonb_build_object(
        'id', t.id, 'name', t.name, 'role', m.role,
        -- money figures only for roles that can see the books (not viewers)
        'receivable', CASE WHEN m.role <> 'viewer' THEN (SELECT COALESCE(sum(i.amount - COALESCE(i.amount_paid,0) - COALESCE(i.amount_credited,0)),0)
                        FROM accounting.invoices i WHERE i.tenant_id = t.id AND i.status IN ('sent','partial')) END,
        'overdue', CASE WHEN m.role <> 'viewer' THEN (SELECT count(*) FROM accounting.invoices i WHERE i.tenant_id = t.id
                        AND i.status IN ('sent','partial') AND i.due_date < current_date) END,
        'payable', CASE WHEN m.role <> 'viewer' THEN (SELECT COALESCE(sum(b.amount - COALESCE(b.amount_paid,0)),0)
                        FROM accounting.bills b WHERE b.tenant_id = t.id AND b.status IN ('open','partial')) END,
        'cash', CASE WHEN m.role <> 'viewer' THEN (SELECT COALESCE(sum(l.debit - l.credit),0) FROM accounting.journal_lines l
                        JOIN accounting.accounts a ON a.id = l.account_id WHERE l.tenant_id = t.id AND a.tenant_id = t.id AND a.is_cash) END,
        'draft_invoices', (SELECT count(*) FROM accounting.invoices i WHERE i.tenant_id = t.id AND i.status = 'draft'),
        'last_entry', (SELECT max(e.entry_date) FROM accounting.journal_entries e WHERE e.tenant_id = t.id)
      ) AS row
      FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id
      WHERE m.user_id = me AND COALESCE(t.is_active, true)
    ) x), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.practice_companies() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.practice_companies() TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- Legal: trust accounting
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS projects.trust_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  bank_name text,
  account_last4 text,
  currency text NOT NULL DEFAULT 'USD',
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.trust_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  trust_account_id uuid NOT NULL REFERENCES projects.trust_accounts(id),
  project_id uuid NOT NULL REFERENCES projects.projects(id),
  contact_id uuid REFERENCES crm.contacts(id),
  entry_date date NOT NULL DEFAULT current_date,
  kind text NOT NULL CHECK (kind IN ('deposit','withdrawal')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  reference text,
  memo text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS trust_entries_matter_idx ON projects.trust_entries (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS trust_entries_account_idx ON projects.trust_entries (tenant_id, trust_account_id);
CREATE TABLE IF NOT EXISTS projects.trust_reconciliations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  trust_account_id uuid NOT NULL REFERENCES projects.trust_accounts(id),
  statement_date date NOT NULL,
  bank_balance numeric(14,2) NOT NULL,
  ledger_balance numeric(14,2) NOT NULL,
  client_total numeric(14,2) NOT NULL,
  balanced boolean NOT NULL,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Entries are a permanent record: no updates or deletes, corrections are opposite entries
CREATE OR REPLACE FUNCTION projects.trust_entries_immutable() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN RAISE EXCEPTION 'Trust entries cannot be changed or deleted. Record an opposite entry instead.'; END $$;
DROP TRIGGER IF EXISTS trust_entries_immutable ON projects.trust_entries;
CREATE TRIGGER trust_entries_immutable BEFORE UPDATE OR DELETE ON projects.trust_entries
  FOR EACH ROW EXECUTE FUNCTION projects.trust_entries_immutable();

CREATE OR REPLACE FUNCTION projects.trust_require_manager(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := projects.require_member(p_tenant);
BEGIN
  IF r NOT IN ('owner','admin') THEN RAISE EXCEPTION 'Only an owner or admin can move client trust money'; END IF;
  RETURN r;
END $$;

CREATE OR REPLACE FUNCTION projects.trust_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := projects.require_member(p_tenant);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see client trust money'; END IF;
  RETURN jsonb_build_object(
    'accounts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'bank_name', a.bank_name,
        'account_last4', a.account_last4, 'currency', a.currency,
        'balance', (SELECT COALESCE(sum(CASE e.kind WHEN 'deposit' THEN e.amount ELSE -e.amount END),0) FROM projects.trust_entries e WHERE e.trust_account_id = a.id AND e.tenant_id = p_tenant),
        'last_reconciled', (SELECT jsonb_build_object('date', x.statement_date, 'balanced', x.balanced) FROM projects.trust_reconciliations x
           WHERE x.trust_account_id = a.id AND x.tenant_id = p_tenant ORDER BY x.statement_date DESC, x.created_at DESC LIMIT 1)) ORDER BY a.name)
      FROM projects.trust_accounts a WHERE a.tenant_id = p_tenant), '[]'::jsonb),
    'matters', COALESCE((SELECT jsonb_agg(jsonb_build_object('project_id', p.id, 'number', p.number, 'name', p.name, 'trust_account_id', s.trust_account_id, 'balance', s.bal) ORDER BY p.name)
      FROM (SELECT e.project_id, e.trust_account_id, sum(CASE e.kind WHEN 'deposit' THEN e.amount ELSE -e.amount END) bal
            FROM projects.trust_entries e WHERE e.tenant_id = p_tenant GROUP BY 1,2) s
      JOIN projects.projects p ON p.id = s.project_id AND p.tenant_id = p_tenant), '[]'::jsonb),
    'can_move', r IN ('owner','admin'));
END $$;

CREATE OR REPLACE FUNCTION projects.trust_account_save(p_tenant uuid, p_name text, p_bank_name text DEFAULT NULL, p_last4 text DEFAULT NULL, p_currency text DEFAULT 'USD')
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.trust_require_manager(p_tenant);
  IF COALESCE(trim(p_name),'') = '' THEN RAISE EXCEPTION 'Give the trust account a name'; END IF;
  IF p_last4 IS NOT NULL AND p_last4 !~ '^[0-9]{0,4}$' THEN RAISE EXCEPTION 'Enter only the last 4 digits of the account number'; END IF;
  INSERT INTO projects.trust_accounts (tenant_id, name, bank_name, account_last4, currency, created_by)
  VALUES (p_tenant, trim(p_name), NULLIF(trim(p_bank_name),''), NULLIF(p_last4,''), COALESCE(NULLIF(upper(trim(p_currency)),''),'USD'), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.trust_ledger(p_tenant uuid, p_project uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := projects.require_member(p_tenant);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see client trust money'; END IF;
  RETURN COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.entry_date, x.created_at) FROM (
    SELECT e.id, e.entry_date, e.kind, e.amount, e.reference, e.memo, e.created_at, a.name AS account, c.name AS contact,
      sum(CASE e.kind WHEN 'deposit' THEN e.amount ELSE -e.amount END) OVER (PARTITION BY e.trust_account_id ORDER BY e.entry_date, e.created_at) AS running
    FROM projects.trust_entries e JOIN projects.trust_accounts a ON a.id = e.trust_account_id
    LEFT JOIN crm.contacts c ON c.id = e.contact_id AND c.tenant_id = p_tenant
    WHERE e.tenant_id = p_tenant AND e.project_id = p_project) x), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.trust_record(p_tenant uuid, p_account uuid, p_project uuid, p_kind text, p_amount numeric,
  p_date date DEFAULT current_date, p_contact uuid DEFAULT NULL, p_reference text DEFAULT NULL, p_memo text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bal numeric; v uuid;
BEGIN
  PERFORM projects.trust_require_manager(p_tenant);
  IF p_kind NOT IN ('deposit','withdrawal') THEN RAISE EXCEPTION 'Choose deposit or withdrawal'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF round(p_amount,2) <> p_amount THEN RAISE EXCEPTION 'Use at most 2 decimal places'; END IF;
  PERFORM 1 FROM projects.trust_accounts WHERE id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trust account not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Matter not found'; END IF;
  IF p_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
  -- account row lock above serialises all moves on this account, so the balance check is safe
  SELECT COALESCE(sum(CASE kind WHEN 'deposit' THEN amount ELSE -amount END),0) INTO bal
    FROM projects.trust_entries WHERE tenant_id = p_tenant AND trust_account_id = p_account AND project_id = p_project;
  IF p_kind = 'withdrawal' AND p_amount > bal THEN
    RAISE EXCEPTION 'This matter only holds % in this trust account. A client ledger can never go below zero.', bal;
  END IF;
  INSERT INTO projects.trust_entries (tenant_id, trust_account_id, project_id, contact_id, entry_date, kind, amount, reference, memo, created_by)
  VALUES (p_tenant, p_account, p_project, p_contact, COALESCE(p_date, current_date), p_kind, p_amount, NULLIF(trim(p_reference),''), NULLIF(trim(p_memo),''), auth.uid())
  RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'balance', bal + CASE p_kind WHEN 'deposit' THEN p_amount ELSE -p_amount END);
END $$;

-- Three-way reconciliation: bank statement vs trust account ledger vs sum of client ledgers
CREATE OR REPLACE FUNCTION projects.trust_reconcile(p_tenant uuid, p_account uuid, p_statement_date date, p_bank_balance numeric, p_save boolean DEFAULT false, p_notes text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := projects.require_member(p_tenant); ledger numeric; clients numeric; neg int; lines jsonb; ok boolean;
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see client trust money'; END IF;
  IF p_save THEN PERFORM projects.trust_require_manager(p_tenant); END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.trust_accounts WHERE id = p_account AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Trust account not found'; END IF;
  IF p_statement_date IS NULL OR p_bank_balance IS NULL THEN RAISE EXCEPTION 'Enter the statement date and balance'; END IF;
  SELECT COALESCE(sum(CASE kind WHEN 'deposit' THEN amount ELSE -amount END),0) INTO ledger
    FROM projects.trust_entries WHERE tenant_id = p_tenant AND trust_account_id = p_account AND entry_date <= p_statement_date;
  SELECT COALESCE(sum(bal),0), count(*) FILTER (WHERE bal < 0),
         COALESCE(jsonb_agg(jsonb_build_object('project_id', s.project_id, 'number', p.number, 'name', p.name, 'balance', s.bal) ORDER BY p.name) FILTER (WHERE s.bal <> 0), '[]'::jsonb)
    INTO clients, neg, lines
    FROM (SELECT project_id, sum(CASE kind WHEN 'deposit' THEN amount ELSE -amount END) bal FROM projects.trust_entries
          WHERE tenant_id = p_tenant AND trust_account_id = p_account AND entry_date <= p_statement_date GROUP BY 1) s
    JOIN projects.projects p ON p.id = s.project_id;
  ok := p_bank_balance = ledger AND ledger = clients AND neg = 0;
  IF p_save THEN
    INSERT INTO projects.trust_reconciliations (tenant_id, trust_account_id, statement_date, bank_balance, ledger_balance, client_total, balanced, notes, created_by)
    VALUES (p_tenant, p_account, p_statement_date, p_bank_balance, ledger, clients, ok, NULLIF(trim(p_notes),''), auth.uid());
  END IF;
  RETURN jsonb_build_object('statement_date', p_statement_date, 'bank_balance', p_bank_balance, 'ledger_balance', ledger,
    'client_total', clients, 'bank_vs_ledger', p_bank_balance - ledger, 'ledger_vs_clients', ledger - clients,
    'negative_clients', neg, 'balanced', ok, 'clients', lines,
    'history', COALESCE((SELECT jsonb_agg(row_to_json(h)::jsonb ORDER BY h.statement_date DESC) FROM (SELECT statement_date, bank_balance, ledger_balance, client_total, balanced, notes, created_at
       FROM projects.trust_reconciliations WHERE tenant_id = p_tenant AND trust_account_id = p_account ORDER BY statement_date DESC LIMIT 12) h), '[]'::jsonb));
END $$;

-- ---------------------------------------------------------------------------------------------
-- Legal: conflict check
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS projects.conflict_checks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  parties text[] NOT NULL,
  matches jsonb NOT NULL DEFAULT '[]',
  match_count int NOT NULL DEFAULT 0,
  decision text NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending','cleared','conflict')),
  decision_notes text,
  project_id uuid REFERENCES projects.projects(id),
  checked_by uuid,
  decided_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  decided_at timestamptz
);

CREATE OR REPLACE FUNCTION projects.conflict_check_run(p_tenant uuid, p_parties text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE names text[]; found jsonb; v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT array_agg(DISTINCT trim(n)) INTO names FROM unnest(p_parties) n WHERE length(trim(n)) >= 2;
  IF names IS NULL THEN RAISE EXCEPTION 'Enter at least one party name (2 letters or more)'; END IF;
  SELECT COALESCE(jsonb_agg(m), '[]'::jsonb) INTO found FROM (
    SELECT DISTINCT ON (kind, id) jsonb_build_object('party', q, 'kind', kind, 'id', id, 'name', name, 'detail', detail) m, kind, id FROM (
      SELECT q, 'contact' kind, c.id, c.name, concat_ws(' · ', c.email, c.phone) detail
        FROM unnest(names) q JOIN crm.contacts c ON c.tenant_id = p_tenant AND (c.name ILIKE '%'||q||'%' OR c.email ILIKE '%'||q||'%')
      UNION ALL
      SELECT q, 'matter', p.id, p.name, concat_ws(' · ', p.number, p.status)
        FROM unnest(names) q JOIN projects.projects p ON p.tenant_id = p_tenant AND (p.name ILIKE '%'||q||'%' OR p.description ILIKE '%'||q||'%')
      UNION ALL
      SELECT q, 'trust', p.id, p.name, 'Named on a trust entry'
        FROM unnest(names) q JOIN projects.trust_entries e ON e.tenant_id = p_tenant AND (e.memo ILIKE '%'||q||'%' OR e.reference ILIKE '%'||q||'%')
        JOIN projects.projects p ON p.id = e.project_id
    ) s ORDER BY kind, id) z;
  INSERT INTO projects.conflict_checks (tenant_id, parties, matches, match_count, checked_by)
  VALUES (p_tenant, names, found, jsonb_array_length(found), auth.uid()) RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'parties', to_jsonb(names), 'matches', found);
END $$;

CREATE OR REPLACE FUNCTION projects.conflict_check_decide(p_tenant uuid, p_check uuid, p_decision text, p_notes text DEFAULT NULL, p_project uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_decision NOT IN ('cleared','conflict') THEN RAISE EXCEPTION 'Choose cleared or conflict'; END IF;
  IF p_project IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Matter not found'; END IF;
  UPDATE projects.conflict_checks SET decision = p_decision, decision_notes = NULLIF(trim(p_notes),''), project_id = p_project,
    decided_by = auth.uid(), decided_at = now()
  WHERE id = p_check AND tenant_id = p_tenant AND decision = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'This check is already decided or was not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.conflict_checks_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb) FROM (
    SELECT k.id, k.parties, k.match_count, k.matches, k.decision, k.decision_notes, k.created_at, k.decided_at, p.name AS matter
    FROM projects.conflict_checks k LEFT JOIN projects.projects p ON p.id = k.project_id
    WHERE k.tenant_id = p_tenant ORDER BY k.created_at DESC LIMIT 100) x), '[]'::jsonb);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Legal: court dates
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS projects.court_dates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  project_id uuid NOT NULL REFERENCES projects.projects(id),
  title text NOT NULL,
  court text,
  judge text,
  starts_at timestamptz NOT NULL,
  remind_days int NOT NULL DEFAULT 3 CHECK (remind_days BETWEEN 0 AND 60),
  status text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled','held','adjourned','cancelled')),
  outcome text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS court_dates_when_idx ON projects.court_dates (tenant_id, starts_at);

CREATE OR REPLACE FUNCTION projects.court_date_save(p_tenant uuid, p_project uuid, p_title text, p_starts_at timestamptz,
  p_court text DEFAULT NULL, p_judge text DEFAULT NULL, p_remind_days int DEFAULT 3, p_id uuid DEFAULT NULL,
  p_status text DEFAULT 'scheduled', p_outcome text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_title),'') = '' OR p_starts_at IS NULL THEN RAISE EXCEPTION 'Enter what the hearing is and when'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Matter not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.court_dates (tenant_id, project_id, title, court, judge, starts_at, remind_days, status, outcome, created_by)
    VALUES (p_tenant, p_project, trim(p_title), NULLIF(trim(p_court),''), NULLIF(trim(p_judge),''), p_starts_at, COALESCE(p_remind_days,3), COALESCE(p_status,'scheduled'), NULLIF(trim(p_outcome),''), auth.uid())
    RETURNING id INTO v;
  ELSE
    UPDATE projects.court_dates SET project_id = p_project, title = trim(p_title), court = NULLIF(trim(p_court),''), judge = NULLIF(trim(p_judge),''),
      starts_at = p_starts_at, remind_days = COALESCE(p_remind_days,3), status = COALESCE(p_status,'scheduled'), outcome = NULLIF(trim(p_outcome),'')
    WHERE id = v AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Hearing not found'; END IF;
  END IF;
  RETURN v;
END $$;

-- Lists hearings and drops a reminder into each member's notifications once a hearing enters its reminder window
CREATE OR REPLACE FUNCTION projects.court_dates_list(p_tenant uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT d.tenant_id, m.user_id, 'Hearing coming up: ' || d.title,
         concat_ws(' · ', p.name, d.court, to_char(d.starts_at, 'DD Mon YYYY HH24:MI')), '/saas/projects/legal?tab=court',
         'court:' || d.id || ':' || to_char(d.starts_at, 'YYYYMMDDHH24MI')
  FROM projects.court_dates d JOIN projects.projects p ON p.id = d.project_id
  JOIN public.tenant_members m ON m.tenant_id = d.tenant_id AND m.role <> 'viewer'
  WHERE d.tenant_id = p_tenant AND d.status = 'scheduled' AND d.starts_at > now()
    AND d.starts_at <= now() + make_interval(days => d.remind_days)
    AND NOT EXISTS (SELECT 1 FROM crm.notifications n WHERE n.tenant_id = d.tenant_id AND n.user_id = m.user_id
                    AND n.dedupe_key = 'court:' || d.id || ':' || to_char(d.starts_at, 'YYYYMMDDHH24MI'));
  RETURN COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.starts_at) FROM (
    SELECT d.id, d.project_id, p.name AS matter, p.number, d.title, d.court, d.judge, d.starts_at, d.remind_days, d.status, d.outcome,
      (d.status = 'scheduled' AND d.starts_at > now() AND d.starts_at <= now() + make_interval(days => d.remind_days)) AS due_soon
    FROM projects.court_dates d JOIN projects.projects p ON p.id = d.project_id
    WHERE d.tenant_id = p_tenant
      AND d.starts_at >= COALESCE(p_from, current_date - 30)::timestamptz
      AND d.starts_at < (COALESCE(p_to, current_date + 365) + 1)::timestamptz) x), '[]'::jsonb);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Agriculture: crop cycles
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS projects.crop_cycles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  project_id uuid REFERENCES projects.projects(id),
  field_name text NOT NULL,
  area numeric(12,2),
  area_unit text NOT NULL DEFAULT 'acre',
  crop text NOT NULL,
  variety text,
  season text,
  planted_on date,
  expected_harvest date,
  harvested_on date,
  yield_qty numeric(14,2),
  yield_unit text NOT NULL DEFAULT 'kg',
  sale_value numeric(14,2),
  status text NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','planted','growing','harvested','failed')),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.crop_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  cycle_id uuid NOT NULL REFERENCES projects.crop_cycles(id) ON DELETE CASCADE,
  cost_date date NOT NULL DEFAULT current_date,
  category text NOT NULL DEFAULT 'other',
  amount numeric(14,2) NOT NULL CHECK (amount >= 0),
  memo text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION projects.crop_cycles_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.planted_on DESC NULLS FIRST, x.created_at DESC) FROM (
    SELECT c.*, (SELECT COALESCE(sum(k.amount),0) FROM projects.crop_costs k WHERE k.cycle_id = c.id AND k.tenant_id = p_tenant) AS total_cost,
      COALESCE((SELECT jsonb_agg(jsonb_build_object('id', k.id, 'cost_date', k.cost_date, 'category', k.category, 'amount', k.amount, 'memo', k.memo) ORDER BY k.cost_date)
        FROM projects.crop_costs k WHERE k.cycle_id = c.id AND k.tenant_id = p_tenant), '[]'::jsonb) AS costs
    FROM projects.crop_cycles c WHERE c.tenant_id = p_tenant) x), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.crop_cycle_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; proj uuid := NULLIF(p_data->>'project_id','')::uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'field_name'),'') = '' OR COALESCE(trim(p_data->>'crop'),'') = '' THEN RAISE EXCEPTION 'Enter the field and the crop'; END IF;
  IF proj IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = proj AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Project not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.crop_cycles (tenant_id, created_by, field_name, crop) VALUES (p_tenant, auth.uid(), trim(p_data->>'field_name'), trim(p_data->>'crop')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.crop_cycles WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Crop cycle not found';
  END IF;
  UPDATE projects.crop_cycles SET project_id = proj, field_name = trim(p_data->>'field_name'), crop = trim(p_data->>'crop'),
    area = NULLIF(p_data->>'area','')::numeric, area_unit = COALESCE(NULLIF(p_data->>'area_unit',''),'acre'),
    variety = NULLIF(trim(p_data->>'variety'),''), season = NULLIF(trim(p_data->>'season'),''),
    planted_on = NULLIF(p_data->>'planted_on','')::date, expected_harvest = NULLIF(p_data->>'expected_harvest','')::date,
    harvested_on = NULLIF(p_data->>'harvested_on','')::date, yield_qty = NULLIF(p_data->>'yield_qty','')::numeric,
    yield_unit = COALESCE(NULLIF(p_data->>'yield_unit',''),'kg'), sale_value = NULLIF(p_data->>'sale_value','')::numeric,
    status = COALESCE(NULLIF(p_data->>'status',''),'planned'), notes = NULLIF(trim(p_data->>'notes'),'')
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.crop_cost_add(p_tenant uuid, p_cycle uuid, p_amount numeric, p_category text DEFAULT 'other', p_date date DEFAULT current_date, p_memo text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_amount IS NULL OR p_amount < 0 THEN RAISE EXCEPTION 'Enter the cost amount'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.crop_cycles WHERE id = p_cycle AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Crop cycle not found'; END IF;
  INSERT INTO projects.crop_costs (tenant_id, cycle_id, cost_date, category, amount, memo, created_by)
  VALUES (p_tenant, p_cycle, COALESCE(p_date, current_date), COALESCE(NULLIF(trim(p_category),''),'other'), p_amount, NULLIF(trim(p_memo),''), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.crop_cost_remove(p_tenant uuid, p_cost uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.crop_costs WHERE id = p_cost AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Agriculture: livestock register
-- ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS projects.animals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  tag text NOT NULL,
  name text,
  species text NOT NULL,
  breed text,
  sex text CHECK (sex IN ('female','male','unknown')),
  herd text,
  born_on date,
  mother_id uuid REFERENCES projects.animals(id),
  status text NOT NULL DEFAULT 'alive' CHECK (status IN ('alive','sold','dead')),
  acquired_on date,
  sold_on date,
  sale_price numeric(14,2),
  buyer_contact_id uuid REFERENCES crm.contacts(id),
  died_on date,
  death_cause text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, tag)
);
CREATE TABLE IF NOT EXISTS projects.animal_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  animal_id uuid NOT NULL REFERENCES projects.animals(id),
  event_date date NOT NULL DEFAULT current_date,
  kind text NOT NULL CHECK (kind IN ('birth','health','vaccination','treatment','weight','sale','death','note')),
  details text,
  weight numeric(10,2),
  cost numeric(14,2),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS animal_events_animal_idx ON projects.animal_events (tenant_id, animal_id);

CREATE OR REPLACE FUNCTION projects.livestock_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object(
    'animals', COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.tag) FROM (
      SELECT a.*, mo.tag AS mother_tag, b.name AS buyer,
        (SELECT max(e.event_date) FROM projects.animal_events e WHERE e.animal_id = a.id AND e.tenant_id = p_tenant) AS last_event,
        (SELECT e.weight FROM projects.animal_events e WHERE e.animal_id = a.id AND e.tenant_id = p_tenant AND e.weight IS NOT NULL ORDER BY e.event_date DESC, e.created_at DESC LIMIT 1) AS last_weight
      FROM projects.animals a LEFT JOIN projects.animals mo ON mo.id = a.mother_id
      LEFT JOIN crm.contacts b ON b.id = a.buyer_contact_id AND b.tenant_id = p_tenant
      WHERE a.tenant_id = p_tenant) x), '[]'::jsonb),
    'herds', COALESCE((SELECT jsonb_agg(jsonb_build_object('herd', h, 'alive', n) ORDER BY h) FROM (
      SELECT COALESCE(herd,'No herd') h, count(*) n FROM projects.animals WHERE tenant_id = p_tenant AND status = 'alive' GROUP BY 1) s), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.animal_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; mother uuid := NULLIF(p_data->>'mother_id','')::uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'tag'),'') = '' OR COALESCE(trim(p_data->>'species'),'') = '' THEN RAISE EXCEPTION 'Enter the tag number and species'; END IF;
  IF mother IS NOT NULL AND (mother = v OR NOT EXISTS (SELECT 1 FROM projects.animals WHERE id = mother AND tenant_id = p_tenant)) THEN RAISE EXCEPTION 'Mother not found'; END IF;
  IF EXISTS (SELECT 1 FROM projects.animals WHERE tenant_id = p_tenant AND lower(tag) = lower(trim(p_data->>'tag')) AND id IS DISTINCT FROM v) THEN
    RAISE EXCEPTION 'Tag % is already in the register', trim(p_data->>'tag'); END IF;
  IF v IS NULL THEN
    INSERT INTO projects.animals (tenant_id, tag, species, created_by) VALUES (p_tenant, trim(p_data->>'tag'), trim(p_data->>'species'), auth.uid()) RETURNING id INTO v;
    IF NULLIF(p_data->>'born_on','') IS NOT NULL AND mother IS NOT NULL THEN
      INSERT INTO projects.animal_events (tenant_id, animal_id, event_date, kind, details, created_by)
      VALUES (p_tenant, mother, (p_data->>'born_on')::date, 'birth', 'Gave birth to ' || trim(p_data->>'tag'), auth.uid());
    END IF;
    INSERT INTO projects.animal_events (tenant_id, animal_id, event_date, kind, details, created_by)
    VALUES (p_tenant, v, COALESCE(NULLIF(p_data->>'born_on','')::date, NULLIF(p_data->>'acquired_on','')::date, current_date),
            CASE WHEN NULLIF(p_data->>'born_on','') IS NOT NULL AND NULLIF(p_data->>'acquired_on','') IS NULL THEN 'birth' ELSE 'note' END,
            CASE WHEN NULLIF(p_data->>'acquired_on','') IS NOT NULL THEN 'Added to register (bought in)' ELSE 'Added to register' END, auth.uid());
  ELSIF NOT EXISTS (SELECT 1 FROM projects.animals WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Animal not found';
  END IF;
  UPDATE projects.animals SET tag = trim(p_data->>'tag'), species = trim(p_data->>'species'), name = NULLIF(trim(p_data->>'name'),''),
    breed = NULLIF(trim(p_data->>'breed'),''), sex = COALESCE(NULLIF(p_data->>'sex',''),'unknown'), herd = NULLIF(trim(p_data->>'herd'),''),
    born_on = NULLIF(p_data->>'born_on','')::date, mother_id = mother, acquired_on = NULLIF(p_data->>'acquired_on','')::date,
    notes = NULLIF(trim(p_data->>'notes'),'')
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

-- Health events, weights, and the two exits (sale, death) which also change the animal's status
CREATE OR REPLACE FUNCTION projects.animal_event_add(p_tenant uuid, p_animal uuid, p_kind text, p_date date DEFAULT current_date,
  p_details text DEFAULT NULL, p_weight numeric DEFAULT NULL, p_cost numeric DEFAULT NULL, p_buyer uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; st text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT status INTO st FROM projects.animals WHERE id = p_animal AND tenant_id = p_tenant FOR UPDATE;
  IF st IS NULL THEN RAISE EXCEPTION 'Animal not found'; END IF;
  IF p_kind NOT IN ('health','vaccination','treatment','weight','sale','death','note') THEN RAISE EXCEPTION 'Unknown event type'; END IF;
  IF p_kind IN ('sale','death') AND st <> 'alive' THEN RAISE EXCEPTION 'This animal is already marked %', st; END IF;
  IF p_kind = 'weight' AND (p_weight IS NULL OR p_weight <= 0) THEN RAISE EXCEPTION 'Enter the weight'; END IF;
  IF p_buyer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_buyer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Buyer not found'; END IF;
  INSERT INTO projects.animal_events (tenant_id, animal_id, event_date, kind, details, weight, cost, created_by)
  VALUES (p_tenant, p_animal, COALESCE(p_date, current_date), p_kind, NULLIF(trim(p_details),''), p_weight, CASE WHEN p_kind = 'sale' THEN NULL ELSE p_cost END, auth.uid())
  RETURNING id INTO v;
  IF p_kind = 'sale' THEN
    UPDATE projects.animals SET status = 'sold', sold_on = COALESCE(p_date, current_date), sale_price = p_cost, buyer_contact_id = p_buyer WHERE id = p_animal;
  ELSIF p_kind = 'death' THEN
    UPDATE projects.animals SET status = 'dead', died_on = COALESCE(p_date, current_date), death_cause = NULLIF(trim(p_details),'') WHERE id = p_animal;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.animal_events_list(p_tenant uuid, p_animal uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(row_to_json(x)::jsonb ORDER BY x.event_date DESC, x.created_at DESC) FROM (
    SELECT e.id, e.event_date, e.kind, e.details, e.weight, e.cost, e.created_at FROM projects.animal_events e
    WHERE e.tenant_id = p_tenant AND e.animal_id = p_animal) x), '[]'::jsonb);
END $$;

-- ---------------------------------------------------------------------------------------------
-- RLS: tables are reached only through the functions above
-- ---------------------------------------------------------------------------------------------
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['trust_accounts','trust_entries','trust_reconciliations','conflict_checks','court_dates','crop_cycles','crop_costs','animals','animal_events'] LOOP
    EXECUTE format('ALTER TABLE projects.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON projects.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

DO $$ DECLARE f text; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'projects' AND p.proname IN ('trust_require_manager','trust_overview','trust_account_save','trust_ledger','trust_record','trust_reconcile',
      'conflict_check_run','conflict_check_decide','conflict_checks_list','court_date_save','court_dates_list',
      'crop_cycles_list','crop_cycle_save','crop_cost_add','crop_cost_remove','livestock_list','animal_save','animal_event_add','animal_events_list','trust_entries_immutable')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    IF f NOT LIKE '%trust_entries_immutable%' AND f NOT LIKE '%trust_require_manager%' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
