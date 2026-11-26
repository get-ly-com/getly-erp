-- 914: recurring bills and recurring journals, bulk actions on invoice, bill, people and item lists,
-- and saved views on the people, items and bills lists.
--
-- Recurring bills and journals work like recurring invoices (accounting.run_recurring_invoices): nothing happens
-- on its own; someone presses "Create due bills" or "Post due journals" and every plan catches up to that date.
-- A plan that hits a problem (locked books, an inactive account, an approval limit) stops for that run and says why.
--
-- Bulk actions go through the same tables and triggers the single-row screens use, so every rule still applies
-- (only drafts can be deleted, a bill over the approval limit needs an owner or admin, a void reverses the ledger).
-- Each row is tried on its own: one refusal never stops the rest, and the result says which rows were skipped.
--
-- Shared check constraints are extended append-only from their live definition:
--   accounting.journal_entries.source_type gets 'recurring_journal'
--   crm.saved_views.entity gets 'employee', 'item', 'bill'

-- ---------- Append-only check constraint changes ----------

DO $$
DECLARE
  v_def TEXT;
  v_values TEXT[];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'accounting.journal_entries'::regclass AND conname = 'journal_entries_source_type_check';
  -- The live list is the {...} array literal inside the definition
  v_values := string_to_array(substring(v_def FROM '\{([^}]*)\}'), ',');
  IF v_values IS NULL OR cardinality(v_values) < 10 THEN
    RAISE EXCEPTION 'Could not read the live source_type list: %', v_def;
  END IF;
  IF NOT 'recurring_journal' = ANY (v_values) THEN
    v_values := array_append(v_values, 'recurring_journal');
    ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
    EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_values);
  END IF;

  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'crm.saved_views'::regclass AND conname = 'saved_views_entity_check';
  SELECT array_agg(m[1]) INTO v_values FROM regexp_matches(v_def, '''([a-z_0-9]+)''', 'g') m;
  IF NOT ('employee' = ANY (v_values) AND 'item' = ANY (v_values) AND 'bill' = ANY (v_values)) THEN
    SELECT array_agg(DISTINCT x) INTO v_values FROM unnest(v_values || ARRAY['employee', 'item', 'bill']) x;
    ALTER TABLE crm.saved_views DROP CONSTRAINT saved_views_entity_check;
    EXECUTE format('ALTER TABLE crm.saved_views ADD CONSTRAINT saved_views_entity_check CHECK (entity = ANY (%L::text[]))', v_values);
  END IF;
END $$;

-- ---------- Tables ----------

CREATE TABLE IF NOT EXISTS accounting.recurring_bills (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  vendor_id UUID NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  vendor_ref TEXT CHECK (vendor_ref IS NULL OR length(vendor_ref) <= 80),
  frequency TEXT NOT NULL DEFAULT 'monthly' CHECK (frequency IN ('weekly', 'monthly', 'quarterly', 'yearly')),
  start_date DATE NOT NULL,
  end_date DATE,
  due_days INT NOT NULL DEFAULT 30 CHECK (due_days BETWEEN 0 AND 365),
  currency TEXT,
  exchange_rate NUMERIC NOT NULL DEFAULT 1 CHECK (exchange_rate > 0),
  line_items JSONB NOT NULL DEFAULT '[]'::jsonb,
  notes TEXT CHECK (notes IS NULL OR length(notes) <= 1000),
  auto_approve BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  runs_done INT NOT NULL DEFAULT 0 CHECK (runs_done >= 0),
  last_run_on DATE,
  last_problem TEXT,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (end_date IS NULL OR end_date >= start_date)
);
CREATE INDEX IF NOT EXISTS idx_recurring_bills_tenant ON accounting.recurring_bills (tenant_id);
CREATE INDEX IF NOT EXISTS idx_recurring_bills_vendor ON accounting.recurring_bills (vendor_id);

CREATE TABLE IF NOT EXISTS accounting.recurring_journals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  memo TEXT NOT NULL CHECK (length(btrim(memo)) BETWEEN 1 AND 200),
  frequency TEXT NOT NULL DEFAULT 'monthly' CHECK (frequency IN ('weekly', 'monthly', 'quarterly', 'yearly')),
  start_date DATE NOT NULL,
  end_date DATE,
  lines JSONB NOT NULL DEFAULT '[]'::jsonb,
  is_active BOOLEAN NOT NULL DEFAULT true,
  runs_done INT NOT NULL DEFAULT 0 CHECK (runs_done >= 0),
  last_run_on DATE,
  last_problem TEXT,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (end_date IS NULL OR end_date >= start_date)
);
CREATE INDEX IF NOT EXISTS idx_recurring_journals_tenant ON accounting.recurring_journals (tenant_id);

-- What each run created. One row per plan and date, so a date is never created twice.
CREATE TABLE IF NOT EXISTS accounting.recurring_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('bill', 'journal')),
  plan_id UUID NOT NULL,
  run_date DATE NOT NULL,
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  approved BOOLEAN NOT NULL DEFAULT false,
  note TEXT,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (kind, plan_id, run_date)
);
CREATE INDEX IF NOT EXISTS idx_recurring_runs_tenant ON accounting.recurring_runs (tenant_id, kind, plan_id);
CREATE INDEX IF NOT EXISTS idx_recurring_runs_bill ON accounting.recurring_runs (bill_id);
CREATE INDEX IF NOT EXISTS idx_recurring_runs_entry ON accounting.recurring_runs (entry_id);

ALTER TABLE accounting.recurring_bills ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.recurring_journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.recurring_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_rows ON accounting.recurring_bills;
DROP POLICY IF EXISTS tenant_rows ON accounting.recurring_journals;
DROP POLICY IF EXISTS tenant_rows ON accounting.recurring_runs;
CREATE POLICY tenant_rows ON accounting.recurring_bills FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
CREATE POLICY tenant_rows ON accounting.recurring_journals FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
CREATE POLICY tenant_rows ON accounting.recurring_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
-- Writes only go through the functions below
GRANT SELECT ON accounting.recurring_bills, accounting.recurring_journals, accounting.recurring_runs TO authenticated;

-- ---------- Helpers ----------

-- Readers: any member whose access is not switched off for accounting
CREATE OR REPLACE FUNCTION accounting.recurring_can_read(p_tenant UUID)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF access.gate(p_tenant, 'accounting.view') = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, 'accounting.view') USING ERRCODE = '42501';
  END IF;
END $$;

-- The date of run number p_n (0 based) of a schedule. A plan that starts on the last day of a month
-- stays on the last day (30 Sep, 31 Oct, 30 Nov), which is what month-end accruals need.
CREATE OR REPLACE FUNCTION accounting.recurring_date(p_start DATE, p_frequency TEXT, p_n INT)
RETURNS DATE LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE
    WHEN p_frequency = 'weekly' THEN p_start + 7 * p_n
    WHEN p_start = (date_trunc('month', p_start) + interval '1 month' - interval '1 day')::date THEN
      (date_trunc('month', p_start) + make_interval(months => 1 + p_n * CASE p_frequency WHEN 'monthly' THEN 1 WHEN 'quarterly' THEN 3 ELSE 12 END)
        - interval '1 day')::date
    ELSE (p_start + make_interval(months => p_n * CASE p_frequency WHEN 'monthly' THEN 1 WHEN 'quarterly' THEN 3 ELSE 12 END))::date END;
$$;

CREATE OR REPLACE FUNCTION accounting.recurring_next(p_start DATE, p_end DATE, p_frequency TEXT, p_runs INT)
RETURNS DATE LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_end IS NULL OR accounting.recurring_date(p_start, p_frequency, p_runs) <= p_end
    THEN accounting.recurring_date(p_start, p_frequency, p_runs) END;
$$;

-- What the plan forms pick from, so the page needs one call
CREATE OR REPLACE FUNCTION accounting.recurring_options(p_tenant UUID, p_kind TEXT)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object(
    'base_currency', accounting.base_currency(p_tenant),
    'vendors', CASE WHEN p_kind = 'bill' THEN (SELECT coalesce(json_agg(json_build_object('id', v.id, 'name', v.name, 'is_active', v.is_active) ORDER BY v.name), '[]'::json)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant) ELSE '[]'::json END,
    'accounts', (SELECT coalesce(json_agg(json_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type, 'is_active', a.is_active) ORDER BY a.code), '[]'::json)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant
        AND (p_kind <> 'bill' OR (a.type IN ('expense', 'asset') AND NOT a.is_cash AND a.code NOT IN ('1200', '1300', '1400', '1590')))),
    'tax_rates', (SELECT coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active) ORDER BY t.name), '[]'::json)
      FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant),
    'cost_centers', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'code', c.code, 'name', c.name, 'is_active', c.is_active) ORDER BY c.code), '[]'::json)
      FROM accounting.cost_centers c WHERE c.tenant_id = p_tenant),
    'people', grc.people(p_tenant)
  );
$$;

-- ---------- Recurring bills ----------

CREATE OR REPLACE FUNCTION accounting.recurring_bill_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.recurring_can_read(p_tenant);
  SELECT json_build_object(
    'plans', (SELECT coalesce(json_agg(json_build_object(
        'id', p.id, 'name', p.name, 'vendor_id', p.vendor_id, 'vendor', v.name, 'vendor_ref', p.vendor_ref,
        'frequency', p.frequency, 'start_date', p.start_date, 'end_date', p.end_date, 'due_days', p.due_days,
        'currency', coalesce(p.currency, accounting.base_currency(p_tenant)), 'exchange_rate', p.exchange_rate,
        'line_items', p.line_items, 'notes', p.notes, 'auto_approve', p.auto_approve, 'is_active', p.is_active,
        'runs_done', p.runs_done, 'last_run_on', p.last_run_on, 'last_problem', p.last_problem,
        'next_on', accounting.recurring_next(p.start_date, p.end_date, p.frequency, p.runs_done),
        'net', (SELECT coalesce(sum(round(coalesce(nullif(l->>'amount', '')::numeric, 0), 2)), 0) FROM jsonb_array_elements(p.line_items) l),
        'created_by', p.created_by, 'created_by_name', grc.person_name(p.created_by), 'created_at', p.created_at,
        'runs', (SELECT coalesce(json_agg(json_build_object('run_date', r.run_date, 'bill_id', r.bill_id, 'bill_number', b.bill_number,
            'status', b.status, 'approved', r.approved, 'note', r.note) ORDER BY r.run_date DESC), '[]'::json)
          FROM (SELECT * FROM accounting.recurring_runs r0 WHERE r0.kind = 'bill' AND r0.plan_id = p.id ORDER BY r0.run_date DESC LIMIT 12) r
          LEFT JOIN accounting.bills b ON b.id = r.bill_id)
      ) ORDER BY NOT p.is_active, p.name), '[]'::json)
      FROM accounting.recurring_bills p JOIN accounting.vendors v ON v.id = p.vendor_id WHERE p.tenant_id = p_tenant),
    'options', accounting.recurring_options(p_tenant, 'bill')
  ) INTO result;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION accounting.recurring_bill_save(p_tenant UUID, p_id UUID, p JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  existing accounting.recurring_bills;
  v_id UUID := p_id;
  v_vendor UUID := nullif(p->>'vendor_id', '')::uuid;
  v_start DATE := nullif(p->>'start_date', '')::date;
  v_end DATE := nullif(p->>'end_date', '')::date;
  v_frequency TEXT := coalesce(nullif(p->>'frequency', ''), 'monthly');
  v_due INT := coalesce(nullif(p->>'due_days', '')::int, 30);
  v_home TEXT := accounting.base_currency(p_tenant);
  v_currency TEXT := upper(coalesce(nullif(btrim(p->>'currency'), ''), v_home));
  v_rate NUMERIC := coalesce(nullif(p->>'exchange_rate', '')::numeric, 1);
  v_lines JSONB := coalesce(p->'line_items', '[]'::jsonb);
  v_clean JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF length(btrim(p->>'name')) > 120 THEN RAISE EXCEPTION 'Keep the name under 120 characters'; END IF;
  IF v_vendor IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a vendor';
  END IF;
  IF v_frequency NOT IN ('weekly', 'monthly', 'quarterly', 'yearly') THEN RAISE EXCEPTION 'Choose how often'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Choose the first bill date'; END IF;
  IF v_end < v_start THEN RAISE EXCEPTION 'The last date can''t be before the first bill'; END IF;
  IF v_due < 0 OR v_due > 365 THEN RAISE EXCEPTION 'Due after must be between 0 and 365 days'; END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code'; END IF;
  IF v_currency = v_home THEN v_rate := 1; END IF;
  IF v_rate <= 0 THEN RAISE EXCEPTION 'Enter an exchange rate above 0'; END IF;
  IF length(coalesce(p->>'vendor_ref', '')) > 80 THEN RAISE EXCEPTION 'Keep their reference under 80 characters'; END IF;
  IF length(coalesce(p->>'notes', '')) > 1000 THEN RAISE EXCEPTION 'Keep the notes under 1000 characters'; END IF;

  IF jsonb_typeof(v_lines) <> 'array' OR jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Add at least one line'; END IF;
  IF jsonb_array_length(v_lines) > 50 THEN RAISE EXCEPTION 'A bill can have up to 50 lines'; END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    LEFT JOIN accounting.accounts a ON a.id::text = l->>'account_id' AND a.tenant_id = p_tenant
      AND a.type IN ('expense', 'asset') AND NOT a.is_cash AND a.code NOT IN ('1200', '1300', '1400', '1590')
    WHERE a.id IS NULL OR coalesce(nullif(l->>'amount', '')::numeric, 0) <= 0
  ) THEN
    RAISE EXCEPTION 'Each line needs an expense or asset account and an amount';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    LEFT JOIN accounting.tax_rates t ON t.id::text = l->>'tax_rate_id' AND t.tenant_id = p_tenant
    WHERE coalesce(l->>'tax_rate_id', '') <> '' AND t.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Tax rate not found';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    LEFT JOIN accounting.cost_centers c ON c.id::text = l->>'cost_center_id' AND c.tenant_id = p_tenant
    WHERE coalesce(l->>'cost_center_id', '') <> '' AND c.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Cost center not found';
  END IF;
  SELECT jsonb_agg(jsonb_build_object(
      'description', left(btrim(coalesce(l->>'description', '')), 200),
      'account_id', l->>'account_id',
      'amount', round((l->>'amount')::numeric, 2),
      'tax_rate_id', coalesce(l->>'tax_rate_id', ''),
      'cost_center_id', coalesce(l->>'cost_center_id', '')) ORDER BY n)
    INTO v_clean FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n);

  IF v_id IS NULL THEN
    INSERT INTO accounting.recurring_bills (tenant_id, name, vendor_id, vendor_ref, frequency, start_date, end_date, due_days,
        currency, exchange_rate, line_items, notes, auto_approve)
      VALUES (p_tenant, btrim(p->>'name'), v_vendor, nullif(btrim(coalesce(p->>'vendor_ref', '')), ''), v_frequency, v_start, v_end, v_due,
        v_currency, v_rate, v_clean, nullif(btrim(coalesce(p->>'notes', '')), ''), coalesce((p->>'auto_approve')::boolean, false))
      RETURNING id INTO v_id;
  ELSE
    SELECT * INTO existing FROM accounting.recurring_bills WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Recurring bill not found'; END IF;
    IF existing.runs_done > 0 AND (v_start <> existing.start_date OR v_frequency <> existing.frequency) THEN
      RAISE EXCEPTION 'Bills were already created from this plan, so its first date and how often can''t change. Set a last date and start a new plan instead.';
    END IF;
    UPDATE accounting.recurring_bills SET
      name = btrim(p->>'name'), vendor_id = v_vendor, vendor_ref = nullif(btrim(coalesce(p->>'vendor_ref', '')), ''),
      frequency = v_frequency, start_date = v_start, end_date = v_end, due_days = v_due, currency = v_currency,
      exchange_rate = v_rate, line_items = v_clean, notes = nullif(btrim(coalesce(p->>'notes', '')), ''),
      auto_approve = coalesce((p->>'auto_approve')::boolean, false), updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.recurring_bill_set_active(p_tenant UUID, p_id UUID, p_active BOOLEAN)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.recurring_bills SET is_active = coalesce(p_active, false), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Recurring bill not found'; END IF;
END $$;

-- Creates every bill that is due up to p_through. Bills are drafts unless the plan says approve straight away;
-- an approval the rules refuse (for example over the approval limit) leaves that bill as a draft and says so.
CREATE OR REPLACE FUNCTION accounting.run_recurring_bills(p_tenant UUID, p_through DATE)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  plan accounting.recurring_bills;
  run_date DATE;
  v_bill UUID;
  v_approved BOOLEAN;
  v_note TEXT;
  v_count INT;
  created INT := 0;
  approved INT := 0;
  problems JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_through IS NULL THEN RAISE EXCEPTION 'Choose a date'; END IF;
  IF p_through > current_date + 366 THEN RAISE EXCEPTION 'Choose a date within the next year'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 914));

  FOR plan IN SELECT * FROM accounting.recurring_bills WHERE tenant_id = p_tenant AND is_active ORDER BY name FOR UPDATE LOOP
    v_count := 0;
    UPDATE accounting.recurring_bills SET last_problem = NULL WHERE id = plan.id;
    LOOP
      run_date := accounting.recurring_date(plan.start_date, plan.frequency, plan.runs_done);
      EXIT WHEN run_date > p_through OR run_date > plan.end_date OR v_count >= 120;
      v_bill := NULL;
      v_approved := false;
      v_note := NULL;
      BEGIN
        INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, line_items, currency, exchange_rate, notes)
          VALUES (p_tenant, plan.vendor_id, plan.vendor_ref, run_date, run_date + plan.due_days,
            plan.line_items, plan.currency, plan.exchange_rate, coalesce(plan.notes, 'From recurring bill ' || plan.name))
          RETURNING id INTO v_bill;
      EXCEPTION WHEN OTHERS THEN
        problems := problems || jsonb_build_object('plan', plan.name, 'date', run_date, 'message', SQLERRM);
        UPDATE accounting.recurring_bills SET last_problem = left(SQLERRM, 300) WHERE id = plan.id;
        EXIT;
      END;
      IF plan.auto_approve THEN
        BEGIN
          UPDATE accounting.bills SET status = 'open', updated_at = now() WHERE id = v_bill AND tenant_id = p_tenant;
          v_approved := true;
        EXCEPTION WHEN OTHERS THEN
          v_note := 'Left as a draft: ' || SQLERRM;
        END;
      END IF;
      INSERT INTO accounting.recurring_runs (tenant_id, kind, plan_id, run_date, bill_id, approved, note)
        VALUES (p_tenant, 'bill', plan.id, run_date, v_bill, v_approved, v_note);
      plan.runs_done := plan.runs_done + 1;
      v_count := v_count + 1;
      created := created + 1;
      IF v_approved THEN approved := approved + 1; END IF;
      UPDATE accounting.recurring_bills SET runs_done = plan.runs_done, last_run_on = run_date,
        last_problem = coalesce(v_note, last_problem) WHERE id = plan.id;
    END LOOP;
  END LOOP;

  RETURN json_build_object('created', created, 'approved', approved, 'problems', problems);
END $$;

-- ---------- Recurring journals ----------

CREATE OR REPLACE FUNCTION accounting.recurring_journal_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.recurring_can_read(p_tenant);
  SELECT json_build_object(
    'plans', (SELECT coalesce(json_agg(json_build_object(
        'id', p.id, 'name', p.name, 'memo', p.memo, 'frequency', p.frequency, 'start_date', p.start_date, 'end_date', p.end_date,
        'lines', p.lines, 'is_active', p.is_active, 'runs_done', p.runs_done, 'last_run_on', p.last_run_on, 'last_problem', p.last_problem,
        'next_on', accounting.recurring_next(p.start_date, p.end_date, p.frequency, p.runs_done),
        'total', (SELECT coalesce(sum(round(coalesce(nullif(l->>'debit', '')::numeric, 0), 2)), 0) FROM jsonb_array_elements(p.lines) l),
        'created_by', p.created_by, 'created_by_name', grc.person_name(p.created_by), 'created_at', p.created_at,
        'runs', (SELECT coalesce(json_agg(json_build_object('run_date', r.run_date, 'entry_id', r.entry_id, 'entry_number', e.entry_number)
            ORDER BY r.run_date DESC), '[]'::json)
          FROM (SELECT * FROM accounting.recurring_runs r0 WHERE r0.kind = 'journal' AND r0.plan_id = p.id ORDER BY r0.run_date DESC LIMIT 12) r
          LEFT JOIN accounting.journal_entries e ON e.id = r.entry_id)
      ) ORDER BY NOT p.is_active, p.name), '[]'::json)
      FROM accounting.recurring_journals p WHERE p.tenant_id = p_tenant),
    'options', accounting.recurring_options(p_tenant, 'journal')
  ) INTO result;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION accounting.recurring_journal_save(p_tenant UUID, p_id UUID, p JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  existing accounting.recurring_journals;
  v_id UUID := p_id;
  v_start DATE := nullif(p->>'start_date', '')::date;
  v_end DATE := nullif(p->>'end_date', '')::date;
  v_frequency TEXT := coalesce(nullif(p->>'frequency', ''), 'monthly');
  v_lines JSONB := coalesce(p->'lines', '[]'::jsonb);
  v_clean JSONB;
  v_debit NUMERIC;
  v_credit NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(btrim(coalesce(p->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF length(btrim(p->>'name')) > 120 THEN RAISE EXCEPTION 'Keep the name under 120 characters'; END IF;
  IF length(btrim(coalesce(p->>'memo', ''))) = 0 THEN RAISE EXCEPTION 'A description is required'; END IF;
  IF length(btrim(p->>'memo')) > 200 THEN RAISE EXCEPTION 'Keep the description under 200 characters'; END IF;
  IF v_frequency NOT IN ('weekly', 'monthly', 'quarterly', 'yearly') THEN RAISE EXCEPTION 'Choose how often'; END IF;
  IF v_start IS NULL THEN RAISE EXCEPTION 'Choose the first posting date'; END IF;
  IF v_end < v_start THEN RAISE EXCEPTION 'The last date can''t be before the first posting'; END IF;

  IF jsonb_typeof(v_lines) <> 'array' OR jsonb_array_length(v_lines) < 2 THEN RAISE EXCEPTION 'A journal entry needs at least two lines'; END IF;
  IF jsonb_array_length(v_lines) > 50 THEN RAISE EXCEPTION 'A journal can have up to 50 lines'; END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    LEFT JOIN accounting.accounts a ON a.id::text = l->>'account_id' AND a.tenant_id = p_tenant
    WHERE a.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Choose an account on every line';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    WHERE coalesce(nullif(l->>'debit', '')::numeric, 0) < 0 OR coalesce(nullif(l->>'credit', '')::numeric, 0) < 0
      OR (coalesce(nullif(l->>'debit', '')::numeric, 0) > 0) = (coalesce(nullif(l->>'credit', '')::numeric, 0) > 0)
  ) THEN
    RAISE EXCEPTION 'Each line needs a debit or a credit, not both';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_lines) l
    LEFT JOIN accounting.cost_centers c ON c.id::text = l->>'cost_center_id' AND c.tenant_id = p_tenant
    WHERE coalesce(l->>'cost_center_id', '') <> '' AND c.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Cost center not found';
  END IF;
  SELECT coalesce(sum(round(coalesce(nullif(l->>'debit', '')::numeric, 0), 2)), 0),
         coalesce(sum(round(coalesce(nullif(l->>'credit', '')::numeric, 0), 2)), 0)
    INTO v_debit, v_credit FROM jsonb_array_elements(v_lines) l;
  IF v_debit <> v_credit THEN RAISE EXCEPTION 'Debits (%) must equal credits (%)', v_debit, v_credit; END IF;
  IF v_debit = 0 THEN RAISE EXCEPTION 'A journal entry needs an amount'; END IF;

  SELECT jsonb_agg(jsonb_build_object(
      'account_id', l->>'account_id',
      'cost_center_id', nullif(l->>'cost_center_id', ''),
      'debit', round(coalesce(nullif(l->>'debit', '')::numeric, 0), 2),
      'credit', round(coalesce(nullif(l->>'credit', '')::numeric, 0), 2)) ORDER BY n)
    INTO v_clean FROM jsonb_array_elements(v_lines) WITH ORDINALITY x(l, n);

  IF v_id IS NULL THEN
    INSERT INTO accounting.recurring_journals (tenant_id, name, memo, frequency, start_date, end_date, lines)
      VALUES (p_tenant, btrim(p->>'name'), btrim(p->>'memo'), v_frequency, v_start, v_end, v_clean)
      RETURNING id INTO v_id;
  ELSE
    SELECT * INTO existing FROM accounting.recurring_journals WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Recurring journal not found'; END IF;
    IF existing.runs_done > 0 AND (v_start <> existing.start_date OR v_frequency <> existing.frequency) THEN
      RAISE EXCEPTION 'Entries were already posted from this plan, so its first date and how often can''t change. Set a last date and start a new plan instead.';
    END IF;
    UPDATE accounting.recurring_journals SET
      name = btrim(p->>'name'), memo = btrim(p->>'memo'), frequency = v_frequency, start_date = v_start,
      end_date = v_end, lines = v_clean, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION accounting.recurring_journal_set_active(p_tenant UUID, p_id UUID, p_active BOOLEAN)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.recurring_journals SET is_active = coalesce(p_active, false), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Recurring journal not found'; END IF;
END $$;

-- Posts every entry that is due up to p_through, through the same insert_entry every journal uses
-- (lock date, balance and account checks). Each posted entry can be reversed from the journal as usual.
CREATE OR REPLACE FUNCTION accounting.run_recurring_journals(p_tenant UUID, p_through DATE)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  plan accounting.recurring_journals;
  run_date DATE;
  v_entry UUID;
  v_count INT;
  posted INT := 0;
  problems JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_through IS NULL THEN RAISE EXCEPTION 'Choose a date'; END IF;
  IF p_through > current_date + 366 THEN RAISE EXCEPTION 'Choose a date within the next year'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 915));

  FOR plan IN SELECT * FROM accounting.recurring_journals WHERE tenant_id = p_tenant AND is_active ORDER BY name FOR UPDATE LOOP
    v_count := 0;
    UPDATE accounting.recurring_journals SET last_problem = NULL WHERE id = plan.id;
    LOOP
      run_date := accounting.recurring_date(plan.start_date, plan.frequency, plan.runs_done);
      EXIT WHEN run_date > p_through OR run_date > plan.end_date OR v_count >= 120;
      BEGIN
        IF EXISTS (
          SELECT 1 FROM jsonb_array_elements(plan.lines) l
          JOIN accounting.accounts a ON a.id::text = l->>'account_id'
          WHERE NOT a.is_active
        ) THEN
          RAISE EXCEPTION 'An account on this plan is inactive';
        END IF;
        v_entry := accounting.insert_entry(p_tenant, run_date, plan.memo, 'recurring_journal', plan.id, NULL, plan.lines);
      EXCEPTION WHEN OTHERS THEN
        problems := problems || jsonb_build_object('plan', plan.name, 'date', run_date, 'message', SQLERRM);
        UPDATE accounting.recurring_journals SET last_problem = left(SQLERRM, 300) WHERE id = plan.id;
        EXIT;
      END;
      INSERT INTO accounting.recurring_runs (tenant_id, kind, plan_id, run_date, entry_id)
        VALUES (p_tenant, 'journal', plan.id, run_date, v_entry);
      plan.runs_done := plan.runs_done + 1;
      v_count := v_count + 1;
      posted := posted + 1;
      UPDATE accounting.recurring_journals SET runs_done = plan.runs_done, last_run_on = run_date WHERE id = plan.id;
    END LOOP;
  END LOOP;

  RETURN json_build_object('posted', posted, 'problems', problems);
END $$;

-- ---------- Delete path (both kinds). What a plan already created stays. ----------

CREATE OR REPLACE FUNCTION accounting.recurring_plan_delete(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind = 'bill' THEN
    DELETE FROM accounting.recurring_bills WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'journal' THEN
    DELETE FROM accounting.recurring_journals WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Unknown plan';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  DELETE FROM accounting.recurring_runs WHERE tenant_id = p_tenant AND kind = p_kind AND plan_id = p_id;
END $$;

-- ---------- Bulk actions ----------

-- Refuses a bulk delete when the person's access switches deleting off, even though editing is on
CREATE OR REPLACE FUNCTION accounting.bulk_check(p_tenant UUID, p_ids UUID[], p_delete_key TEXT, p_is_delete BOOLEAN)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_ids IS NULL OR cardinality(p_ids) = 0 THEN RAISE EXCEPTION 'Select at least one row'; END IF;
  IF cardinality(p_ids) > 500 THEN RAISE EXCEPTION 'Select up to 500 rows at a time'; END IF;
  IF p_is_delete AND access.gate(p_tenant, p_delete_key) = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, p_delete_key) USING ERRCODE = '42501';
  END IF;
END $$;

-- Invoices: send (drafts), void (posted), delete (drafts)
CREATE OR REPLACE FUNCTION accounting.bulk_invoices(p_tenant UUID, p_ids UUID[], p_action TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rec RECORD;
  changed INT := 0;
  skipped INT := 0;
  errors JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_action NOT IN ('send', 'void', 'delete') THEN RAISE EXCEPTION 'Choose what to do'; END IF;
  PERFORM accounting.bulk_check(p_tenant, p_ids, 'accounting.delete', p_action = 'delete');

  FOR rec IN SELECT id, invoice_number, status FROM accounting.invoices
      WHERE tenant_id = p_tenant AND id = ANY (p_ids) ORDER BY invoice_number LOOP
    IF (p_action IN ('send', 'delete') AND rec.status <> 'draft') OR (p_action = 'void' AND rec.status IN ('draft', 'void')) THEN
      skipped := skipped + 1;
      CONTINUE;
    END IF;
    BEGIN
      IF p_action = 'send' THEN
        UPDATE accounting.invoices SET status = 'sent', updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'void' THEN
        UPDATE accounting.invoices SET status = 'void', updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSE
        DELETE FROM accounting.invoices WHERE id = rec.id AND tenant_id = p_tenant;
      END IF;
      changed := changed + 1;
    EXCEPTION WHEN OTHERS THEN
      errors := errors || jsonb_build_object('id', rec.id, 'number', rec.invoice_number, 'message', SQLERRM);
    END;
  END LOOP;
  -- Rows that already matched, were in the wrong state, or are not in this company
  skipped := cardinality(p_ids) - changed - jsonb_array_length(errors);
  RETURN json_build_object('changed', changed, 'skipped', skipped, 'errors', errors);
END $$;

-- Bills: approve (drafts), void (posted), delete (drafts)
CREATE OR REPLACE FUNCTION accounting.bulk_bills(p_tenant UUID, p_ids UUID[], p_action TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rec RECORD;
  changed INT := 0;
  skipped INT := 0;
  errors JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_action NOT IN ('approve', 'void', 'delete') THEN RAISE EXCEPTION 'Choose what to do'; END IF;
  PERFORM accounting.bulk_check(p_tenant, p_ids, 'accounting.delete', p_action = 'delete');

  FOR rec IN SELECT id, bill_number, status FROM accounting.bills
      WHERE tenant_id = p_tenant AND id = ANY (p_ids) ORDER BY bill_number LOOP
    IF (p_action IN ('approve', 'delete') AND rec.status <> 'draft') OR (p_action = 'void' AND rec.status IN ('draft', 'void')) THEN
      skipped := skipped + 1;
      CONTINUE;
    END IF;
    BEGIN
      IF p_action = 'approve' THEN
        UPDATE accounting.bills SET status = 'open', updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'void' THEN
        UPDATE accounting.bills SET status = 'void', updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSE
        DELETE FROM accounting.bills WHERE id = rec.id AND tenant_id = p_tenant;
      END IF;
      changed := changed + 1;
    EXCEPTION WHEN OTHERS THEN
      errors := errors || jsonb_build_object('id', rec.id, 'number', rec.bill_number, 'message', SQLERRM);
    END;
  END LOOP;
  -- Rows that already matched, were in the wrong state, or are not in this company
  skipped := cardinality(p_ids) - changed - jsonb_array_length(errors);
  RETURN json_build_object('changed', changed, 'skipped', skipped, 'errors', errors);
END $$;

-- People: department, manager, work location, employment type. Owners and admins, like editing one person.
CREATE OR REPLACE FUNCTION hr.bulk_employees(p_tenant UUID, p_ids UUID[], p_action TEXT, p_value TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rec RECORD;
  v_value TEXT := nullif(btrim(coalesce(p_value, '')), '');
  v_uuid UUID;
  changed INT := 0;
  skipped INT := 0;
  errors JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_action NOT IN ('department', 'manager', 'location', 'employment_type') THEN RAISE EXCEPTION 'Choose what to change'; END IF;
  PERFORM accounting.bulk_check(p_tenant, p_ids, 'hr.delete', false);

  IF p_action IN ('department', 'manager') AND v_value IS NOT NULL THEN
    IF v_value !~ '^[0-9a-fA-F-]{36}$' THEN RAISE EXCEPTION 'Choose from the list'; END IF;
    v_uuid := v_value::uuid;
  END IF;
  IF p_action = 'department' AND v_uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Department not found';
  END IF;
  IF p_action = 'manager' AND v_uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Manager not found';
  END IF;
  IF p_action = 'location' AND length(coalesce(v_value, '')) > 120 THEN RAISE EXCEPTION 'Keep the location under 120 characters'; END IF;
  IF p_action = 'employment_type' AND coalesce(v_value, '') NOT IN ('full_time', 'part_time', 'contractor') THEN
    RAISE EXCEPTION 'Choose full time, part time or contractor';
  END IF;

  FOR rec IN SELECT id, first_name, last_name, department_id, manager_id, work_location, employment_type
      FROM hr.employees WHERE tenant_id = p_tenant AND id = ANY (p_ids) ORDER BY first_name, last_name FOR UPDATE LOOP
    IF (p_action = 'department' AND rec.department_id IS NOT DISTINCT FROM v_uuid)
      OR (p_action = 'manager' AND rec.manager_id IS NOT DISTINCT FROM v_uuid)
      OR (p_action = 'location' AND rec.work_location IS NOT DISTINCT FROM v_value)
      OR (p_action = 'employment_type' AND rec.employment_type = v_value) THEN
      skipped := skipped + 1;
      CONTINUE;
    END IF;
    BEGIN
      IF p_action = 'department' THEN
        UPDATE hr.employees SET department_id = v_uuid, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'manager' THEN
        -- No one manages themself, directly or through a chain
        IF v_uuid = rec.id THEN
          RAISE EXCEPTION 'Someone can''t be their own manager';
        END IF;
        IF EXISTS (
          WITH RECURSIVE chain(id) AS (
            SELECT v_uuid
            UNION SELECT e.manager_id FROM hr.employees e JOIN chain c ON e.id = c.id WHERE e.manager_id IS NOT NULL)
          SELECT 1 FROM chain WHERE id = rec.id) THEN
          RAISE EXCEPTION 'That manager reports to this person';
        END IF;
        UPDATE hr.employees SET manager_id = v_uuid, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'location' THEN
        UPDATE hr.employees SET work_location = v_value, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSE
        UPDATE hr.employees SET employment_type = v_value, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      END IF;
      changed := changed + 1;
    EXCEPTION WHEN OTHERS THEN
      errors := errors || jsonb_build_object('id', rec.id, 'number', btrim(rec.first_name || ' ' || coalesce(rec.last_name, '')), 'message', SQLERRM);
    END;
  END LOOP;
  -- Rows that already matched, were in the wrong state, or are not in this company
  skipped := cardinality(p_ids) - changed - jsonb_array_length(errors);
  RETURN json_build_object('changed', changed, 'skipped', skipped, 'errors', errors);
END $$;

-- Items: category, supplier, reorder level, delete
CREATE OR REPLACE FUNCTION inventory.bulk_items(p_tenant UUID, p_ids UUID[], p_action TEXT, p_value TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  rec RECORD;
  v_value TEXT := nullif(btrim(coalesce(p_value, '')), '');
  v_uuid UUID;
  v_level INT;
  changed INT := 0;
  skipped INT := 0;
  errors JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_action NOT IN ('category', 'supplier', 'reorder_level', 'delete') THEN RAISE EXCEPTION 'Choose what to change'; END IF;
  PERFORM accounting.bulk_check(p_tenant, p_ids, 'inventory.delete', p_action = 'delete');

  IF p_action IN ('category', 'supplier') AND v_value IS NOT NULL THEN
    IF v_value !~ '^[0-9a-fA-F-]{36}$' THEN RAISE EXCEPTION 'Choose from the list'; END IF;
    v_uuid := v_value::uuid;
  END IF;
  IF p_action = 'category' AND v_uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.categories WHERE id = v_uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Category not found';
  END IF;
  IF p_action = 'supplier' AND v_uuid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Supplier not found';
  END IF;
  IF p_action = 'reorder_level' THEN
    IF coalesce(v_value, '') !~ '^\d{1,9}$' THEN RAISE EXCEPTION 'Enter the reorder level as a whole number of 0 or more'; END IF;
    v_level := v_value::int;
  END IF;

  FOR rec IN SELECT id, name, category_id, vendor_id, reorder_level FROM inventory.items
      WHERE tenant_id = p_tenant AND id = ANY (p_ids) ORDER BY name FOR UPDATE LOOP
    IF (p_action = 'category' AND rec.category_id IS NOT DISTINCT FROM v_uuid)
      OR (p_action = 'supplier' AND rec.vendor_id IS NOT DISTINCT FROM v_uuid)
      OR (p_action = 'reorder_level' AND rec.reorder_level = v_level) THEN
      skipped := skipped + 1;
      CONTINUE;
    END IF;
    BEGIN
      IF p_action = 'category' THEN
        UPDATE inventory.items SET category_id = v_uuid, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'supplier' THEN
        UPDATE inventory.items SET vendor_id = v_uuid, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSIF p_action = 'reorder_level' THEN
        UPDATE inventory.items SET reorder_level = v_level, updated_at = now() WHERE id = rec.id AND tenant_id = p_tenant;
      ELSE
        DELETE FROM inventory.items WHERE id = rec.id AND tenant_id = p_tenant;
      END IF;
      changed := changed + 1;
    EXCEPTION
      WHEN foreign_key_violation THEN
        errors := errors || jsonb_build_object('id', rec.id, 'number', rec.name, 'message', 'It is used on other records, so it can''t be deleted');
      WHEN OTHERS THEN
        errors := errors || jsonb_build_object('id', rec.id, 'number', rec.name, 'message', SQLERRM);
    END;
  END LOOP;
  -- Rows that already matched, were in the wrong state, or are not in this company
  skipped := cardinality(p_ids) - changed - jsonb_array_length(errors);
  RETURN json_build_object('changed', changed, 'skipped', skipped, 'errors', errors);
END $$;

-- ---------- Grants ----------

REVOKE ALL ON FUNCTION accounting.recurring_can_read(UUID), accounting.recurring_options(UUID, TEXT),
  accounting.bulk_check(UUID, UUID[], TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.recurring_date(DATE, TEXT, INT), accounting.recurring_next(DATE, DATE, TEXT, INT) TO authenticated;
REVOKE ALL ON FUNCTION
  accounting.recurring_bill_list(UUID), accounting.recurring_bill_save(UUID, UUID, JSONB),
  accounting.recurring_bill_set_active(UUID, UUID, BOOLEAN), accounting.run_recurring_bills(UUID, DATE),
  accounting.recurring_journal_list(UUID), accounting.recurring_journal_save(UUID, UUID, JSONB),
  accounting.recurring_journal_set_active(UUID, UUID, BOOLEAN), accounting.run_recurring_journals(UUID, DATE),
  accounting.recurring_plan_delete(UUID, TEXT, UUID), accounting.bulk_invoices(UUID, UUID[], TEXT),
  accounting.bulk_bills(UUID, UUID[], TEXT), hr.bulk_employees(UUID, UUID[], TEXT, TEXT),
  inventory.bulk_items(UUID, UUID[], TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.recurring_bill_list(UUID), accounting.recurring_bill_save(UUID, UUID, JSONB),
  accounting.recurring_bill_set_active(UUID, UUID, BOOLEAN), accounting.run_recurring_bills(UUID, DATE),
  accounting.recurring_journal_list(UUID), accounting.recurring_journal_save(UUID, UUID, JSONB),
  accounting.recurring_journal_set_active(UUID, UUID, BOOLEAN), accounting.run_recurring_journals(UUID, DATE),
  accounting.recurring_plan_delete(UUID, TEXT, UUID), accounting.bulk_invoices(UUID, UUID[], TEXT),
  accounting.bulk_bills(UUID, UUID[], TEXT), hr.bulk_employees(UUID, UUID[], TEXT, TEXT),
  inventory.bulk_items(UUID, UUID[], TEXT, TEXT) TO authenticated;
