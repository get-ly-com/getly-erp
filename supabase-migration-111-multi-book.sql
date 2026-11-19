-- Migration 111: parallel ledgers (multi-book accounting)
--
-- The existing journal (journal_entries / journal_lines) stays the PRIMARY book
-- (IFRS) and is never written to here. Every other book (local GAAP, tax,
-- management) is the primary book plus its own adjustment entries, minus any
-- primary source types the book excludes (e.g. a local GAAP that does not adopt
-- IFRS 16 leases or IFRS 9 ECL).
--
--   accounting.books               one row per ledger; one primary IFRS book per tenant
--   accounting.book_entries/lines  balanced adjustment entries, per-book lock date, reversible
--   accounting.book_exclusions     primary source types left out of a book
--   accounting.book_asset_rules    book depreciation method/life per asset account (asset class)
--
-- Reports: book_trial_balance, book_balance_sheet, book_profit_and_loss (same
-- shape as trial_balance / balance_sheet / profit_and_loss), book_differences.

-- ---------------------------------------------------------------- tables

CREATE TABLE accounting.books (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  basis TEXT NOT NULL CHECK (basis IN ('ifrs', 'local_gaap', 'tax', 'management')),
  currency TEXT NOT NULL DEFAULT 'USD',
  is_primary BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  lock_date DATE,
  notes TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE UNIQUE INDEX books_one_primary ON accounting.books (tenant_id) WHERE is_primary;

CREATE TABLE accounting.book_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES accounting.books(id) ON DELETE CASCADE,
  entry_number BIGINT NOT NULL,
  entry_date DATE NOT NULL,
  memo TEXT,
  source TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'depreciation_rule', 'reversal')),
  primary_entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  reversal_of UUID REFERENCES accounting.book_entries(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (book_id, entry_number)
);
CREATE UNIQUE INDEX book_entries_one_reversal ON accounting.book_entries (reversal_of) WHERE reversal_of IS NOT NULL;
CREATE INDEX book_entries_tenant_idx ON accounting.book_entries (tenant_id);
CREATE INDEX book_entries_book_date_idx ON accounting.book_entries (book_id, entry_date);
CREATE INDEX book_entries_primary_idx ON accounting.book_entries (primary_entry_id);

CREATE TABLE accounting.book_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entry_id UUID NOT NULL REFERENCES accounting.book_entries(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  asset_id UUID REFERENCES accounting.fixed_assets(id) ON DELETE SET NULL,
  debit NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (debit >= 0),
  credit NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
  memo TEXT,
  CHECK ((debit > 0) <> (credit > 0))
);
CREATE INDEX book_lines_tenant_idx ON accounting.book_lines (tenant_id);
CREATE INDEX book_lines_entry_idx ON accounting.book_lines (entry_id);
CREATE INDEX book_lines_account_idx ON accounting.book_lines (account_id);
CREATE INDEX book_lines_asset_idx ON accounting.book_lines (asset_id);

CREATE TABLE accounting.book_exclusions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES accounting.books(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL,
  reason TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (book_id, source_type)
);
CREATE INDEX book_exclusions_tenant_idx ON accounting.book_exclusions (tenant_id);

CREATE TABLE accounting.book_asset_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES accounting.books(id) ON DELETE CASCADE,
  asset_account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  method TEXT NOT NULL CHECK (method IN ('straight_line', 'declining_balance', 'none')),
  life_months INTEGER CHECK (life_months IS NULL OR life_months > 0),
  annual_rate NUMERIC(7,4) CHECK (annual_rate IS NULL OR (annual_rate > 0 AND annual_rate <= 1)),
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (book_id, asset_account_id)
);
CREATE INDEX book_asset_rules_tenant_idx ON accounting.book_asset_rules (tenant_id);
CREATE INDEX book_asset_rules_account_idx ON accounting.book_asset_rules (asset_account_id);

-- Every book entry must balance (checked at commit so lines can be added one by one)
CREATE OR REPLACE FUNCTION accounting.book_entry_balanced()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_entry UUID := coalesce(NEW.entry_id, OLD.entry_id);
  v_dr NUMERIC;
  v_cr NUMERIC;
BEGIN
  SELECT coalesce(sum(debit), 0), coalesce(sum(credit), 0) INTO v_dr, v_cr
    FROM accounting.book_lines WHERE entry_id = v_entry;
  IF v_dr <> v_cr THEN
    RAISE EXCEPTION 'Book entry does not balance: debits % and credits %', v_dr, v_cr;
  END IF;
  RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER book_lines_balanced
  AFTER INSERT OR UPDATE OR DELETE ON accounting.book_lines
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION accounting.book_entry_balanced();

ALTER TABLE accounting.books ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.book_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.book_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.book_exclusions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.book_asset_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY tenant_rows ON accounting.books FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.book_entries FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.book_lines FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.book_exclusions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.book_asset_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));

GRANT SELECT ON accounting.books, accounting.book_entries, accounting.book_lines,
  accounting.book_exclusions, accounting.book_asset_rules TO authenticated;

-- Seed one primary IFRS book per tenant
INSERT INTO accounting.books (tenant_id, code, name, basis, currency, is_primary)
SELECT t.id, 'IFRS', 'IFRS (primary ledger)', 'ifrs', coalesce(s.base_currency, 'USD'), true
FROM public.tenants t
LEFT JOIN accounting.settings s ON s.tenant_id = t.id
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------- internals

-- Makes sure the tenant has its primary book (tenants created after this migration)
CREATE OR REPLACE FUNCTION accounting.ensure_primary_book(p_tenant uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  SELECT id INTO v_id FROM accounting.books WHERE tenant_id = p_tenant AND is_primary;
  IF v_id IS NULL THEN
    INSERT INTO accounting.books (tenant_id, code, name, basis, currency, is_primary)
    VALUES (p_tenant, 'IFRS', 'IFRS (primary ledger)', 'ifrs',
      coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'USD'), true)
    ON CONFLICT DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
      SELECT id INTO v_id FROM accounting.books WHERE tenant_id = p_tenant AND is_primary;
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

-- Resolves a book (NULL = primary) and checks it belongs to the tenant
CREATE OR REPLACE FUNCTION accounting.book_of(p_tenant uuid, p_book uuid)
RETURNS accounting.books
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v accounting.books;
BEGIN
  IF p_book IS NULL THEN
    PERFORM accounting.ensure_primary_book(p_tenant);
    SELECT * INTO v FROM accounting.books WHERE tenant_id = p_tenant AND is_primary;
  ELSE
    SELECT * INTO v FROM accounting.books WHERE id = p_book AND tenant_id = p_tenant;
  END IF;
  IF v.id IS NULL THEN
    RAISE EXCEPTION 'That book was not found';
  END IF;
  RETURN v;
END;
$function$;

-- Every line of a book between two dates: primary lines (less excluded source
-- types) plus the book's own adjustment lines. The primary book is exactly the journal.
CREATE OR REPLACE FUNCTION accounting.book_ledger_lines(p_tenant uuid, p_book uuid, p_from date, p_to date)
RETURNS TABLE(account_id uuid, debit numeric, credit numeric, entry_date date, origin text, source_type text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT l.account_id, l.debit, l.credit, e.entry_date, 'primary', e.source_type
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  WHERE l.tenant_id = p_tenant
    AND e.entry_date <= p_to AND (p_from IS NULL OR e.entry_date >= p_from)
    AND NOT EXISTS (
      SELECT 1 FROM accounting.book_exclusions x
      JOIN accounting.books b ON b.id = x.book_id AND NOT b.is_primary
      WHERE x.book_id = p_book AND x.source_type = e.source_type)
  UNION ALL
  SELECT bl.account_id, bl.debit, bl.credit, be.entry_date, 'adjustment', be.source
  FROM accounting.book_lines bl
  JOIN accounting.book_entries be ON be.id = bl.entry_id
  JOIN accounting.books b ON b.id = be.book_id AND NOT b.is_primary
  WHERE be.tenant_id = p_tenant AND be.book_id = p_book
    AND be.entry_date <= p_to AND (p_from IS NULL OR be.entry_date >= p_from);
$function$;

-- Posts a balanced adjustment into a (non-primary) book. Lines: [{account_id, debit|credit, memo?, asset_id?}]
CREATE OR REPLACE FUNCTION accounting.insert_book_entry(p_tenant uuid, p_book uuid, p_date date, p_memo text,
  p_source text, p_primary_entry uuid, p_reversal_of uuid, p_lines jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_id UUID;
  v_no BIGINT;
  v_dr NUMERIC;
  v_cr NUMERIC;
  v_line JSONB;
BEGIN
  v_book := accounting.book_of(p_tenant, p_book);
  IF v_book.is_primary THEN
    RAISE EXCEPTION 'The primary book is the main journal. Post to it from the journal page instead';
  END IF;
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'Choose a date';
  END IF;
  IF v_book.lock_date IS NOT NULL AND p_date <= v_book.lock_date THEN
    RAISE EXCEPTION '% is locked up to %', v_book.name, to_char(v_book.lock_date, 'DD Mon YYYY');
  END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) < 2 THEN
    RAISE EXCEPTION 'An entry needs at least two lines';
  END IF;
  IF p_primary_entry IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM accounting.journal_entries WHERE id = p_primary_entry AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'The linked journal entry was not found';
  END IF;
  FOR v_line IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts
                   WHERE id = (v_line->>'account_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Choose an account on every line';
    END IF;
  END LOOP;
  SELECT coalesce(sum(round(coalesce((l->>'debit')::numeric, 0), 2)), 0),
         coalesce(sum(round(coalesce((l->>'credit')::numeric, 0), 2)), 0)
    INTO v_dr, v_cr FROM jsonb_array_elements(p_lines) l;
  IF v_dr <> v_cr OR v_dr = 0 THEN
    RAISE EXCEPTION 'Debits (%) and credits (%) must be equal and not zero', v_dr, v_cr;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(v_book.id::text, 111));
  SELECT coalesce(max(entry_number), 0) + 1 INTO v_no FROM accounting.book_entries WHERE book_id = v_book.id;

  INSERT INTO accounting.book_entries (tenant_id, book_id, entry_number, entry_date, memo, source,
    primary_entry_id, reversal_of, created_by)
  VALUES (p_tenant, v_book.id, v_no, p_date, nullif(trim(p_memo), ''), p_source,
    p_primary_entry, p_reversal_of, auth.uid())
  RETURNING id INTO v_id;

  INSERT INTO accounting.book_lines (tenant_id, entry_id, account_id, asset_id, debit, credit, memo)
  SELECT p_tenant, v_id, (l->>'account_id')::uuid, nullif(l->>'asset_id', '')::uuid,
    round(coalesce((l->>'debit')::numeric, 0), 2), round(coalesce((l->>'credit')::numeric, 0), 2),
    nullif(l->>'memo', '')
  FROM jsonb_array_elements(p_lines) l
  WHERE round(coalesce((l->>'debit')::numeric, 0), 2) > 0 OR round(coalesce((l->>'credit')::numeric, 0), 2) > 0;

  RETURN v_id;
END;
$function$;

-- ---------------------------------------------------------------- book setup

CREATE OR REPLACE FUNCTION accounting.list_books(p_tenant uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM accounting.ensure_primary_book(p_tenant);
  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'id', b.id, 'code', b.code, 'name', b.name, 'basis', b.basis, 'currency', b.currency,
      'is_primary', b.is_primary, 'is_active', b.is_active, 'lock_date', b.lock_date, 'notes', b.notes,
      'entries', (SELECT count(*) FROM accounting.book_entries e WHERE e.book_id = b.id),
      'exclusions', coalesce((SELECT json_agg(json_build_object('id', x.id, 'source_type', x.source_type, 'reason', x.reason)
                               ORDER BY x.source_type) FROM accounting.book_exclusions x WHERE x.book_id = b.id), '[]'::json),
      'asset_rules', coalesce((SELECT json_agg(json_build_object('id', r.id, 'asset_account_id', r.asset_account_id,
                                 'account_code', a.code, 'account_name', a.name, 'method', r.method,
                                 'life_months', r.life_months, 'annual_rate', r.annual_rate) ORDER BY a.code)
                               FROM accounting.book_asset_rules r JOIN accounting.accounts a ON a.id = r.asset_account_id
                               WHERE r.book_id = b.id), '[]'::json)
    ) ORDER BY b.is_primary DESC, b.code)
    FROM accounting.books b WHERE b.tenant_id = p_tenant), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.save_book(p_tenant uuid, p_book uuid, p_code text, p_name text,
  p_basis text, p_currency text, p_lock_date date, p_active boolean, p_notes text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_book accounting.books;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_code), '') = '' OR coalesce(trim(p_name), '') = '' THEN
    RAISE EXCEPTION 'Give the book a code and a name';
  END IF;
  IF p_basis NOT IN ('ifrs', 'local_gaap', 'tax', 'management') THEN
    RAISE EXCEPTION 'Choose what basis the book follows';
  END IF;
  IF p_book IS NULL THEN
    PERFORM accounting.ensure_primary_book(p_tenant);
    INSERT INTO accounting.books (tenant_id, code, name, basis, currency, lock_date, is_active, notes)
    VALUES (p_tenant, upper(trim(p_code)), trim(p_name), p_basis,
      coalesce(nullif(upper(trim(p_currency)), ''), 'USD'), p_lock_date, coalesce(p_active, true), nullif(trim(p_notes), ''))
    RETURNING id INTO v_id;
  ELSE
    v_book := accounting.book_of(p_tenant, p_book);
    IF v_book.is_primary AND p_basis <> 'ifrs' THEN
      RAISE EXCEPTION 'The primary book always follows IFRS';
    END IF;
    UPDATE accounting.books SET code = upper(trim(p_code)), name = trim(p_name), basis = p_basis,
      currency = coalesce(nullif(upper(trim(p_currency)), ''), currency), lock_date = p_lock_date,
      is_active = CASE WHEN is_primary THEN true ELSE coalesce(p_active, true) END, notes = nullif(trim(p_notes), '')
    WHERE id = v_book.id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'Another book already uses the code %', upper(trim(p_code));
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.set_book_exclusion(p_tenant uuid, p_book uuid, p_source_type text,
  p_excluded boolean, p_reason text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  IF v_book.is_primary THEN
    RAISE EXCEPTION 'Nothing can be left out of the primary book';
  END IF;
  IF coalesce(trim(p_source_type), '') = '' THEN
    RAISE EXCEPTION 'Choose a kind of entry';
  END IF;
  IF v_book.lock_date IS NOT NULL AND EXISTS (
    SELECT 1 FROM accounting.journal_entries
    WHERE tenant_id = p_tenant AND source_type = p_source_type AND entry_date <= v_book.lock_date) THEN
    RAISE EXCEPTION 'That would change % before its lock date', v_book.name;
  END IF;
  IF coalesce(p_excluded, true) THEN
    INSERT INTO accounting.book_exclusions (tenant_id, book_id, source_type, reason)
    VALUES (p_tenant, v_book.id, trim(p_source_type), nullif(trim(p_reason), ''))
    ON CONFLICT (book_id, source_type) DO UPDATE SET reason = EXCLUDED.reason;
  ELSE
    DELETE FROM accounting.book_exclusions WHERE book_id = v_book.id AND source_type = trim(p_source_type);
  END IF;
  RETURN json_build_object('success', true);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.save_book_asset_rule(p_tenant uuid, p_book uuid, p_asset_account uuid,
  p_method text, p_life_months integer, p_annual_rate numeric)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  IF v_book.is_primary THEN
    RAISE EXCEPTION 'The primary book uses the asset register depreciation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_asset_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the asset account';
  END IF;
  IF p_method IS NULL THEN
    DELETE FROM accounting.book_asset_rules WHERE book_id = v_book.id AND asset_account_id = p_asset_account;
    RETURN NULL;
  END IF;
  IF p_method NOT IN ('straight_line', 'declining_balance', 'none') THEN
    RAISE EXCEPTION 'Choose a depreciation method';
  END IF;
  IF p_method = 'straight_line' AND coalesce(p_life_months, 0) <= 0 THEN
    RAISE EXCEPTION 'Enter the useful life in months';
  END IF;
  IF p_method = 'declining_balance' AND (coalesce(p_annual_rate, 0) <= 0 OR p_annual_rate > 1) THEN
    RAISE EXCEPTION 'Enter a yearly rate between 0 and 1 (for example 0.25)';
  END IF;
  INSERT INTO accounting.book_asset_rules (tenant_id, book_id, asset_account_id, method, life_months, annual_rate)
  VALUES (p_tenant, v_book.id, p_asset_account, p_method, p_life_months, p_annual_rate)
  ON CONFLICT (book_id, asset_account_id) DO UPDATE
    SET method = EXCLUDED.method, life_months = EXCLUDED.life_months, annual_rate = EXCLUDED.annual_rate
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

-- ---------------------------------------------------------------- adjustments

CREATE OR REPLACE FUNCTION accounting.post_book_entry(p_tenant uuid, p_book uuid, p_date date, p_memo text,
  p_lines jsonb, p_primary_entry uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.insert_book_entry(p_tenant, p_book, p_date, p_memo, 'manual', p_primary_entry, NULL, p_lines);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.reverse_book_entry(p_tenant uuid, p_entry uuid, p_date date)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v accounting.book_entries;
  v_lines JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO v FROM accounting.book_entries WHERE id = p_entry AND tenant_id = p_tenant;
  IF v.id IS NULL THEN
    RAISE EXCEPTION 'That entry was not found';
  END IF;
  IF v.reversal_of IS NOT NULL THEN
    RAISE EXCEPTION 'This entry is itself a reversal';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.book_entries WHERE reversal_of = v.id) THEN
    RAISE EXCEPTION 'This entry has already been reversed';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'asset_id', asset_id,
           'debit', credit, 'credit', debit, 'memo', memo))
    INTO v_lines FROM accounting.book_lines WHERE entry_id = v.id;
  RETURN accounting.insert_book_entry(p_tenant, v.book_id, coalesce(p_date, v.entry_date),
    'Reversal of #' || v.entry_number || coalesce(': ' || v.memo, ''), 'reversal', v.primary_entry_id, v.id, v_lines);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.book_journal(p_tenant uuid, p_book uuid, p_from date, p_to date)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  RETURN coalesce((
    SELECT json_agg(json_build_object(
      'id', e.id, 'entry_number', e.entry_number, 'entry_date', e.entry_date, 'memo', e.memo, 'source', e.source,
      'primary_entry_id', e.primary_entry_id, 'primary_entry_number', je.entry_number,
      'reversal_of', e.reversal_of,
      'reversed', EXISTS (SELECT 1 FROM accounting.book_entries r WHERE r.reversal_of = e.id),
      'total', (SELECT sum(debit) FROM accounting.book_lines WHERE entry_id = e.id),
      'lines', (SELECT json_agg(json_build_object('account_id', l.account_id, 'code', a.code, 'name', a.name,
                 'debit', l.debit, 'credit', l.credit, 'memo', l.memo) ORDER BY l.debit DESC, a.code)
                FROM accounting.book_lines l JOIN accounting.accounts a ON a.id = l.account_id WHERE l.entry_id = e.id)
    ) ORDER BY e.entry_date DESC, e.entry_number DESC)
    FROM accounting.book_entries e
    LEFT JOIN accounting.journal_entries je ON je.id = e.primary_entry_id
    WHERE e.book_id = v_book.id
      AND (p_from IS NULL OR e.entry_date >= p_from) AND (p_to IS NULL OR e.entry_date <= p_to)), '[]'::json);
END;
$function$;

-- ---------------------------------------------------------------- reports

CREATE OR REPLACE FUNCTION accounting.book_trial_balance(p_tenant uuid, p_book uuid, p_as_of date)
RETURNS TABLE(account_id uuid, code text, name text, type text, debit numeric, credit numeric)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  RETURN QUERY
  SELECT a.id, a.code, a.name, a.type,
    coalesce(sum(x.debit), 0)::numeric, coalesce(sum(x.credit), 0)::numeric
  FROM accounting.accounts a
  LEFT JOIN accounting.book_ledger_lines(p_tenant, v_book.id, NULL, coalesce(p_as_of, current_date)) x
    ON x.account_id = a.id
  WHERE a.tenant_id = p_tenant
  GROUP BY a.id, a.code, a.name, a.type
  ORDER BY a.code;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.book_balance_sheet(p_tenant uuid, p_book uuid, p_as_of date)
RETURNS json
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_out JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  WITH rows AS (
    SELECT a.id AS account_id, a.code, a.name, a.type,
      sum(CASE WHEN a.type IN ('asset', 'expense') THEN l.debit - l.credit ELSE l.credit - l.debit END) AS amount
    FROM accounting.book_ledger_lines(p_tenant, v_book.id, NULL, coalesce(p_as_of, current_date)) l
    JOIN accounting.accounts a ON a.id = l.account_id
    GROUP BY a.id
    HAVING sum(l.debit - l.credit) <> 0
  ), totals AS (
    SELECT
      coalesce(sum(amount) FILTER (WHERE type = 'asset'), 0) AS assets,
      coalesce(sum(amount) FILTER (WHERE type = 'liability'), 0) AS liabilities,
      coalesce(sum(amount) FILTER (WHERE type = 'equity'), 0) AS equity,
      coalesce(sum(amount) FILTER (WHERE type = 'revenue'), 0)
        - coalesce(sum(amount) FILTER (WHERE type = 'expense'), 0) AS earnings
    FROM rows
  )
  SELECT json_build_object(
    'book', json_build_object('id', v_book.id, 'code', v_book.code, 'name', v_book.name, 'basis', v_book.basis),
    'assets', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'asset'), '[]'::json),
    'liabilities', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'liability'), '[]'::json),
    'equity', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'equity'), '[]'::json),
    'earnings', totals.earnings,
    'total_assets', totals.assets,
    'total_liabilities', totals.liabilities,
    'total_equity', totals.equity + totals.earnings,
    'balanced', totals.assets = totals.liabilities + totals.equity + totals.earnings
  ) INTO v_out FROM totals;
  RETURN v_out;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.book_profit_and_loss(p_tenant uuid, p_book uuid, p_from date, p_to date)
RETURNS json
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_out JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  WITH rows AS (
    SELECT a.id AS account_id, a.code, a.name, a.type,
      sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END) AS amount
    FROM accounting.book_ledger_lines(p_tenant, v_book.id, p_from, p_to) l
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE a.type IN ('revenue', 'expense') AND NOT (l.origin = 'primary' AND l.source_type = 'closing')
    GROUP BY a.id
    HAVING sum(l.debit - l.credit) <> 0
  ), totals AS (
    SELECT
      coalesce(sum(amount) FILTER (WHERE type = 'revenue'), 0) AS revenue,
      coalesce(sum(amount) FILTER (WHERE type = 'expense'), 0) AS expenses,
      coalesce(sum(amount) FILTER (WHERE code IN ('5000', '5100')), 0) AS cost_of_sales
    FROM rows
  )
  SELECT json_build_object(
    'book', json_build_object('id', v_book.id, 'code', v_book.code, 'name', v_book.name, 'basis', v_book.basis),
    'revenue', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'revenue'), '[]'::json),
    'expenses', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'expense'), '[]'::json),
    'total_revenue', totals.revenue,
    'total_expenses', totals.expenses,
    'cost_of_sales', totals.cost_of_sales,
    'gross_profit', totals.revenue - totals.cost_of_sales,
    'net_income', totals.revenue - totals.expenses
  ) INTO v_out FROM totals;
  RETURN v_out;
END;
$function$;

-- Per account: primary vs book for the period (movement) and at the end date (balance).
-- Amounts are signed debit-minus-credit.
CREATE OR REPLACE FUNCTION accounting.book_differences(p_tenant uuid, p_book uuid, p_from date, p_to date)
RETURNS json
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_primary UUID;
  v_to DATE := coalesce(p_to, current_date);
  v_out JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_book := accounting.book_of(p_tenant, p_book);
  v_primary := accounting.ensure_primary_book(p_tenant);
  WITH p AS (
    SELECT account_id,
      sum(debit - credit) FILTER (WHERE p_from IS NULL OR entry_date >= p_from) AS mv,
      sum(debit - credit) AS bal
    FROM accounting.book_ledger_lines(p_tenant, v_primary, NULL, v_to) GROUP BY account_id
  ), b AS (
    SELECT account_id,
      sum(debit - credit) FILTER (WHERE p_from IS NULL OR entry_date >= p_from) AS mv,
      sum(debit - credit) AS bal,
      sum(debit - credit) FILTER (WHERE origin = 'adjustment' AND (p_from IS NULL OR entry_date >= p_from)) AS adj
    FROM accounting.book_ledger_lines(p_tenant, v_book.id, NULL, v_to) GROUP BY account_id
  ), rows AS (
    SELECT a.id AS account_id, a.code, a.name, a.type,
      coalesce(p.mv, 0) AS primary_movement, coalesce(b.mv, 0) AS book_movement,
      coalesce(b.mv, 0) - coalesce(p.mv, 0) AS difference,
      coalesce(b.adj, 0) AS from_adjustments,
      coalesce(b.mv, 0) - coalesce(p.mv, 0) - coalesce(b.adj, 0) AS from_exclusions,
      coalesce(p.bal, 0) AS primary_balance, coalesce(b.bal, 0) AS book_balance,
      coalesce(b.bal, 0) - coalesce(p.bal, 0) AS balance_difference
    FROM accounting.accounts a
    LEFT JOIN p ON p.account_id = a.id
    LEFT JOIN b ON b.account_id = a.id
    WHERE a.tenant_id = p_tenant
      AND (coalesce(p.bal, 0) <> 0 OR coalesce(b.bal, 0) <> 0 OR coalesce(p.mv, 0) <> 0 OR coalesce(b.mv, 0) <> 0)
  )
  SELECT json_build_object(
    'book', json_build_object('id', v_book.id, 'code', v_book.code, 'name', v_book.name, 'basis', v_book.basis),
    'from', p_from, 'to', v_to,
    'rows', coalesce((SELECT json_agg(r ORDER BY (r.difference = 0 AND r.balance_difference = 0), r.code) FROM rows r), '[]'::json),
    'profit_difference', coalesce((SELECT sum(CASE WHEN type IN ('revenue', 'expense') THEN -difference ELSE 0 END) FROM rows), 0),
    'accounts_different', (SELECT count(*) FROM rows WHERE difference <> 0 OR balance_difference <> 0)
  ) INTO v_out;
  RETURN v_out;
END;
$function$;

-- ---------------------------------------------------------------- automatic rules

-- Book depreciation for each asset whose asset account has a rule in this book.
-- Posts, dated p_through, the change in (book cumulative depreciation - register
-- cumulative depreciation) not yet booked. Running it again posts nothing new.
CREATE OR REPLACE FUNCTION accounting.run_book_depreciation(p_tenant uuid, p_book uuid, p_through date)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_book accounting.books;
  v_lines JSONB := '[]'::jsonb;
  v_assets INT := 0;
  v_total NUMERIC := 0;
  v_entry UUID;
  r RECORD;
  v_months INT;
  v_base NUMERIC;
  v_book_cum NUMERIC;
  v_delta NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL THEN
    RAISE EXCEPTION 'Choose a date';
  END IF;
  v_book := accounting.book_of(p_tenant, p_book);
  IF v_book.is_primary THEN
    RAISE EXCEPTION 'The primary book uses the asset register depreciation';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(v_book.id::text, 112));

  FOR r IN
    SELECT fa.*, ru.method, ru.life_months AS rule_life, ru.annual_rate,
      coalesce((SELECT sum(d.amount) FROM accounting.depreciation_lines d
                WHERE d.asset_id = fa.id AND d.period <= p_through), 0) AS register_cum,
      coalesce((SELECT sum(bl.debit - bl.credit) FROM accounting.book_lines bl
                JOIN accounting.book_entries be ON be.id = bl.entry_id
                WHERE be.book_id = v_book.id AND bl.asset_id = fa.id AND bl.account_id = fa.expense_account_id), 0) AS booked
    FROM accounting.fixed_assets fa
    JOIN accounting.book_asset_rules ru ON ru.book_id = v_book.id AND ru.asset_account_id = fa.asset_account_id
    WHERE fa.tenant_id = p_tenant AND fa.start_date <= p_through
  LOOP
    -- Months of use counted the same way as the register: the start month counts
    v_months := (extract(year FROM age(date_trunc('month', least(p_through, coalesce(r.disposed_on, p_through))),
                                        date_trunc('month', r.start_date))) * 12
               + extract(month FROM age(date_trunc('month', least(p_through, coalesce(r.disposed_on, p_through))),
                                        date_trunc('month', r.start_date))))::int + 1;
    v_base := r.cost - r.salvage;
    v_book_cum := CASE r.method
      WHEN 'none' THEN 0
      WHEN 'straight_line' THEN round(v_base * least(v_months, r.rule_life)::numeric / r.rule_life, 2)
      ELSE least(v_base, round(r.cost * (1 - power(1 - r.annual_rate / 12, v_months)), 2))
    END;
    IF r.method = 'declining_balance' AND r.rule_life IS NOT NULL AND v_months >= r.rule_life THEN
      v_book_cum := v_base;
    END IF;
    v_delta := round(v_book_cum - r.register_cum - r.booked, 2);
    IF v_delta <> 0 THEN
      v_lines := v_lines
        || jsonb_build_object('account_id', r.expense_account_id, 'asset_id', r.id, 'memo', r.name,
             'debit', greatest(v_delta, 0), 'credit', greatest(-v_delta, 0))
        || jsonb_build_object('account_id', r.accumulated_account_id, 'asset_id', r.id, 'memo', r.name,
             'debit', greatest(-v_delta, 0), 'credit', greatest(v_delta, 0));
      v_assets := v_assets + 1;
      v_total := v_total + v_delta;
    END IF;
  END LOOP;

  IF v_assets > 0 THEN
    v_entry := accounting.insert_book_entry(p_tenant, v_book.id, p_through,
      v_book.name || ' depreciation difference to ' || to_char(p_through, 'DD Mon YYYY'),
      'depreciation_rule', NULL, NULL, v_lines);
  END IF;
  RETURN json_build_object('entry_id', v_entry, 'assets', v_assets, 'difference', v_total);
END;
$function$;

-- ---------------------------------------------------------------- grants

REVOKE EXECUTE ON FUNCTION accounting.book_entry_balanced(),
  accounting.ensure_primary_book(uuid), accounting.book_of(uuid, uuid),
  accounting.book_ledger_lines(uuid, uuid, date, date),
  accounting.insert_book_entry(uuid, uuid, date, text, text, uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION
  accounting.list_books(uuid),
  accounting.save_book(uuid, uuid, text, text, text, text, date, boolean, text),
  accounting.set_book_exclusion(uuid, uuid, text, boolean, text),
  accounting.save_book_asset_rule(uuid, uuid, uuid, text, integer, numeric),
  accounting.post_book_entry(uuid, uuid, date, text, jsonb, uuid),
  accounting.reverse_book_entry(uuid, uuid, date),
  accounting.book_journal(uuid, uuid, date, date),
  accounting.book_trial_balance(uuid, uuid, date),
  accounting.book_balance_sheet(uuid, uuid, date),
  accounting.book_profit_and_loss(uuid, uuid, date, date),
  accounting.book_differences(uuid, uuid, date, date),
  accounting.run_book_depreciation(uuid, uuid, date)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.list_books(uuid),
  accounting.save_book(uuid, uuid, text, text, text, text, date, boolean, text),
  accounting.set_book_exclusion(uuid, uuid, text, boolean, text),
  accounting.save_book_asset_rule(uuid, uuid, uuid, text, integer, numeric),
  accounting.post_book_entry(uuid, uuid, date, text, jsonb, uuid),
  accounting.reverse_book_entry(uuid, uuid, date),
  accounting.book_journal(uuid, uuid, date, date),
  accounting.book_trial_balance(uuid, uuid, date),
  accounting.book_balance_sheet(uuid, uuid, date),
  accounting.book_profit_and_loss(uuid, uuid, date, date),
  accounting.book_differences(uuid, uuid, date, date),
  accounting.run_book_depreciation(uuid, uuid, date)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
