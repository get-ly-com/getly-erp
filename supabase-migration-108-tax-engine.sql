-- Run after supabase-migration-105 (uses the 'withholding_tax' ledger source registered there).
-- In-house global tax engine (Avalara / Vertex style), withholding tax on vendor payments, and US 1099 reporting.
-- Extends the existing tax: accounting.tax_rates (simple invoice-line rates), tax returns and e-invoicing stay as they are.
--   1. Jurisdictions (country / state / county / city / special, with optional postal code ranges), layered and
--      effective-dated rates per product tax category, customer exemption certificates, registrations / nexus,
--      and customer tax profiles (business + VAT number) for EU B2B reverse charge.
--      Global reference rows have tenant_id NULL and are readable by every signed-in user; a company can add its own.
--      Seeded rates are 'starter rates - verify' and must be checked against the tax authority before relying on them.
--   2. accounting.calculate_tax(p_tenant, ship_from, ship_to, customer, lines, date): per-line jurisdiction breakdown,
--      totals and a plain-English explanation. Read-only, posts nothing.
--   3. Withholding tax: rules per vendor type / country / service category with rate and threshold. Paying a bill with
--      WHT pays the net through accounting.record_payment and settles the WHT portion as a vendor credit
--      Dr 2000 Accounts Payable / Cr 2170 Withholding Tax Payable (source 'withholding_tax'), so the bill closes.
--      Certificates per vendor per period, and remittance to the authority Dr 2170 / Cr bank.
--   4. US 1099-NEC / MISC: vendor flags (eligible, TIN, form, box), yearly totals of payments of 600 or more.

-- ---------------------------------------------------------------- accounts
INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, '2170', 'Withholding Tax Payable', 'liability', true, false FROM public.tenants t
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.wht_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  VALUES (p_tenant, '2170', 'Withholding Tax Payable', 'liability', true, false)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

-- ---------------------------------------------------------------- tax engine tables
CREATE TABLE accounting.tax_jurisdictions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL,
  name text NOT NULL,
  level text NOT NULL CHECK (level IN ('country', 'state', 'county', 'city', 'special')),
  country text NOT NULL CHECK (country ~ '^[A-Z]{2}$'),
  region text,
  county text,
  city text,
  postal_from text,
  postal_to text,
  tax_name text NOT NULL DEFAULT 'Sales tax',
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((postal_from IS NULL) = (postal_to IS NULL))
);
CREATE UNIQUE INDEX uq_tax_jurisdictions_code ON accounting.tax_jurisdictions
  (coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'::uuid), code);
CREATE INDEX idx_tax_jurisdictions_tenant ON accounting.tax_jurisdictions (tenant_id);
CREATE INDEX idx_tax_jurisdictions_country ON accounting.tax_jurisdictions (country);

CREATE TABLE accounting.tax_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL CHECK (code ~ '^[a-z0-9_]+$'),
  name text NOT NULL,
  -- what to do when a jurisdiction has no rate for this category:
  -- standard = use the jurisdiction's standard rate, zero = 0% (taxable, zero rated), exempt = 0% (outside the tax)
  fallback text NOT NULL DEFAULT 'standard' CHECK (fallback IN ('standard', 'zero', 'exempt')),
  description text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_tax_categories_code ON accounting.tax_categories
  (coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'::uuid), code);
CREATE INDEX idx_tax_categories_tenant ON accounting.tax_categories (tenant_id);

CREATE TABLE accounting.tax_jurisdiction_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction_id uuid NOT NULL REFERENCES accounting.tax_jurisdictions(id) ON DELETE CASCADE,
  category_code text NOT NULL DEFAULT 'standard',
  rate numeric NOT NULL CHECK (rate >= 0 AND rate <= 100),
  effective_from date NOT NULL DEFAULT '2000-01-01',
  effective_to date,
  note text,
  is_starter boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (effective_to IS NULL OR effective_to >= effective_from)
);
CREATE INDEX idx_tax_jrates_tenant ON accounting.tax_jurisdiction_rates (tenant_id);
CREATE INDEX idx_tax_jrates_jurisdiction ON accounting.tax_jurisdiction_rates (jurisdiction_id, category_code, effective_from);

CREATE TABLE accounting.tax_customer_profiles (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  is_business boolean NOT NULL DEFAULT false,
  vat_number text,
  vat_number_valid boolean NOT NULL DEFAULT false,
  vat_checked_on date,
  country text CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_tax_customer_profiles_tenant ON accounting.tax_customer_profiles (tenant_id);

CREATE TABLE accounting.tax_exemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  jurisdiction_id uuid REFERENCES accounting.tax_jurisdictions(id) ON DELETE CASCADE, -- NULL = every jurisdiction
  certificate_number text NOT NULL,
  reason text,
  valid_from date NOT NULL DEFAULT current_date,
  expires_on date,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_tax_exemptions_tenant ON accounting.tax_exemptions (tenant_id);
CREATE INDEX idx_tax_exemptions_customer ON accounting.tax_exemptions (customer_id);
CREATE INDEX idx_tax_exemptions_jurisdiction ON accounting.tax_exemptions (jurisdiction_id);

CREATE TABLE accounting.tax_registrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  jurisdiction_id uuid NOT NULL REFERENCES accounting.tax_jurisdictions(id) ON DELETE CASCADE,
  registration_number text,
  kind text NOT NULL DEFAULT 'registered' CHECK (kind IN ('registered', 'nexus')),
  registered_from date NOT NULL DEFAULT current_date,
  registered_to date,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, jurisdiction_id)
);
CREATE INDEX idx_tax_registrations_jurisdiction ON accounting.tax_registrations (jurisdiction_id);

-- ---------------------------------------------------------------- withholding / 1099 tables
CREATE TABLE accounting.wht_vendor_profiles (
  vendor_id uuid PRIMARY KEY REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_type text NOT NULL DEFAULT 'company' CHECK (vendor_type IN ('individual', 'company', 'partnership', 'non_resident', 'government', 'other')),
  country text CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  service_category text,
  wht_exempt boolean NOT NULL DEFAULT false,
  wht_certificate_ref text,
  is_1099 boolean NOT NULL DEFAULT false,
  tin text,
  form_1099 text NOT NULL DEFAULT 'NEC' CHECK (form_1099 IN ('NEC', 'MISC')),
  box_1099 text NOT NULL DEFAULT '1',
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_wht_vendor_profiles_tenant ON accounting.wht_vendor_profiles (tenant_id);

CREATE TABLE accounting.wht_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  vendor_type text,      -- NULL = any
  country text,          -- NULL = any
  service_category text, -- NULL = any
  rate numeric NOT NULL CHECK (rate >= 0 AND rate < 100),
  threshold numeric NOT NULL DEFAULT 0 CHECK (threshold >= 0),
  effective_from date NOT NULL DEFAULT '2000-01-01',
  effective_to date,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_wht_rules_tenant ON accounting.wht_rules (tenant_id);

CREATE TABLE accounting.wht_certificates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  certificate_number text NOT NULL,
  period_from date NOT NULL,
  period_to date NOT NULL,
  total_gross numeric NOT NULL,
  total_wht numeric NOT NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, certificate_number)
);
CREATE INDEX idx_wht_certificates_vendor ON accounting.wht_certificates (vendor_id);

CREATE TABLE accounting.wht_remittances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  remittance_number text NOT NULL,
  remit_date date NOT NULL,
  bank_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  reference text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, remittance_number)
);
CREATE INDEX idx_wht_remittances_bank ON accounting.wht_remittances (bank_account_id);

CREATE TABLE accounting.wht_deductions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bill_id uuid NOT NULL REFERENCES accounting.bills(id) ON DELETE CASCADE,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  rule_id uuid REFERENCES accounting.wht_rules(id) ON DELETE SET NULL,
  payment_id uuid REFERENCES accounting.payments(id) ON DELETE SET NULL,
  credit_id uuid REFERENCES accounting.vendor_credits(id) ON DELETE SET NULL,
  certificate_id uuid REFERENCES accounting.wht_certificates(id) ON DELETE SET NULL,
  remittance_id uuid REFERENCES accounting.wht_remittances(id) ON DELETE SET NULL,
  pay_date date NOT NULL,
  gross numeric NOT NULL CHECK (gross > 0),
  rate numeric NOT NULL,
  wht_amount numeric NOT NULL CHECK (wht_amount >= 0),
  net numeric NOT NULL CHECK (net >= 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_wht_deductions_tenant ON accounting.wht_deductions (tenant_id, pay_date);
CREATE INDEX idx_wht_deductions_bill ON accounting.wht_deductions (bill_id);
CREATE INDEX idx_wht_deductions_vendor ON accounting.wht_deductions (vendor_id);
CREATE INDEX idx_wht_deductions_rule ON accounting.wht_deductions (rule_id);
CREATE INDEX idx_wht_deductions_payment ON accounting.wht_deductions (payment_id);
CREATE INDEX idx_wht_deductions_credit ON accounting.wht_deductions (credit_id);
CREATE INDEX idx_wht_deductions_certificate ON accounting.wht_deductions (certificate_id);
CREATE INDEX idx_wht_deductions_remittance ON accounting.wht_deductions (remittance_id);

-- ---------------------------------------------------------------- RLS
ALTER TABLE accounting.tax_jurisdictions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_jurisdiction_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_customer_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_exemptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.wht_vendor_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.wht_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.wht_certificates ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.wht_remittances ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.wht_deductions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.tax_jurisdictions FOR SELECT TO authenticated
  USING (tenant_id IS NULL OR tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_categories FOR SELECT TO authenticated
  USING (tenant_id IS NULL OR tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_jurisdiction_rates FOR SELECT TO authenticated
  USING (tenant_id IS NULL OR tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_customer_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_exemptions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_registrations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.wht_vendor_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.wht_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.wht_certificates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.wht_remittances FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.wht_deductions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.tax_jurisdictions, accounting.tax_categories, accounting.tax_jurisdiction_rates,
  accounting.tax_customer_profiles, accounting.tax_exemptions, accounting.tax_registrations,
  accounting.wht_vendor_profiles, accounting.wht_rules, accounting.wht_certificates, accounting.wht_remittances,
  accounting.wht_deductions TO authenticated;

-- ---------------------------------------------------------------- starter reference data (global, tenant_id NULL)
INSERT INTO accounting.tax_categories (tenant_id, code, name, fallback, description) VALUES
  (NULL, 'standard', 'Standard', 'standard', 'Most goods and services'),
  (NULL, 'reduced', 'Reduced', 'standard', 'Reduced rate goods (books, hotels, some food). Falls back to standard where no reduced rate is set'),
  (NULL, 'super_reduced', 'Super reduced', 'standard', 'Lowest positive rate in some EU countries'),
  (NULL, 'zero', 'Zero rated', 'zero', 'Taxable at 0% (exports, some basics)'),
  (NULL, 'exempt', 'Exempt', 'exempt', 'Outside the tax (financial services, health, education)'),
  (NULL, 'digital', 'Digital services', 'standard', 'Electronically supplied services, taxed where the customer is'),
  (NULL, 'food', 'Food and groceries', 'standard', 'Basic food for home consumption'),
  (NULL, 'luxury', 'Luxury / sin goods', 'standard', 'Higher slab where one exists (India GST)'),
  (NULL, 'services', 'Professional services', 'standard', 'Consulting and other services');

WITH j(code, name, level, country, region, tax_name) AS (VALUES
  ('AT', 'Austria', 'country', 'AT', NULL, 'VAT'), ('BE', 'Belgium', 'country', 'BE', NULL, 'VAT'),
  ('BG', 'Bulgaria', 'country', 'BG', NULL, 'VAT'), ('HR', 'Croatia', 'country', 'HR', NULL, 'VAT'),
  ('CY', 'Cyprus', 'country', 'CY', NULL, 'VAT'), ('CZ', 'Czechia', 'country', 'CZ', NULL, 'VAT'),
  ('DK', 'Denmark', 'country', 'DK', NULL, 'VAT'), ('EE', 'Estonia', 'country', 'EE', NULL, 'VAT'),
  ('FI', 'Finland', 'country', 'FI', NULL, 'VAT'), ('FR', 'France', 'country', 'FR', NULL, 'VAT'),
  ('DE', 'Germany', 'country', 'DE', NULL, 'VAT'), ('GR', 'Greece', 'country', 'GR', NULL, 'VAT'),
  ('HU', 'Hungary', 'country', 'HU', NULL, 'VAT'), ('IE', 'Ireland', 'country', 'IE', NULL, 'VAT'),
  ('IT', 'Italy', 'country', 'IT', NULL, 'VAT'), ('LV', 'Latvia', 'country', 'LV', NULL, 'VAT'),
  ('LT', 'Lithuania', 'country', 'LT', NULL, 'VAT'), ('LU', 'Luxembourg', 'country', 'LU', NULL, 'VAT'),
  ('MT', 'Malta', 'country', 'MT', NULL, 'VAT'), ('NL', 'Netherlands', 'country', 'NL', NULL, 'VAT'),
  ('PL', 'Poland', 'country', 'PL', NULL, 'VAT'), ('PT', 'Portugal', 'country', 'PT', NULL, 'VAT'),
  ('RO', 'Romania', 'country', 'RO', NULL, 'VAT'), ('SK', 'Slovakia', 'country', 'SK', NULL, 'VAT'),
  ('SI', 'Slovenia', 'country', 'SI', NULL, 'VAT'), ('ES', 'Spain', 'country', 'ES', NULL, 'VAT'),
  ('SE', 'Sweden', 'country', 'SE', NULL, 'VAT'),
  ('GB', 'United Kingdom', 'country', 'GB', NULL, 'VAT'), ('AE', 'United Arab Emirates', 'country', 'AE', NULL, 'VAT'),
  ('SA', 'Saudi Arabia', 'country', 'SA', NULL, 'VAT'), ('PK', 'Pakistan', 'country', 'PK', NULL, 'Sales tax'),
  ('IN', 'India', 'country', 'IN', NULL, 'GST'), ('US', 'United States', 'country', 'US', NULL, 'Sales tax'),
  ('US-CA', 'California', 'state', 'US', 'CA', 'Sales tax'), ('US-NY', 'New York', 'state', 'US', 'NY', 'Sales tax'),
  ('US-TX', 'Texas', 'state', 'US', 'TX', 'Sales tax'), ('US-FL', 'Florida', 'state', 'US', 'FL', 'Sales tax'),
  ('US-WA', 'Washington', 'state', 'US', 'WA', 'Sales tax'), ('US-IL', 'Illinois', 'state', 'US', 'IL', 'Sales tax')
)
INSERT INTO accounting.tax_jurisdictions (tenant_id, code, name, level, country, region, tax_name)
SELECT NULL, code, name, level, country, region, tax_name FROM j;

WITH r(code, category, rate, eff_from, eff_to) AS (VALUES
  ('AT', 'standard', 20, NULL, NULL), ('AT', 'reduced', 10, NULL, NULL),
  ('BE', 'standard', 21, NULL, NULL), ('BE', 'reduced', 6, NULL, NULL),
  ('BG', 'standard', 20, NULL, NULL), ('HR', 'standard', 25, NULL, NULL),
  ('CY', 'standard', 19, NULL, NULL), ('CZ', 'standard', 21, NULL, NULL),
  ('DK', 'standard', 25, NULL, NULL),
  ('EE', 'standard', 22, NULL, '2025-06-30'), ('EE', 'standard', 24, '2025-07-01', NULL),
  ('FI', 'standard', 24, NULL, '2024-08-31'), ('FI', 'standard', 25.5, '2024-09-01', NULL),
  ('FR', 'standard', 20, NULL, NULL), ('FR', 'reduced', 10, NULL, NULL), ('FR', 'food', 5.5, NULL, NULL),
  ('DE', 'standard', 19, NULL, NULL), ('DE', 'reduced', 7, NULL, NULL), ('DE', 'food', 7, NULL, NULL),
  ('GR', 'standard', 24, NULL, NULL), ('HU', 'standard', 27, NULL, NULL),
  ('IE', 'standard', 23, NULL, NULL), ('IE', 'reduced', 13.5, NULL, NULL), ('IE', 'food', 0, NULL, NULL),
  ('IT', 'standard', 22, NULL, NULL), ('IT', 'reduced', 10, NULL, NULL), ('IT', 'food', 4, NULL, NULL),
  ('LV', 'standard', 21, NULL, NULL), ('LT', 'standard', 21, NULL, NULL),
  ('LU', 'standard', 17, NULL, NULL), ('MT', 'standard', 18, NULL, NULL),
  ('NL', 'standard', 21, NULL, NULL), ('NL', 'reduced', 9, NULL, NULL), ('NL', 'food', 9, NULL, NULL),
  ('PL', 'standard', 23, NULL, NULL), ('PL', 'reduced', 8, NULL, NULL),
  ('PT', 'standard', 23, NULL, NULL),
  ('RO', 'standard', 19, NULL, '2025-07-31'), ('RO', 'standard', 21, '2025-08-01', NULL),
  ('SK', 'standard', 20, NULL, '2024-12-31'), ('SK', 'standard', 23, '2025-01-01', NULL),
  ('SI', 'standard', 22, NULL, NULL),
  ('ES', 'standard', 21, NULL, NULL), ('ES', 'reduced', 10, NULL, NULL), ('ES', 'super_reduced', 4, NULL, NULL),
  ('SE', 'standard', 25, NULL, NULL), ('SE', 'food', 12, NULL, NULL),
  ('GB', 'standard', 20, NULL, NULL), ('GB', 'reduced', 5, NULL, NULL), ('GB', 'food', 0, NULL, NULL),
  ('AE', 'standard', 5, NULL, NULL), ('SA', 'standard', 15, NULL, NULL),
  ('PK', 'standard', 18, NULL, NULL),
  ('IN', 'standard', 18, NULL, NULL), ('IN', 'services', 18, NULL, NULL), ('IN', 'food', 0, NULL, NULL),
  ('IN', 'reduced', 12, NULL, '2025-09-21'), ('IN', 'reduced', 5, '2025-09-22', NULL),
  ('IN', 'super_reduced', 5, NULL, NULL),
  ('IN', 'luxury', 28, NULL, '2025-09-21'), ('IN', 'luxury', 40, '2025-09-22', NULL),
  ('US', 'standard', 0, NULL, NULL),
  ('US-CA', 'standard', 7.25, NULL, NULL), ('US-CA', 'food', 0, NULL, NULL),
  ('US-NY', 'standard', 4, NULL, NULL), ('US-NY', 'food', 0, NULL, NULL),
  ('US-TX', 'standard', 6.25, NULL, NULL), ('US-TX', 'food', 0, NULL, NULL),
  ('US-FL', 'standard', 6, NULL, NULL), ('US-FL', 'food', 0, NULL, NULL),
  ('US-WA', 'standard', 6.5, NULL, NULL), ('US-WA', 'food', 0, NULL, NULL),
  ('US-IL', 'standard', 6.25, NULL, NULL), ('US-IL', 'food', 1, NULL, NULL)
)
INSERT INTO accounting.tax_jurisdiction_rates (tenant_id, jurisdiction_id, category_code, rate, effective_from, effective_to, note, is_starter)
SELECT NULL, j.id, r.category, r.rate, coalesce(r.eff_from::date, '2000-01-01'), r.eff_to::date, 'starter rates — verify', true
FROM r JOIN accounting.tax_jurisdictions j ON j.code = r.code AND j.tenant_id IS NULL;

-- ---------------------------------------------------------------- calculate_tax
CREATE OR REPLACE FUNCTION accounting.tax_rate_for(p_tenant uuid, p_jurisdiction uuid, p_category text, p_date date)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT r.rate FROM accounting.tax_jurisdiction_rates r
  WHERE r.jurisdiction_id = p_jurisdiction AND r.category_code = p_category
    AND (r.tenant_id IS NULL OR r.tenant_id = p_tenant)
    AND p_date >= r.effective_from AND (r.effective_to IS NULL OR p_date <= r.effective_to)
  ORDER BY (r.tenant_id IS NOT NULL) DESC, r.effective_from DESC LIMIT 1;
$function$;

CREATE OR REPLACE FUNCTION accounting.calculate_tax(p_tenant uuid, p_ship_from jsonb, p_ship_to jsonb, p_customer uuid,
  p_lines jsonb, p_date date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  d date := coalesce(p_date, current_date);
  eu text[] := ARRAY['AT','BE','BG','HR','CY','CZ','DK','EE','FI','FR','DE','GR','HU','IE','IT','LV','LT','LU','MT','NL','PL','PT','RO','SK','SI','ES','SE'];
  from_c text := upper(nullif(trim(coalesce(p_ship_from->>'country', '')), ''));
  to_c text := upper(nullif(trim(coalesce(p_ship_to->>'country', '')), ''));
  to_region text := upper(nullif(trim(coalesce(p_ship_to->>'region', p_ship_to->>'state', '')), ''));
  to_county text := upper(nullif(trim(coalesce(p_ship_to->>'county', '')), ''));
  to_city text := upper(nullif(trim(coalesce(p_ship_to->>'city', '')), ''));
  to_postal text := upper(nullif(replace(coalesce(p_ship_to->>'postal_code', ''), ' ', ''), ''));
  prof accounting.tax_customer_profiles;
  vat_no text;
  is_b2b boolean := false;
  reverse_charge boolean := false;
  has_regs boolean;
  juris jsonb := '[]'::jsonb;
  jr record;
  ln jsonb;
  i int := 0;
  amt numeric;
  cat text;
  cat_row accounting.tax_categories;
  taxes jsonb;
  line_tax numeric;
  rate numeric;
  why text;
  out_lines jsonb := '[]'::jsonb;
  notes text[] := ARRAY[]::text[];
  sub numeric := 0;
  tot_tax numeric := 0;
  summary jsonb := '{}'::jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF to_c IS NULL THEN RAISE EXCEPTION 'Enter the country the goods or services go to'; END IF;
  IF jsonb_typeof(coalesce(p_lines, 'null'::jsonb)) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one line';
  END IF;

  IF p_customer IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Customer not found';
    END IF;
    SELECT * INTO prof FROM accounting.tax_customer_profiles WHERE customer_id = p_customer;
  END IF;
  vat_no := nullif(trim(coalesce(p_ship_to->>'vat_number', prof.vat_number, '')), '');
  is_b2b := coalesce((p_ship_to->>'is_business')::boolean, prof.is_business, false) OR vat_no IS NOT NULL;

  IF from_c IS NOT NULL AND from_c <> to_c AND from_c = ANY (eu) AND to_c = ANY (eu) AND is_b2b
     AND vat_no IS NOT NULL AND (p_customer IS NULL OR coalesce(prof.vat_number_valid, false) OR p_ship_to ? 'vat_number') THEN
    reverse_charge := true;
    notes := notes || ('EU cross-border business sale from ' || from_c || ' to ' || to_c || ' with VAT number ' || vat_no
      || ': reverse charge applies, no VAT charged. The invoice must say "Reverse charge" and the customer accounts for the VAT.');
  ELSIF from_c IS NOT NULL AND from_c <> to_c THEN
    notes := notes || ('Cross-border sale from ' || from_c || ' to ' || to_c || ': destination rules used.');
  END IF;

  has_regs := EXISTS (SELECT 1 FROM accounting.tax_registrations WHERE tenant_id = p_tenant);

  -- every active jurisdiction whose address fields all match the ship-to address
  FOR jr IN
    SELECT j.*, CASE j.level WHEN 'country' THEN 1 WHEN 'state' THEN 2 WHEN 'county' THEN 3 WHEN 'city' THEN 4 ELSE 5 END AS ord,
      reg.id AS reg_id, reg.registration_number,
      (SELECT e.certificate_number FROM accounting.tax_exemptions e
        WHERE e.tenant_id = p_tenant AND e.customer_id = p_customer AND e.is_active
          AND (e.jurisdiction_id IS NULL OR e.jurisdiction_id = j.id)
          AND d >= e.valid_from AND (e.expires_on IS NULL OR d <= e.expires_on) LIMIT 1) AS exempt_cert
    FROM accounting.tax_jurisdictions j
    LEFT JOIN accounting.tax_registrations reg ON reg.jurisdiction_id = j.id AND reg.tenant_id = p_tenant
      AND d >= reg.registered_from AND (reg.registered_to IS NULL OR d <= reg.registered_to)
    WHERE j.is_active AND (j.tenant_id IS NULL OR j.tenant_id = p_tenant) AND j.country = to_c
      AND (j.region IS NULL OR upper(j.region) = to_region)
      AND (j.county IS NULL OR upper(j.county) = to_county)
      AND (j.city IS NULL OR upper(j.city) = to_city)
      AND (j.postal_from IS NULL OR (to_postal IS NOT NULL AND to_postal BETWEEN upper(j.postal_from) AND upper(j.postal_to)))
      -- a company's own jurisdiction with the same code replaces the global one
      AND NOT (j.tenant_id IS NULL AND EXISTS (SELECT 1 FROM accounting.tax_jurisdictions o WHERE o.tenant_id = p_tenant AND o.code = j.code))
    ORDER BY ord, j.code
  LOOP
    IF has_regs AND jr.reg_id IS NULL THEN
      notes := notes || (jr.name || ': not charged, you have no registration or nexus there.');
      CONTINUE;
    END IF;
    IF jr.exempt_cert IS NOT NULL THEN
      notes := notes || (jr.name || ': customer is exempt (certificate ' || jr.exempt_cert || ').');
    END IF;
    juris := juris || jsonb_build_object('id', jr.id, 'code', jr.code, 'name', jr.name, 'level', jr.level,
      'tax_name', jr.tax_name, 'exempt_cert', jr.exempt_cert, 'registration', jr.registration_number);
  END LOOP;
  IF jsonb_array_length(juris) = 0 AND NOT reverse_charge THEN
    notes := notes || ('No tax jurisdiction set up or registered for ' || to_c || coalesce(' / ' || to_region, '') || ', so no tax is charged.');
  END IF;
  IF NOT has_regs THEN
    notes := notes || 'You have no tax registrations yet, so every matching jurisdiction is charged. Add registrations to charge only where you have nexus.'::text;
  END IF;

  FOR ln IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    i := i + 1;
    amt := round(coalesce(nullif(ln->>'amount', '')::numeric,
      coalesce(nullif(ln->>'quantity', '')::numeric, 1) * coalesce(nullif(ln->>'unit_price', '')::numeric, 0)), 2);
    cat := lower(coalesce(nullif(trim(ln->>'category'), ''), 'standard'));
    SELECT * INTO cat_row FROM accounting.tax_categories c WHERE c.code = cat AND (c.tenant_id IS NULL OR c.tenant_id = p_tenant)
      ORDER BY (c.tenant_id IS NOT NULL) DESC LIMIT 1;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line %: unknown tax category "%"', i, cat; END IF;
    taxes := '[]'::jsonb;
    line_tax := 0;
    FOR jr IN SELECT * FROM jsonb_to_recordset(juris) AS x(id uuid, code text, name text, level text, tax_name text, exempt_cert text) LOOP
      rate := accounting.tax_rate_for(p_tenant, jr.id, cat, d);
      IF reverse_charge THEN
        rate := 0; why := 'reverse charge';
      ELSIF jr.exempt_cert IS NOT NULL THEN
        rate := 0; why := 'customer exempt (' || jr.exempt_cert || ')';
      ELSIF rate IS NOT NULL THEN
        why := cat_row.name || ' rate';
      ELSIF cat_row.fallback = 'zero' THEN
        rate := 0; why := 'zero rated';
      ELSIF cat_row.fallback = 'exempt' THEN
        rate := 0; why := 'exempt supply';
      ELSE
        rate := accounting.tax_rate_for(p_tenant, jr.id, 'standard', d);
        why := CASE WHEN cat = 'standard' THEN 'standard rate' ELSE 'no ' || cat_row.name || ' rate on file, standard rate used' END;
        IF rate IS NULL THEN CONTINUE; END IF;
      END IF;
      taxes := taxes || jsonb_build_object('jurisdiction', jr.name, 'code', jr.code, 'level', jr.level, 'tax_name', jr.tax_name,
        'rate', rate, 'taxable', amt, 'tax', round(amt * rate / 100, 2), 'reason', why);
      line_tax := line_tax + round(amt * rate / 100, 2);
      summary := jsonb_set(summary, ARRAY[jr.code], jsonb_build_object('jurisdiction', jr.name, 'level', jr.level, 'tax_name', jr.tax_name,
        'taxable', coalesce((summary #>> ARRAY[jr.code, 'taxable'])::numeric, 0) + amt,
        'tax', coalesce((summary #>> ARRAY[jr.code, 'tax'])::numeric, 0) + round(amt * rate / 100, 2)));
    END LOOP;
    out_lines := out_lines || jsonb_build_object('line', i, 'description', ln->>'description', 'category', cat,
      'amount', amt, 'taxes', taxes, 'tax', line_tax, 'rate', CASE WHEN amt = 0 THEN 0 ELSE round(line_tax / amt * 100, 4) END,
      'total', amt + line_tax);
    sub := sub + amt;
    tot_tax := tot_tax + line_tax;
  END LOOP;

  IF EXISTS (SELECT 1 FROM jsonb_to_recordset(juris) AS x(id uuid) JOIN accounting.tax_jurisdiction_rates r ON r.jurisdiction_id = x.id
             WHERE r.is_starter AND d >= r.effective_from AND (r.effective_to IS NULL OR d <= r.effective_to)) THEN
    notes := notes || 'Some rates used are starter rates — verify them with the tax authority before relying on them.'::text;
  END IF;

  RETURN jsonb_build_object('date', d, 'ship_from', from_c, 'ship_to', to_c, 'reverse_charge', reverse_charge,
    'lines', out_lines, 'jurisdictions', coalesce((SELECT jsonb_agg(v) FROM jsonb_each(summary) AS s(k, v)), '[]'::jsonb),
    'subtotal', sub, 'tax_total', tot_tax, 'total', sub + tot_tax, 'explanation', to_jsonb(notes));
END;
$function$;

-- ---------------------------------------------------------------- tax engine management
CREATE OR REPLACE FUNCTION accounting.tax_engine_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'jurisdictions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'code', j.code, 'name', j.name, 'level', j.level,
        'country', j.country, 'region', j.region, 'county', j.county, 'city', j.city, 'postal_from', j.postal_from,
        'postal_to', j.postal_to, 'tax_name', j.tax_name, 'is_active', j.is_active, 'global', j.tenant_id IS NULL,
        'registered', EXISTS (SELECT 1 FROM accounting.tax_registrations g WHERE g.jurisdiction_id = j.id AND g.tenant_id = p_tenant))
      ORDER BY j.country, j.level <> 'country', j.code)
      FROM accounting.tax_jurisdictions j WHERE j.tenant_id IS NULL OR j.tenant_id = p_tenant), '[]'::jsonb),
    'rates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'jurisdiction_id', r.jurisdiction_id, 'jurisdiction', j.code,
        'category', r.category_code, 'rate', r.rate, 'effective_from', r.effective_from, 'effective_to', r.effective_to,
        'note', r.note, 'is_starter', r.is_starter, 'global', r.tenant_id IS NULL) ORDER BY j.code, r.category_code, r.effective_from)
      FROM accounting.tax_jurisdiction_rates r JOIN accounting.tax_jurisdictions j ON j.id = r.jurisdiction_id
      WHERE r.tenant_id IS NULL OR r.tenant_id = p_tenant), '[]'::jsonb),
    'categories', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name, 'fallback', c.fallback,
        'description', c.description, 'global', c.tenant_id IS NULL) ORDER BY c.tenant_id NULLS FIRST, c.name)
      FROM accounting.tax_categories c WHERE c.tenant_id IS NULL OR c.tenant_id = p_tenant), '[]'::jsonb),
    'exemptions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'customer_id', e.customer_id, 'customer', cu.name,
        'jurisdiction_id', e.jurisdiction_id, 'jurisdiction', j.name, 'certificate_number', e.certificate_number, 'reason', e.reason,
        'valid_from', e.valid_from, 'expires_on', e.expires_on, 'is_active', e.is_active,
        'expired', e.expires_on IS NOT NULL AND e.expires_on < current_date) ORDER BY cu.name)
      FROM accounting.tax_exemptions e JOIN accounting.customers cu ON cu.id = e.customer_id
      LEFT JOIN accounting.tax_jurisdictions j ON j.id = e.jurisdiction_id WHERE e.tenant_id = p_tenant), '[]'::jsonb),
    'registrations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'jurisdiction_id', g.jurisdiction_id, 'jurisdiction', j.name,
        'code', j.code, 'registration_number', g.registration_number, 'kind', g.kind, 'registered_from', g.registered_from,
        'registered_to', g.registered_to) ORDER BY j.code)
      FROM accounting.tax_registrations g JOIN accounting.tax_jurisdictions j ON j.id = g.jurisdiction_id WHERE g.tenant_id = p_tenant), '[]'::jsonb),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', cu.id, 'name', cu.name, 'is_business', coalesce(p.is_business, false),
        'vat_number', p.vat_number, 'vat_number_valid', coalesce(p.vat_number_valid, false), 'country', p.country) ORDER BY cu.name)
      FROM accounting.customers cu LEFT JOIN accounting.tax_customer_profiles p ON p.customer_id = cu.id
      WHERE cu.tenant_id = p_tenant AND cu.is_active), '[]'::jsonb));
END;
$function$;

-- One save function for every tax engine record kind. Global (shared) rows cannot be changed by a company.
CREATE OR REPLACE FUNCTION accounting.tax_engine_save(p_tenant uuid, p_kind text, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_j uuid := nullif(p_data->>'jurisdiction_id', '')::uuid;
  v_c uuid := nullif(p_data->>'customer_id', '')::uuid;
  t text := nullif(trim(coalesce(p_data->>'name', '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_j IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_jurisdictions WHERE id = v_j AND (tenant_id IS NULL OR tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Jurisdiction not found';
  END IF;
  IF v_c IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_c AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

  IF p_kind = 'jurisdiction' THEN
    IF t IS NULL OR nullif(trim(coalesce(p_data->>'code', '')), '') IS NULL THEN RAISE EXCEPTION 'Enter a code and a name'; END IF;
    IF v_id IS NULL THEN
      INSERT INTO accounting.tax_jurisdictions (tenant_id, code, name, level, country, region, county, city, postal_from, postal_to, tax_name)
      VALUES (p_tenant, upper(trim(p_data->>'code')), t, coalesce(nullif(p_data->>'level', ''), 'special'), upper(trim(p_data->>'country')),
        nullif(trim(coalesce(p_data->>'region', '')), ''), nullif(trim(coalesce(p_data->>'county', '')), ''),
        nullif(trim(coalesce(p_data->>'city', '')), ''), nullif(trim(coalesce(p_data->>'postal_from', '')), ''),
        nullif(trim(coalesce(p_data->>'postal_to', '')), ''), coalesce(nullif(trim(p_data->>'tax_name'), ''), 'Sales tax'))
      RETURNING id INTO v_id;
    ELSE
      UPDATE accounting.tax_jurisdictions SET name = t, is_active = coalesce((p_data->>'is_active')::boolean, is_active),
        tax_name = coalesce(nullif(trim(p_data->>'tax_name'), ''), tax_name)
      WHERE id = v_id AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Only your own jurisdictions can be changed'; END IF;
    END IF;

  ELSIF p_kind = 'rate' THEN
    IF v_j IS NULL THEN RAISE EXCEPTION 'Choose a jurisdiction'; END IF;
    IF nullif(p_data->>'rate', '') IS NULL THEN RAISE EXCEPTION 'Enter a rate'; END IF;
    IF NOT EXISTS (SELECT 1 FROM accounting.tax_categories WHERE code = coalesce(nullif(p_data->>'category', ''), 'standard')
                   AND (tenant_id IS NULL OR tenant_id = p_tenant)) THEN RAISE EXCEPTION 'Unknown tax category'; END IF;
    IF v_id IS NULL THEN
      INSERT INTO accounting.tax_jurisdiction_rates (tenant_id, jurisdiction_id, category_code, rate, effective_from, effective_to, note)
      VALUES (p_tenant, v_j, coalesce(nullif(p_data->>'category', ''), 'standard'), (p_data->>'rate')::numeric,
        coalesce(nullif(p_data->>'effective_from', '')::date, current_date), nullif(p_data->>'effective_to', '')::date,
        nullif(trim(coalesce(p_data->>'note', '')), ''))
      RETURNING id INTO v_id;
    ELSE
      UPDATE accounting.tax_jurisdiction_rates SET effective_to = nullif(p_data->>'effective_to', '')::date
      WHERE id = v_id AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Only your own rates can be changed. Add your own rate to override a starter rate'; END IF;
    END IF;

  ELSIF p_kind = 'category' THEN
    IF t IS NULL THEN RAISE EXCEPTION 'Enter a name'; END IF;
    INSERT INTO accounting.tax_categories (tenant_id, code, name, fallback, description)
    VALUES (p_tenant, lower(regexp_replace(coalesce(nullif(p_data->>'code', ''), t), '[^A-Za-z0-9]+', '_', 'g')), t,
      coalesce(nullif(p_data->>'fallback', ''), 'standard'), nullif(trim(coalesce(p_data->>'description', '')), ''))
    RETURNING id INTO v_id;

  ELSIF p_kind = 'exemption' THEN
    IF v_c IS NULL THEN RAISE EXCEPTION 'Choose a customer'; END IF;
    IF nullif(trim(coalesce(p_data->>'certificate_number', '')), '') IS NULL THEN RAISE EXCEPTION 'Enter the certificate number'; END IF;
    IF v_id IS NULL THEN
      INSERT INTO accounting.tax_exemptions (tenant_id, customer_id, jurisdiction_id, certificate_number, reason, valid_from, expires_on)
      VALUES (p_tenant, v_c, v_j, trim(p_data->>'certificate_number'), nullif(trim(coalesce(p_data->>'reason', '')), ''),
        coalesce(nullif(p_data->>'valid_from', '')::date, current_date), nullif(p_data->>'expires_on', '')::date)
      RETURNING id INTO v_id;
    ELSE
      UPDATE accounting.tax_exemptions SET is_active = coalesce((p_data->>'is_active')::boolean, is_active),
        expires_on = CASE WHEN p_data ? 'expires_on' THEN nullif(p_data->>'expires_on', '')::date ELSE expires_on END
      WHERE id = v_id AND tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Certificate not found'; END IF;
    END IF;

  ELSIF p_kind = 'registration' THEN
    IF v_j IS NULL THEN RAISE EXCEPTION 'Choose a jurisdiction'; END IF;
    INSERT INTO accounting.tax_registrations (tenant_id, jurisdiction_id, registration_number, kind, registered_from, registered_to)
    VALUES (p_tenant, v_j, nullif(trim(coalesce(p_data->>'registration_number', '')), ''), coalesce(nullif(p_data->>'kind', ''), 'registered'),
      coalesce(nullif(p_data->>'registered_from', '')::date, current_date), nullif(p_data->>'registered_to', '')::date)
    ON CONFLICT (tenant_id, jurisdiction_id) DO UPDATE SET registration_number = EXCLUDED.registration_number, kind = EXCLUDED.kind,
      registered_from = EXCLUDED.registered_from, registered_to = EXCLUDED.registered_to
    RETURNING id INTO v_id;

  ELSIF p_kind = 'customer' THEN
    IF v_c IS NULL THEN RAISE EXCEPTION 'Choose a customer'; END IF;
    INSERT INTO accounting.tax_customer_profiles (customer_id, tenant_id, is_business, vat_number, vat_number_valid, vat_checked_on, country)
    VALUES (v_c, p_tenant, coalesce((p_data->>'is_business')::boolean, false), nullif(upper(replace(coalesce(p_data->>'vat_number', ''), ' ', '')), ''),
      coalesce((p_data->>'vat_number_valid')::boolean, false),
      CASE WHEN coalesce((p_data->>'vat_number_valid')::boolean, false) THEN current_date END, nullif(upper(trim(coalesce(p_data->>'country', ''))), ''))
    ON CONFLICT (customer_id) DO UPDATE SET is_business = EXCLUDED.is_business, vat_number = EXCLUDED.vat_number,
      vat_number_valid = EXCLUDED.vat_number_valid, vat_checked_on = EXCLUDED.vat_checked_on, country = EXCLUDED.country, updated_at = now();
    v_id := v_c;
  ELSE
    RAISE EXCEPTION 'Unknown record type %', p_kind;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.tax_engine_delete(p_tenant uuid, p_kind text, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind = 'jurisdiction' THEN DELETE FROM accounting.tax_jurisdictions WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'rate' THEN DELETE FROM accounting.tax_jurisdiction_rates WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'category' THEN DELETE FROM accounting.tax_categories WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'exemption' THEN DELETE FROM accounting.tax_exemptions WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'registration' THEN DELETE FROM accounting.tax_registrations WHERE id = p_id AND tenant_id = p_tenant;
  ELSE RAISE EXCEPTION 'Unknown record type %', p_kind;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found, or it is a shared starter record that cannot be removed'; END IF;
END;
$function$;

-- ---------------------------------------------------------------- withholding tax
CREATE OR REPLACE FUNCTION accounting.wht_rule_for(p_tenant uuid, p_vendor uuid, p_date date)
 RETURNS accounting.wht_rules LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT r.* FROM accounting.wht_rules r
  LEFT JOIN accounting.wht_vendor_profiles p ON p.vendor_id = p_vendor
  WHERE r.tenant_id = p_tenant AND r.is_active AND NOT coalesce(p.wht_exempt, false)
    AND p_date >= r.effective_from AND (r.effective_to IS NULL OR p_date <= r.effective_to)
    AND (r.vendor_type IS NULL OR r.vendor_type = coalesce(p.vendor_type, 'company'))
    AND (r.country IS NULL OR r.country = p.country)
    AND (r.service_category IS NULL OR lower(r.service_category) = lower(p.service_category))
  ORDER BY (r.vendor_type IS NOT NULL)::int + (r.country IS NOT NULL)::int + (r.service_category IS NOT NULL)::int DESC, r.created_at DESC
  LIMIT 1;
$function$;

CREATE OR REPLACE FUNCTION accounting.wht_preview(p_tenant uuid, p_bill uuid, p_amount numeric, p_date date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.bills;
  r accounting.wht_rules;
  gross numeric := round(p_amount, 2);
  w numeric := 0;
  note text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  r := accounting.wht_rule_for(p_tenant, b.vendor_id, coalesce(p_date, current_date));
  IF r.id IS NULL THEN
    note := 'No withholding rule matches this vendor.';
  ELSIF gross < r.threshold THEN
    note := 'Below the ' || r.threshold || ' threshold of rule "' || r.name || '", nothing withheld.';
  ELSE
    w := round(gross * r.rate / 100, 2);
    note := 'Rule "' || r.name || '": ' || r.rate || '% of ' || gross || '.';
  END IF;
  RETURN jsonb_build_object('rule_id', r.id, 'rule', r.name, 'rate', CASE WHEN w > 0 THEN r.rate ELSE 0 END,
    'gross', gross, 'wht', w, 'net', gross - w, 'balance', b.amount - b.amount_paid, 'note', note);
END;
$function$;

-- Pay a bill with withholding: net goes to the vendor through accounting.record_payment, the withheld part is settled
-- as a vendor credit Dr 2000 / Cr 2170, so the bill balance falls by the gross amount.
CREATE OR REPLACE FUNCTION accounting.pay_bill_with_wht(p_tenant uuid, p_bill uuid, p_bank uuid, p_date date, p_gross numeric,
  p_reference text DEFAULT NULL, p_rate numeric DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  b accounting.bills;
  r accounting.wht_rules;
  gross numeric := round(p_gross, 2);
  v_rate numeric := 0;
  w numeric := 0;
  net numeric;
  pay_id uuid;
  v_credit uuid;
  v_ded uuid := gen_random_uuid();
  next_number bigint;
  number_text text;
  wht_acct uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.wht_accounts(p_tenant);
  wht_acct := accounting.account_by_code(p_tenant, '2170');
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF b.status NOT IN ('open', 'partial') THEN RAISE EXCEPTION 'Only approved bills with a balance can be paid'; END IF;
  IF coalesce(b.exchange_rate, 1) <> 1 THEN RAISE EXCEPTION 'Withholding payments are for base-currency bills only'; END IF;
  IF coalesce(gross, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount to settle'; END IF;
  IF gross > b.amount - b.amount_paid THEN RAISE EXCEPTION 'That is more than the % still owed', b.amount - b.amount_paid; END IF;
  IF p_date IS NULL THEN RAISE EXCEPTION 'Enter the payment date'; END IF;

  IF p_rate IS NOT NULL THEN
    IF p_rate < 0 OR p_rate >= 100 THEN RAISE EXCEPTION 'Withholding rate must be between 0 and 100'; END IF;
    v_rate := p_rate;
  ELSE
    r := accounting.wht_rule_for(p_tenant, b.vendor_id, p_date);
    IF r.id IS NOT NULL AND gross >= r.threshold THEN v_rate := r.rate; END IF;
  END IF;
  w := round(gross * v_rate / 100, 2);
  net := gross - w;

  IF net > 0 THEN
    pay_id := accounting.record_payment(p_tenant, NULL, p_bill, p_bank, p_date, net,
      coalesce(nullif(trim(p_reference), ''), 'Payment net of withholding'), NULL);
  END IF;

  IF w > 0 THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4));
    SELECT coalesce(max(substring(credit_number FROM '\d+$')::bigint), 0) + 1 INTO next_number
      FROM accounting.vendor_credits WHERE tenant_id = p_tenant;
    number_text := 'VC-' || lpad(next_number::text, 4, '0');
    INSERT INTO accounting.vendor_credits (tenant_id, bill_id, account_id, credit_number, credit_date, amount, reason, base_amount)
      VALUES (p_tenant, p_bill, wht_acct, number_text, p_date, w, 'Withholding tax ' || v_rate || '% withheld', w)
      RETURNING id INTO v_credit;
    INSERT INTO accounting.wht_deductions (id, tenant_id, bill_id, vendor_id, rule_id, payment_id, credit_id, pay_date, gross, rate, wht_amount, net, created_by)
      VALUES (v_ded, p_tenant, p_bill, b.vendor_id, r.id, pay_id, v_credit, p_date, gross, v_rate, w, net, auth.uid());
    PERFORM accounting.insert_entry(p_tenant, p_date, 'Withholding tax on ' || b.bill_number || ' (' || number_text || ')',
      'withholding_tax', v_ded, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2000'), 'debit', w),
        jsonb_build_object('account_id', wht_acct, 'credit', w)));
    UPDATE accounting.bills SET updated_at = now() WHERE id = p_bill;
  ELSE
    INSERT INTO accounting.wht_deductions (id, tenant_id, bill_id, vendor_id, rule_id, payment_id, pay_date, gross, rate, wht_amount, net, created_by)
      VALUES (v_ded, p_tenant, p_bill, b.vendor_id, r.id, pay_id, p_date, gross, 0, 0, net, auth.uid());
  END IF;

  SELECT * INTO b FROM accounting.bills WHERE id = p_bill;
  RETURN jsonb_build_object('deduction_id', v_ded, 'payment_id', pay_id, 'credit_id', v_credit, 'gross', gross, 'rate', v_rate,
    'wht', w, 'net', net, 'bill_status', b.status, 'balance', b.amount - b.amount_paid);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.wht_save_rule(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF nullif(trim(coalesce(p_data->>'name', '')), '') IS NULL THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF nullif(p_data->>'rate', '') IS NULL THEN RAISE EXCEPTION 'Enter a rate'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.wht_rules (tenant_id, name, vendor_type, country, service_category, rate, threshold, effective_from, effective_to)
    VALUES (p_tenant, trim(p_data->>'name'), nullif(p_data->>'vendor_type', ''), nullif(upper(trim(coalesce(p_data->>'country', ''))), ''),
      nullif(trim(coalesce(p_data->>'service_category', '')), ''), (p_data->>'rate')::numeric,
      coalesce(nullif(p_data->>'threshold', '')::numeric, 0), coalesce(nullif(p_data->>'effective_from', '')::date, '2000-01-01'),
      nullif(p_data->>'effective_to', '')::date)
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.wht_rules SET is_active = coalesce((p_data->>'is_active')::boolean, is_active),
      effective_to = CASE WHEN p_data ? 'effective_to' THEN nullif(p_data->>'effective_to', '')::date ELSE effective_to END
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.wht_save_vendor(p_tenant uuid, p_vendor uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vendor not found'; END IF;
  INSERT INTO accounting.wht_vendor_profiles (vendor_id, tenant_id, vendor_type, country, service_category, wht_exempt,
    wht_certificate_ref, is_1099, tin, form_1099, box_1099)
  VALUES (p_vendor, p_tenant, coalesce(nullif(p_data->>'vendor_type', ''), 'company'), nullif(upper(trim(coalesce(p_data->>'country', ''))), ''),
    nullif(trim(coalesce(p_data->>'service_category', '')), ''), coalesce((p_data->>'wht_exempt')::boolean, false),
    nullif(trim(coalesce(p_data->>'wht_certificate_ref', '')), ''), coalesce((p_data->>'is_1099')::boolean, false),
    nullif(trim(coalesce(p_data->>'tin', '')), ''), coalesce(nullif(p_data->>'form_1099', ''), 'NEC'), coalesce(nullif(p_data->>'box_1099', ''), '1'))
  ON CONFLICT (vendor_id) DO UPDATE SET vendor_type = EXCLUDED.vendor_type, country = EXCLUDED.country,
    service_category = EXCLUDED.service_category, wht_exempt = EXCLUDED.wht_exempt, wht_certificate_ref = EXCLUDED.wht_certificate_ref,
    is_1099 = EXCLUDED.is_1099, tin = EXCLUDED.tin, form_1099 = EXCLUDED.form_1099, box_1099 = EXCLUDED.box_1099, updated_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.wht_issue_certificate(p_tenant uuid, p_vendor uuid, p_from date, p_to date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  g numeric;
  w numeric;
  n bigint;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid period'; END IF;
  SELECT sum(gross), sum(wht_amount) INTO g, w FROM accounting.wht_deductions
    WHERE tenant_id = p_tenant AND vendor_id = p_vendor AND certificate_id IS NULL AND wht_amount > 0 AND pay_date BETWEEN p_from AND p_to;
  IF coalesce(w, 0) = 0 THEN RAISE EXCEPTION 'No uncertified withholding for this vendor in that period'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'whtcert', 0));
  SELECT count(*) + 1 INTO n FROM accounting.wht_certificates WHERE tenant_id = p_tenant;
  INSERT INTO accounting.wht_certificates (tenant_id, vendor_id, certificate_number, period_from, period_to, total_gross, total_wht, created_by)
    VALUES (p_tenant, p_vendor, 'WHT-' || lpad(n::text, 4, '0'), p_from, p_to, g, w, auth.uid()) RETURNING id INTO v_id;
  UPDATE accounting.wht_deductions SET certificate_id = v_id
    WHERE tenant_id = p_tenant AND vendor_id = p_vendor AND certificate_id IS NULL AND wht_amount > 0 AND pay_date BETWEEN p_from AND p_to;
  RETURN v_id;
END;
$function$;

-- Pay withheld tax over to the authority: Dr 2170 Withholding Tax Payable / Cr bank.
CREATE OR REPLACE FUNCTION accounting.wht_remit(p_tenant uuid, p_bank uuid, p_date date, p_from date, p_to date, p_reference text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid := gen_random_uuid();
  amt numeric;
  n bigint;
  num text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.wht_accounts(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_bank AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose a bank account';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid period'; END IF;
  SELECT sum(wht_amount) INTO amt FROM accounting.wht_deductions
    WHERE tenant_id = p_tenant AND remittance_id IS NULL AND wht_amount > 0 AND pay_date BETWEEN p_from AND p_to;
  IF coalesce(amt, 0) = 0 THEN RAISE EXCEPTION 'Nothing withheld and unpaid in that period'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || 'whtremit', 0));
  SELECT count(*) + 1 INTO n FROM accounting.wht_remittances WHERE tenant_id = p_tenant;
  num := 'WHTR-' || lpad(n::text, 4, '0');
  INSERT INTO accounting.wht_remittances (id, tenant_id, remittance_number, remit_date, bank_account_id, period_from, period_to, amount, reference, created_by)
    VALUES (v_id, p_tenant, num, coalesce(p_date, current_date), p_bank, p_from, p_to, amt, nullif(trim(coalesce(p_reference, '')), ''), auth.uid());
  UPDATE accounting.wht_deductions SET remittance_id = v_id
    WHERE tenant_id = p_tenant AND remittance_id IS NULL AND wht_amount > 0 AND pay_date BETWEEN p_from AND p_to;
  PERFORM accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'Withholding tax remitted ' || num || ' (' || p_from || ' to ' || p_to || ')',
    'withholding_tax', v_id, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2170'), 'debit', amt),
      jsonb_build_object('account_id', p_bank, 'credit', amt)));
  RETURN jsonb_build_object('id', v_id, 'number', num, 'amount', amt);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.wht_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'payable', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
      WHERE a.tenant_id = p_tenant AND a.code = '2170'), 0),
    'unremitted', coalesce((SELECT sum(wht_amount) FROM accounting.wht_deductions WHERE tenant_id = p_tenant AND remittance_id IS NULL), 0),
    'rules', coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.is_active DESC, r.name) FROM accounting.wht_rules r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'vendor_type', coalesce(p.vendor_type, 'company'),
        'country', p.country, 'service_category', p.service_category, 'wht_exempt', coalesce(p.wht_exempt, false),
        'wht_certificate_ref', p.wht_certificate_ref, 'is_1099', coalesce(p.is_1099, false), 'tin', p.tin,
        'form_1099', coalesce(p.form_1099, 'NEC'), 'box_1099', coalesce(p.box_1099, '1')) ORDER BY v.name)
      FROM accounting.vendors v LEFT JOIN accounting.wht_vendor_profiles p ON p.vendor_id = v.id
      WHERE v.tenant_id = p_tenant AND v.is_active), '[]'::jsonb),
    'open_bills', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'bill_number', b.bill_number, 'vendor', v.name,
        'vendor_id', b.vendor_id, 'due_date', b.due_date, 'balance', b.amount - b.amount_paid) ORDER BY b.due_date)
      FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
      WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND coalesce(b.exchange_rate, 1) = 1), '[]'::jsonb),
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb),
    'deductions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'pay_date', d.pay_date, 'bill_number', b.bill_number,
        'vendor', v.name, 'vendor_id', d.vendor_id, 'gross', d.gross, 'rate', d.rate, 'wht', d.wht_amount, 'net', d.net,
        'certificate', c.certificate_number, 'remittance', m.remittance_number) ORDER BY d.pay_date DESC, d.created_at DESC)
      FROM accounting.wht_deductions d JOIN accounting.bills b ON b.id = d.bill_id JOIN accounting.vendors v ON v.id = d.vendor_id
      LEFT JOIN accounting.wht_certificates c ON c.id = d.certificate_id LEFT JOIN accounting.wht_remittances m ON m.id = d.remittance_id
      WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'certificates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'number', c.certificate_number, 'vendor', v.name,
        'tin', p.tin, 'period_from', c.period_from, 'period_to', c.period_to, 'gross', c.total_gross, 'wht', c.total_wht,
        'created_at', c.created_at) ORDER BY c.created_at DESC)
      FROM accounting.wht_certificates c JOIN accounting.vendors v ON v.id = c.vendor_id
      LEFT JOIN accounting.wht_vendor_profiles p ON p.vendor_id = c.vendor_id WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'remittances', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'number', m.remittance_number, 'remit_date', m.remit_date,
        'bank', a.name, 'period_from', m.period_from, 'period_to', m.period_to, 'amount', m.amount, 'reference', m.reference)
        ORDER BY m.remit_date DESC)
      FROM accounting.wht_remittances m JOIN accounting.accounts a ON a.id = m.bank_account_id WHERE m.tenant_id = p_tenant), '[]'::jsonb));
END;
$function$;

-- ---------------------------------------------------------------- 1099
-- Cash paid to 1099 vendors in the calendar year (payments plus tax withheld on their behalf), 600 or more.
CREATE OR REPLACE FUNCTION accounting.report_1099(p_tenant uuid, p_year int)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  y0 date := make_date(p_year, 1, 1);
  y1 date := make_date(p_year, 12, 31);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object('year', p_year, 'threshold', 600, 'vendors', coalesce((
    SELECT jsonb_agg(x ORDER BY x->>'name') FROM (
      SELECT jsonb_build_object('vendor_id', v.id, 'name', v.name, 'tin', p.tin, 'address', v.address, 'form', p.form_1099,
        'box', p.box_1099, 'paid', t.paid, 'withheld', t.withheld, 'total', t.paid + t.withheld,
        'reportable', t.paid + t.withheld >= 600, 'missing_tin', p.tin IS NULL) AS x
      FROM accounting.vendors v JOIN accounting.wht_vendor_profiles p ON p.vendor_id = v.id AND p.is_1099
      CROSS JOIN LATERAL (SELECT
        coalesce((SELECT sum(pm.base_amount) FROM accounting.payments pm JOIN accounting.bills b ON b.id = pm.bill_id
          WHERE b.vendor_id = v.id AND pm.tenant_id = p_tenant AND pm.voided_at IS NULL AND NOT coalesce(pm.is_write_off, false)
            AND pm.payment_date BETWEEN y0 AND y1), 0) AS paid,
        coalesce((SELECT sum(d.wht_amount) FROM accounting.wht_deductions d
          WHERE d.vendor_id = v.id AND d.tenant_id = p_tenant AND d.pay_date BETWEEN y0 AND y1), 0) AS withheld) t
      WHERE v.tenant_id = p_tenant) s), '[]'::jsonb));
END;
$function$;

-- ---------------------------------------------------------------- grants
DO $g$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'accounting.wht_accounts(uuid)',
    'accounting.tax_rate_for(uuid,uuid,text,date)',
    'accounting.calculate_tax(uuid,jsonb,jsonb,uuid,jsonb,date)',
    'accounting.tax_engine_overview(uuid)',
    'accounting.tax_engine_save(uuid,text,jsonb)',
    'accounting.tax_engine_delete(uuid,text,uuid)',
    'accounting.wht_rule_for(uuid,uuid,date)',
    'accounting.wht_preview(uuid,uuid,numeric,date)',
    'accounting.pay_bill_with_wht(uuid,uuid,uuid,date,numeric,text,numeric)',
    'accounting.wht_save_rule(uuid,jsonb)',
    'accounting.wht_save_vendor(uuid,uuid,jsonb)',
    'accounting.wht_issue_certificate(uuid,uuid,date,date)',
    'accounting.wht_remit(uuid,uuid,date,date,date,text)',
    'accounting.wht_overview(uuid)',
    'accounting.report_1099(uuid,int)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
  END LOOP;
END $g$;
-- internal helpers stay private
REVOKE ALL ON FUNCTION accounting.wht_accounts(uuid), accounting.tax_rate_for(uuid,uuid,text,date),
  accounting.wht_rule_for(uuid,uuid,date) FROM authenticated;
GRANT EXECUTE ON FUNCTION accounting.calculate_tax(uuid,jsonb,jsonb,uuid,jsonb,date), accounting.tax_engine_overview(uuid),
  accounting.tax_engine_save(uuid,text,jsonb), accounting.tax_engine_delete(uuid,text,uuid),
  accounting.wht_preview(uuid,uuid,numeric,date), accounting.pay_bill_with_wht(uuid,uuid,uuid,date,numeric,text,numeric),
  accounting.wht_save_rule(uuid,jsonb), accounting.wht_save_vendor(uuid,uuid,jsonb),
  accounting.wht_issue_certificate(uuid,uuid,date,date), accounting.wht_remit(uuid,uuid,date,date,date,text),
  accounting.wht_overview(uuid), accounting.report_1099(uuid,int) TO authenticated;

NOTIFY pgrst, 'reload schema';
