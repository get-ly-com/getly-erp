-- Data migration from another system (QuickBooks, Xero, Tally, Sage, Zoho, SAP Business One, Odoo or any spreadsheet).
-- Flow (page /saas/setup/import):
--   1. The page reads a CSV export. The accounting service (migration-import.js) sends ONLY the headers and the first
--      20 rows to Claude, which guesses the source system, the kind of data and a column mapping (and, for a chart of
--      accounts or trial balance, which of our account codes each of their accounts belongs to). Anything Claude did
--      not see is matched here by accounting.migration_suggest_accounts (same code, else a similar name).
--   2. The person checks and edits the mapping; it can be saved as a template per source system.
--   3. The page sends the mapped rows to accounting.migration_stage under a batch id it generated (re-sending the
--      same batch id replaces the staged rows, so retries are safe), then accounting.migration_validate checks
--      everything in SQL: required fields, duplicates against existing records and within the file, the trial
--      balance balancing, open invoices and bills against the receivable / payable control accounts, unmapped accounts.
--   4. accounting.migration_import creates the records in chunks (call it until finished) through the same tables
--      and triggers the app itself uses, so numbering, posting and checks all still run. Rows already imported are
--      never imported twice.
--   5. accounting.migration_rollback undoes a whole batch as long as nothing created by it has been used since.
--
-- Opening balances (no double counting):
--   * The trial balance goes in as ONE balanced journal entry (source 'manual', source_id = the batch id) dated the
--     cut-over date, through accounting.insert_entry.
--   * When the batch option open_items is true, receivables and payables come from the open invoice and open bill
--     imports instead, so the trial balance lines mapped to 1200 Accounts Receivable and 2000 Accounts Payable are left
--     out of that entry and the difference goes to 3900 Opening Balance Equity.
--   * Each open invoice is a real invoice dated the cut-over date (original number kept, original date in the
--     description, original due date kept for ageing). Its normal posting is Dr 1200 / Cr 4000, so when the batch is
--     finished one entry Dr 4000 / Cr 3900 takes the revenue back out: no revenue is recorded twice.
--   * Each open bill is a real bill on 1990 Opening Balance Clearing (Dr 1990 / Cr 2000); one entry Dr 3900 / Cr 1990
--     clears it when the batch is finished.
--   * So 3900 ends at zero when the open items add up to the old system's control accounts. Validation shows any
--     difference, which stays in 3900 for the accountant to look at.

-- ---------- tables ----------
CREATE TABLE accounting.migration_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source_system TEXT NOT NULL CHECK (source_system IN ('quickbooks', 'xero', 'tally', 'sage', 'zoho', 'sap_b1', 'odoo', 'excel')),
  dataset TEXT NOT NULL CHECK (dataset IN ('accounts', 'trial_balance', 'customers', 'vendors', 'items', 'employees', 'open_invoices', 'open_bills')),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  column_map JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(column_map) = 'object'),
  account_map JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(account_map) = 'object'),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, source_system, dataset, name)
);
CREATE INDEX idx_migration_templates_created_by ON accounting.migration_templates (created_by);
ALTER TABLE accounting.migration_templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.migration_templates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.migration_templates TO authenticated;

CREATE TABLE accounting.migration_batches (
  id UUID PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source_system TEXT NOT NULL CHECK (source_system IN ('quickbooks', 'xero', 'tally', 'sage', 'zoho', 'sap_b1', 'odoo', 'excel')),
  dataset TEXT NOT NULL CHECK (dataset IN ('accounts', 'trial_balance', 'customers', 'vendors', 'items', 'employees', 'open_invoices', 'open_bills')),
  file_name TEXT NOT NULL CHECK (length(btrim(file_name)) BETWEEN 1 AND 200),
  cutover_date DATE NOT NULL,
  options JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(options) = 'object'),
  column_map JSONB NOT NULL DEFAULT '{}',
  account_map JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(account_map) = 'object'),
  ai_detection JSONB,
  status TEXT NOT NULL DEFAULT 'staged' CHECK (status IN ('staged', 'validated', 'importing', 'imported', 'rolled_back')),
  row_count INTEGER NOT NULL DEFAULT 0,
  summary JSONB,
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  validated_at TIMESTAMP,
  imported_at TIMESTAMP,
  rolled_back_at TIMESTAMP,
  rolled_back_by UUID REFERENCES auth.users(id) ON DELETE SET NULL
);
CREATE INDEX idx_migration_batches_tenant ON accounting.migration_batches (tenant_id, created_at DESC);
CREATE INDEX idx_migration_batches_entry ON accounting.migration_batches (entry_id);
CREATE INDEX idx_migration_batches_created_by ON accounting.migration_batches (created_by);
CREATE INDEX idx_migration_batches_rolled_back_by ON accounting.migration_batches (rolled_back_by);
ALTER TABLE accounting.migration_batches ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.migration_batches FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.migration_batches TO authenticated;

CREATE TABLE accounting.migration_rows (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  batch_id UUID NOT NULL REFERENCES accounting.migration_batches(id) ON DELETE CASCADE,
  row_no INTEGER NOT NULL CHECK (row_no >= 1),
  data JSONB NOT NULL CHECK (jsonb_typeof(data) = 'object'),
  resolved JSONB,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'ok', 'error', 'duplicate', 'skipped', 'imported', 'rolled_back')),
  message TEXT,
  record_id UUID,
  UNIQUE (batch_id, row_no)
);
CREATE INDEX idx_migration_rows_tenant ON accounting.migration_rows (tenant_id);
CREATE INDEX idx_migration_rows_status ON accounting.migration_rows (batch_id, status, row_no);
CREATE INDEX idx_migration_rows_record ON accounting.migration_rows (record_id) WHERE record_id IS NOT NULL;
ALTER TABLE accounting.migration_rows ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.migration_rows FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.migration_rows TO authenticated;

-- ---------- helpers (internal) ----------
-- 1,234.50 / (45.00) / -45 / $45.00 / 45.00 Cr
CREATE OR REPLACE FUNCTION accounting.migration_num(p_value text)
 RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE
  t text := btrim(coalesce(p_value, ''));
  c text;
  n numeric;
BEGIN
  IF t = '' OR t = '-' THEN RETURN NULL; END IF;
  c := regexp_replace(t, '[^0-9.\-()]', '', 'g');
  IF c !~ '[0-9]' THEN RETURN NULL; END IF;
  n := regexp_replace(c, '[()\-]', '', 'g')::numeric;
  IF c LIKE '%(%' OR c LIKE '-%' OR t ~* 'cr\.?$' THEN n := -n; END IF;
  IF abs(n) >= 1e12 THEN RETURN NULL; END IF;
  RETURN round(n, 2);
EXCEPTION WHEN others THEN RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.migration_date(p_value text)
 RETURNS date LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
BEGIN
  IF p_value IS NULL OR btrim(p_value) !~ '^\d{4}-\d{2}-\d{2}$' THEN RETURN NULL; END IF;
  RETURN btrim(p_value)::date;
EXCEPTION WHEN others THEN RETURN NULL;
END;
$function$;

-- Their account type words to ours
CREATE OR REPLACE FUNCTION accounting.migration_type(p_value text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN t = '' THEN NULL
    WHEN t ~ '(cost of|cogs|direct cost|purchase|expense|expenditure|overhead|depreciation)' THEN 'expense'
    WHEN t ~ '(income|revenue|sales|turnover)' THEN 'revenue'
    WHEN t ~ '(equity|capital|retained|reserve|drawing|owner)' THEN 'equity'
    WHEN t ~ '(payable|liabilit|credit card|loan|borrowing|accrual|provision|duties|tax|overdraft)' THEN 'liability'
    WHEN t ~ '(asset|receivable|bank|cash|inventory|stock|fixed|prepay|debtor|deposit)' THEN 'asset'
    WHEN t ~ 'creditor' THEN 'liability'
  END
  FROM (SELECT lower(btrim(coalesce(p_value, ''))) AS t) x;
$function$;

-- Same pattern as hr.ensure_account
CREATE OR REPLACE FUNCTION accounting.migration_ensure_account(p_tenant uuid, p_code text, p_name text, p_type text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid := accounting.account_by_code(p_tenant, p_code);
BEGIN
  IF v_id IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system)
      VALUES (p_tenant, p_code, p_name, p_type, true)
      ON CONFLICT (tenant_id, code) DO NOTHING
      RETURNING id INTO v_id;
    v_id := coalesce(v_id, accounting.account_by_code(p_tenant, p_code));
  END IF;
  RETURN v_id;
END;
$function$;

-- First table that still points at a record (any foreign key, including cascading ones), ignoring rows
-- with ids in p_ignore. NULL when nothing uses it.
CREATE OR REPLACE FUNCTION accounting.migration_in_use(p_table regclass, p_id uuid, p_ignore uuid[])
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r record;
  v_found boolean;
BEGIN
  FOR r IN
    SELECT c.conrelid::regclass AS tbl, a.attname AS col,
      EXISTS (SELECT 1 FROM pg_catalog.pg_attribute x WHERE x.attrelid = c.conrelid AND x.attname = 'id' AND NOT x.attisdropped) AS has_id
    FROM pg_catalog.pg_constraint c
    JOIN pg_catalog.pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    WHERE c.contype = 'f' AND c.confrelid = p_table AND cardinality(c.conkey) = 1
      AND c.conrelid <> 'accounting.migration_rows'::regclass
  LOOP
    IF r.has_id THEN
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1 AND NOT (id = ANY ($2)))', r.tbl, r.col)
        INTO v_found USING p_id, coalesce(p_ignore, '{}');
    ELSE
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', r.tbl, r.col) INTO v_found USING p_id;
    END IF;
    IF v_found THEN RETURN r.tbl::text; END IF;
  END LOOP;
  RETURN NULL;
END;
$function$;

-- ---------- account suggestions (for accounts the AI didn't see) ----------
-- p_labels: [{key, code, name, type}] -> [{key, code, name, confidence}]
CREATE OR REPLACE FUNCTION accounting.migration_suggest_accounts(p_tenant uuid, p_labels jsonb)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_labels) <> 'array' OR jsonb_array_length(p_labels) > 5000 THEN
    RAISE EXCEPTION 'Send up to 5,000 accounts at a time';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('key', l->>'key', 'code', m.code, 'name', m.name, 'confidence', coalesce(m.score, 0)) ORDER BY n)
    FROM jsonb_array_elements(p_labels) WITH ORDINALITY x(l, n)
    LEFT JOIN LATERAL (
      SELECT a.code, a.name, CASE WHEN a.code = btrim(l->>'code') THEN 1
        ELSE accounting.bill_capture_name_score(a.name, l->>'name') END AS score
      FROM accounting.accounts a
      WHERE a.tenant_id = p_tenant AND coalesce(a.is_active, true)
        AND (a.code = btrim(l->>'code') OR accounting.bill_capture_name_score(a.name, l->>'name') >= 0.5)
        AND (accounting.migration_type(l->>'type') IS NULL OR a.code = btrim(l->>'code') OR a.type = accounting.migration_type(l->>'type'))
      ORDER BY 3 DESC, a.code LIMIT 1
    ) m ON true
  ), '[]');
END;
$function$;

-- ---------- templates ----------
CREATE OR REPLACE FUNCTION accounting.migration_template_save(p_tenant uuid, p_source text, p_dataset text, p_name text,
  p_column_map jsonb, p_account_map jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  t accounting.migration_templates;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(coalesce(p_column_map::text, '')) > 50000 OR length(coalesce(p_account_map::text, '')) > 500000 THEN
    RAISE EXCEPTION 'That mapping is too big to save';
  END IF;
  INSERT INTO accounting.migration_templates (tenant_id, source_system, dataset, name, column_map, account_map)
  VALUES (p_tenant, p_source, p_dataset, btrim(coalesce(p_name, '')), coalesce(p_column_map, '{}'), coalesce(p_account_map, '{}'))
  ON CONFLICT (tenant_id, source_system, dataset, name) DO UPDATE
    SET column_map = EXCLUDED.column_map, account_map = EXCLUDED.account_map, updated_at = now()
  RETURNING * INTO t;
  RETURN to_jsonb(t);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.migration_template_delete(p_tenant uuid, p_template uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.migration_templates WHERE id = p_template AND tenant_id = p_tenant;
END;
$function$;

-- ---------- staging ----------
-- p_rows: [{...field: value}] already mapped to our field names (dates as YYYY-MM-DD), numbered from p_first_row.
-- p_first_row = 1 starts the batch again (replaces anything staged before); later chunks add to it.
CREATE OR REPLACE FUNCTION accounting.migration_stage(p_tenant uuid, p_batch uuid, p_source text, p_dataset text,
  p_file text, p_cutover date, p_options jsonb, p_column_map jsonb, p_account_map jsonb, p_ai jsonb,
  p_rows jsonb, p_first_row integer DEFAULT 1)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.migration_batches;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_batch IS NULL OR p_cutover IS NULL THEN RAISE EXCEPTION 'Choose a cut-over date'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 1000 THEN
    RAISE EXCEPTION 'Send up to 1,000 rows at a time';
  END IF;
  IF coalesce(p_first_row, 0) < 1 THEN RAISE EXCEPTION 'Rows are numbered from 1'; END IF;
  IF p_cutover > current_date + 366 OR p_cutover < date '2000-01-01' THEN RAISE EXCEPTION 'Check the cut-over date'; END IF;

  SELECT * INTO b FROM accounting.migration_batches WHERE id = p_batch FOR UPDATE;
  IF FOUND AND b.tenant_id <> p_tenant THEN RAISE EXCEPTION 'Not found'; END IF;
  IF FOUND AND b.status NOT IN ('staged', 'validated') THEN
    RAISE EXCEPTION 'This import has already started, so it can''t be changed. Start a new one.';
  END IF;

  INSERT INTO accounting.migration_batches (id, tenant_id, source_system, dataset, file_name, cutover_date, options,
    column_map, account_map, ai_detection)
  VALUES (p_batch, p_tenant, p_source, p_dataset, coalesce(nullif(btrim(p_file), ''), 'import.csv'), p_cutover,
    coalesce(p_options, '{}'), coalesce(p_column_map, '{}'), coalesce(p_account_map, '{}'), p_ai)
  ON CONFLICT (id) DO UPDATE SET source_system = EXCLUDED.source_system, dataset = EXCLUDED.dataset,
    file_name = EXCLUDED.file_name, cutover_date = EXCLUDED.cutover_date, options = EXCLUDED.options,
    column_map = EXCLUDED.column_map, account_map = EXCLUDED.account_map,
    ai_detection = coalesce(EXCLUDED.ai_detection, accounting.migration_batches.ai_detection),
    status = 'staged', summary = NULL, validated_at = NULL;

  IF p_first_row = 1 THEN DELETE FROM accounting.migration_rows WHERE batch_id = p_batch; END IF;

  INSERT INTO accounting.migration_rows (tenant_id, batch_id, row_no, data)
  SELECT p_tenant, p_batch, p_first_row + n::int - 1,
    (SELECT coalesce(jsonb_object_agg(k, left(btrim(v), 500)), '{}') FROM jsonb_each_text(r) e(k, v) WHERE nullif(btrim(v), '') IS NOT NULL)
  FROM jsonb_array_elements(p_rows) WITH ORDINALITY x(r, n)
  WHERE jsonb_typeof(r) = 'object'
  ON CONFLICT (batch_id, row_no) DO UPDATE SET data = EXCLUDED.data, status = 'pending', message = NULL, resolved = NULL;

  UPDATE accounting.migration_batches SET row_count = (SELECT count(*) FROM accounting.migration_rows WHERE batch_id = p_batch)
  WHERE id = p_batch;
  IF (SELECT row_count FROM accounting.migration_batches WHERE id = p_batch) > 20000 THEN
    RAISE EXCEPTION 'One import can hold up to 20,000 rows. Split the file.';
  END IF;
  RETURN jsonb_build_object('batch', p_batch, 'rows', (SELECT row_count FROM accounting.migration_batches WHERE id = p_batch));
END;
$function$;

-- ---------- validation ----------
CREATE OR REPLACE FUNCTION accounting.migration_validate(p_tenant uuid, p_batch uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.migration_batches;
  r accounting.migration_rows;
  d jsonb;
  v_err text[];
  v_status text;
  v_msg text;
  v_key text;
  v_res jsonb;
  v_home text := accounting.base_currency(p_tenant);
  v_lock date;
  v_open_items boolean;
  v_issues jsonb := '[]';
  v_checks jsonb := '{}';
  v_code text; v_name text; v_type text; v_id uuid; v_amt numeric; v_rate numeric; v_cur text; v_date date;
  v_first text; v_last text;
  v_dr numeric; v_cr numeric; v_ar numeric; v_ap numeric; v_ar_open numeric; v_ap_open numeric;
  v_tb uuid;
  v_counts jsonb;
  v_unmapped jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM accounting.migration_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status NOT IN ('staged', 'validated') THEN RAISE EXCEPTION 'This import has already started'; END IF;
  IF b.row_count = 0 THEN RAISE EXCEPTION 'There are no rows to check'; END IF;
  v_open_items := coalesce((b.options->>'open_items')::boolean, false);
  SELECT lock_date INTO v_lock FROM accounting.settings WHERE tenant_id = p_tenant;

  IF b.dataset IN ('trial_balance', 'open_invoices', 'open_bills') AND b.cutover_date <= v_lock THEN
    v_issues := v_issues || jsonb_build_object('level', 'error',
      'message', format('Your books are locked through %s. Choose a cut-over date after that.', v_lock));
  END IF;

  FOR r IN SELECT * FROM accounting.migration_rows WHERE batch_id = p_batch ORDER BY row_no LOOP
    d := r.data; v_err := '{}'; v_status := 'ok'; v_msg := NULL; v_key := NULL; v_res := '{}';

    IF b.dataset = 'accounts' THEN
      v_code := btrim(d->>'code'); v_name := btrim(d->>'name'); v_type := accounting.migration_type(d->>'type');
      IF v_code IS NULL THEN v_err := v_err || 'needs an account code'::text; END IF;
      IF v_name IS NULL THEN v_err := v_err || 'needs a name'::text; END IF;
      IF v_code IS NOT NULL AND length(v_code) > 20 THEN v_err := v_err || 'the code is longer than 20 characters'::text; END IF;
      IF v_type IS NULL THEN v_err := v_err || format('the type "%s" isn''t one we recognise (use asset, liability, equity, income or expense)', coalesce(d->>'type', ''))::text; END IF;
      v_key := 'code:' || lower(v_code);
      v_res := jsonb_build_object('code', v_code, 'name', v_name, 'type', v_type);
      IF cardinality(v_err) = 0 THEN
        IF nullif(b.account_map->>coalesce(v_code, v_name), '') IS NOT NULL
           AND accounting.account_by_code(p_tenant, b.account_map->>coalesce(v_code, v_name)) IS NOT NULL
           AND b.account_map->>coalesce(v_code, v_name) <> v_code THEN
          v_status := 'skipped'; v_msg := 'Mapped to your account ' || (b.account_map->>coalesce(v_code, v_name));
        ELSIF accounting.account_by_code(p_tenant, v_code) IS NOT NULL THEN
          v_status := 'duplicate'; v_msg := 'An account with this code is already here';
        END IF;
      END IF;

    ELSIF b.dataset = 'trial_balance' THEN
      v_name := coalesce(btrim(d->>'account_code'), btrim(d->>'account_name'));
      IF v_name IS NULL THEN v_err := v_err || 'needs an account code or name'::text; END IF;
      v_code := coalesce(nullif(b.account_map->>v_name, ''),
        CASE WHEN accounting.account_by_code(p_tenant, btrim(d->>'account_code')) IS NOT NULL THEN btrim(d->>'account_code') END);
      v_id := accounting.account_by_code(p_tenant, v_code);
      IF v_name IS NOT NULL AND v_id IS NULL THEN
        v_err := v_err || format('the account "%s" isn''t mapped to one of your accounts', v_name)::text;
      END IF;
      IF d ? 'debit' OR d ? 'credit' THEN
        v_amt := coalesce(accounting.migration_num(d->>'debit'), 0) - coalesce(accounting.migration_num(d->>'credit'), 0);
        IF (d ? 'debit' AND accounting.migration_num(d->>'debit') IS NULL) OR (d ? 'credit' AND accounting.migration_num(d->>'credit') IS NULL) THEN
          v_err := v_err || 'the debit or credit isn''t a number'::text;
        END IF;
      ELSE
        v_amt := accounting.migration_num(d->>'balance');
        IF v_amt IS NULL THEN v_err := v_err || 'needs a debit, a credit or a balance'::text; END IF;
      END IF;
      v_res := jsonb_build_object('account_id', v_id, 'code', v_code, 'label', v_name, 'amount', coalesce(v_amt, 0));
      IF cardinality(v_err) = 0 THEN
        IF coalesce(v_amt, 0) = 0 THEN v_status := 'skipped'; v_msg := 'Zero balance';
        ELSIF v_open_items AND v_code IN ('1200', '2000') THEN
          v_status := 'skipped'; v_msg := 'Left out: this balance comes from the open ' || CASE WHEN v_code = '1200' THEN 'invoices' ELSE 'bills' END || ' you import';
        END IF;
      END IF;

    ELSIF b.dataset IN ('customers', 'vendors') THEN
      v_name := btrim(d->>'name');
      IF v_name IS NULL THEN v_err := v_err || 'needs a name'::text; END IF;
      IF length(v_name) > 200 THEN v_err := v_err || 'the name is longer than 200 characters'::text; END IF;
      IF d->>'email' IS NOT NULL AND d->>'email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN v_err := v_err || 'the email doesn''t look right'::text; END IF;
      v_key := CASE WHEN d->>'email' IS NOT NULL THEN 'email:' || lower(d->>'email') ELSE 'name:' || lower(v_name) END;
      v_res := jsonb_build_object('name', v_name, 'email', lower(d->>'email'), 'phone', d->>'phone',
        'address', nullif(concat_ws(', ', d->>'address', d->>'city', d->>'region', d->>'postcode', d->>'country'), ''));
      IF cardinality(v_err) = 0 THEN
        IF b.dataset = 'customers' AND EXISTS (SELECT 1 FROM accounting.customers c WHERE c.tenant_id = p_tenant
            AND (lower(c.name) = lower(v_name) OR (d->>'email' IS NOT NULL AND lower(c.email) = lower(d->>'email')))) THEN
          v_status := 'duplicate'; v_msg := 'A customer with this name or email is already here';
        ELSIF b.dataset = 'vendors' AND EXISTS (SELECT 1 FROM accounting.vendors c WHERE c.tenant_id = p_tenant
            AND (lower(c.name) = lower(v_name) OR (d->>'email' IS NOT NULL AND lower(c.email) = lower(d->>'email')))) THEN
          v_status := 'duplicate'; v_msg := 'A vendor with this name or email is already here';
        END IF;
      END IF;

    ELSIF b.dataset = 'items' THEN
      v_code := btrim(d->>'sku'); v_name := btrim(d->>'name');
      IF v_code IS NULL THEN v_err := v_err || 'needs a SKU'::text; END IF;
      IF v_name IS NULL THEN v_err := v_err || 'needs a name'::text; END IF;
      v_amt := accounting.migration_num(d->>'price');
      IF d->>'price' IS NOT NULL AND (v_amt IS NULL OR v_amt < 0) THEN v_err := v_err || 'the price isn''t a number'::text; END IF;
      IF length(d->>'unit') > 20 THEN v_err := v_err || 'the unit is longer than 20 characters'::text; END IF;
      v_key := 'sku:' || lower(v_code);
      v_res := jsonb_build_object('sku', v_code, 'name', v_name, 'price', coalesce(v_amt, 0), 'unit', d->>'unit', 'barcode', left(d->>'barcode', 64));
      IF cardinality(v_err) = 0 AND EXISTS (SELECT 1 FROM inventory.items i WHERE i.tenant_id = p_tenant
          AND (lower(i.sku) = lower(v_code) OR (d->>'barcode' IS NOT NULL AND i.barcode = btrim(d->>'barcode')))) THEN
        v_status := 'duplicate'; v_msg := 'An item with this SKU or barcode is already here';
      END IF;

    ELSIF b.dataset = 'employees' THEN
      v_first := btrim(d->>'first_name'); v_last := btrim(d->>'last_name');
      IF v_first IS NULL AND d->>'full_name' IS NOT NULL THEN
        v_first := split_part(btrim(d->>'full_name'), ' ', 1);
        v_last := nullif(btrim(substr(btrim(d->>'full_name'), length(v_first) + 1)), '');
      END IF;
      IF v_first IS NULL THEN v_err := v_err || 'needs a first name'::text; END IF;
      v_date := coalesce(accounting.migration_date(d->>'start_date'), b.cutover_date);
      IF d->>'start_date' IS NOT NULL AND accounting.migration_date(d->>'start_date') IS NULL THEN v_err := v_err || 'the start date isn''t a date'::text; END IF;
      IF d->>'email' IS NOT NULL AND d->>'email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN v_err := v_err || 'the email doesn''t look right'::text; END IF;
      v_type := CASE WHEN lower(d->>'employment_type') LIKE '%part%' THEN 'part_time'
        WHEN lower(d->>'employment_type') ~ '(contract|freelance|consult)' THEN 'contractor' ELSE 'full_time' END;
      v_key := CASE WHEN d->>'email' IS NOT NULL THEN 'email:' || lower(d->>'email') ELSE 'name:' || lower(concat_ws(' ', v_first, v_last)) END;
      v_res := jsonb_build_object('first_name', left(v_first, 100), 'last_name', left(v_last, 100), 'email', lower(d->>'email'),
        'phone', left(d->>'phone', 50), 'job_title', left(d->>'job_title', 100), 'start_date', v_date, 'employment_type', v_type);
      IF cardinality(v_err) = 0 AND EXISTS (SELECT 1 FROM hr.employees e WHERE e.tenant_id = p_tenant
          AND ((d->>'email' IS NOT NULL AND lower(e.email) = lower(d->>'email'))
            OR lower(concat_ws(' ', e.first_name, e.last_name)) = lower(concat_ws(' ', v_first, v_last)))) THEN
        v_status := 'duplicate'; v_msg := 'An employee with this name or email is already here';
      END IF;

    ELSIF b.dataset IN ('open_invoices', 'open_bills') THEN
      v_name := btrim(d->>CASE WHEN b.dataset = 'open_invoices' THEN 'customer' ELSE 'vendor' END);
      v_code := btrim(d->>'number');
      v_id := NULL;
      IF v_name IS NULL THEN v_err := v_err || CASE WHEN b.dataset = 'open_invoices' THEN 'needs a customer' ELSE 'needs a vendor' END::text;
      ELSIF b.dataset = 'open_invoices' THEN
        SELECT c.id INTO v_id FROM accounting.customers c WHERE c.tenant_id = p_tenant AND lower(c.name) = lower(v_name)
          ORDER BY coalesce(c.is_active, true) DESC, c.created_at LIMIT 1;
        IF v_id IS NULL THEN v_err := v_err || format('the customer "%s" isn''t here yet. Import your customers first', v_name)::text; END IF;
      ELSE
        SELECT c.id INTO v_id FROM accounting.vendors c WHERE c.tenant_id = p_tenant AND lower(c.name) = lower(v_name)
          ORDER BY coalesce(c.is_active, true) DESC, c.created_at LIMIT 1;
        IF v_id IS NULL THEN v_err := v_err || format('the vendor "%s" isn''t here yet. Import your vendors first', v_name)::text; END IF;
      END IF;
      IF v_code IS NULL THEN v_err := v_err || 'needs the invoice or bill number'::text; END IF;
      v_amt := coalesce(accounting.migration_num(d->>'open_amount'), accounting.migration_num(d->>'total'));
      IF v_amt IS NULL OR v_amt <= 0 THEN v_err := v_err || 'needs an amount still owed above zero'::text; END IF;
      v_cur := upper(coalesce(btrim(d->>'currency'), v_home));
      IF v_cur !~ '^[A-Z]{3}$' THEN v_err := v_err || 'the currency must be a three-letter code'::text; END IF;
      v_rate := CASE WHEN v_cur = v_home THEN 1 ELSE accounting.migration_num(d->>'exchange_rate') END;
      IF v_rate IS NULL OR v_rate <= 0 THEN v_err := v_err || format('needs an exchange rate to %s', v_home)::text; END IF;
      IF d->>'due_date' IS NOT NULL AND accounting.migration_date(d->>'due_date') IS NULL THEN v_err := v_err || 'the due date isn''t a date'::text; END IF;
      v_key := lower(coalesce(v_id::text, '') || ':' || coalesce(accounting.bill_capture_clean_ref(v_code), ''));
      IF b.dataset = 'open_invoices' THEN v_key := lower(coalesce(v_code, '')); END IF;
      v_res := jsonb_build_object('party_id', v_id, 'number', v_code, 'amount', v_amt, 'currency', v_cur, 'rate', v_rate,
        'base', round(coalesce(v_amt, 0) * coalesce(v_rate, 1), 2),
        'due_date', coalesce(accounting.migration_date(d->>'due_date'), b.cutover_date),
        'date', accounting.migration_date(d->>CASE WHEN b.dataset = 'open_invoices' THEN 'invoice_date' ELSE 'bill_date' END));
      IF cardinality(v_err) = 0 THEN
        IF b.dataset = 'open_invoices' AND EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.invoice_number = v_code) THEN
          v_status := 'duplicate'; v_msg := 'An invoice with this number is already here';
        ELSIF b.dataset = 'open_bills' AND EXISTS (SELECT 1 FROM accounting.bills x WHERE x.tenant_id = p_tenant AND x.vendor_id = v_id
            AND x.status <> 'void' AND accounting.bill_capture_clean_ref(x.vendor_ref) = accounting.bill_capture_clean_ref(v_code)) THEN
          v_status := 'duplicate'; v_msg := 'A bill from this vendor with this number is already here';
        END IF;
      END IF;
    END IF;

    IF cardinality(v_err) > 0 THEN
      v_status := 'error';
      v_msg := upper(left(array_to_string(v_err, '; '), 1)) || substr(array_to_string(v_err, '; '), 2);
    END IF;
    UPDATE accounting.migration_rows SET status = v_status, message = v_msg,
      resolved = v_res || jsonb_build_object('key', v_key)
    WHERE id = r.id;
  END LOOP;

  -- The same record twice in the file counts once
  UPDATE accounting.migration_rows m SET status = 'duplicate', message = 'Appears earlier in this file (row ' || x.first_row || ')'
  FROM (SELECT id, first_value(row_no) OVER w AS first_row, row_number() OVER w AS n
        FROM accounting.migration_rows WHERE batch_id = p_batch AND status IN ('ok', 'skipped', 'duplicate')
          AND resolved->>'key' IS NOT NULL AND resolved->>'key' NOT IN ('', 'name:', 'sku:', 'code:')
        WINDOW w AS (PARTITION BY resolved->>'key' ORDER BY row_no)) x
  WHERE m.id = x.id AND x.n > 1 AND m.status = 'ok';

  -- ---------- whole-file checks ----------
  IF b.dataset = 'trial_balance' THEN
    SELECT coalesce(sum(greatest((resolved->>'amount')::numeric, 0)), 0), coalesce(sum(greatest(-(resolved->>'amount')::numeric, 0)), 0),
      coalesce(sum((resolved->>'amount')::numeric) FILTER (WHERE resolved->>'code' = '1200'), 0),
      coalesce(-sum((resolved->>'amount')::numeric) FILTER (WHERE resolved->>'code' = '2000'), 0)
    INTO v_dr, v_cr, v_ar, v_ap FROM accounting.migration_rows WHERE batch_id = p_batch;
    SELECT coalesce(sum((m.resolved->>'base')::numeric) FILTER (WHERE x.dataset = 'open_invoices'), 0),
      coalesce(sum((m.resolved->>'base')::numeric) FILTER (WHERE x.dataset = 'open_bills'), 0)
    INTO v_ar_open, v_ap_open
    FROM accounting.migration_batches x JOIN accounting.migration_rows m ON m.batch_id = x.id
    WHERE x.tenant_id = p_tenant AND x.dataset IN ('open_invoices', 'open_bills') AND x.status <> 'rolled_back'
      AND m.status IN ('ok', 'imported');
    v_checks := jsonb_build_object('debits', v_dr, 'credits', v_cr, 'balanced', v_dr = v_cr,
      'receivable', v_ar, 'payable', v_ap, 'open_invoices', v_ar_open, 'open_bills', v_ap_open, 'open_items', v_open_items);
    IF v_dr <> v_cr THEN
      v_issues := v_issues || jsonb_build_object('level', 'error', 'message',
        format('The trial balance doesn''t balance: debits %s, credits %s (difference %s). Check the file is complete.', v_dr, v_cr, v_dr - v_cr));
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'error') THEN
      v_issues := v_issues || jsonb_build_object('level', 'error', 'message',
        'Every trial balance line must be fixed before it can be imported, so the opening entry stays balanced.');
    END IF;
    SELECT coalesce(jsonb_agg(DISTINCT resolved->>'label'), '[]') INTO v_unmapped
      FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'error' AND resolved->>'account_id' IS NULL AND resolved->>'label' IS NOT NULL;
    v_checks := v_checks || jsonb_build_object('unmapped_accounts', v_unmapped);
    IF EXISTS (SELECT 1 FROM accounting.migration_batches x WHERE x.tenant_id = p_tenant AND x.id <> p_batch
        AND x.dataset = 'trial_balance' AND x.status IN ('importing', 'imported')) THEN
      v_issues := v_issues || jsonb_build_object('level', 'warning', 'message',
        'Opening balances were already imported once. Undo that import first unless you mean to add to it.');
    END IF;
    IF v_open_items THEN
      IF v_ar <> v_ar_open THEN
        v_issues := v_issues || jsonb_build_object('level', 'warning', 'message',
          format('Receivables in the trial balance are %s but open invoices add up to %s. The difference of %s will sit in 3900 Opening Balance Equity until it is explained.', v_ar, v_ar_open, v_ar - v_ar_open));
      END IF;
      IF v_ap <> v_ap_open THEN
        v_issues := v_issues || jsonb_build_object('level', 'warning', 'message',
          format('Payables in the trial balance are %s but open bills add up to %s. The difference of %s will sit in 3900 Opening Balance Equity until it is explained.', v_ap, v_ap_open, v_ap - v_ap_open));
      END IF;
    ELSIF v_ar_open <> 0 OR v_ap_open <> 0 THEN
      v_issues := v_issues || jsonb_build_object('level', 'error', 'message',
        'You are also importing open invoices or bills. Tick "Receivables and payables come from open invoices and bills" so they aren''t counted twice.');
    END IF;

  ELSIF b.dataset IN ('open_invoices', 'open_bills') THEN
    SELECT x.id INTO v_tb FROM accounting.migration_batches x WHERE x.tenant_id = p_tenant AND x.dataset = 'trial_balance'
      AND x.status <> 'rolled_back' ORDER BY x.created_at DESC LIMIT 1;
    SELECT coalesce(sum((resolved->>'base')::numeric), 0) INTO v_ar_open FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'ok';
    v_checks := jsonb_build_object('open_total', v_ar_open);
    IF v_tb IS NOT NULL THEN
      SELECT CASE WHEN b.dataset = 'open_invoices' THEN coalesce(sum((resolved->>'amount')::numeric) FILTER (WHERE resolved->>'code' = '1200'), 0)
        ELSE coalesce(-sum((resolved->>'amount')::numeric) FILTER (WHERE resolved->>'code' = '2000'), 0) END
      INTO v_amt FROM accounting.migration_rows WHERE batch_id = v_tb;
      v_checks := v_checks || jsonb_build_object('control_in_trial_balance', v_amt,
        'trial_balance_uses_open_items', (SELECT coalesce((options->>'open_items')::boolean, false) FROM accounting.migration_batches WHERE id = v_tb));
      IF v_amt <> v_ar_open THEN
        v_issues := v_issues || jsonb_build_object('level', 'warning', 'message',
          format('These add up to %s but the trial balance shows %s on %s. Check nothing is missing.', v_ar_open, v_amt,
            CASE WHEN b.dataset = 'open_invoices' THEN '1200 Accounts Receivable' ELSE '2000 Accounts Payable' END));
      END IF;
      IF NOT (v_checks->>'trial_balance_uses_open_items')::boolean THEN
        v_issues := v_issues || jsonb_build_object('level', 'error', 'message',
          'Your trial balance import already includes receivables and payables. Undo it and import it again with "Receivables and payables come from open invoices and bills" ticked, so nothing is counted twice.');
      END IF;
    END IF;
  END IF;

  SELECT jsonb_object_agg(status, n) INTO v_counts FROM (SELECT status, count(*) n FROM accounting.migration_rows WHERE batch_id = p_batch GROUP BY status) c;
  IF coalesce((v_counts->>'ok')::int, 0) = 0 AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_issues) i WHERE i->>'level' = 'error') THEN
    v_issues := v_issues || jsonb_build_object('level', 'error', 'message', 'There is nothing new to import in this file.');
  END IF;

  UPDATE accounting.migration_batches SET status = 'validated', validated_at = now(),
    summary = jsonb_build_object('counts', v_counts, 'checks', v_checks, 'issues', v_issues,
      'can_import', NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_issues) i WHERE i->>'level' = 'error'))
  WHERE id = p_batch RETURNING * INTO b;
  RETURN b.summary;
END;
$function$;

-- ---------- import (call until finished) ----------
CREATE OR REPLACE FUNCTION accounting.migration_import(p_tenant uuid, p_batch uuid, p_limit integer DEFAULT 200)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.migration_batches;
  r accounting.migration_rows;
  x jsonb;
  v_id uuid;
  v_lines jsonb;
  v_plug numeric;
  v_equity uuid;
  v_clear uuid;
  v_total numeric;
  v_done int := 0;
  v_failed int := 0;
  v_left int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM accounting.migration_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status = 'imported' THEN
    RETURN jsonb_build_object('finished', true, 'imported', 0, 'remaining', 0, 'status', b.status);
  END IF;
  IF b.status = 'rolled_back' THEN RAISE EXCEPTION 'This import was undone. Start a new one.'; END IF;
  IF b.status = 'staged' THEN RAISE EXCEPTION 'Check the file before importing it'; END IF;
  IF b.status = 'validated' AND NOT coalesce((b.summary->>'can_import')::boolean, false) THEN
    RAISE EXCEPTION 'Fix the problems found in the check first';
  END IF;
  UPDATE accounting.migration_batches SET status = 'importing' WHERE id = p_batch;

  IF b.dataset = 'trial_balance' THEN
    IF b.entry_id IS NULL THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('account_id', account_id,
          'debit', CASE WHEN amt > 0 THEN amt ELSE 0 END, 'credit', CASE WHEN amt < 0 THEN -amt ELSE 0 END)), '[]'),
        coalesce(sum(amt), 0)
      INTO v_lines, v_plug
      FROM (SELECT (resolved->>'account_id')::uuid AS account_id, sum((resolved->>'amount')::numeric) AS amt
            FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'ok' GROUP BY 1) g
      WHERE amt <> 0;
      IF v_plug <> 0 THEN
        IF NOT coalesce((b.options->>'open_items')::boolean, false) THEN RAISE EXCEPTION 'The trial balance doesn''t balance'; END IF;
        v_equity := accounting.migration_ensure_account(p_tenant, '3900', 'Opening Balance Equity', 'equity');
        v_lines := v_lines || jsonb_build_object('account_id', v_equity,
          'debit', CASE WHEN v_plug < 0 THEN -v_plug ELSE 0 END, 'credit', CASE WHEN v_plug > 0 THEN v_plug ELSE 0 END);
      END IF;
      v_id := accounting.insert_entry(p_tenant, b.cutover_date,
        left('Opening balances imported from ' || b.source_system || ' (' || b.file_name || ')', 300), 'manual', p_batch, NULL, v_lines);
      UPDATE accounting.migration_batches SET entry_id = v_id WHERE id = p_batch;
      UPDATE accounting.migration_rows SET status = 'imported', record_id = v_id WHERE batch_id = p_batch AND status = 'ok';
      GET DIAGNOSTICS v_done = ROW_COUNT;
    END IF;
  ELSE
    IF b.dataset = 'open_bills' THEN
      v_clear := accounting.migration_ensure_account(p_tenant, '1990', 'Opening Balance Clearing', 'asset');
    END IF;
    FOR r IN SELECT * FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'ok'
             ORDER BY row_no LIMIT greatest(1, least(coalesce(p_limit, 200), 1000)) LOOP
      x := r.resolved;
      BEGIN
        IF b.dataset = 'accounts' THEN
          INSERT INTO accounting.accounts (tenant_id, code, name, type)
          VALUES (p_tenant, x->>'code', x->>'name', x->>'type') RETURNING id INTO v_id;
        ELSIF b.dataset = 'customers' THEN
          INSERT INTO accounting.customers (tenant_id, name, email, phone, address)
          VALUES (p_tenant, x->>'name', x->>'email', x->>'phone', x->>'address') RETURNING id INTO v_id;
        ELSIF b.dataset = 'vendors' THEN
          INSERT INTO accounting.vendors (tenant_id, name, email, phone, address)
          VALUES (p_tenant, x->>'name', x->>'email', x->>'phone', x->>'address') RETURNING id INTO v_id;
        ELSIF b.dataset = 'items' THEN
          INSERT INTO inventory.items (tenant_id, sku, name, price, unit, barcode, quantity)
          VALUES (p_tenant, x->>'sku', x->>'name', (x->>'price')::numeric, x->>'unit', x->>'barcode', 0) RETURNING id INTO v_id;
        ELSIF b.dataset = 'employees' THEN
          PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':employees', 0));
          INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, email, phone, job_title, start_date, employment_type)
          SELECT p_tenant, coalesce(max(e.employee_number), 0) + 1, x->>'first_name', x->>'last_name', x->>'email', x->>'phone',
            x->>'job_title', (x->>'start_date')::date, x->>'employment_type'
          FROM hr.employees e WHERE e.tenant_id = p_tenant RETURNING id INTO v_id;
        ELSIF b.dataset = 'open_invoices' THEN
          INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_number, invoice_date, due_date, currency, exchange_rate,
            amount, description, line_items)
          VALUES (p_tenant, (x->>'party_id')::uuid, x->>'number', b.cutover_date, (x->>'due_date')::date, x->>'currency',
            (x->>'rate')::numeric, (x->>'amount')::numeric,
            left('Opening balance brought in from ' || b.source_system || coalesce(', originally dated ' || (x->>'date'), ''), 500),
            jsonb_build_array(jsonb_build_object('description', 'Opening balance for ' || (x->>'number'), 'quantity', 1, 'unit_price', (x->>'amount')::numeric)))
          RETURNING id INTO v_id;
          UPDATE accounting.invoices SET status = 'sent' WHERE id = v_id;
        ELSIF b.dataset = 'open_bills' THEN
          INSERT INTO accounting.bills (tenant_id, vendor_id, bill_number, vendor_ref, bill_date, due_date, currency, exchange_rate,
            amount, notes, line_items)
          VALUES (p_tenant, (x->>'party_id')::uuid, '', x->>'number', b.cutover_date, (x->>'due_date')::date, x->>'currency',
            (x->>'rate')::numeric, (x->>'amount')::numeric,
            left('Opening balance brought in from ' || b.source_system || coalesce(', originally dated ' || (x->>'date'), ''), 500),
            jsonb_build_array(jsonb_build_object('description', 'Opening balance for ' || (x->>'number'), 'amount', (x->>'amount')::numeric, 'account_id', v_clear)))
          RETURNING id INTO v_id;
          UPDATE accounting.bills SET status = 'open' WHERE id = v_id;
        END IF;
        UPDATE accounting.migration_rows SET status = 'imported', record_id = v_id, message = NULL WHERE id = r.id;
        v_done := v_done + 1;
      EXCEPTION WHEN others THEN
        UPDATE accounting.migration_rows SET status = 'error', message = left(SQLERRM, 300) WHERE id = r.id;
        v_failed := v_failed + 1;
      END;
    END LOOP;
  END IF;

  SELECT count(*) INTO v_left FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'ok';
  IF v_left = 0 THEN
    -- Takes the opening invoices' revenue back out, or clears the opening bills, against 3900 (see the top of this file)
    IF b.dataset IN ('open_invoices', 'open_bills') AND b.entry_id IS NULL THEN
      IF b.dataset = 'open_invoices' THEN
        SELECT coalesce(sum(i.base_amount), 0) INTO v_total FROM accounting.migration_rows m
          JOIN accounting.invoices i ON i.id = m.record_id WHERE m.batch_id = p_batch AND m.status = 'imported';
      ELSE
        SELECT coalesce(sum(x2.base_amount), 0) INTO v_total FROM accounting.migration_rows m
          JOIN accounting.bills x2 ON x2.id = m.record_id WHERE m.batch_id = p_batch AND m.status = 'imported';
      END IF;
      IF v_total > 0 THEN
        v_equity := accounting.migration_ensure_account(p_tenant, '3900', 'Opening Balance Equity', 'equity');
        IF b.dataset = 'open_invoices' THEN
          v_lines := jsonb_build_array(
            jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', v_total),
            jsonb_build_object('account_id', v_equity, 'credit', v_total));
        ELSE
          v_clear := accounting.migration_ensure_account(p_tenant, '1990', 'Opening Balance Clearing', 'asset');
          v_lines := jsonb_build_array(
            jsonb_build_object('account_id', v_equity, 'debit', v_total),
            jsonb_build_object('account_id', v_clear, 'credit', v_total));
        END IF;
        v_id := accounting.insert_entry(p_tenant, b.cutover_date,
          CASE WHEN b.dataset = 'open_invoices' THEN 'Opening invoices: move to Opening Balance Equity' ELSE 'Opening bills: move to Opening Balance Equity' END,
          'manual', p_batch, NULL, v_lines);
        UPDATE accounting.migration_batches SET entry_id = v_id WHERE id = p_batch;
      END IF;
    END IF;
    UPDATE accounting.migration_batches SET status = 'imported', imported_at = now() WHERE id = p_batch;
  END IF;

  RETURN jsonb_build_object('finished', v_left = 0, 'imported', v_done, 'failed', v_failed, 'remaining', v_left,
    'total_imported', (SELECT count(*) FROM accounting.migration_rows WHERE batch_id = p_batch AND status = 'imported'),
    'status', CASE WHEN v_left = 0 THEN 'imported' ELSE 'importing' END);
END;
$function$;

-- ---------- undo a whole batch ----------
CREATE OR REPLACE FUNCTION accounting.migration_rollback(p_tenant uuid, p_batch uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.migration_batches;
  r record;
  v_ignore uuid[];
  v_used text;
  v_removed int := 0;
  v_kept int := 0;
  v_tbl regclass;
  v_label text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM accounting.migration_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF b.status = 'rolled_back' THEN RETURN jsonb_build_object('status', 'rolled_back', 'removed', 0); END IF;
  IF b.status NOT IN ('importing', 'imported') THEN
    -- Nothing was created yet: just close it
    UPDATE accounting.migration_batches SET status = 'rolled_back', rolled_back_at = now(), rolled_back_by = auth.uid() WHERE id = p_batch;
    RETURN jsonb_build_object('status', 'rolled_back', 'removed', 0);
  END IF;

  -- Records from this import, and void opening invoices and bills from imports already undone, don't count as use
  SELECT coalesce(array_agg(m.record_id), '{}') INTO v_ignore FROM accounting.migration_rows m
    JOIN accounting.migration_batches x ON x.id = m.batch_id
    WHERE x.tenant_id = p_tenant AND m.record_id IS NOT NULL AND (x.id = p_batch OR x.status = 'rolled_back');

  IF b.dataset = 'trial_balance' THEN
    IF b.entry_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = b.entry_id) THEN
      PERFORM accounting.reverse_entry(b.entry_id);
    END IF;
    v_removed := 1;
  ELSIF b.dataset IN ('open_invoices', 'open_bills') THEN
    FOR r IN SELECT m.record_id FROM accounting.migration_rows m WHERE m.batch_id = p_batch AND m.status = 'imported' LOOP
      IF b.dataset = 'open_invoices' THEN
        SELECT invoice_number INTO v_label FROM accounting.invoices
          WHERE id = r.record_id AND (coalesce(amount_paid, 0) > 0 OR coalesce(amount_credited, 0) > 0);
        IF FOUND THEN RAISE EXCEPTION 'Invoice % already has payments or credit notes, so this import can''t be undone. Remove those first.', v_label; END IF;
        UPDATE accounting.invoices SET status = 'void' WHERE id = r.record_id AND status <> 'void';
      ELSE
        SELECT coalesce(vendor_ref, bill_number) INTO v_label FROM accounting.bills WHERE id = r.record_id AND coalesce(amount_paid, 0) > 0;
        IF FOUND THEN RAISE EXCEPTION 'Bill % already has payments, so this import can''t be undone. Remove those first.', v_label; END IF;
        UPDATE accounting.bills SET status = 'void' WHERE id = r.record_id AND status <> 'void';
      END IF;
      v_removed := v_removed + 1;
    END LOOP;
    IF b.entry_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = b.entry_id) THEN
      PERFORM accounting.reverse_entry(b.entry_id);
    END IF;
  ELSE
    v_tbl := CASE b.dataset WHEN 'accounts' THEN 'accounting.accounts' WHEN 'customers' THEN 'accounting.customers'
      WHEN 'vendors' THEN 'accounting.vendors' WHEN 'items' THEN 'inventory.items' ELSE 'hr.employees' END::regclass;
    FOR r IN SELECT m.record_id, m.row_no FROM accounting.migration_rows m WHERE m.batch_id = p_batch AND m.status = 'imported' ORDER BY m.row_no LOOP
      v_used := accounting.migration_in_use(v_tbl, r.record_id, v_ignore);
      IF v_used IS NOT NULL THEN
        RAISE EXCEPTION 'Row % of this import has been used since (in %), so the import can''t be undone.', r.row_no, v_used;
      END IF;
      BEGIN
        EXECUTE format('DELETE FROM %s WHERE id = $1 AND tenant_id = $2', v_tbl) USING r.record_id, p_tenant;
        v_removed := v_removed + 1;
      EXCEPTION WHEN foreign_key_violation THEN
        -- Only void opening invoices or bills from an undone import still point at it: hide it instead
        IF b.dataset IN ('customers', 'vendors') THEN
          EXECUTE format('UPDATE %s SET is_active = false WHERE id = $1', v_tbl) USING r.record_id;
          v_kept := v_kept + 1;
        ELSE
          RAISE EXCEPTION 'Row % of this import is in use, so the import can''t be undone.', r.row_no;
        END IF;
      END;
    END LOOP;
  END IF;

  UPDATE accounting.migration_rows SET status = 'rolled_back' WHERE batch_id = p_batch AND status = 'imported';
  UPDATE accounting.migration_batches SET status = 'rolled_back', rolled_back_at = now(), rolled_back_by = auth.uid() WHERE id = p_batch;
  RETURN jsonb_build_object('status', 'rolled_back', 'removed', v_removed, 'deactivated', v_kept);
END;
$function$;

-- ---------- history ----------
CREATE OR REPLACE FUNCTION accounting.migration_list(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', b.id, 'source_system', b.source_system, 'dataset', b.dataset, 'file_name', b.file_name,
      'cutover_date', b.cutover_date, 'status', b.status, 'row_count', b.row_count, 'entry_id', b.entry_id,
      'counts', b.summary->'counts', 'created_at', b.created_at, 'imported_at', b.imported_at, 'rolled_back_at', b.rolled_back_at,
      'imported', (SELECT count(*) FROM accounting.migration_rows m WHERE m.batch_id = b.id AND m.status IN ('imported', 'rolled_back')),
      'created_by', (SELECT u.email FROM auth.users u WHERE u.id = b.created_by)) ORDER BY b.created_at DESC)
    FROM (SELECT * FROM accounting.migration_batches WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) b
  ), '[]');
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.migration_get(p_tenant uuid, p_batch uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.migration_batches;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM accounting.migration_batches WHERE id = p_batch AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN to_jsonb(b) || jsonb_build_object('problems', coalesce((
    SELECT jsonb_agg(jsonb_build_object('row_no', row_no, 'status', status, 'message', message, 'data', data) ORDER BY row_no)
    FROM (SELECT * FROM accounting.migration_rows WHERE batch_id = p_batch AND status IN ('error', 'duplicate', 'skipped')
          ORDER BY row_no LIMIT 2000) m), '[]'));
END;
$function$;

-- ---------- permissions ----------
REVOKE ALL ON FUNCTION accounting.migration_num(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_date(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_type(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_ensure_account(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.migration_in_use(regclass, uuid, uuid[]) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.migration_suggest_accounts(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_template_save(uuid, text, text, text, jsonb, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_template_delete(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_stage(uuid, uuid, text, text, text, date, jsonb, jsonb, jsonb, jsonb, jsonb, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_validate(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_import(uuid, uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_rollback(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_list(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.migration_get(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.migration_num(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_date(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_type(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_suggest_accounts(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_template_save(uuid, text, text, text, jsonb, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_template_delete(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_stage(uuid, uuid, text, text, text, date, jsonb, jsonb, jsonb, jsonb, jsonb, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_validate(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_import(uuid, uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_rollback(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_list(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.migration_get(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
