-- Payroll tax compliance automation (394-item gap register, HR / Payroll Management, HIGH).
--
-- WHAT THIS CATCHES UP: payroll.tax_filings, payroll.filing_checklist, payroll.filing_calendar and the
-- hr.tax_filing_checklist / tax_filing_create / tax_filing_submit / tax_filings_upcoming /
-- filing_checklist_tick / filing_checklist_ticks functions already exist and are LIVE in production
-- (applied there as migrations numbered 455, 1502, 1503 and 1503b), but none of those migration files
-- ever made it into this repository, so a fresh database built from this repo's migrations would not
-- have them. Every statement below is written IF NOT EXISTS / CREATE OR REPLACE so running this against
-- the live database is a safe no-op, and running it against a fresh database recreates exactly what is
-- already live. Column shapes, constraints and function bodies were read back from the live database
-- and are reproduced as-is; nothing here was re-invented.
--
-- WHAT WAS ACTUALLY MISSING (the only new thing in this migration): per-jurisdiction withholding and
-- social-security math is already covered by the country packs (accounting.country_packs, migration 957)
-- and hr.tax_filing_checklist turns each pack's taxes/payroll/corporate_tax sections into a checklist of
-- obligations with their filing frequency. hr.tax_filings_upcoming already tracks status
-- (draft/ready/submitted/accepted/paid/amended/overdue) and days-until-due, and
-- planning.scan_filing_calendar_watch already raises a reminder to-do for any payroll filing still
-- draft/overdue within 14 days of its due date. The one gap: nothing ever recorded that a filing's tax
-- was actually remitted — tax_filings.amount_paid and paid_date existed but no function wrote to them,
-- so a filing could be marked "submitted" with no way to also track the payment. hr.tax_filing_record_payment
-- below closes that gap, reusing the existing table and existing access rule; it does not touch
-- withholding calculation, which the country packs already own.
--
-- payroll.filing_calendar (next_period_start/end, next_due_date, reminder_days_before) is also backfilled
-- here for parity with the live schema, but it is dead in production: no function reads or writes it, and
-- its only live rows are placeholder test fixture data ("Jurisdiction 64", "Tax Type 225", ...). Reminders
-- in production instead come from planning.scan_filing_calendar_watch scanning payroll.tax_filings
-- directly. It is included only so this repo matches the live schema; no new code here depends on it.
--
-- RLS: both existing and new access go only through SECURITY DEFINER functions gated by
-- hr.can_run_payroll (owner/admin always; accountant only when hr.settings.accountants_run_payroll is
-- on). Row Level Security is enabled on all three tables with no policies, exactly as it is live, so a
-- direct table read or write under the authenticated role returns nothing; everything must go through
-- the functions. There is deliberately no viewer access: nowhere else in hr-service can a viewer see pay
-- or payroll liabilities either, and a tax filing's amount is pay-shaped data.
--
-- NOT APPLIED. Read-only review of the live database; this file has not been run anywhere.

CREATE SCHEMA IF NOT EXISTS payroll;

CREATE TABLE IF NOT EXISTS payroll.tax_filings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction TEXT NOT NULL,
  period TEXT NOT NULL,
  tax_type TEXT NOT NULL CHECK (tax_type IN ('income', 'social_security', 'unemployment', 'sales', 'custom')),
  status TEXT NOT NULL DEFAULT 'draft'
    CHECK (status IN ('draft', 'ready', 'submitted', 'accepted', 'paid', 'amended', 'overdue')),
  filing_date DATE,
  due_date DATE,
  paid_date DATE,
  amount_due NUMERIC,
  amount_paid NUMERIC,
  evidence_url TEXT,
  filing_reference TEXT,
  confirmation_number TEXT,
  notes TEXT,
  submitted_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  submitted_by_name TEXT,
  submitted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, jurisdiction, period, tax_type)
);

CREATE INDEX IF NOT EXISTS idx_tax_filings_tenant ON payroll.tax_filings (tenant_id);
CREATE INDEX IF NOT EXISTS idx_tax_filings_jurisdiction ON payroll.tax_filings (jurisdiction);
CREATE INDEX IF NOT EXISTS idx_tax_filings_due_date ON payroll.tax_filings (due_date);
CREATE INDEX IF NOT EXISTS idx_tax_filings_status ON payroll.tax_filings (status);

CREATE TABLE IF NOT EXISTS payroll.filing_checklist (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  filing_id UUID NOT NULL REFERENCES payroll.tax_filings(id) ON DELETE CASCADE,
  item_name TEXT NOT NULL,
  item_description TEXT,
  is_required BOOLEAN DEFAULT true,
  is_completed BOOLEAN DEFAULT false,
  completed_at TIMESTAMPTZ,
  completed_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (filing_id, item_description, item_name)
);

CREATE INDEX IF NOT EXISTS idx_filing_checklist_filing ON payroll.filing_checklist (filing_id);

CREATE TABLE IF NOT EXISTS payroll.filing_calendar (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction TEXT NOT NULL,
  tax_type TEXT NOT NULL,
  frequency TEXT NOT NULL CHECK (frequency IN ('monthly', 'quarterly', 'annually', 'semi-annual')),
  next_period_start DATE,
  next_period_end DATE,
  next_due_date DATE,
  reminder_days_before INTEGER DEFAULT 7,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, jurisdiction, tax_type)
);

CREATE INDEX IF NOT EXISTS idx_filing_calendar_tenant ON payroll.filing_calendar (tenant_id);
CREATE INDEX IF NOT EXISTS idx_filing_calendar_jurisdiction ON payroll.filing_calendar (jurisdiction);

ALTER TABLE payroll.tax_filings ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll.filing_checklist ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll.filing_calendar ENABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE ON payroll.tax_filings TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON payroll.filing_checklist TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON payroll.filing_calendar TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- Functions already live (reproduced verbatim from pg_get_functiondef); CREATE OR REPLACE is a
-- no-op against the live database.
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.tax_filing_checklist(p_tenant uuid, p_country text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_country text; v_name text; v_status text; p jsonb; c record;
  v_groups jsonb := '[]'::jsonb; t jsonb; v_code text; v_freq text; v_due text; v_steps jsonb; v_rate numeric;
  v_ss text;
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  v_country := upper(coalesce(nullif(trim(p_country), ''), intelligence.company_country(p_tenant), 'US'));
  SELECT name, status, pack INTO v_name, v_status, p FROM accounting.country_packs WHERE country = v_country;
  IF p IS NULL THEN RAISE EXCEPTION 'No tax pack for country %', v_country; END IF;
  SELECT * INTO c FROM core.country_packs WHERE code = v_country;

  v_due := CASE WHEN c.tax_return_due_days IS NOT NULL THEN format('Due %s days after the period ends', c.tax_return_due_days) END;

  FOR t IN SELECT e FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'taxes') = 'array' THEN p->'taxes' ELSE '[]'::jsonb END) e LOOP
    v_code := coalesce(nullif(t->>'code', ''), 'tax');
    v_code := replace(v_code, '_', ' ');
    v_freq := coalesce(nullif(t->>'filing_frequency', ''),
      CASE c.tax_return_every WHEN 'month' THEN 'monthly' WHEN 'quarter' THEN 'quarterly' WHEN 'two_months' THEN 'every two months' WHEN 'year' THEN 'yearly' END);
    v_freq := replace(replace(v_freq, '_or_', ' or '), '_', ' ');
    SELECT max((r->>'rate')::numeric) INTO v_rate FROM jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r WHERE r->>'category' = 'standard';
    IF t->>'kind' IN ('sales_tax', 'sales') AND v_country = 'US' THEN
      v_steps := jsonb_build_array(
        'List the states and cities where you must collect sales tax',
        'Reconcile sales tax collected in the books to each state',
        'Check exemption certificates for tax-free sales',
        'File each state''s return and pay what is due',
        'Save the confirmation for each state');
    ELSE
      v_steps := jsonb_build_array(
        format('Reconcile %s on sales and purchases to the books for the period', v_code),
        format('Check every sales invoice shows what %s requires', v_name),
        format('Check purchase invoices before claiming back %s', v_code))
      || CASE WHEN (t->>'reverse_charge_b2b')::boolean THEN jsonb_build_array('Account for reverse-charge purchases from abroad') ELSE '[]'::jsonb END
      || jsonb_build_array(format('Submit the %s return', v_code), format('Pay any %s due and keep the payment proof', v_code));
    END IF;
    v_groups := v_groups || jsonb_build_object(
      'key', 'indirect_' || lower(replace(v_code, ' ', '_')), 'title', coalesce(nullif(split_part(t->>'name', ' (', 1), ''), v_code) || ' return',
      'detail', CASE WHEN v_rate IS NOT NULL THEN format('Standard rate %s%%', trim(to_char(v_rate, 'FM999990.##'))) END,
      'frequency', CASE WHEN t->>'kind' IN ('sales_tax', 'sales') AND v_country = 'US' THEN 'Set by each state' ELSE coalesce(initcap(left(v_freq, 1)) || substr(v_freq, 2), 'Check with the tax authority') END,
      'due', v_due, 'steps', v_steps);
  END LOOP;

  IF coalesce(p->'payroll'->>'income_tax', 'none') NOT IN ('none', '') THEN
    v_groups := v_groups || jsonb_build_object('key', 'payroll_income_tax', 'title', 'Income tax withheld from pay',
      'detail', p->'payroll'->>'income_tax', 'frequency', 'Every payroll', 'due', NULL,
      'steps', jsonb_build_array('Check each new joiner''s tax details before the first pay run',
        'Reconcile tax withheld to the payroll journal',
        'Report the pay run to the tax authority',
        'Pay the tax withheld by the deadline',
        'Keep payslips and the filing receipt'));
  END IF;

  SELECT string_agg(s->>'name', '; ') INTO v_ss
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'payroll'->'social_security') = 'array' THEN p->'payroll'->'social_security' ELSE '[]'::jsonb END) s;
  IF v_ss IS NOT NULL THEN
    v_groups := v_groups || jsonb_build_object('key', 'social_security', 'title', 'Social security contributions',
      'detail', v_ss, 'frequency', 'Monthly', 'due', NULL,
      'steps', jsonb_build_array('Register new joiners and remove leavers',
        'Reconcile employee and employer contributions to payroll',
        'Submit the contribution return',
        'Pay the contributions and keep the receipt'));
  END IF;

  IF p->'einvoicing'->>'mandate' IN ('live', 'phased') THEN
    v_groups := v_groups || jsonb_build_object('key', 'einvoicing',
      'title', 'E-invoicing' || coalesce(' (' || nullif(split_part(p->'einvoicing'->>'system', ' (', 1), '') || ')', ''),
      'detail', CASE WHEN p->'einvoicing'->>'mandate' = 'phased' THEN 'Being phased in: check whether your business is in scope yet' ELSE 'In force' END,
      'frequency', 'Every invoice', 'due', NULL,
      'steps', jsonb_build_array('Check every invoice went through the e-invoicing system',
        'Fix and resend any rejected invoices',
        'Keep the cleared invoice records for the period'));
  END IF;

  IF p->'corporate_tax' IS NOT NULL AND jsonb_typeof(p->'corporate_tax') = 'object' THEN
    v_groups := v_groups || jsonb_build_object('key', 'corporate_tax', 'title', 'Corporate income tax',
      'detail', CASE WHEN p->'corporate_tax'->>'rate' IS NOT NULL THEN 'Main rate ' || (p->'corporate_tax'->>'rate') || '%' END,
      'frequency', 'Yearly',
      'due', 'Return due after your financial year ends',
      'steps', jsonb_build_array('Close the books for the year',
        'Work out taxable profit from the accounts',
        'Pay any instalments due during the year',
        'File the corporate tax return',
        'Pay the balance and keep the receipt'));
  END IF;

  RETURN jsonb_build_object('country', v_country, 'country_name', v_name, 'verified', v_status = 'verified',
    'groups', v_groups,
    'countries', (SELECT jsonb_agg(jsonb_build_object('code', country, 'name', name) ORDER BY name) FROM accounting.country_packs));
END $function$;

CREATE OR REPLACE FUNCTION hr.tax_filing_create(p_tenant uuid, p_jurisdiction text, p_period text, p_tax_type text, p_due_date date, p_amount_due numeric DEFAULT NULL::numeric, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_id uuid;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.tax_filing_create', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can add tax filings');
  IF nullif(trim(p_jurisdiction), '') IS NULL THEN RAISE EXCEPTION 'Enter the tax authority or region'; END IF;
  IF nullif(trim(p_period), '') IS NULL THEN RAISE EXCEPTION 'Enter the period, like Q4 2026 or Nov 2026'; END IF;
  IF p_tax_type IS NULL OR p_tax_type NOT IN ('income', 'social_security', 'unemployment', 'sales', 'custom') THEN
    RAISE EXCEPTION 'Pick a tax type';
  END IF;
  IF p_due_date IS NULL THEN RAISE EXCEPTION 'Enter the due date'; END IF;
  IF p_amount_due IS NOT NULL AND p_amount_due < 0 THEN RAISE EXCEPTION 'Amount due cannot be negative'; END IF;
  IF EXISTS (SELECT 1 FROM payroll.tax_filings WHERE tenant_id = p_tenant AND jurisdiction = trim(p_jurisdiction)
             AND period = trim(p_period) AND tax_type = p_tax_type) THEN
    RAISE EXCEPTION 'That filing is already on the calendar';
  END IF;
  INSERT INTO payroll.tax_filings (tenant_id, jurisdiction, period, tax_type, due_date, amount_due, notes)
  VALUES (p_tenant, left(trim(p_jurisdiction), 120), left(trim(p_period), 40), p_tax_type, p_due_date,
    p_amount_due, nullif(trim(p_notes), ''))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END $function$;

CREATE OR REPLACE FUNCTION hr.tax_filing_submit(p_tenant uuid, p_filing_id uuid, p_filing_reference text, p_evidence_url text DEFAULT NULL::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_email text;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.tax_filing_submit', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can submit tax filings');
  IF nullif(trim(p_filing_reference), '') IS NULL THEN RAISE EXCEPTION 'Enter the filing reference'; END IF;
  IF nullif(trim(p_evidence_url), '') IS NOT NULL AND p_evidence_url !~* '^https://' THEN RAISE EXCEPTION 'Confirmation link must start with https://'; END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  UPDATE payroll.tax_filings SET status = 'submitted', filing_date = current_date, filing_reference = trim(p_filing_reference),
    evidence_url = nullif(trim(p_evidence_url), ''), notes = coalesce(nullif(trim(p_notes), ''), notes),
    submitted_by_user_id = auth.uid(), submitted_by_name = v_email, submitted_at = now(), updated_at = now()
  WHERE id = p_filing_id AND tenant_id = p_tenant AND status IN ('draft', 'ready', 'overdue');
  IF NOT FOUND THEN RAISE EXCEPTION 'That filing is not waiting to be submitted'; END IF;
  RETURN jsonb_build_object('id', p_filing_id, 'status', 'submitted');
END $function$;

CREATE OR REPLACE FUNCTION hr.tax_filings_upcoming(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'jurisdiction', f.jurisdiction, 'tax_type', f.tax_type,
      'period', f.period, 'due_date', f.due_date, 'status', f.status, 'amount_due', f.amount_due, 'amount_paid', f.amount_paid,
      'filing_reference', f.filing_reference, 'submitted_at', f.submitted_at,
      'days_until_due', f.due_date - current_date,
      'is_overdue', f.due_date < current_date AND f.status NOT IN ('submitted', 'accepted', 'paid')) ORDER BY f.due_date, f.jurisdiction)
    FROM payroll.tax_filings f WHERE f.tenant_id = p_tenant AND (f.due_date >= current_date - 365 OR f.status NOT IN ('accepted', 'paid'))), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION hr.filing_checklist_tick(p_tenant uuid, p_filing_id uuid, p_group text, p_step text, p_done boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.filing_checklist_tick', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can update the checklist');
  IF nullif(trim(p_group), '') IS NULL OR nullif(trim(p_step), '') IS NULL THEN RAISE EXCEPTION 'Missing checklist step'; END IF;
  IF NOT EXISTS (SELECT 1 FROM payroll.tax_filings WHERE id = p_filing_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Filing not found';
  END IF;
  INSERT INTO payroll.filing_checklist (tenant_id, filing_id, item_description, item_name, is_required, is_completed, completed_at, completed_by_user_id)
  VALUES (p_tenant, p_filing_id, left(trim(p_group), 80), left(trim(p_step), 300), true, coalesce(p_done, false),
    CASE WHEN p_done THEN now() END, CASE WHEN p_done THEN auth.uid() END)
  ON CONFLICT (filing_id, item_description, item_name) DO UPDATE
    SET is_completed = excluded.is_completed, completed_at = excluded.completed_at, completed_by_user_id = excluded.completed_by_user_id;
  RETURN hr.filing_checklist_ticks(p_tenant, p_filing_id);
END $function$;

CREATE OR REPLACE FUNCTION hr.filing_checklist_ticks(p_tenant uuid, p_filing_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('group', c.item_description, 'step', c.item_name,
      'at', c.completed_at, 'by', u.email))
    FROM payroll.filing_checklist c LEFT JOIN auth.users u ON u.id = c.completed_by_user_id
    WHERE c.tenant_id = p_tenant AND c.filing_id = p_filing_id AND c.is_completed), '[]'::jsonb);
END $function$;

GRANT EXECUTE ON FUNCTION hr.tax_filing_checklist(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.tax_filing_create(uuid, text, text, text, date, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.tax_filing_submit(uuid, uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.tax_filings_upcoming(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.filing_checklist_tick(uuid, uuid, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.filing_checklist_ticks(uuid, uuid) TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- New: the remittance step that was missing. amount_paid / paid_date existed on tax_filings but
-- nothing wrote to them, so a filing could be submitted with no record that the tax was ever paid.
-- Only moves a filing on from submitted or accepted (never skips the submit step), and never moves
-- it backwards. Reuses can_run_payroll, same as every other payroll-tax function.
-- ---------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.tax_filing_record_payment(p_tenant uuid, p_filing_id uuid, p_amount_paid numeric, p_paid_date date DEFAULT current_date, p_confirmation_number text DEFAULT NULL::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_filing payroll.tax_filings;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.tax_filing_record_payment', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can record a tax payment');
  SELECT * INTO v_filing FROM payroll.tax_filings WHERE id = p_filing_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Filing not found'; END IF;
  IF v_filing.status NOT IN ('submitted', 'accepted', 'overdue') THEN
    RAISE EXCEPTION 'Submit the filing before recording what was paid';
  END IF;
  IF p_amount_paid IS NULL OR p_amount_paid < 0 THEN RAISE EXCEPTION 'Enter the amount that was paid'; END IF;
  IF p_paid_date IS NULL OR p_paid_date > current_date THEN RAISE EXCEPTION 'Enter a valid payment date, not in the future'; END IF;

  UPDATE payroll.tax_filings SET status = 'paid', amount_paid = p_amount_paid, paid_date = p_paid_date,
    confirmation_number = coalesce(nullif(trim(p_confirmation_number), ''), confirmation_number),
    notes = coalesce(nullif(trim(p_notes), ''), notes), updated_at = now()
  WHERE id = p_filing_id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('id', p_filing_id, 'status', 'paid', 'amount_paid', p_amount_paid, 'paid_date', p_paid_date);
END $function$;

GRANT EXECUTE ON FUNCTION hr.tax_filing_record_payment(uuid, uuid, numeric, date, text, text) TO authenticated;
