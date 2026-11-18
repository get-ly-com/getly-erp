-- Run after supabase-migration-062a (and the other 06x files; nothing here depends on them).
-- People: deeper payroll, recruitment (applicant tracking) and learning (training).
--
-- ===== 1. Payroll rule packs
-- Country rules are DATA, one editable copy per company (hr.rule_packs.params). A person is put on
-- a pack in hr.payroll_profiles. When a pay run line is worked out (hr.calc_line, update_pay_line),
-- a trigger on hr.pay_lines replaces the flat-rate tax with the pack's rules and writes the
-- breakdown to hr.pay_line_items. People with no pack keep the flat rates in HR settings exactly
-- as before. No existing function is replaced.
--
-- Sources for the starting figures (checked 7 November 2026). Companies must check them; the
-- screen says so and records when the company last checked its pack.
-- * Saudi Arabia, GOSI. Legacy contributors (registered before 3 July 2024): annuities 9% employee
--   + 9% employer, SANED (unemployment) 0.75% + 0.75%, occupational hazards 2% employer only.
--   Non-Saudis: occupational hazards 2% employer only. Contribution wage is basic + housing, capped
--   at SAR 45,000 a month (Social Insurance Law art. 8(2)).
--   https://beta.gosi.gov.sa/en/social-insurance
--   https://misa.gov.sa/app/uploads/2025/07/Social-Insurance-Law.pdf  (Royal Decree M/273, in
--   force 3 July 2024: new entrants' annuities rate rises 0.5 points each side every July,
--   9% (2024), 9.5% (2025), 10% (2026), 10.5% (2027), 11% (2028 on)).
--   The SAR 1,500 minimum contribution wage is from secondary sources, so it is marked to check.
-- * Saudi end of service (Labour Law art. 84): half a month's wage a year for the first 5 years,
--   a full month for each later year, pro rata. https://hrsd.gov.sa/en/knowledge-centre/articles/317
-- * UAE: no personal income tax on salary. Gratuity (Federal Decree-Law 33 of 2021, art. 51):
--   21 days' basic wage a year for years 1 to 5, 30 days after, capped at 2 years' wage, due after
--   1 year of service. https://u.ae/en/information-and-services/jobs/Sector-of-employment/employment-in-the-private-sector/end-of-service-benefits-for-employees-in-the-private-sector
--   GPSSA for UAE nationals (Federal Law 57 of 2023): employee 11%, employer 12.5% in the private
--   sector (the government adds 2.5% under AED 20,000), ceiling AED 70,000.
--   https://www.gpssa.gov.ae/pages/en/media-center/news/gpssa-reviews-most-prominent-features-federal-law-no-57-2023
--   Wages go through WPS: https://www.mohre.gov.ae/en/guidance-and-awareness-portal-new/wages-protection-system
-- * United Kingdom 2026/27 (6 April 2026 to 5 April 2027), England, Wales and Northern Ireland:
--   personal allowance 12,570 (code 1257L), 20% to 37,700 taxable, 40% to 125,140, 45% above.
--   Class 1 NI monthly: primary threshold 1,048, upper earnings limit 4,189, secondary threshold
--   417; employee 8% then 2%, employer 15%.
--   https://www.gov.uk/guidance/rates-and-thresholds-for-employers-2026-to-2027
--   Tax is worked out on a month 1 (non-cumulative) basis. Scottish codes are flagged, not built in.
-- * United States 2026: Social Security 6.2% each side to 184,500; Medicare 1.45% each side, plus
--   0.9% employee only over 200,000. https://www.irs.gov/taxtopics/tc751
--   Federal withholding: IRS Pub 15-T percentage method for a 2020 or later W-4 without the Step 2
--   box, which comes to the 2026 brackets applied to (annual wages - standard deduction), single
--   16,100 / married filing jointly 32,200.
--   https://www.irs.gov/newsroom/irs-releases-tax-inflation-adjustments-for-tax-year-2026-including-amendments-from-the-one-big-beautiful-bill
--   https://www.irs.gov/publications/p15t
--   State income tax is a rate the company enters. FUTA 0.6% on the first 7,000 assumes full state
--   credit.
-- Payroll tax filing is not done here: the filing summary gives the totals for the government portal.
--
-- ===== 2. Recruitment
-- Jobs, a public careers page per company (/careers/[slug]), applicants on a pipeline, interviews
-- (optionally a Scheduler video meeting), scorecards, offer letters from templates, and hire, which
-- creates the HR employee with hr.save_employee. Data is in hr. The careers page is public, so its
-- few functions live in workforce (already open to visitors for the contractor portal) rather than
-- opening hr to anonymous callers. CVs go to the private hr-documents bucket under careers/.
--
-- ===== 3. Learning (schema learning)
-- Courses with text or video lessons, an optional quiz with a pass mark, assignments to people or
-- whole departments with due dates, completion tracking, certificates that expire, in-app renewal
-- and overdue alerts once a day, and a compliance view of required training.

-- =====================================================================================
-- 1. PAYROLL
-- =====================================================================================

CREATE TABLE hr.rule_packs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  country TEXT NOT NULL CHECK (country IN ('SA', 'AE', 'GB', 'US')),
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  params JSONB NOT NULL CHECK (jsonb_typeof(params) = 'object'),
  is_active BOOLEAN NOT NULL DEFAULT true,
  checked_on DATE,
  checked_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX idx_hr_rule_packs_tenant ON hr.rule_packs (tenant_id);

CREATE TABLE hr.payroll_profiles (
  employee_id UUID PRIMARY KEY REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_pack_id UUID REFERENCES hr.rule_packs(id) ON DELETE SET NULL,
  is_national BOOLEAN NOT NULL DEFAULT false,
  gosi_new_law BOOLEAN NOT NULL DEFAULT false,
  basic_monthly NUMERIC(14,2) CHECK (basic_monthly IS NULL OR basic_monthly BETWEEN 0 AND 1e9),
  housing_allowance NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (housing_allowance BETWEEN 0 AND 1e9),
  transport_allowance NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (transport_allowance BETWEEN 0 AND 1e9),
  other_allowance NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (other_allowance BETWEEN 0 AND 1e9),
  regular_deduction NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (regular_deduction BETWEEN 0 AND 1e9),
  regular_deduction_label TEXT CHECK (length(regular_deduction_label) <= 80),
  tax_code TEXT CHECK (length(tax_code) <= 12),
  filing_status TEXT NOT NULL DEFAULT 'single' CHECK (filing_status IN ('single', 'married')),
  extra_withholding NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (extra_withholding BETWEEN 0 AND 1e7),
  state_rate NUMERIC(6,3) CHECK (state_rate IS NULL OR state_rate BETWEEN 0 AND 20),
  national_id TEXT CHECK (length(national_id) <= 40),
  bank_name TEXT CHECK (length(bank_name) <= 80),
  bank_code TEXT CHECK (length(bank_code) <= 20),
  iban TEXT CHECK (iban IS NULL OR iban ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{8,30}$'),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_hr_payroll_profiles_tenant ON hr.payroll_profiles (tenant_id);
CREATE INDEX idx_hr_payroll_profiles_pack ON hr.payroll_profiles (rule_pack_id);

CREATE TABLE hr.payroll_company (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  establishment_id TEXT CHECK (length(establishment_id) <= 40),
  employer_reference TEXT CHECK (length(employer_reference) <= 40),
  bank_code TEXT CHECK (length(bank_code) <= 20),
  iban TEXT CHECK (iban IS NULL OR iban ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{8,30}$'),
  gratuity_on BOOLEAN NOT NULL DEFAULT true,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- kind: earning, tax, employee (contributions), other (deductions), employer, info (not money moved)
CREATE TABLE hr.pay_line_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  line_id UUID NOT NULL REFERENCES hr.pay_lines(id) ON DELETE CASCADE,
  run_id UUID NOT NULL REFERENCES hr.pay_runs(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  position INT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('earning', 'tax', 'employee', 'other', 'employer', 'info')),
  code TEXT NOT NULL,
  label TEXT NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  rate NUMERIC(8,4),
  base NUMERIC(14,2)
);
CREATE INDEX idx_hr_pay_line_items_line ON hr.pay_line_items (line_id, position);
CREATE INDEX idx_hr_pay_line_items_run ON hr.pay_line_items (run_id);
CREATE INDEX idx_hr_pay_line_items_tenant ON hr.pay_line_items (tenant_id);
CREATE INDEX idx_hr_pay_line_items_employee ON hr.pay_line_items (employee_id);

CREATE TABLE hr.gratuity_accruals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id UUID NOT NULL REFERENCES hr.pay_runs(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  country TEXT NOT NULL,
  years_of_service NUMERIC(8,3) NOT NULL,
  wage_base NUMERIC(14,2) NOT NULL,
  owed_to_date NUMERIC(14,2) NOT NULL,
  accrual NUMERIC(14,2) NOT NULL,
  cost_center_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (run_id, employee_id)
);
CREATE INDEX idx_hr_gratuity_tenant ON hr.gratuity_accruals (tenant_id);
CREATE INDEX idx_hr_gratuity_employee ON hr.gratuity_accruals (employee_id);

ALTER TABLE hr.rule_packs ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.payroll_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.payroll_company ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_line_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.gratuity_accruals ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.rule_packs FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
CREATE POLICY tenant_rows ON hr.payroll_profiles FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
CREATE POLICY tenant_rows ON hr.payroll_company FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
CREATE POLICY tenant_rows ON hr.pay_line_items FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
CREATE POLICY tenant_rows ON hr.gratuity_accruals FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
GRANT SELECT ON hr.rule_packs, hr.payroll_profiles, hr.payroll_company, hr.pay_line_items, hr.gratuity_accruals TO authenticated;

-- The starting rules for each country. Every figure can be changed per company.
CREATE FUNCTION hr.default_rule_params(p_country TEXT)
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_country
    WHEN 'SA' THEN jsonb_build_object(
      'gosi', jsonb_build_object(
        'wage_parts', jsonb_build_array('basic', 'housing'),
        'min_wage', 1500, 'max_wage', 45000,
        'legacy_employee', 9, 'legacy_employer', 9,
        'new_law', jsonb_build_array(
          jsonb_build_object('from', '2024-07-03', 'each', 9),
          jsonb_build_object('from', '2025-07-01', 'each', 9.5),
          jsonb_build_object('from', '2026-07-01', 'each', 10),
          jsonb_build_object('from', '2027-07-01', 'each', 10.5),
          jsonb_build_object('from', '2028-07-01', 'each', 11)),
        'saned_employee', 0.75, 'saned_employer', 0.75,
        'hazard_employer', 2, 'non_national_hazard_employer', 2),
      'gratuity', jsonb_build_object(
        'wage_parts', jsonb_build_array('basic', 'housing', 'transport'),
        'first_years', 5, 'first_months_per_year', 0.5, 'later_months_per_year', 1),
      'to_check', jsonb_build_array('gosi.min_wage'))
    WHEN 'AE' THEN jsonb_build_object(
      'gpssa', jsonb_build_object('wage_parts', jsonb_build_array('basic', 'housing'),
        'employee', 11, 'employer', 12.5, 'min_wage', 0, 'max_wage', 70000),
      'gratuity', jsonb_build_object('first_years', 5, 'days_first', 21, 'days_later', 30, 'cap_months', 24, 'min_years', 1),
      'to_check', jsonb_build_array())
    WHEN 'GB' THEN jsonb_build_object(
      'tax_year', '2026/27', 'default_tax_code', '1257L',
      'income_tax', jsonb_build_object('bands', jsonb_build_array(
        jsonb_build_object('upto', 37700, 'rate', 20),
        jsonb_build_object('upto', 125140, 'rate', 40),
        jsonb_build_object('upto', NULL, 'rate', 45))),
      'ni', jsonb_build_object('primary_threshold', 1048, 'upper_earnings_limit', 4189, 'secondary_threshold', 417,
        'employee_main', 8, 'employee_upper', 2, 'employer', 15),
      'pension', jsonb_build_object('on', false, 'employee', 5, 'employer', 3, 'lower_year', 6240, 'upper_year', 50270),
      'to_check', jsonb_build_array('pension.lower_year', 'pension.upper_year'))
    WHEN 'US' THEN jsonb_build_object(
      'tax_year', 2026,
      'federal', jsonb_build_object(
        'single', jsonb_build_object('standard_deduction', 16100, 'brackets', jsonb_build_array(
          jsonb_build_object('from', 0, 'rate', 10), jsonb_build_object('from', 12400, 'rate', 12),
          jsonb_build_object('from', 50400, 'rate', 22), jsonb_build_object('from', 105700, 'rate', 24),
          jsonb_build_object('from', 201775, 'rate', 32), jsonb_build_object('from', 256225, 'rate', 35),
          jsonb_build_object('from', 640600, 'rate', 37))),
        'married', jsonb_build_object('standard_deduction', 32200, 'brackets', jsonb_build_array(
          jsonb_build_object('from', 0, 'rate', 10), jsonb_build_object('from', 24800, 'rate', 12),
          jsonb_build_object('from', 100800, 'rate', 22), jsonb_build_object('from', 211400, 'rate', 24),
          jsonb_build_object('from', 403550, 'rate', 32), jsonb_build_object('from', 512450, 'rate', 35),
          jsonb_build_object('from', 768700, 'rate', 37)))),
      'social_security', jsonb_build_object('rate', 6.2, 'wage_base', 184500),
      'medicare', jsonb_build_object('rate', 1.45, 'additional_rate', 0.9, 'additional_over', 200000),
      'futa', jsonb_build_object('on', true, 'rate', 0.6, 'wage_base', 7000),
      'state', jsonb_build_object('name', 'State income tax', 'rate', 0),
      'to_check', jsonb_build_array('state.rate'))
  END;
$$;

-- A number at a path in the params, or a plain-English error
CREATE FUNCTION hr.param_num(p_params JSONB, p_path TEXT[], p_label TEXT, p_min NUMERIC, p_max NUMERIC)
RETURNS NUMERIC
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v JSONB := p_params #> p_path;
BEGIN
  IF v IS NULL OR jsonb_typeof(v) <> 'number' OR (v::text)::numeric < p_min OR (v::text)::numeric > p_max THEN
    RAISE EXCEPTION '% must be a number from % to %', p_label, p_min, p_max;
  END IF;
  RETURN (v::text)::numeric;
END;
$$;

CREATE FUNCTION hr.check_rule_params(p_country TEXT, p_params JSONB)
RETURNS VOID
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  item JSONB;
  last_upto NUMERIC := 0;
  last_from NUMERIC := -1;
  status TEXT;
BEGIN
  IF p_params IS NULL OR jsonb_typeof(p_params) <> 'object' THEN
    RAISE EXCEPTION 'The rules are missing';
  END IF;
  IF p_country = 'SA' THEN
    PERFORM hr.param_num(p_params, '{gosi,min_wage}', 'GOSI minimum wage', 0, 1e6);
    PERFORM hr.param_num(p_params, '{gosi,max_wage}', 'GOSI maximum wage', 1, 1e7);
    PERFORM hr.param_num(p_params, '{gosi,legacy_employee}', 'GOSI annuities, employee', 0, 30);
    PERFORM hr.param_num(p_params, '{gosi,legacy_employer}', 'GOSI annuities, employer', 0, 30);
    PERFORM hr.param_num(p_params, '{gosi,saned_employee}', 'SANED, employee', 0, 10);
    PERFORM hr.param_num(p_params, '{gosi,saned_employer}', 'SANED, employer', 0, 10);
    PERFORM hr.param_num(p_params, '{gosi,hazard_employer}', 'Occupational hazards', 0, 10);
    PERFORM hr.param_num(p_params, '{gosi,non_national_hazard_employer}', 'Occupational hazards for non-Saudis', 0, 10);
    IF jsonb_typeof(p_params #> '{gosi,new_law}') <> 'array' THEN
      RAISE EXCEPTION 'Add the new-law annuities steps';
    END IF;
    FOR item IN SELECT * FROM jsonb_array_elements(p_params #> '{gosi,new_law}') LOOP
      IF (item->>'from') !~ '^\d{4}-\d{2}-\d{2}$' THEN
        RAISE EXCEPTION 'Each new-law step needs a start date';
      END IF;
      PERFORM hr.param_num(item, '{each}', 'Each new-law step', 0, 30);
    END LOOP;
    PERFORM hr.param_num(p_params, '{gratuity,first_years}', 'Years at the first rate', 0, 50);
    PERFORM hr.param_num(p_params, '{gratuity,first_months_per_year}', 'Months a year at first', 0, 3);
    PERFORM hr.param_num(p_params, '{gratuity,later_months_per_year}', 'Months a year later', 0, 3);
  ELSIF p_country = 'AE' THEN
    PERFORM hr.param_num(p_params, '{gpssa,employee}', 'GPSSA, employee', 0, 30);
    PERFORM hr.param_num(p_params, '{gpssa,employer}', 'GPSSA, employer', 0, 30);
    PERFORM hr.param_num(p_params, '{gpssa,min_wage}', 'GPSSA minimum wage', 0, 1e6);
    PERFORM hr.param_num(p_params, '{gpssa,max_wage}', 'GPSSA maximum wage', 1, 1e7);
    PERFORM hr.param_num(p_params, '{gratuity,first_years}', 'Years at the first rate', 0, 50);
    PERFORM hr.param_num(p_params, '{gratuity,days_first}', 'Days a year at first', 0, 60);
    PERFORM hr.param_num(p_params, '{gratuity,days_later}', 'Days a year later', 0, 60);
    PERFORM hr.param_num(p_params, '{gratuity,cap_months}', 'Gratuity cap in months', 0, 120);
    PERFORM hr.param_num(p_params, '{gratuity,min_years}', 'Years before gratuity is due', 0, 10);
  ELSIF p_country = 'GB' THEN
    IF jsonb_typeof(p_params #> '{income_tax,bands}') <> 'array' OR jsonb_array_length(p_params #> '{income_tax,bands}') = 0 THEN
      RAISE EXCEPTION 'Add at least one income tax band';
    END IF;
    FOR item IN SELECT * FROM jsonb_array_elements(p_params #> '{income_tax,bands}') LOOP
      PERFORM hr.param_num(item, '{rate}', 'Each band''s rate', 0, 100);
      IF jsonb_typeof(item->'upto') = 'number' THEN
        IF (item->>'upto')::numeric <= last_upto THEN
          RAISE EXCEPTION 'Tax bands must go up in order';
        END IF;
        last_upto := (item->>'upto')::numeric;
      END IF;
    END LOOP;
    PERFORM hr.param_num(p_params, '{ni,primary_threshold}', 'NI primary threshold', 0, 1e6);
    PERFORM hr.param_num(p_params, '{ni,upper_earnings_limit}', 'NI upper earnings limit', 0, 1e6);
    PERFORM hr.param_num(p_params, '{ni,secondary_threshold}', 'NI secondary threshold', 0, 1e6);
    PERFORM hr.param_num(p_params, '{ni,employee_main}', 'Employee NI main rate', 0, 30);
    PERFORM hr.param_num(p_params, '{ni,employee_upper}', 'Employee NI upper rate', 0, 30);
    PERFORM hr.param_num(p_params, '{ni,employer}', 'Employer NI rate', 0, 30);
    PERFORM hr.param_num(p_params, '{pension,employee}', 'Pension, employee', 0, 50);
    PERFORM hr.param_num(p_params, '{pension,employer}', 'Pension, employer', 0, 50);
    PERFORM hr.param_num(p_params, '{pension,lower_year}', 'Pension lower limit', 0, 1e6);
    PERFORM hr.param_num(p_params, '{pension,upper_year}', 'Pension upper limit', 0, 1e7);
  ELSIF p_country = 'US' THEN
    FOREACH status IN ARRAY ARRAY['single', 'married'] LOOP
      PERFORM hr.param_num(p_params, ARRAY['federal', status, 'standard_deduction'], 'Standard deduction', 0, 1e6);
      IF jsonb_typeof(p_params #> ARRAY['federal', status, 'brackets']) <> 'array' THEN
        RAISE EXCEPTION 'Add the federal brackets';
      END IF;
      last_from := -1;
      FOR item IN SELECT * FROM jsonb_array_elements(p_params #> ARRAY['federal', status, 'brackets']) LOOP
        PERFORM hr.param_num(item, '{rate}', 'Each bracket''s rate', 0, 100);
        IF hr.param_num(item, '{from}', 'Each bracket''s start', 0, 1e8) <= last_from THEN
          RAISE EXCEPTION 'Brackets must go up in order';
        END IF;
        last_from := (item->>'from')::numeric;
      END LOOP;
    END LOOP;
    PERFORM hr.param_num(p_params, '{social_security,rate}', 'Social Security rate', 0, 20);
    PERFORM hr.param_num(p_params, '{social_security,wage_base}', 'Social Security wage base', 0, 1e7);
    PERFORM hr.param_num(p_params, '{medicare,rate}', 'Medicare rate', 0, 10);
    PERFORM hr.param_num(p_params, '{medicare,additional_rate}', 'Additional Medicare rate', 0, 10);
    PERFORM hr.param_num(p_params, '{medicare,additional_over}', 'Additional Medicare threshold', 0, 1e8);
    PERFORM hr.param_num(p_params, '{futa,rate}', 'FUTA rate', 0, 10);
    PERFORM hr.param_num(p_params, '{futa,wage_base}', 'FUTA wage base', 0, 1e6);
    PERFORM hr.param_num(p_params, '{state,rate}', 'State tax rate', 0, 20);
  ELSE
    RAISE EXCEPTION 'Choose Saudi Arabia, United Arab Emirates, United Kingdom or United States';
  END IF;
END;
$$;

CREATE FUNCTION hr.item(p_kind TEXT, p_code TEXT, p_label TEXT, p_amount NUMERIC, p_rate NUMERIC DEFAULT NULL, p_base NUMERIC DEFAULT NULL)
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object('kind', p_kind, 'code', p_code, 'label', p_label, 'amount', round(p_amount, 2), 'rate', p_rate, 'base', round(p_base, 2));
$$;

-- Sum of the named wage parts
CREATE FUNCTION hr.wage_of(p_parts JSONB, p_basic NUMERIC, p_housing NUMERIC, p_transport NUMERIC, p_other NUMERIC)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(sum(CASE x WHEN 'basic' THEN p_basic WHEN 'housing' THEN p_housing
    WHEN 'transport' THEN p_transport WHEN 'other' THEN p_other ELSE 0 END), 0)
  FROM jsonb_array_elements_text(coalesce(p_parts, '["basic"]'::jsonb)) x;
$$;

-- End of service owed if the person left on p_as_of (monthly amounts, not pro rata)
CREATE FUNCTION hr.gratuity_owed(p_country TEXT, p_params JSONB, p_start DATE, p_as_of DATE,
  p_basic NUMERIC, p_housing NUMERIC, p_transport NUMERIC, p_other NUMERIC)
RETURNS NUMERIC
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  g JSONB := p_params->'gratuity';
  years NUMERIC;
  first_years NUMERIC := coalesce((g->>'first_years')::numeric, 5);
  wage NUMERIC;
  owed NUMERIC;
BEGIN
  IF p_start IS NULL OR p_as_of < p_start THEN
    RETURN 0;
  END IF;
  years := (p_as_of - p_start + 1)::numeric / 365;
  IF p_country = 'SA' THEN
    wage := hr.wage_of(g->'wage_parts', p_basic, p_housing, p_transport, p_other);
    owed := wage * (coalesce((g->>'first_months_per_year')::numeric, 0.5) * least(years, first_years)
      + coalesce((g->>'later_months_per_year')::numeric, 1) * greatest(years - first_years, 0));
  ELSIF p_country = 'AE' THEN
    -- Basic wage only, a day's wage is a year's basic over 365
    owed := p_basic * 12 / 365 * (coalesce((g->>'days_first')::numeric, 21) * least(years, first_years)
      + coalesce((g->>'days_later')::numeric, 30) * greatest(years - first_years, 0));
    owed := least(owed, p_basic * coalesce((g->>'cap_months')::numeric, 24));
  ELSE
    RETURN 0;
  END IF;
  RETURN round(greatest(owed, 0), 2);
END;
$$;

-- UK income tax for one period on a month 1 (non-cumulative) basis
CREATE FUNCTION hr.uk_tax(p_code TEXT, p_gross NUMERIC, p_params JSONB, p_periods INT)
RETURNS TABLE (tax NUMERIC, free_pay NUMERIC, taxable NUMERIC, note TEXT)
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  code TEXT := upper(regexp_replace(coalesce(nullif(p_code, ''), p_params->>'default_tax_code', '1257L'), '\s', '', 'g'));
  bands JSONB := p_params #> '{income_tax,bands}';
  band JSONB;
  allowance NUMERIC;
  flat_rate NUMERIC;
  lower_limit NUMERIC := 0;
  upper_limit NUMERIC;
  remaining NUMERIC;
  part NUMERIC;
  v_tax NUMERIC := 0;
  v_note TEXT;
  is_k BOOLEAN := false;
BEGIN
  code := regexp_replace(code, '(W1|M1|X)$', '');
  IF code ~ '^S' THEN
    v_note := 'Scottish tax code: Scottish bands are not built in, so check this tax';
    code := substr(code, 2);
  ELSIF code ~ '^C' THEN
    code := substr(code, 2);   -- Welsh rates match England
  END IF;

  IF code = 'NT' THEN
    RETURN QUERY SELECT 0::numeric, 0::numeric, 0::numeric, coalesce(v_note, 'No tax (code NT)');
    RETURN;
  ELSIF code IN ('BR', 'D0', 'D1') THEN
    flat_rate := (bands -> CASE code WHEN 'BR' THEN 0 WHEN 'D0' THEN 1 ELSE 2 END ->> 'rate')::numeric;
    RETURN QUERY SELECT trunc(floor(greatest(p_gross, 0)) * coalesce(flat_rate, 0) / 100, 2), 0::numeric, floor(greatest(p_gross, 0)), v_note;
    RETURN;
  ELSIF code = '0T' THEN
    allowance := 0;
  ELSIF code ~ '^[0-9]{1,5}[LMNT]$' THEN
    allowance := (substring(code FROM '^[0-9]+'))::numeric * 10 + 9;
  ELSIF code ~ '^K[0-9]{1,5}$' THEN
    allowance := -((substr(code, 2))::numeric * 10 + 9);
    is_k := true;
  ELSE
    allowance := 12579;
    v_note := 'Tax code ' || code || ' was not recognised, so 1257L was used. Check it.';
  END IF;

  free_pay := round(allowance / p_periods, 2);
  taxable := greatest(floor(p_gross - free_pay), 0);
  remaining := taxable;
  FOR band IN SELECT * FROM jsonb_array_elements(bands) LOOP
    EXIT WHEN remaining <= 0;
    upper_limit := CASE WHEN jsonb_typeof(band->'upto') = 'number' THEN (band->>'upto')::numeric / p_periods END;
    part := CASE WHEN upper_limit IS NULL THEN remaining ELSE least(remaining, greatest(upper_limit - lower_limit, 0)) END;
    v_tax := v_tax + part * (band->>'rate')::numeric / 100;
    remaining := remaining - part;
    lower_limit := coalesce(upper_limit, lower_limit);
  END LOOP;
  -- K codes: never more than half the pay
  IF is_k THEN
    v_tax := least(v_tax, p_gross / 2);
  END IF;
  RETURN QUERY SELECT trunc(v_tax, 2), free_pay, taxable, v_note;
END;
$$;

-- Income tax on an annual amount from brackets [{from, rate}]
CREATE FUNCTION hr.bracket_tax(p_brackets JSONB, p_amount NUMERIC)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(sum(greatest(least(p_amount, coalesce(b.next_from, p_amount)) - b.from_amount, 0) * b.rate / 100), 0)
  FROM (
    SELECT (x->>'from')::numeric AS from_amount, (x->>'rate')::numeric AS rate,
      lead((x->>'from')::numeric) OVER (ORDER BY (x->>'from')::numeric) AS next_from
    FROM jsonb_array_elements(p_brackets) x
  ) b;
$$;

-- The heart of it: one person's pay for one period under their rule pack.
-- Returns NULL when the person has no active pack (the flat HR rates then apply as before).
CREATE FUNCTION hr.rule_calc(p_tenant UUID, p_employee UUID, p_start DATE, p_end DATE, p_pay_type TEXT,
  p_hours NUMERIC, p_rate NUMERIC, p_unpaid_days NUMERIC, p_additions NUMERIC)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  prof hr.payroll_profiles;
  pack hr.rule_packs;
  person hr.employees;
  comp hr.compensation;
  k JSONB;
  month_days INT;
  worked_from DATE;
  worked_to DATE;
  worked_days INT;
  f NUMERIC;
  m_basic NUMERIC;
  basic NUMERIC;
  housing NUMERIC;
  transport NUMERIC;
  other NUMERIC;
  package NUMERIC;
  unpaid NUMERIC := 0;
  gross NUMERIC;
  items JSONB := '[]'::jsonb;
  v_tax NUMERIC := 0;
  v_employee NUMERIC := 0;
  v_other NUMERIC := 0;
  v_employer NUMERIC := 0;
  amt NUMERIC;
  wage NUMERIC;
  rate_e NUMERIC;
  rate_r NUMERIC;
  ytd NUMERIC;
  annual NUMERIC;
  status TEXT;
  uk RECORD;
  q_low NUMERIC;
  q_high NUMERIC;
  q_pay NUMERIC;
BEGIN
  SELECT * INTO prof FROM hr.payroll_profiles WHERE employee_id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND OR prof.rule_pack_id IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO pack FROM hr.rule_packs WHERE id = prof.rule_pack_id AND is_active;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  k := pack.params;
  SELECT * INTO person FROM hr.employees WHERE id = p_employee;
  SELECT * INTO comp FROM hr.compensation WHERE employee_id = p_employee;

  -- Part months, the same way hr.calc_line does it
  month_days := hr.working_days(p_tenant, p_start, p_end);
  worked_from := greatest(p_start, person.start_date);
  worked_to := least(p_end, coalesce(person.end_date, p_end));
  worked_days := CASE WHEN worked_to >= worked_from THEN hr.working_days(p_tenant, worked_from, worked_to) ELSE 0 END;
  f := CASE WHEN month_days = 0 THEN 0 ELSE worked_days::numeric / month_days END;

  m_basic := coalesce(prof.basic_monthly, CASE WHEN coalesce(comp.pay_type, 'salary') = 'salary' THEN coalesce(comp.amount, 0) / 12 ELSE 0 END);
  basic := CASE WHEN p_pay_type = 'hourly' THEN round(coalesce(p_hours, 0) * coalesce(p_rate, 0), 2) ELSE round(m_basic * f, 2) END;
  housing := round(prof.housing_allowance * f, 2);
  transport := round(prof.transport_allowance * f, 2);
  other := round(prof.other_allowance * f, 2);
  package := basic + housing + transport + other;
  IF p_pay_type <> 'hourly' AND month_days > 0 AND coalesce(p_unpaid_days, 0) > 0 THEN
    unpaid := least(round((m_basic + prof.housing_allowance + prof.transport_allowance + prof.other_allowance) / month_days * p_unpaid_days, 2), package);
  END IF;
  gross := greatest(package - unpaid, 0) + round(coalesce(p_additions, 0), 2);

  items := items || hr.item('earning', 'basic', CASE WHEN p_pay_type = 'hourly' THEN 'Basic pay (' || coalesce(p_hours, 0) || ' hours)' ELSE 'Basic salary' END, basic);
  IF housing > 0 THEN items := items || hr.item('earning', 'housing', 'Housing allowance', housing); END IF;
  IF transport > 0 THEN items := items || hr.item('earning', 'transport', 'Transport allowance', transport); END IF;
  IF other > 0 THEN items := items || hr.item('earning', 'other_allowance', 'Other allowances', other); END IF;
  IF unpaid > 0 THEN items := items || hr.item('earning', 'unpaid', 'Unpaid leave (' || p_unpaid_days || ' days)', -unpaid); END IF;
  IF coalesce(p_additions, 0) > 0 THEN items := items || hr.item('earning', 'additions', 'Bonus, overtime and other additions', p_additions); END IF;

  IF pack.country = 'SA' THEN
    wage := hr.wage_of(k #> '{gosi,wage_parts}', basic, housing, transport, other);
    IF wage > 0 THEN
      wage := least(greatest(wage, (k #>> '{gosi,min_wage}')::numeric), (k #>> '{gosi,max_wage}')::numeric);
    END IF;
    IF prof.is_national THEN
      IF prof.gosi_new_law THEN
        SELECT (x->>'each')::numeric INTO rate_e FROM jsonb_array_elements(k #> '{gosi,new_law}') x
          WHERE (x->>'from')::date <= p_start ORDER BY (x->>'from')::date DESC LIMIT 1;
        rate_e := coalesce(rate_e, (k #>> '{gosi,legacy_employee}')::numeric);
        rate_r := rate_e;
      ELSE
        rate_e := (k #>> '{gosi,legacy_employee}')::numeric;
        rate_r := (k #>> '{gosi,legacy_employer}')::numeric;
      END IF;
      amt := round(wage * rate_e / 100, 2); v_employee := v_employee + amt;
      items := items || hr.item('employee', 'gosi_annuities', 'GOSI annuities', amt, rate_e, wage);
      amt := round(wage * (k #>> '{gosi,saned_employee}')::numeric / 100, 2); v_employee := v_employee + amt;
      items := items || hr.item('employee', 'gosi_saned', 'SANED unemployment insurance', amt, (k #>> '{gosi,saned_employee}')::numeric, wage);
      amt := round(wage * rate_r / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'gosi_annuities_employer', 'GOSI annuities (employer)', amt, rate_r, wage);
      amt := round(wage * (k #>> '{gosi,saned_employer}')::numeric / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'gosi_saned_employer', 'SANED (employer)', amt, (k #>> '{gosi,saned_employer}')::numeric, wage);
      amt := round(wage * (k #>> '{gosi,hazard_employer}')::numeric / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'gosi_hazards', 'Occupational hazards (employer)', amt, (k #>> '{gosi,hazard_employer}')::numeric, wage);
    ELSE
      amt := round(wage * (k #>> '{gosi,non_national_hazard_employer}')::numeric / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'gosi_hazards', 'Occupational hazards (employer)', amt, (k #>> '{gosi,non_national_hazard_employer}')::numeric, wage);
    END IF;

  ELSIF pack.country = 'AE' THEN
    IF prof.is_national THEN
      wage := hr.wage_of(k #> '{gpssa,wage_parts}', basic, housing, transport, other);
      IF wage > 0 THEN
        wage := least(greatest(wage, (k #>> '{gpssa,min_wage}')::numeric), (k #>> '{gpssa,max_wage}')::numeric);
      END IF;
      amt := round(wage * (k #>> '{gpssa,employee}')::numeric / 100, 2); v_employee := v_employee + amt;
      items := items || hr.item('employee', 'gpssa', 'GPSSA pension', amt, (k #>> '{gpssa,employee}')::numeric, wage);
      amt := round(wage * (k #>> '{gpssa,employer}')::numeric / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'gpssa_employer', 'GPSSA pension (employer)', amt, (k #>> '{gpssa,employer}')::numeric, wage);
    END IF;

  ELSIF pack.country = 'GB' THEN
    SELECT * INTO uk FROM hr.uk_tax(prof.tax_code, gross, k, 12);
    v_tax := uk.tax;
    items := items || hr.item('tax', 'paye', 'Income tax (PAYE, code ' || upper(coalesce(nullif(prof.tax_code, ''), k->>'default_tax_code', '1257L')) || ')', uk.tax, NULL, uk.taxable);
    IF uk.note IS NOT NULL THEN items := items || hr.item('info', 'tax_note', uk.note, 0); END IF;
    amt := round(greatest(least(gross, (k #>> '{ni,upper_earnings_limit}')::numeric) - (k #>> '{ni,primary_threshold}')::numeric, 0) * (k #>> '{ni,employee_main}')::numeric / 100
      + greatest(gross - (k #>> '{ni,upper_earnings_limit}')::numeric, 0) * (k #>> '{ni,employee_upper}')::numeric / 100, 2);
    v_employee := v_employee + amt;
    items := items || hr.item('employee', 'ni_employee', 'National Insurance', amt, (k #>> '{ni,employee_main}')::numeric, gross);
    amt := round(greatest(gross - (k #>> '{ni,secondary_threshold}')::numeric, 0) * (k #>> '{ni,employer}')::numeric / 100, 2);
    v_employer := v_employer + amt;
    items := items || hr.item('employer', 'ni_employer', 'Employer National Insurance', amt, (k #>> '{ni,employer}')::numeric, gross);
    IF coalesce((k #>> '{pension,on}')::boolean, false) THEN
      q_low := (k #>> '{pension,lower_year}')::numeric / 12;
      q_high := (k #>> '{pension,upper_year}')::numeric / 12;
      q_pay := greatest(least(gross, q_high) - q_low, 0);
      amt := round(q_pay * (k #>> '{pension,employee}')::numeric / 100, 2); v_employee := v_employee + amt;
      items := items || hr.item('employee', 'pension', 'Workplace pension', amt, (k #>> '{pension,employee}')::numeric, q_pay);
      amt := round(q_pay * (k #>> '{pension,employer}')::numeric / 100, 2); v_employer := v_employer + amt;
      items := items || hr.item('employer', 'pension_employer', 'Workplace pension (employer)', amt, (k #>> '{pension,employer}')::numeric, q_pay);
    END IF;

  ELSIF pack.country = 'US' THEN
    status := prof.filing_status;
    annual := gross * 12;
    amt := round(hr.bracket_tax(k #> ARRAY['federal', status, 'brackets'],
      greatest(annual - (k #>> ARRAY['federal', status, 'standard_deduction'])::numeric, 0)) / 12, 2) + prof.extra_withholding;
    v_tax := v_tax + amt;
    items := items || hr.item('tax', 'federal', 'Federal income tax (' || CASE status WHEN 'married' THEN 'married filing jointly' ELSE 'single' END || ')', amt);
    rate_e := coalesce(prof.state_rate, (k #>> '{state,rate}')::numeric, 0);
    IF rate_e > 0 THEN
      amt := round(gross * rate_e / 100, 2); v_tax := v_tax + amt;
      items := items || hr.item('tax', 'state', coalesce(k #>> '{state,name}', 'State income tax'), amt, rate_e, gross);
    END IF;
    -- Earlier approved pay this calendar year, for the Social Security and FUTA caps
    SELECT coalesce(sum(l.gross), 0) INTO ytd FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
      WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
        AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
    wage := greatest(least(gross, (k #>> '{social_security,wage_base}')::numeric - ytd), 0);
    amt := round(wage * (k #>> '{social_security,rate}')::numeric / 100, 2);
    v_employee := v_employee + amt; v_employer := v_employer + amt;
    items := items || hr.item('employee', 'social_security', 'Social Security', amt, (k #>> '{social_security,rate}')::numeric, wage);
    items := items || hr.item('employer', 'social_security_employer', 'Social Security (employer)', amt, (k #>> '{social_security,rate}')::numeric, wage);
    amt := round(gross * (k #>> '{medicare,rate}')::numeric / 100, 2);
    v_employee := v_employee + amt; v_employer := v_employer + amt;
    items := items || hr.item('employee', 'medicare', 'Medicare', amt, (k #>> '{medicare,rate}')::numeric, gross);
    items := items || hr.item('employer', 'medicare_employer', 'Medicare (employer)', amt, (k #>> '{medicare,rate}')::numeric, gross);
    wage := greatest(ytd + gross - (k #>> '{medicare,additional_over}')::numeric, 0) - greatest(ytd - (k #>> '{medicare,additional_over}')::numeric, 0);
    IF wage > 0 THEN
      amt := round(wage * (k #>> '{medicare,additional_rate}')::numeric / 100, 2); v_employee := v_employee + amt;
      items := items || hr.item('employee', 'medicare_additional', 'Additional Medicare', amt, (k #>> '{medicare,additional_rate}')::numeric, wage);
    END IF;
    IF coalesce((k #>> '{futa,on}')::boolean, false) THEN
      wage := greatest(least(gross, (k #>> '{futa,wage_base}')::numeric - ytd), 0);
      amt := round(wage * (k #>> '{futa,rate}')::numeric / 100, 2);
      IF amt > 0 THEN
        v_employer := v_employer + amt;
        items := items || hr.item('employer', 'futa', 'Federal unemployment (FUTA)', amt, (k #>> '{futa,rate}')::numeric, wage);
      END IF;
    END IF;
  END IF;

  IF prof.regular_deduction > 0 THEN
    v_other := prof.regular_deduction;
    items := items || hr.item('other', 'regular', coalesce(prof.regular_deduction_label, 'Regular deduction'), prof.regular_deduction);
  END IF;

  IF pack.country IN ('SA', 'AE') THEN
    amt := hr.gratuity_owed(pack.country, k, person.start_date, least(p_end, coalesce(person.end_date, p_end)),
      m_basic, prof.housing_allowance, prof.transport_allowance, prof.other_allowance);
    items := items || hr.item('info', 'gratuity_to_date', 'End of service built up to date', amt);
  END IF;

  RETURN jsonb_build_object('pack_id', pack.id, 'pack_name', pack.name, 'country', pack.country, 'currency', pack.currency,
    'base_pay', package, 'unpaid_deduction', unpaid, 'gross', gross,
    'income_tax', round(v_tax, 2), 'employee_contributions', round(v_employee, 2), 'other_deductions', round(v_other, 2),
    'employer_contributions', round(v_employer, 2), 'items', items);
END;
$$;

-- Before a draft line is saved: pack rules replace the flat rates, and amounts typed by hand stay
CREATE FUNCTION hr.apply_rule_pack()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  run hr.pay_runs;
  r JSONB;
  room NUMERIC;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = NEW.run_id;
  IF run.status IS DISTINCT FROM 'draft' THEN
    RETURN NEW;
  END IF;
  r := hr.rule_calc(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.pay_type,
    NEW.hours, NEW.rate, NEW.unpaid_days, NEW.additions);
  IF r IS NULL THEN
    RETURN NEW;
  END IF;
  NEW.base_pay := (r->>'base_pay')::numeric;
  NEW.unpaid_deduction := (r->>'unpaid_deduction')::numeric;
  NEW.gross := (r->>'gross')::numeric;
  IF NOT NEW.income_tax_set THEN NEW.income_tax := (r->>'income_tax')::numeric; END IF;
  IF NOT NEW.employee_set THEN NEW.employee_contributions := (r->>'employee_contributions')::numeric; END IF;
  IF NOT NEW.other_set THEN NEW.other_deductions := (r->>'other_deductions')::numeric; END IF;
  IF NOT NEW.employer_set THEN NEW.employer_contributions := (r->>'employer_contributions')::numeric; END IF;
  -- A month with almost no pay: worked-out deductions never take pay below zero
  IF NEW.income_tax + NEW.employee_contributions + NEW.other_deductions > NEW.gross THEN
    IF NOT NEW.other_set THEN
      NEW.other_deductions := greatest(NEW.gross - NEW.income_tax - NEW.employee_contributions, 0);
    END IF;
    room := NEW.gross - NEW.income_tax - NEW.other_deductions;
    IF NOT NEW.employee_set AND NEW.employee_contributions > room THEN
      NEW.employee_contributions := greatest(room, 0);
    END IF;
    IF NEW.income_tax + NEW.employee_contributions + NEW.other_deductions > NEW.gross THEN
      RAISE EXCEPTION 'Deductions can''t be more than the gross pay';
    END IF;
  END IF;
  NEW.net := NEW.gross - NEW.income_tax - NEW.employee_contributions - NEW.other_deductions;
  RETURN NEW;
END;
$$;

-- After a draft line is saved: write the breakdown for the payslip
CREATE FUNCTION hr.write_line_items()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  run hr.pay_runs;
  r JSONB;
  manual JSONB := '{}'::jsonb;
BEGIN
  SELECT * INTO run FROM hr.pay_runs WHERE id = NEW.run_id;
  IF run.status IS DISTINCT FROM 'draft' THEN
    RETURN NULL;
  END IF;
  DELETE FROM hr.pay_line_items WHERE line_id = NEW.id;
  r := hr.rule_calc(NEW.tenant_id, NEW.employee_id, run.period_start, run.period_end, NEW.pay_type,
    NEW.hours, NEW.rate, NEW.unpaid_days, NEW.additions);
  IF r IS NULL THEN
    RETURN NULL;
  END IF;
  -- A total typed by hand replaces the worked-out items of that kind
  IF NEW.income_tax_set THEN manual := manual || jsonb_build_object('tax', NEW.income_tax); END IF;
  IF NEW.employee_set THEN manual := manual || jsonb_build_object('employee', NEW.employee_contributions); END IF;
  IF NEW.other_set THEN manual := manual || jsonb_build_object('other', NEW.other_deductions); END IF;
  IF NEW.employer_set THEN manual := manual || jsonb_build_object('employer', NEW.employer_contributions); END IF;

  INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount, rate, base)
  SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, n, x->>'kind', x->>'code', x->>'label',
    (x->>'amount')::numeric, (x->>'rate')::numeric, (x->>'base')::numeric
  FROM jsonb_array_elements(r->'items') WITH ORDINALITY AS t(x, n)
  WHERE NOT manual ? (x->>'kind');

  INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
  SELECT NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 900 + row_number() OVER (), m.key, 'manual_' || m.key,
    CASE m.key WHEN 'tax' THEN 'Income tax (entered by hand)' WHEN 'employee' THEN 'Employee contributions (entered by hand)'
      WHEN 'other' THEN 'Other deductions (entered by hand)' ELSE 'Employer contributions (entered by hand)' END,
    (m.value::text)::numeric
  FROM jsonb_each(manual) m WHERE (m.value::text)::numeric <> 0;

  -- Worked-out deductions that were trimmed to fit the pay
  IF NOT NEW.employee_set AND NEW.employee_contributions < (r->>'employee_contributions')::numeric THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 950, 'employee', 'trimmed',
      'Contributions trimmed so pay is not below zero', NEW.employee_contributions - (r->>'employee_contributions')::numeric);
  END IF;
  IF NOT NEW.other_set AND NEW.other_deductions < (r->>'other_deductions')::numeric THEN
    INSERT INTO hr.pay_line_items (tenant_id, line_id, run_id, employee_id, position, kind, code, label, amount)
    VALUES (NEW.tenant_id, NEW.id, NEW.run_id, NEW.employee_id, 951, 'other', 'trimmed',
      'Deductions trimmed so pay is not below zero', NEW.other_deductions - (r->>'other_deductions')::numeric);
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER apply_rule_pack BEFORE INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.apply_rule_pack();
CREATE TRIGGER write_line_items AFTER INSERT OR UPDATE ON hr.pay_lines
  FOR EACH ROW EXECUTE FUNCTION hr.write_line_items();

-- An account by code, added if the company doesn't have it yet
CREATE FUNCTION hr.ensure_account(p_tenant UUID, p_code TEXT, p_name TEXT, p_type TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := accounting.account_by_code(p_tenant, p_code);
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
$$;

-- The end of service entry is a 'payroll' journal entry (the source types are fixed) with its own
-- id worked out from the pay run, so voiding the run's main entry never touches it and the other way round
CREATE FUNCTION hr.gratuity_entry_id(p_run UUID)
RETURNS UUID
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT md5('gratuity:' || p_run::text)::uuid $$;

-- When a run is approved: book this month's end of service build-up (KSA and UAE packs).
-- When it is voided: reverse that entry too.
CREATE FUNCTION hr.on_pay_run_status()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person RECORD;
  owed NUMERIC;
  prior_total NUMERIC;
  lines JSONB;
  total NUMERIC;
  expense UUID;
  provision UUID;
BEGIN
  IF OLD.status = 'draft' AND NEW.status = 'approved' THEN
    IF coalesce((SELECT gratuity_on FROM hr.payroll_company WHERE tenant_id = NEW.tenant_id), true) THEN
      FOR person IN
        SELECT l.employee_id, l.cost_center_id, e.start_date, e.end_date, p.country, p.params, f.housing_allowance,
          f.transport_allowance, f.other_allowance,
          coalesce(f.basic_monthly, CASE WHEN coalesce(c.pay_type, 'salary') = 'salary' THEN coalesce(c.amount, 0) / 12
            ELSE (SELECT sum(i.amount) FROM hr.pay_line_items i WHERE i.line_id = l.id AND i.code = 'basic') END, 0) AS basic
        FROM hr.pay_lines l
        JOIN hr.employees e ON e.id = l.employee_id
        JOIN hr.payroll_profiles f ON f.employee_id = l.employee_id
        JOIN hr.rule_packs p ON p.id = f.rule_pack_id AND p.is_active AND p.country IN ('SA', 'AE')
        LEFT JOIN hr.compensation c ON c.employee_id = l.employee_id
        WHERE l.run_id = NEW.id
      LOOP
        owed := hr.gratuity_owed(person.country, person.params, person.start_date,
          least(NEW.period_end, coalesce(person.end_date, NEW.period_end)),
          person.basic, person.housing_allowance, person.transport_allowance, person.other_allowance);
        SELECT coalesce(sum(a.accrual), 0) INTO prior_total FROM hr.gratuity_accruals a JOIN hr.pay_runs r ON r.id = a.run_id
          WHERE a.employee_id = person.employee_id AND r.status <> 'void' AND r.id <> NEW.id;
        INSERT INTO hr.gratuity_accruals (tenant_id, run_id, employee_id, country, years_of_service, wage_base, owed_to_date, accrual, cost_center_id)
          VALUES (NEW.tenant_id, NEW.id, person.employee_id, person.country,
            round(greatest(least(NEW.period_end, coalesce(person.end_date, NEW.period_end)) - person.start_date + 1, 0)::numeric / 365, 3),
            CASE WHEN person.country = 'AE' THEN person.basic
              ELSE hr.wage_of(person.params #> '{gratuity,wage_parts}', person.basic, person.housing_allowance, person.transport_allowance, person.other_allowance) END,
            owed, owed - prior_total, person.cost_center_id)
          ON CONFLICT (run_id, employee_id) DO UPDATE SET owed_to_date = EXCLUDED.owed_to_date, accrual = EXCLUDED.accrual;
      END LOOP;
    END IF;

    SELECT coalesce(sum(accrual), 0) INTO total FROM hr.gratuity_accruals WHERE run_id = NEW.id;
    IF total <> 0 THEN
      expense := hr.ensure_account(NEW.tenant_id, '6220', 'End of Service Benefits', 'expense');
      provision := hr.ensure_account(NEW.tenant_id, '2450', 'End of Service Provision', 'liability');
      SELECT jsonb_agg(x) INTO lines FROM (
        SELECT jsonb_build_object('account_id', expense, 'cost_center_id', cost_center_id,
          CASE WHEN sum(accrual) > 0 THEN 'debit' ELSE 'credit' END, abs(sum(accrual))) AS x
          FROM hr.gratuity_accruals WHERE run_id = NEW.id GROUP BY cost_center_id HAVING sum(accrual) <> 0
        UNION ALL
        SELECT jsonb_build_object('account_id', provision, CASE WHEN total > 0 THEN 'credit' ELSE 'debit' END, abs(total))
      ) t;
      PERFORM accounting.insert_entry(NEW.tenant_id, NEW.pay_date, 'End of service build-up ' || to_char(NEW.period_start, 'FMMonth YYYY'),
        'payroll', hr.gratuity_entry_id(NEW.id), NULL, lines);
    END IF;
  ELSIF NEW.status = 'void' AND OLD.status IN ('approved', 'paid') THEN
    PERFORM accounting.sync_entry(NEW.tenant_id, 'payroll', hr.gratuity_entry_id(NEW.id), NULL, NULL, NULL);
    DELETE FROM hr.gratuity_accruals WHERE run_id = NEW.id;
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER on_pay_run_status AFTER UPDATE OF status ON hr.pay_runs
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION hr.on_pay_run_status();

-- ----- Screens

-- Everything the payroll rules screen needs
CREATE FUNCTION hr.payroll_setup(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  RETURN json_build_object(
    'packs', coalesce((SELECT json_agg(json_build_object('id', p.id, 'country', p.country, 'name', p.name, 'currency', p.currency,
        'params', p.params, 'is_active', p.is_active, 'checked_on', p.checked_on, 'updated_at', p.updated_at,
        'people', (SELECT count(*) FROM hr.payroll_profiles f WHERE f.rule_pack_id = p.id)) ORDER BY p.name)
      FROM hr.rule_packs p WHERE p.tenant_id = p_tenant), '[]'::json),
    'people', coalesce((SELECT json_agg(json_build_object('employee_id', e.id, 'employee_number', e.employee_number,
        'first_name', e.first_name, 'last_name', e.last_name, 'job_title', e.job_title, 'start_date', e.start_date,
        'end_date', e.end_date, 'employment_type', e.employment_type,
        'pay_type', c.pay_type, 'pay_amount', c.amount, 'profile', CASE WHEN f.employee_id IS NOT NULL THEN row_to_json(f) END) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e LEFT JOIN hr.compensation c ON c.employee_id = e.id
      LEFT JOIN hr.payroll_profiles f ON f.employee_id = e.id
      WHERE e.tenant_id = p_tenant AND e.employment_type <> 'contractor'), '[]'::json),
    'company', (SELECT row_to_json(c) FROM hr.payroll_company c WHERE c.tenant_id = p_tenant),
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'USD'),
    'defaults', json_build_object('SA', hr.default_rule_params('SA'), 'AE', hr.default_rule_params('AE'),
      'GB', hr.default_rule_params('GB'), 'US', hr.default_rule_params('US'))
  );
END;
$$;

CREATE FUNCTION hr.add_rule_pack(p_tenant UUID, p_country TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base_name TEXT := CASE p_country WHEN 'SA' THEN 'Saudi Arabia' WHEN 'AE' THEN 'United Arab Emirates'
    WHEN 'GB' THEN 'United Kingdom 2026/27' WHEN 'US' THEN 'United States 2026' END;
  v_name TEXT;
  n INT := 1;
  new_id UUID;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF base_name IS NULL THEN
    RAISE EXCEPTION 'Choose Saudi Arabia, United Arab Emirates, United Kingdom or United States';
  END IF;
  v_name := base_name;
  WHILE EXISTS (SELECT 1 FROM hr.rule_packs WHERE tenant_id = p_tenant AND name = v_name) LOOP
    n := n + 1;
    v_name := base_name || ' (' || n || ')';
  END LOOP;
  INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params)
    VALUES (p_tenant, p_country, v_name, CASE p_country WHEN 'SA' THEN 'SAR' WHEN 'AE' THEN 'AED' WHEN 'GB' THEN 'GBP' ELSE 'USD' END,
      hr.default_rule_params(p_country))
    RETURNING id INTO new_id;
  RETURN (SELECT row_to_json(p) FROM hr.rule_packs p WHERE id = new_id);
END;
$$;

CREATE FUNCTION hr.save_rule_pack(p_tenant UUID, p_pack UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pack hr.rule_packs;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_params JSONB := p_data->'params';
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO pack FROM hr.rule_packs WHERE id = p_pack AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Rule pack not found';
  END IF;
  IF length(v_name) = 0 OR length(v_name) > 80 THEN
    RAISE EXCEPTION 'Give the pack a name of up to 80 characters';
  END IF;
  IF coalesce(p_data->>'currency', pack.currency) !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Enter a three-letter currency code, like SAR';
  END IF;
  v_params := coalesce(v_params, pack.params);
  PERFORM hr.check_rule_params(pack.country, v_params);
  UPDATE hr.rule_packs SET name = v_name, currency = coalesce(p_data->>'currency', currency), params = v_params,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active),
      checked_on = CASE WHEN coalesce((p_data->>'checked')::boolean, false) THEN current_date ELSE checked_on END,
      checked_by = CASE WHEN coalesce((p_data->>'checked')::boolean, false) THEN auth.uid() ELSE checked_by END,
      updated_at = now()
    WHERE id = p_pack;
  RETURN (SELECT row_to_json(p) FROM hr.rule_packs p WHERE id = p_pack);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'Another pack already has that name';
END;
$$;

CREATE FUNCTION hr.delete_rule_pack(p_tenant UUID, p_pack UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF EXISTS (SELECT 1 FROM hr.payroll_profiles WHERE rule_pack_id = p_pack) THEN
    RAISE EXCEPTION 'People are still on this pack. Move them to another pack first, or turn it off.';
  END IF;
  DELETE FROM hr.rule_packs WHERE id = p_pack AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Rule pack not found';
  END IF;
END;
$$;

CREATE FUNCTION hr.save_payroll_profile(p_tenant UUID, p_employee UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_pack UUID := nullif(p_data->>'rule_pack_id', '')::uuid;
  v_iban TEXT := nullif(upper(regexp_replace(coalesce(p_data->>'iban', ''), '\s', '', 'g')), '');
  v_code TEXT := nullif(upper(btrim(coalesce(p_data->>'tax_code', ''))), '');
  num TEXT;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF v_pack IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.rule_packs WHERE id = v_pack AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Rule pack not found';
  END IF;
  IF v_iban IS NOT NULL AND v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{8,30}$' THEN
    RAISE EXCEPTION 'That IBAN doesn''t look right. It starts with two letters and two numbers, like SA03 8000 ...';
  END IF;
  IF v_code IS NOT NULL AND v_code !~ '^[SC]?([0-9]{1,5}[LMNT]|K[0-9]{1,5}|BR|D0|D1|NT|0T)(W1|M1|X)?$' THEN
    RAISE EXCEPTION 'Enter a UK tax code like 1257L, BR, D0, NT, 0T or K475';
  END IF;
  FOREACH num IN ARRAY ARRAY['basic_monthly', 'housing_allowance', 'transport_allowance', 'other_allowance', 'regular_deduction', 'extra_withholding'] LOOP
    IF nullif(p_data->>num, '') IS NOT NULL AND ((p_data->>num) !~ '^\d+(\.\d{1,2})?$' OR (p_data->>num)::numeric >= 1e9) THEN
      RAISE EXCEPTION 'Amounts must be zero or more, with up to 2 decimals';
    END IF;
  END LOOP;
  IF nullif(p_data->>'state_rate', '') IS NOT NULL AND ((p_data->>'state_rate') !~ '^\d+(\.\d{1,3})?$' OR (p_data->>'state_rate')::numeric > 20) THEN
    RAISE EXCEPTION 'State tax rate must be from 0 to 20 percent';
  END IF;
  IF coalesce(p_data->>'filing_status', 'single') NOT IN ('single', 'married') THEN
    RAISE EXCEPTION 'Choose single or married filing jointly';
  END IF;
  IF length(p_data->>'national_id') > 40 OR length(p_data->>'bank_name') > 80 OR length(p_data->>'bank_code') > 20
    OR length(p_data->>'regular_deduction_label') > 80 THEN
    RAISE EXCEPTION 'One of the details is too long';
  END IF;

  INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, is_national, gosi_new_law, basic_monthly,
      housing_allowance, transport_allowance, other_allowance, regular_deduction, regular_deduction_label, tax_code,
      filing_status, extra_withholding, state_rate, national_id, bank_name, bank_code, iban)
    VALUES (p_employee, p_tenant, v_pack, coalesce((p_data->>'is_national')::boolean, false),
      coalesce((p_data->>'gosi_new_law')::boolean, false), nullif(p_data->>'basic_monthly', '')::numeric,
      coalesce(nullif(p_data->>'housing_allowance', '')::numeric, 0), coalesce(nullif(p_data->>'transport_allowance', '')::numeric, 0),
      coalesce(nullif(p_data->>'other_allowance', '')::numeric, 0), coalesce(nullif(p_data->>'regular_deduction', '')::numeric, 0),
      nullif(btrim(p_data->>'regular_deduction_label'), ''), v_code, coalesce(nullif(p_data->>'filing_status', ''), 'single'),
      coalesce(nullif(p_data->>'extra_withholding', '')::numeric, 0), nullif(p_data->>'state_rate', '')::numeric,
      nullif(btrim(p_data->>'national_id'), ''), nullif(btrim(p_data->>'bank_name'), ''), nullif(upper(btrim(p_data->>'bank_code')), ''), v_iban)
    ON CONFLICT (employee_id) DO UPDATE SET rule_pack_id = EXCLUDED.rule_pack_id, is_national = EXCLUDED.is_national,
      gosi_new_law = EXCLUDED.gosi_new_law, basic_monthly = EXCLUDED.basic_monthly, housing_allowance = EXCLUDED.housing_allowance,
      transport_allowance = EXCLUDED.transport_allowance, other_allowance = EXCLUDED.other_allowance,
      regular_deduction = EXCLUDED.regular_deduction, regular_deduction_label = EXCLUDED.regular_deduction_label,
      tax_code = EXCLUDED.tax_code, filing_status = EXCLUDED.filing_status, extra_withholding = EXCLUDED.extra_withholding,
      state_rate = EXCLUDED.state_rate, national_id = EXCLUDED.national_id, bank_name = EXCLUDED.bank_name,
      bank_code = EXCLUDED.bank_code, iban = EXCLUDED.iban, updated_at = now();
  RETURN (SELECT row_to_json(f) FROM hr.payroll_profiles f WHERE employee_id = p_employee);
END;
$$;

CREATE FUNCTION hr.save_payroll_company(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_iban TEXT := nullif(upper(regexp_replace(coalesce(p_data->>'iban', ''), '\s', '', 'g')), '');
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF v_iban IS NOT NULL AND v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{8,30}$' THEN
    RAISE EXCEPTION 'That IBAN doesn''t look right. It starts with two letters and two numbers.';
  END IF;
  IF length(p_data->>'establishment_id') > 40 OR length(p_data->>'employer_reference') > 40 OR length(p_data->>'bank_code') > 20 THEN
    RAISE EXCEPTION 'One of the details is too long';
  END IF;
  INSERT INTO hr.payroll_company (tenant_id, establishment_id, employer_reference, bank_code, iban, gratuity_on)
    VALUES (p_tenant, nullif(btrim(p_data->>'establishment_id'), ''), nullif(btrim(p_data->>'employer_reference'), ''),
      nullif(upper(btrim(p_data->>'bank_code')), ''), v_iban, coalesce((p_data->>'gratuity_on')::boolean, true))
    ON CONFLICT (tenant_id) DO UPDATE SET establishment_id = EXCLUDED.establishment_id, employer_reference = EXCLUDED.employer_reference,
      bank_code = EXCLUDED.bank_code, iban = EXCLUDED.iban, gratuity_on = EXCLUDED.gratuity_on, updated_at = now();
  RETURN (SELECT row_to_json(c) FROM hr.payroll_company c WHERE tenant_id = p_tenant);
END;
$$;

-- What a person would be paid for a full month, without making a pay run
CREATE FUNCTION hr.preview_pay(p_tenant UUID, p_employee UUID, p_month DATE)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_start DATE := date_trunc('month', coalesce(p_month, current_date))::date;
  v_end DATE := (date_trunc('month', coalesce(p_month, current_date)) + interval '1 month - 1 day')::date;
  comp hr.compensation;
  r JSONB;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO comp FROM hr.compensation WHERE employee_id = p_employee AND tenant_id = p_tenant;
  r := hr.rule_calc(p_tenant, p_employee, v_start, v_end, coalesce(comp.pay_type, 'salary'),
    CASE WHEN comp.pay_type = 'hourly' THEN round(comp.hours_per_week * 52 / 12, 2) END, comp.amount, 0, 0);
  IF r IS NULL THEN
    RAISE EXCEPTION 'Put this person on a rule pack first';
  END IF;
  RETURN (r || jsonb_build_object('net', (r->>'gross')::numeric - (r->>'income_tax')::numeric
    - (r->>'employee_contributions')::numeric - (r->>'other_deductions')::numeric,
    'period_start', v_start, 'period_end', v_end))::json;
END;
$$;

-- The payslip breakdown. Same access as hr.payslip: payroll people, or the person once approved.
CREATE FUNCTION hr.payslip_detail(p_tenant UUID, p_line UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  line hr.pay_lines;
  run hr.pay_runs;
  person hr.employees;
  pack hr.rule_packs;
BEGIN
  SELECT * INTO line FROM hr.pay_lines WHERE id = p_line AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payslip not found';
  END IF;
  SELECT * INTO run FROM hr.pay_runs WHERE id = line.run_id;
  SELECT * INTO person FROM hr.employees WHERE id = line.employee_id;
  IF NOT hr.can_run_payroll(p_tenant) AND (person.user_id IS DISTINCT FROM auth.uid() OR run.status NOT IN ('approved', 'paid')) THEN
    RAISE EXCEPTION 'Payslip not found';
  END IF;
  SELECT p.* INTO pack FROM hr.payroll_profiles f JOIN hr.rule_packs p ON p.id = f.rule_pack_id WHERE f.employee_id = line.employee_id;
  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(json_build_object('kind', kind, 'code', code, 'label', label, 'amount', amount,
      'rate', rate, 'base', base) ORDER BY position) FROM hr.pay_line_items WHERE line_id = p_line), '[]'::json),
    'pack', CASE WHEN pack.id IS NOT NULL THEN json_build_object('name', pack.name, 'country', pack.country, 'currency', pack.currency) END,
    'gratuity', (SELECT json_build_object('owed_to_date', owed_to_date, 'accrual', accrual, 'years', years_of_service)
      FROM hr.gratuity_accruals WHERE run_id = run.id AND employee_id = line.employee_id),
    'national_id', CASE WHEN hr.can_run_payroll(p_tenant) OR person.user_id = auth.uid()
      THEN (SELECT national_id FROM hr.payroll_profiles WHERE employee_id = line.employee_id) END
  );
END;
$$;

-- Totals for the government portals and the bank, for an approved or paid run
CREATE FUNCTION hr.pay_run_files(p_tenant UUID, p_run UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  run hr.pay_runs;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  SELECT * INTO run FROM hr.pay_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run not found';
  END IF;
  RETURN json_build_object(
    'run', row_to_json(run),
    'company', (SELECT json_build_object('name', t.name, 'establishment_id', c.establishment_id, 'employer_reference', c.employer_reference,
        'bank_code', c.bank_code, 'iban', c.iban)
      FROM public.tenants t LEFT JOIN hr.payroll_company c ON c.tenant_id = t.id WHERE t.id = p_tenant),
    'currency', coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'USD'),
    'lines', coalesce((SELECT json_agg(json_build_object(
        'line_id', l.id, 'employee_id', e.id, 'employee_number', e.employee_number,
        'name', btrim(e.first_name || ' ' || e.last_name), 'country', p.country,
        'national_id', f.national_id, 'bank_name', f.bank_name, 'bank_code', f.bank_code, 'iban', f.iban,
        'basic', coalesce((SELECT sum(amount) FROM hr.pay_line_items i WHERE i.line_id = l.id AND i.code = 'basic'), l.base_pay),
        'housing', coalesce((SELECT sum(amount) FROM hr.pay_line_items i WHERE i.line_id = l.id AND i.code = 'housing'), 0),
        'gross', l.gross, 'deductions', l.income_tax + l.employee_contributions + l.other_deductions, 'net', l.net,
        'unpaid_days', l.unpaid_days, 'working_days', hr.working_days(p_tenant, run.period_start, run.period_end)
      ) ORDER BY e.employee_number)
      FROM hr.pay_lines l JOIN hr.employees e ON e.id = l.employee_id
      LEFT JOIN hr.payroll_profiles f ON f.employee_id = l.employee_id
      LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
      WHERE l.run_id = p_run), '[]'::json),
    'filing', coalesce((SELECT json_agg(json_build_object('country', x.country, 'kind', x.kind, 'code', x.code, 'label', x.label,
        'amount', x.amount, 'people', x.people) ORDER BY x.country, x.kind, x.label)
      FROM (SELECT coalesce(p.country, '') AS country, i.kind, i.code, min(i.label) AS label, sum(i.amount) AS amount,
          count(DISTINCT i.employee_id) AS people
        FROM hr.pay_line_items i
        LEFT JOIN hr.payroll_profiles f ON f.employee_id = i.employee_id
        LEFT JOIN hr.rule_packs p ON p.id = f.rule_pack_id
        WHERE i.run_id = p_run AND i.kind IN ('tax', 'employee', 'employer')
        GROUP BY 1, 2, 3) x), '[]'::json),
    'flat', (SELECT json_build_object('income_tax', coalesce(sum(l.income_tax), 0), 'employee', coalesce(sum(l.employee_contributions), 0),
        'employer', coalesce(sum(l.employer_contributions), 0), 'people', count(*))
      FROM hr.pay_lines l WHERE l.run_id = p_run AND NOT EXISTS (SELECT 1 FROM hr.pay_line_items i WHERE i.line_id = l.id)),
    'gratuity', (SELECT json_build_object('accrual', coalesce(sum(accrual), 0), 'owed_to_date', coalesce(sum(owed_to_date), 0), 'people', count(*))
      FROM hr.gratuity_accruals WHERE run_id = p_run)
  );
END;
$$;

-- =====================================================================================
-- 2. RECRUITMENT
-- =====================================================================================

CREATE TABLE hr.careers (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  slug TEXT NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]([a-z0-9-]{1,38})[a-z0-9]$'),
  is_on BOOLEAN NOT NULL DEFAULT true,
  intro TEXT CHECK (length(intro) <= 2000),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE hr.jobs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_number INT NOT NULL,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 120),
  department_id UUID REFERENCES hr.departments(id) ON DELETE SET NULL,
  location TEXT CHECK (length(location) <= 120),
  employment_type TEXT NOT NULL DEFAULT 'full_time' CHECK (employment_type IN ('full_time', 'part_time', 'contractor')),
  work_mode TEXT NOT NULL DEFAULT 'on_site' CHECK (work_mode IN ('on_site', 'hybrid', 'remote')),
  description TEXT CHECK (length(description) <= 10000),
  salary_text TEXT CHECK (length(salary_text) <= 120),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'open', 'closed')),
  hiring_manager_id UUID,
  openings INT NOT NULL DEFAULT 1 CHECK (openings BETWEEN 1 AND 500),
  opened_at TIMESTAMPTZ,
  closed_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, job_number)
);
CREATE INDEX idx_hr_jobs_tenant ON hr.jobs (tenant_id, status);
CREATE INDEX idx_hr_jobs_department ON hr.jobs (department_id);

CREATE TABLE hr.applicants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  job_id UUID NOT NULL REFERENCES hr.jobs(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL CHECK (length(full_name) BETWEEN 1 AND 200),
  email TEXT NOT NULL CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(email) <= 254),
  phone TEXT CHECK (length(phone) <= 40),
  cv_url TEXT CHECK (cv_url IS NULL OR (cv_url ~* '^https?://' AND length(cv_url) <= 500)),
  cv_path TEXT,
  cv_name TEXT,
  cover_note TEXT CHECK (length(cover_note) <= 4000),
  source TEXT NOT NULL DEFAULT 'careers' CHECK (source IN ('careers', 'added', 'referral')),
  stage TEXT NOT NULL DEFAULT 'applied' CHECK (stage IN ('applied', 'screening', 'interview', 'offer', 'hired', 'rejected')),
  stage_changed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  rejected_reason TEXT CHECK (length(rejected_reason) <= 500),
  employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  upload_token TEXT,
  upload_until TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_hr_applicants_email ON hr.applicants (job_id, lower(email));
CREATE INDEX idx_hr_applicants_tenant ON hr.applicants (tenant_id, stage);
CREATE INDEX idx_hr_applicants_employee ON hr.applicants (employee_id);

CREATE TABLE hr.applicant_notes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL REFERENCES hr.applicants(id) ON DELETE CASCADE,
  author_id UUID,
  body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 4000),
  is_system BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_hr_applicant_notes ON hr.applicant_notes (applicant_id, created_at);
CREATE INDEX idx_hr_applicant_notes_tenant ON hr.applicant_notes (tenant_id);

CREATE TABLE hr.interviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL REFERENCES hr.applicants(id) ON DELETE CASCADE,
  starts_at TIMESTAMPTZ NOT NULL,
  duration_minutes INT NOT NULL DEFAULT 45 CHECK (duration_minutes BETWEEN 10 AND 480),
  kind TEXT NOT NULL DEFAULT 'video' CHECK (kind IN ('video', 'phone', 'on_site')),
  location TEXT CHECK (length(location) <= 300),
  interviewer_ids UUID[] NOT NULL DEFAULT '{}',
  meeting_id UUID,
  status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'done', 'cancelled')),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_hr_interviews_applicant ON hr.interviews (applicant_id, starts_at);
CREATE INDEX idx_hr_interviews_tenant ON hr.interviews (tenant_id, starts_at);

CREATE TABLE hr.scorecards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL REFERENCES hr.applicants(id) ON DELETE CASCADE,
  interview_id UUID REFERENCES hr.interviews(id) ON DELETE SET NULL,
  author_id UUID NOT NULL,
  ratings JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(ratings) = 'object'),
  overall INT NOT NULL CHECK (overall BETWEEN 1 AND 5),
  recommendation TEXT NOT NULL CHECK (recommendation IN ('strong_yes', 'yes', 'no', 'strong_no')),
  notes TEXT CHECK (length(notes) <= 4000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_hr_scorecards ON hr.scorecards (applicant_id, author_id, coalesce(interview_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX idx_hr_scorecards_tenant ON hr.scorecards (tenant_id);
CREATE INDEX idx_hr_scorecards_interview ON hr.scorecards (interview_id);

CREATE TABLE hr.offer_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
  body TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 20000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE hr.offers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL REFERENCES hr.applicants(id) ON DELETE CASCADE,
  template_id UUID REFERENCES hr.offer_templates(id) ON DELETE SET NULL,
  pay_type TEXT NOT NULL DEFAULT 'salary' CHECK (pay_type IN ('salary', 'hourly')),
  pay_amount NUMERIC(14,2) NOT NULL CHECK (pay_amount >= 0),
  start_date DATE NOT NULL,
  body TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'accepted', 'declined', 'withdrawn')),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_at TIMESTAMPTZ
);
CREATE INDEX idx_hr_offers_applicant ON hr.offers (applicant_id);
CREATE INDEX idx_hr_offers_tenant ON hr.offers (tenant_id);

ALTER TABLE hr.careers ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.applicants ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.applicant_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.interviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.scorecards ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.offer_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.offers ENABLE ROW LEVEL SECURITY;
-- Members see jobs (to know what's open); people data is for owners and admins. Hiring managers
-- and interviewers work through the functions below, which check them one by one.
CREATE POLICY tenant_rows ON hr.careers FOR SELECT TO authenticated USING (hr.is_member(tenant_id));
CREATE POLICY tenant_rows ON hr.jobs FOR SELECT TO authenticated USING (hr.is_member(tenant_id));
CREATE POLICY tenant_rows ON hr.applicants FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON hr.applicant_notes FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON hr.interviews FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON hr.scorecards FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON hr.offer_templates FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON hr.offers FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
GRANT SELECT ON hr.careers, hr.jobs, hr.applicants, hr.applicant_notes, hr.interviews, hr.scorecards,
  hr.offer_templates, hr.offers TO authenticated;

-- Who may see a job's applicants: owners and admins, the job's hiring manager, and its interviewers
CREATE FUNCTION hr.can_see_job(p_tenant UUID, p_job UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT hr.is_manager(p_tenant) OR (hr.is_member(p_tenant) AND (
    EXISTS (SELECT 1 FROM hr.jobs WHERE id = p_job AND tenant_id = p_tenant AND hiring_manager_id = auth.uid())
    OR EXISTS (SELECT 1 FROM hr.interviews i JOIN hr.applicants a ON a.id = i.applicant_id
      WHERE a.job_id = p_job AND i.tenant_id = p_tenant AND auth.uid() = ANY (i.interviewer_ids))));
$$;

CREATE FUNCTION hr.require_job(p_tenant UUID, p_job UUID)
RETURNS hr.jobs
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  job hr.jobs;
BEGIN
  SELECT * INTO job FROM hr.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT hr.can_see_job(p_tenant, p_job) THEN
    RAISE EXCEPTION 'Job not found';
  END IF;
  RETURN job;
END;
$$;

CREATE FUNCTION hr.require_applicant(p_tenant UUID, p_applicant UUID)
RETURNS hr.applicants
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants;
BEGIN
  SELECT * INTO person FROM hr.applicants WHERE id = p_applicant AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT hr.can_see_job(p_tenant, person.job_id) THEN
    RAISE EXCEPTION 'Applicant not found';
  END IF;
  RETURN person;
END;
$$;

CREATE FUNCTION hr.require_recruiter(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only owners and admins can do that';
  END IF;
END;
$$;

CREATE FUNCTION hr.member_name(p_user UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(raw_user_meta_data->>'full_name'), ''), split_part(email, '@', 1)) FROM auth.users WHERE id = p_user;
$$;

CREATE FUNCTION hr.applicant_log(p_applicant hr.applicants, p_body TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO hr.applicant_notes (tenant_id, applicant_id, author_id, body, is_system)
    VALUES (p_applicant.tenant_id, p_applicant.id, auth.uid(), left(p_body, 4000), true);
$$;

-- Tell owners, admins and the hiring manager (never the person doing it)
CREATE FUNCTION hr.alert_recruiters(p_tenant UUID, p_job UUID, p_title TEXT, p_body TEXT, p_link TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT DISTINCT p_tenant, m.user_id, left(p_title, 200), left(p_body, 500), p_link, p_key
    FROM public.tenant_members m
    WHERE m.tenant_id = p_tenant AND m.user_id IS DISTINCT FROM auth.uid()
      AND (m.role IN ('owner', 'admin') OR m.user_id = (SELECT hiring_manager_id FROM hr.jobs WHERE id = p_job))
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

CREATE FUNCTION hr.recruiting(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN json_build_object(
    'is_manager', hr.is_manager(p_tenant),
    'careers', (SELECT row_to_json(c) FROM hr.careers c WHERE c.tenant_id = p_tenant),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'jobs', coalesce((SELECT json_agg(json_build_object('id', j.id, 'job_number', j.job_number, 'title', j.title,
        'department_id', j.department_id, 'department', d.name, 'location', j.location, 'employment_type', j.employment_type,
        'work_mode', j.work_mode, 'status', j.status, 'openings', j.openings, 'salary_text', j.salary_text,
        'description', j.description, 'hiring_manager_id', j.hiring_manager_id, 'hiring_manager', hr.member_name(j.hiring_manager_id),
        'opened_at', j.opened_at, 'closed_at', j.closed_at, 'created_at', j.created_at,
        'stages', (SELECT json_object_agg(stage, n) FROM (SELECT stage, count(*) AS n FROM hr.applicants WHERE job_id = j.id GROUP BY stage) s),
        'new_this_week', (SELECT count(*) FROM hr.applicants WHERE job_id = j.id AND created_at > now() - interval '7 days'))
        ORDER BY CASE j.status WHEN 'open' THEN 0 WHEN 'draft' THEN 1 ELSE 2 END, j.created_at DESC)
      FROM hr.jobs j LEFT JOIN hr.departments d ON d.id = j.department_id
      WHERE j.tenant_id = p_tenant AND hr.can_see_job(p_tenant, j.id)), '[]'::json),
    'upcoming', coalesce((SELECT json_agg(json_build_object('id', i.id, 'starts_at', i.starts_at, 'kind', i.kind,
        'applicant_id', a.id, 'applicant', a.full_name, 'job_id', j.id, 'job', j.title,
        'room_url', (SELECT room_url FROM scheduler.meetings WHERE id = i.meeting_id)) ORDER BY i.starts_at)
      FROM hr.interviews i JOIN hr.applicants a ON a.id = i.applicant_id JOIN hr.jobs j ON j.id = a.job_id
      WHERE i.tenant_id = p_tenant AND i.status = 'scheduled' AND i.starts_at > now() - interval '2 hours'
        AND i.starts_at < now() + interval '14 days' AND hr.can_see_job(p_tenant, j.id)), '[]'::json),
    'templates', CASE WHEN hr.is_manager(p_tenant) THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'body', body) ORDER BY name)
      FROM hr.offer_templates WHERE tenant_id = p_tenant), '[]'::json) END,
    'default_template', hr.default_offer_text()
  );
END;
$$;

CREATE FUNCTION hr.default_offer_text()
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT E'{{today}}\n\nDear {{candidate_name}},\n\nWe are delighted to offer you the role of {{job_title}} at {{company}}.\n\n'
    || E'Start date: {{start_date}}\nPay: {{pay}}\nWork type: {{employment_type}}\nLocation: {{location}}\nReporting to: {{hiring_manager}}\n\n'
    || E'This offer depends on the usual checks, including your right to work. Your full terms will be in your contract of employment.\n\n'
    || E'Please reply to let us know whether you accept. We look forward to working with you.\n\nKind regards,\n\n{{company}}';
$$;

CREATE FUNCTION hr.save_careers(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_slug TEXT := lower(btrim(coalesce(p_data->>'slug', '')));
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF v_slug !~ '^[a-z0-9]([a-z0-9-]{1,38})[a-z0-9]$' THEN
    RAISE EXCEPTION 'The web address can use 3 to 40 lowercase letters, numbers and dashes';
  END IF;
  IF length(p_data->>'intro') > 2000 THEN
    RAISE EXCEPTION 'Keep the introduction under 2,000 characters';
  END IF;
  INSERT INTO hr.careers (tenant_id, slug, is_on, intro)
    VALUES (p_tenant, v_slug, coalesce((p_data->>'is_on')::boolean, true), nullif(btrim(p_data->>'intro'), ''))
    ON CONFLICT (tenant_id) DO UPDATE SET slug = EXCLUDED.slug, is_on = EXCLUDED.is_on, intro = EXCLUDED.intro, updated_at = now();
  RETURN (SELECT row_to_json(c) FROM hr.careers c WHERE tenant_id = p_tenant);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'Another company already uses that web address';
END;
$$;

CREATE FUNCTION hr.save_job(p_tenant UUID, p_job UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row_id UUID := p_job;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_department UUID := nullif(p_data->>'department_id', '')::uuid;
  v_manager UUID := nullif(p_data->>'hiring_manager_id', '')::uuid;
  v_openings INT := coalesce(nullif(p_data->>'openings', '')::int, 1);
  next_number INT;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF length(v_title) = 0 OR length(v_title) > 120 THEN
    RAISE EXCEPTION 'Enter a job title of up to 120 characters';
  END IF;
  IF coalesce(p_data->>'employment_type', 'full_time') NOT IN ('full_time', 'part_time', 'contractor') THEN
    RAISE EXCEPTION 'Choose full time, part time or contractor';
  END IF;
  IF coalesce(p_data->>'work_mode', 'on_site') NOT IN ('on_site', 'hybrid', 'remote') THEN
    RAISE EXCEPTION 'Choose on site, hybrid or remote';
  END IF;
  IF v_openings NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Openings must be between 1 and 500';
  END IF;
  IF length(p_data->>'description') > 10000 OR length(p_data->>'location') > 120 OR length(p_data->>'salary_text') > 120 THEN
    RAISE EXCEPTION 'One of the fields is too long';
  END IF;
  IF v_department IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_department AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Department not found';
  END IF;
  IF v_manager IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_manager) THEN
    RAISE EXCEPTION 'The hiring manager must be in your team';
  END IF;
  IF row_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 66));
    SELECT coalesce(max(job_number), 0) + 1 INTO next_number FROM hr.jobs WHERE tenant_id = p_tenant;
    INSERT INTO hr.jobs (tenant_id, job_number, title, department_id, location, employment_type, work_mode, description,
        salary_text, hiring_manager_id, openings, created_by)
      VALUES (p_tenant, next_number, v_title, v_department, nullif(btrim(p_data->>'location'), ''),
        coalesce(nullif(p_data->>'employment_type', ''), 'full_time'), coalesce(nullif(p_data->>'work_mode', ''), 'on_site'),
        nullif(btrim(p_data->>'description'), ''), nullif(btrim(p_data->>'salary_text'), ''), v_manager, v_openings, auth.uid())
      RETURNING id INTO row_id;
  ELSE
    UPDATE hr.jobs SET title = v_title, department_id = v_department, location = nullif(btrim(p_data->>'location'), ''),
        employment_type = coalesce(nullif(p_data->>'employment_type', ''), 'full_time'),
        work_mode = coalesce(nullif(p_data->>'work_mode', ''), 'on_site'), description = nullif(btrim(p_data->>'description'), ''),
        salary_text = nullif(btrim(p_data->>'salary_text'), ''), hiring_manager_id = v_manager, openings = v_openings, updated_at = now()
      WHERE id = row_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Job not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(j) FROM hr.jobs j WHERE id = row_id);
END;
$$;

CREATE FUNCTION hr.set_job_status(p_tenant UUID, p_job UUID, p_status TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF p_status NOT IN ('draft', 'open', 'closed') THEN
    RAISE EXCEPTION 'Choose draft, open or closed';
  END IF;
  UPDATE hr.jobs SET status = p_status, updated_at = now(),
      opened_at = CASE WHEN p_status = 'open' THEN coalesce(opened_at, now()) ELSE opened_at END,
      closed_at = CASE WHEN p_status = 'closed' THEN now() ELSE NULL END
    WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Job not found';
  END IF;
  RETURN (SELECT row_to_json(j) FROM hr.jobs j WHERE id = p_job);
END;
$$;

CREATE FUNCTION hr.delete_job(p_tenant UUID, p_job UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF EXISTS (SELECT 1 FROM hr.applicants WHERE job_id = p_job) THEN
    RAISE EXCEPTION 'This job has applicants, so close it instead of deleting it';
  END IF;
  DELETE FROM hr.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Job not found';
  END IF;
END;
$$;

CREATE FUNCTION hr.applicant_card(p_applicant hr.applicants)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('id', p_applicant.id, 'full_name', p_applicant.full_name, 'email', p_applicant.email,
    'phone', p_applicant.phone, 'stage', p_applicant.stage, 'source', p_applicant.source, 'created_at', p_applicant.created_at,
    'stage_changed_at', p_applicant.stage_changed_at, 'has_cv', p_applicant.cv_path IS NOT NULL OR p_applicant.cv_url IS NOT NULL,
    'employee_id', p_applicant.employee_id,
    'score', (SELECT round(avg(overall), 1) FROM hr.scorecards WHERE applicant_id = p_applicant.id),
    'scorecards', (SELECT count(*) FROM hr.scorecards WHERE applicant_id = p_applicant.id),
    'next_interview', (SELECT min(starts_at) FROM hr.interviews WHERE applicant_id = p_applicant.id AND status = 'scheduled' AND starts_at > now()),
    'offer', (SELECT status FROM hr.offers WHERE applicant_id = p_applicant.id ORDER BY created_at DESC LIMIT 1));
$$;

CREATE FUNCTION hr.job_board(p_tenant UUID, p_job UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  job hr.jobs := hr.require_job(p_tenant, p_job);
BEGIN
  RETURN json_build_object(
    'job', (SELECT row_to_json(x) FROM (SELECT j.*, d.name AS department, hr.member_name(j.hiring_manager_id) AS hiring_manager
      FROM hr.jobs j LEFT JOIN hr.departments d ON d.id = j.department_id WHERE j.id = p_job) x),
    'applicants', coalesce((SELECT json_agg(hr.applicant_card(a) ORDER BY a.stage_changed_at DESC)
      FROM hr.applicants a WHERE a.job_id = p_job), '[]'::json),
    'is_manager', hr.is_manager(p_tenant),
    'careers_slug', (SELECT slug FROM hr.careers WHERE tenant_id = p_tenant AND is_on)
  );
END;
$$;

CREATE FUNCTION hr.applicant_detail(p_tenant UUID, p_applicant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
BEGIN
  RETURN json_build_object(
    'applicant', (hr.applicant_card(person)::jsonb || jsonb_build_object('cv_url', person.cv_url, 'cv_path', person.cv_path,
      'cv_name', person.cv_name, 'cover_note', person.cover_note, 'rejected_reason', person.rejected_reason, 'job_id', person.job_id))::json,
    'job', (SELECT json_build_object('id', id, 'title', title, 'employment_type', employment_type, 'department_id', department_id,
      'location', location, 'hiring_manager_id', hiring_manager_id) FROM hr.jobs WHERE id = person.job_id),
    'interviews', coalesce((SELECT json_agg(json_build_object('id', i.id, 'starts_at', i.starts_at, 'duration_minutes', i.duration_minutes,
        'kind', i.kind, 'location', i.location, 'status', i.status, 'interviewer_ids', i.interviewer_ids,
        'interviewers', (SELECT json_agg(hr.member_name(u)) FROM unnest(i.interviewer_ids) u),
        'room_url', (SELECT room_url FROM scheduler.meetings WHERE id = i.meeting_id)) ORDER BY i.starts_at)
      FROM hr.interviews i WHERE i.applicant_id = p_applicant), '[]'::json),
    'scorecards', coalesce((SELECT json_agg(json_build_object('id', s.id, 'interview_id', s.interview_id, 'author_id', s.author_id,
        'author', hr.member_name(s.author_id), 'ratings', s.ratings, 'overall', s.overall, 'recommendation', s.recommendation,
        'notes', s.notes, 'created_at', s.created_at, 'mine', s.author_id = auth.uid()) ORDER BY s.created_at)
      FROM hr.scorecards s WHERE s.applicant_id = p_applicant), '[]'::json),
    'offers', CASE WHEN hr.is_manager(p_tenant) THEN coalesce((SELECT json_agg(row_to_json(o) ORDER BY o.created_at DESC)
      FROM hr.offers o WHERE o.applicant_id = p_applicant), '[]'::json) ELSE '[]'::json END,
    'notes', coalesce((SELECT json_agg(json_build_object('id', n.id, 'body', n.body, 'is_system', n.is_system,
        'author', hr.member_name(n.author_id), 'created_at', n.created_at) ORDER BY n.created_at DESC)
      FROM hr.applicant_notes n WHERE n.applicant_id = p_applicant), '[]'::json),
    'is_manager', hr.is_manager(p_tenant)
  );
END;
$$;

CREATE FUNCTION hr.add_applicant(p_tenant UUID, p_job UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants;
  v_email TEXT := lower(btrim(coalesce(p_data->>'email', '')));
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  PERFORM hr.require_job(p_tenant, p_job);
  IF length(btrim(coalesce(p_data->>'full_name', ''))) = 0 THEN
    RAISE EXCEPTION 'Enter their name';
  END IF;
  IF v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF nullif(p_data->>'cv_url', '') IS NOT NULL AND (p_data->>'cv_url') !~* '^https?://' THEN
    RAISE EXCEPTION 'The CV link must start with https://';
  END IF;
  INSERT INTO hr.applicants (tenant_id, job_id, full_name, email, phone, cv_url, cover_note, source, created_by)
    VALUES (p_tenant, p_job, left(btrim(p_data->>'full_name'), 200), v_email, nullif(btrim(p_data->>'phone'), ''),
      nullif(btrim(p_data->>'cv_url'), ''), nullif(btrim(p_data->>'cover_note'), ''),
      CASE WHEN p_data->>'source' = 'referral' THEN 'referral' ELSE 'added' END, auth.uid())
    RETURNING * INTO person;
  PERFORM hr.applicant_log(person, 'Added by ' || coalesce(hr.member_name(auth.uid()), 'a team member'));
  RETURN hr.applicant_card(person);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'Someone with that email has already applied for this job';
  WHEN check_violation THEN
    RAISE EXCEPTION 'One of the details is too long or not valid';
END;
$$;

CREATE FUNCTION hr.stage_word(p_stage TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_stage WHEN 'applied' THEN 'Applied' WHEN 'screening' THEN 'Screening' WHEN 'interview' THEN 'Interview'
    WHEN 'offer' THEN 'Offer' WHEN 'hired' THEN 'Hired' WHEN 'rejected' THEN 'Not moving forward' ELSE p_stage END;
$$;

CREATE FUNCTION hr.move_applicant(p_tenant UUID, p_applicant UUID, p_stage TEXT, p_note TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
BEGIN
  IF p_stage NOT IN ('applied', 'screening', 'interview', 'offer', 'rejected') THEN
    RAISE EXCEPTION 'Use Hire to move someone to Hired';
  END IF;
  IF person.stage = 'hired' THEN
    RAISE EXCEPTION 'This person has been hired already';
  END IF;
  IF p_stage IN ('offer', 'rejected') AND NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only owners and admins can make offers or turn people down';
  END IF;
  IF length(p_note) > 500 THEN
    RAISE EXCEPTION 'Keep the reason under 500 characters';
  END IF;
  IF person.stage = p_stage THEN
    RETURN hr.applicant_card(person);
  END IF;
  UPDATE hr.applicants SET stage = p_stage, stage_changed_at = now(),
      rejected_reason = CASE WHEN p_stage = 'rejected' THEN nullif(btrim(p_note), '') END
    WHERE id = p_applicant RETURNING * INTO person;
  PERFORM hr.applicant_log(person, 'Moved to ' || hr.stage_word(p_stage)
    || CASE WHEN nullif(btrim(p_note), '') IS NOT NULL THEN ': ' || btrim(p_note) ELSE '' END);
  RETURN hr.applicant_card(person);
END;
$$;

CREATE FUNCTION hr.add_applicant_note(p_tenant UUID, p_applicant UUID, p_body TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
BEGIN
  IF length(btrim(coalesce(p_body, ''))) = 0 OR length(p_body) > 4000 THEN
    RAISE EXCEPTION 'Write a note of up to 4,000 characters';
  END IF;
  INSERT INTO hr.applicant_notes (tenant_id, applicant_id, author_id, body) VALUES (p_tenant, person.id, auth.uid(), btrim(p_body));
END;
$$;

CREATE FUNCTION hr.schedule_interview(p_tenant UUID, p_applicant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
  job hr.jobs;
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'video');
  v_minutes INT := coalesce(nullif(p_data->>'duration_minutes', '')::int, 45);
  v_starts TIMESTAMPTZ;
  v_people UUID[];
  v_meeting UUID;
  v_meeting_json JSONB;
  v_id UUID;
  v_problem TEXT;
  zone TEXT := scheduler.tz(p_tenant);
BEGIN
  IF NOT hr.is_manager(p_tenant) AND NOT EXISTS (SELECT 1 FROM hr.jobs WHERE id = person.job_id AND hiring_manager_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only owners, admins and the hiring manager can book interviews';
  END IF;
  SELECT * INTO job FROM hr.jobs WHERE id = person.job_id;
  IF v_kind NOT IN ('video', 'phone', 'on_site') THEN
    RAISE EXCEPTION 'Choose video, phone or in person';
  END IF;
  IF v_minutes NOT BETWEEN 10 AND 480 THEN
    RAISE EXCEPTION 'Interviews last between 10 minutes and 8 hours';
  END IF;
  IF coalesce(p_data->>'date', '') !~ '^\d{4}-\d{2}-\d{2}$' OR coalesce(p_data->>'time', '') !~ '^\d{2}:\d{2}$' THEN
    RAISE EXCEPTION 'Choose a date and time';
  END IF;
  v_starts := ((p_data->>'date') || ' ' || (p_data->>'time'))::timestamp AT TIME ZONE zone;
  IF v_starts < now() - interval '1 day' THEN
    RAISE EXCEPTION 'Choose a time that hasn''t passed';
  END IF;
  SELECT coalesce(array_agg(DISTINCT m.user_id), '{}') INTO v_people
    FROM jsonb_array_elements_text(coalesce(p_data->'interviewer_ids', '[]'::jsonb)) x
    JOIN public.tenant_members m ON m.tenant_id = p_tenant AND m.user_id::text = x;
  IF length(p_data->>'location') > 300 THEN
    RAISE EXCEPTION 'Keep the place or phone number under 300 characters';
  END IF;

  -- A video interview gets a Scheduler meeting with its own room link, when Scheduler allows it
  IF v_kind = 'video' THEN
    BEGIN
      v_meeting_json := scheduler.create_meeting(p_tenant, jsonb_build_object(
        'title', left('Interview: ' || person.full_name || ' for ' || job.title, 200),
        'date', p_data->>'date', 'time', p_data->>'time', 'duration_minutes', v_minutes,
        'notes', 'Interview booked from Recruitment'))::jsonb;
      v_meeting := (v_meeting_json->>'id')::uuid;
    EXCEPTION WHEN OTHERS THEN
      v_meeting := NULL;
      v_problem := SQLERRM;
    END;
  END IF;

  INSERT INTO hr.interviews (tenant_id, applicant_id, starts_at, duration_minutes, kind, location, interviewer_ids, meeting_id, created_by)
    VALUES (p_tenant, person.id, v_starts, v_minutes, v_kind, nullif(btrim(p_data->>'location'), ''), v_people, v_meeting, auth.uid())
    RETURNING id INTO v_id;
  IF person.stage IN ('applied', 'screening') THEN
    UPDATE hr.applicants SET stage = 'interview', stage_changed_at = now() WHERE id = person.id RETURNING * INTO person;
  END IF;
  PERFORM hr.applicant_log(person, 'Interview booked for ' || to_char(v_starts AT TIME ZONE zone, 'FMDD Mon YYYY HH24:MI') || ' (' || zone || ')');
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT p_tenant, u, left('Interview with ' || person.full_name, 200),
      left(job.title || ', ' || to_char(v_starts AT TIME ZONE zone, 'FMDD Mon HH24:MI'), 500),
      '/saas/hr/recruitment/' || job.id || '?applicant=' || person.id, 'interview:' || v_id
    FROM unnest(v_people) u WHERE u IS DISTINCT FROM auth.uid()
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  RETURN json_build_object('id', v_id, 'meeting_id', v_meeting,
    'room_url', (SELECT room_url FROM scheduler.meetings WHERE id = v_meeting), 'meeting_problem', v_problem);
END;
$$;

CREATE FUNCTION hr.set_interview_status(p_tenant UUID, p_interview UUID, p_status TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  meeting UUID;
  person hr.applicants;
BEGIN
  SELECT a.* INTO person FROM hr.interviews i JOIN hr.applicants a ON a.id = i.applicant_id WHERE i.id = p_interview AND i.tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Interview not found';
  END IF;
  PERFORM hr.require_applicant(p_tenant, person.id);
  IF p_status NOT IN ('scheduled', 'done', 'cancelled') THEN
    RAISE EXCEPTION 'Choose scheduled, done or cancelled';
  END IF;
  UPDATE hr.interviews SET status = p_status WHERE id = p_interview RETURNING meeting_id INTO meeting;
  IF p_status = 'cancelled' AND meeting IS NOT NULL THEN
    UPDATE scheduler.meetings SET status = 'cancelled' WHERE id = meeting AND tenant_id = p_tenant AND status <> 'cancelled';
  END IF;
  IF p_status = 'cancelled' THEN
    PERFORM hr.applicant_log(person, 'Interview cancelled');
  END IF;
END;
$$;

CREATE FUNCTION hr.save_scorecard(p_tenant UUID, p_applicant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
  v_interview UUID := nullif(p_data->>'interview_id', '')::uuid;
  v_overall INT := nullif(p_data->>'overall', '')::int;
  v_ratings JSONB := coalesce(p_data->'ratings', '{}'::jsonb);
  r RECORD;
BEGIN
  IF v_interview IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.interviews WHERE id = v_interview AND applicant_id = person.id) THEN
    RAISE EXCEPTION 'Interview not found';
  END IF;
  IF v_overall IS NULL OR v_overall NOT BETWEEN 1 AND 5 THEN
    RAISE EXCEPTION 'Give an overall rating from 1 to 5';
  END IF;
  IF coalesce(p_data->>'recommendation', '') NOT IN ('strong_yes', 'yes', 'no', 'strong_no') THEN
    RAISE EXCEPTION 'Choose whether you would hire them';
  END IF;
  IF jsonb_typeof(v_ratings) <> 'object' THEN
    RAISE EXCEPTION 'Ratings are missing';
  END IF;
  FOR r IN SELECT key, value FROM jsonb_each(v_ratings) LOOP
    IF length(r.key) > 60 OR jsonb_typeof(r.value) <> 'number' OR (r.value::text)::int NOT BETWEEN 1 AND 5 THEN
      RAISE EXCEPTION 'Each rating must be from 1 to 5';
    END IF;
  END LOOP;
  IF length(p_data->>'notes') > 4000 THEN
    RAISE EXCEPTION 'Keep notes under 4,000 characters';
  END IF;
  INSERT INTO hr.scorecards (tenant_id, applicant_id, interview_id, author_id, ratings, overall, recommendation, notes)
    VALUES (p_tenant, person.id, v_interview, auth.uid(), v_ratings, v_overall, p_data->>'recommendation', nullif(btrim(p_data->>'notes'), ''))
    ON CONFLICT (applicant_id, author_id, coalesce(interview_id, '00000000-0000-0000-0000-000000000000'::uuid))
    DO UPDATE SET ratings = EXCLUDED.ratings, overall = EXCLUDED.overall, recommendation = EXCLUDED.recommendation,
      notes = EXCLUDED.notes, updated_at = now();
END;
$$;

CREATE FUNCTION hr.save_offer_template(p_tenant UUID, p_template UUID, p_name TEXT, p_body TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row_id UUID := p_template;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF length(btrim(coalesce(p_name, ''))) = 0 OR length(p_name) > 80 THEN
    RAISE EXCEPTION 'Give the template a name of up to 80 characters';
  END IF;
  IF length(btrim(coalesce(p_body, ''))) = 0 OR length(p_body) > 20000 THEN
    RAISE EXCEPTION 'Write the letter, up to 20,000 characters';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO hr.offer_templates (tenant_id, name, body) VALUES (p_tenant, btrim(p_name), p_body) RETURNING id INTO row_id;
  ELSE
    UPDATE hr.offer_templates SET name = btrim(p_name), body = p_body WHERE id = row_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Template not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(t) FROM hr.offer_templates t WHERE id = row_id);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'Another template already has that name';
END;
$$;

CREATE FUNCTION hr.delete_offer_template(p_tenant UUID, p_template UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  DELETE FROM hr.offer_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Template not found';
  END IF;
END;
$$;

-- Fill a letter's {{placeholders}}
CREATE FUNCTION hr.fill_letter(p_body TEXT, p_values JSONB)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  out_text TEXT := p_body;
  v RECORD;
BEGIN
  FOR v IN SELECT key, value FROM jsonb_each_text(p_values) LOOP
    out_text := replace(out_text, '{{' || v.key || '}}', coalesce(v.value, ''));
  END LOOP;
  RETURN out_text;
END;
$$;

CREATE FUNCTION hr.make_offer(p_tenant UUID, p_applicant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
  job hr.jobs;
  v_template UUID := nullif(p_data->>'template_id', '')::uuid;
  v_body TEXT;
  v_type TEXT := coalesce(nullif(p_data->>'pay_type', ''), 'salary');
  v_amount NUMERIC := nullif(p_data->>'pay_amount', '')::numeric;
  v_start DATE := nullif(p_data->>'start_date', '')::date;
  v_currency TEXT := coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'USD');
  v_id UUID;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  SELECT * INTO job FROM hr.jobs WHERE id = person.job_id;
  IF person.stage IN ('hired', 'rejected') THEN
    RAISE EXCEPTION 'This person is % already', lower(hr.stage_word(person.stage));
  END IF;
  IF v_type NOT IN ('salary', 'hourly') THEN
    RAISE EXCEPTION 'Choose salary or hourly pay';
  END IF;
  IF v_amount IS NULL OR v_amount <= 0 OR v_amount >= 1e10 THEN
    RAISE EXCEPTION 'Enter the pay you are offering';
  END IF;
  IF v_start IS NULL THEN
    RAISE EXCEPTION 'Choose a start date';
  END IF;
  IF v_template IS NOT NULL THEN
    SELECT body INTO v_body FROM hr.offer_templates WHERE id = v_template AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Template not found';
    END IF;
  ELSE
    v_body := hr.default_offer_text();
  END IF;
  v_body := hr.fill_letter(v_body, jsonb_build_object(
    'today', to_char(current_date, 'FMDD FMMonth YYYY'),
    'candidate_name', person.full_name,
    'job_title', job.title,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'start_date', to_char(v_start, 'FMDD FMMonth YYYY'),
    'pay', v_currency || ' ' || to_char(v_amount, 'FM999,999,999,990.00') || CASE v_type WHEN 'hourly' THEN ' an hour' ELSE ' a year' END,
    'employment_type', CASE job.employment_type WHEN 'part_time' THEN 'Part time' WHEN 'contractor' THEN 'Contractor' ELSE 'Full time' END,
    'location', coalesce(job.location, CASE job.work_mode WHEN 'remote' THEN 'Remote' ELSE 'To be confirmed' END),
    'department', coalesce((SELECT name FROM hr.departments WHERE id = job.department_id), ''),
    'hiring_manager', coalesce(hr.member_name(job.hiring_manager_id), 'your manager')));
  IF nullif(btrim(p_data->>'body'), '') IS NOT NULL THEN
    v_body := p_data->>'body';   -- edited before saving
  END IF;
  IF length(v_body) > 20000 THEN
    RAISE EXCEPTION 'The letter is too long';
  END IF;
  UPDATE hr.offers SET status = 'withdrawn', decided_at = now() WHERE applicant_id = person.id AND status IN ('draft', 'sent');
  INSERT INTO hr.offers (tenant_id, applicant_id, template_id, pay_type, pay_amount, start_date, body, created_by)
    VALUES (p_tenant, person.id, v_template, v_type, round(v_amount, 2), v_start, v_body, auth.uid())
    RETURNING id INTO v_id;
  IF person.stage <> 'offer' THEN
    UPDATE hr.applicants SET stage = 'offer', stage_changed_at = now() WHERE id = person.id RETURNING * INTO person;
  END IF;
  PERFORM hr.applicant_log(person, 'Offer letter written');
  RETURN (SELECT row_to_json(o) FROM hr.offers o WHERE id = v_id);
END;
$$;

CREATE FUNCTION hr.set_offer_status(p_tenant UUID, p_offer UUID, p_status TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  offer hr.offers;
  person hr.applicants;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF p_status NOT IN ('sent', 'accepted', 'declined', 'withdrawn') THEN
    RAISE EXCEPTION 'Choose sent, accepted, declined or withdrawn';
  END IF;
  SELECT * INTO offer FROM hr.offers WHERE id = p_offer AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Offer not found';
  END IF;
  IF offer.status IN ('accepted', 'declined', 'withdrawn') AND p_status <> offer.status THEN
    RAISE EXCEPTION 'This offer was % already', offer.status;
  END IF;
  UPDATE hr.offers SET status = p_status, decided_at = CASE WHEN p_status <> 'sent' THEN now() END WHERE id = p_offer;
  SELECT * INTO person FROM hr.applicants WHERE id = offer.applicant_id;
  PERFORM hr.applicant_log(person, 'Offer ' || CASE p_status WHEN 'sent' THEN 'marked as sent' ELSE p_status END);
  RETURN (SELECT row_to_json(o) FROM hr.offers o WHERE id = p_offer);
END;
$$;

-- Hire: makes the HR employee (through hr.save_employee, so all its checks apply)
CREATE FUNCTION hr.hire_applicant(p_tenant UUID, p_applicant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
  job hr.jobs;
  offer hr.offers;
  employee JSON;
  v_first TEXT;
  v_last TEXT;
  hired INT;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF person.stage = 'hired' THEN
    RAISE EXCEPTION 'This person has been hired already';
  END IF;
  SELECT * INTO job FROM hr.jobs WHERE id = person.job_id;
  SELECT * INTO offer FROM hr.offers WHERE applicant_id = person.id AND status IN ('accepted', 'sent', 'draft') ORDER BY created_at DESC LIMIT 1;
  v_first := split_part(btrim(person.full_name), ' ', 1);
  v_last := btrim(substr(btrim(person.full_name), length(v_first) + 1));
  employee := hr.save_employee(p_tenant, NULL, jsonb_build_object(
    'first_name', coalesce(nullif(p_data->>'first_name', ''), v_first),
    'last_name', coalesce(nullif(p_data->>'last_name', ''), v_last),
    'email', person.email, 'phone', person.phone,
    'job_title', coalesce(nullif(p_data->>'job_title', ''), job.title),
    'department_id', coalesce(nullif(p_data->>'department_id', ''), job.department_id::text),
    'manager_id', nullif(p_data->>'manager_id', ''),
    'employment_type', job.employment_type,
    'start_date', coalesce(nullif(p_data->>'start_date', ''), offer.start_date::text),
    'pay_type', coalesce(nullif(p_data->>'pay_type', ''), offer.pay_type, 'salary'),
    'pay_amount', coalesce(nullif(p_data->>'pay_amount', ''), offer.pay_amount::text, '0'),
    'notes', 'Hired through Recruitment for ' || job.title));
  UPDATE hr.applicants SET stage = 'hired', stage_changed_at = now(), employee_id = (employee->>'id')::uuid
    WHERE id = person.id RETURNING * INTO person;
  IF offer.id IS NOT NULL AND offer.status <> 'accepted' THEN
    UPDATE hr.offers SET status = 'accepted', decided_at = now() WHERE id = offer.id;
  END IF;
  PERFORM hr.applicant_log(person, 'Hired. Employee record created.');
  -- Close the job when every opening is filled
  SELECT count(*) INTO hired FROM hr.applicants WHERE job_id = job.id AND stage = 'hired';
  IF hired >= job.openings AND job.status = 'open' THEN
    UPDATE hr.jobs SET status = 'closed', closed_at = now(), updated_at = now() WHERE id = job.id;
  END IF;
  RETURN json_build_object('employee', employee, 'job_closed', hired >= job.openings AND job.status = 'open');
END;
$$;

-- CV files: careers/<tenant>/<applicant>/<token>-<name> in the private hr-documents bucket
CREATE FUNCTION hr.can_read_cv_file(p_name TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  folders TEXT[] := storage.foldername(p_name);
  v_tenant UUID;
  v_applicant UUID;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR folders[1] <> 'careers' THEN
    RETURN false;
  END IF;
  v_tenant := hr.uuid_or_null(folders[2]);
  v_applicant := hr.uuid_or_null(folders[3]);
  RETURN EXISTS (SELECT 1 FROM hr.applicants a WHERE a.id = v_applicant AND a.tenant_id = v_tenant
    AND a.cv_path = p_name AND hr.can_see_job(v_tenant, a.job_id));
END;
$$;

-- =====================================================================================
-- 2b. The public careers page (workforce schema is the one open to visitors)
-- =====================================================================================

CREATE FUNCTION workforce.careers_page(p_slug TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c hr.careers;
BEGIN
  SELECT * INTO c FROM hr.careers WHERE slug = lower(p_slug) AND is_on;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = c.tenant_id AND is_active) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = c.tenant_id),
    'intro', c.intro,
    'jobs', coalesce((SELECT json_agg(json_build_object('id', j.id, 'title', j.title, 'department', d.name, 'location', j.location,
        'employment_type', j.employment_type, 'work_mode', j.work_mode, 'salary_text', j.salary_text, 'opened_at', j.opened_at)
        ORDER BY j.opened_at DESC NULLS LAST)
      FROM hr.jobs j LEFT JOIN hr.departments d ON d.id = j.department_id
      WHERE j.tenant_id = c.tenant_id AND j.status = 'open'), '[]'::json));
END;
$$;

CREATE FUNCTION workforce.careers_job(p_slug TEXT, p_job UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c hr.careers;
BEGIN
  SELECT * INTO c FROM hr.careers WHERE slug = lower(p_slug) AND is_on;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN (SELECT json_build_object('company', (SELECT name FROM public.tenants WHERE id = c.tenant_id),
      'id', j.id, 'title', j.title, 'department', d.name, 'location', j.location, 'employment_type', j.employment_type,
      'work_mode', j.work_mode, 'salary_text', j.salary_text, 'description', j.description, 'opened_at', j.opened_at)
    FROM hr.jobs j LEFT JOIN hr.departments d ON d.id = j.department_id
    WHERE j.id = p_job AND j.tenant_id = c.tenant_id AND j.status = 'open');
END;
$$;

CREATE FUNCTION workforce.careers_apply(p_slug TEXT, p_job UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c hr.careers;
  job hr.jobs;
  person hr.applicants;
  v_email TEXT := lower(btrim(coalesce(p_data->>'email', '')));
  v_name TEXT := btrim(coalesce(p_data->>'full_name', ''));
  v_token TEXT := replace(gen_random_uuid()::text, '-', '');
BEGIN
  SELECT * INTO c FROM hr.careers WHERE slug = lower(p_slug) AND is_on;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This job is not taking applications';
  END IF;
  SELECT * INTO job FROM hr.jobs WHERE id = p_job AND tenant_id = c.tenant_id AND status = 'open';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This job is not taking applications';
  END IF;
  -- The hidden field only robots fill in
  IF nullif(p_data->>'website', '') IS NOT NULL THEN
    RAISE EXCEPTION 'Something went wrong. Please try again.';
  END IF;
  IF length(v_name) = 0 OR length(v_name) > 200 THEN
    RAISE EXCEPTION 'Enter your name';
  END IF;
  IF v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254 THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF length(p_data->>'phone') > 40 OR length(p_data->>'cover_note') > 4000 THEN
    RAISE EXCEPTION 'One of your answers is too long';
  END IF;
  IF nullif(btrim(p_data->>'cv_url'), '') IS NOT NULL AND ((p_data->>'cv_url') !~* '^https?://' OR length(p_data->>'cv_url') > 500) THEN
    RAISE EXCEPTION 'Your CV link must start with https://';
  END IF;
  -- At most 30 applications a job an hour, and 300 a company a day
  IF (SELECT count(*) FROM hr.applicants WHERE job_id = job.id AND created_at > now() - interval '1 hour' AND source = 'careers') >= 30
    OR (SELECT count(*) FROM hr.applicants WHERE tenant_id = c.tenant_id AND created_at > now() - interval '1 day' AND source = 'careers') >= 300 THEN
    RAISE EXCEPTION 'Lots of people are applying right now. Please try again in an hour.';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.applicants WHERE job_id = job.id AND lower(email) = v_email) THEN
    RAISE EXCEPTION 'You have already applied for this job. We will be in touch.';
  END IF;
  INSERT INTO hr.applicants (tenant_id, job_id, full_name, email, phone, cv_url, cover_note, source, upload_token, upload_until)
    VALUES (c.tenant_id, job.id, v_name, v_email, nullif(btrim(p_data->>'phone'), ''), nullif(btrim(p_data->>'cv_url'), ''),
      nullif(btrim(p_data->>'cover_note'), ''), 'careers', v_token, now() + interval '30 minutes')
    RETURNING * INTO person;
  INSERT INTO hr.applicant_notes (tenant_id, applicant_id, body, is_system) VALUES (c.tenant_id, person.id, 'Applied on the careers page', true);
  PERFORM hr.alert_recruiters(c.tenant_id, job.id, 'New applicant for ' || job.title, person.full_name || ' applied on your careers page',
    '/saas/hr/recruitment/' || job.id || '?applicant=' || person.id, 'applicant:' || person.id);
  RETURN json_build_object('applicant', person.id, 'tenant', c.tenant_id, 'upload_token', v_token);
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'You have already applied for this job. We will be in touch.';
END;
$$;

-- Lets the person who just applied upload one CV, for 30 minutes
CREATE FUNCTION workforce.can_upload_cv(p_name TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  folders TEXT[] := storage.foldername(p_name);
  v_tenant UUID;
  v_applicant UUID;
  file_part TEXT := regexp_replace(p_name, '^.*/', '');
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR folders[1] <> 'careers' THEN
    RETURN false;
  END IF;
  v_tenant := hr.uuid_or_null(folders[2]);
  v_applicant := hr.uuid_or_null(folders[3]);
  RETURN EXISTS (SELECT 1 FROM hr.applicants a WHERE a.id = v_applicant AND a.tenant_id = v_tenant
      AND a.upload_token IS NOT NULL AND a.upload_until > now() AND a.cv_path IS NULL
      AND split_part(file_part, '-', 1) = a.upload_token)
    AND NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'hr-documents'
      AND o.name LIKE 'careers/' || v_tenant || '/' || v_applicant || '/%');
END;
$$;

CREATE FUNCTION workforce.careers_attach_cv(p_applicant UUID, p_token TEXT, p_path TEXT, p_name TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  person hr.applicants;
BEGIN
  SELECT * INTO person FROM hr.applicants WHERE id = p_applicant AND upload_token = p_token AND upload_until > now() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The upload link has expired. Your application was still sent.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'hr-documents' AND name = p_path
      AND name LIKE 'careers/' || person.tenant_id || '/' || person.id || '/' || p_token || '-%') THEN
    RAISE EXCEPTION 'We could not find your file. Your application was still sent.';
  END IF;
  UPDATE hr.applicants SET cv_path = p_path, cv_name = left(coalesce(nullif(btrim(p_name), ''), 'CV'), 200),
      upload_token = NULL, upload_until = NULL
    WHERE id = person.id;
END;
$$;

CREATE POLICY hr_careers_cv_upload ON storage.objects FOR INSERT TO anon, authenticated
  WITH CHECK (bucket_id = 'hr-documents' AND workforce.can_upload_cv(name));
CREATE POLICY hr_careers_cv_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'hr-documents' AND hr.can_read_cv_file(name));

-- =====================================================================================
-- 3. LEARNING
-- =====================================================================================

CREATE TABLE learning.courses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 160),
  summary TEXT CHECK (length(summary) <= 2000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'published', 'archived')),
  is_required BOOLEAN NOT NULL DEFAULT false,
  pass_mark INT CHECK (pass_mark IS NULL OR pass_mark BETWEEN 1 AND 100),
  valid_months INT CHECK (valid_months IS NULL OR valid_months BETWEEN 1 AND 120),
  renew_days_before INT NOT NULL DEFAULT 30 CHECK (renew_days_before BETWEEN 1 AND 180),
  default_due_days INT NOT NULL DEFAULT 14 CHECK (default_due_days BETWEEN 1 AND 365),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_learning_courses_tenant ON learning.courses (tenant_id, status);

CREATE TABLE learning.lessons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  course_id UUID NOT NULL REFERENCES learning.courses(id) ON DELETE CASCADE,
  position INT NOT NULL,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 160),
  body TEXT CHECK (length(body) <= 50000),
  video_url TEXT CHECK (video_url IS NULL OR (video_url ~* '^https://' AND length(video_url) <= 500)),
  minutes INT CHECK (minutes IS NULL OR minutes BETWEEN 1 AND 600)
);
CREATE INDEX idx_learning_lessons_course ON learning.lessons (course_id, position);
CREATE INDEX idx_learning_lessons_tenant ON learning.lessons (tenant_id);

CREATE TABLE learning.questions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  course_id UUID NOT NULL REFERENCES learning.courses(id) ON DELETE CASCADE,
  position INT NOT NULL,
  prompt TEXT NOT NULL CHECK (length(prompt) BETWEEN 1 AND 1000),
  options JSONB NOT NULL CHECK (jsonb_typeof(options) = 'array' AND jsonb_array_length(options) BETWEEN 2 AND 6),
  answer INT NOT NULL CHECK (answer >= 0)
);
CREATE INDEX idx_learning_questions_course ON learning.questions (course_id, position);
CREATE INDEX idx_learning_questions_tenant ON learning.questions (tenant_id);

CREATE TABLE learning.certificates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  course_id UUID NOT NULL REFERENCES learning.courses(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  assignment_id UUID,
  number TEXT NOT NULL,
  issued_on DATE NOT NULL,
  expires_on DATE,
  score INT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX idx_learning_certificates_employee ON learning.certificates (employee_id, course_id, issued_on DESC);
CREATE INDEX idx_learning_certificates_course ON learning.certificates (course_id);

CREATE TABLE learning.assignments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  course_id UUID NOT NULL REFERENCES learning.courses(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  department_id UUID REFERENCES hr.departments(id) ON DELETE SET NULL,
  due_date DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'assigned' CHECK (status IN ('assigned', 'completed', 'cancelled')),
  renews_certificate_id UUID REFERENCES learning.certificates(id) ON DELETE SET NULL,
  assigned_by UUID,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  completed_how TEXT CHECK (completed_how IN ('online', 'recorded'))
);
CREATE UNIQUE INDEX uq_learning_open_assignment ON learning.assignments (course_id, employee_id) WHERE status = 'assigned';
CREATE INDEX idx_learning_assignments_tenant ON learning.assignments (tenant_id, status, due_date);
CREATE INDEX idx_learning_assignments_employee ON learning.assignments (employee_id);
CREATE INDEX idx_learning_assignments_department ON learning.assignments (department_id);
CREATE INDEX idx_learning_assignments_renews ON learning.assignments (renews_certificate_id);
ALTER TABLE learning.certificates ADD CONSTRAINT certificates_assignment_fk
  FOREIGN KEY (assignment_id) REFERENCES learning.assignments(id) ON DELETE SET NULL;
CREATE INDEX idx_learning_certificates_assignment ON learning.certificates (assignment_id);

CREATE TABLE learning.lesson_progress (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assignment_id UUID NOT NULL REFERENCES learning.assignments(id) ON DELETE CASCADE,
  lesson_id UUID NOT NULL REFERENCES learning.lessons(id) ON DELETE CASCADE,
  done_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (assignment_id, lesson_id)
);
CREATE INDEX idx_learning_progress_lesson ON learning.lesson_progress (lesson_id);
CREATE INDEX idx_learning_progress_tenant ON learning.lesson_progress (tenant_id);

CREATE TABLE learning.attempts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assignment_id UUID NOT NULL REFERENCES learning.assignments(id) ON DELETE CASCADE,
  score INT NOT NULL,
  passed BOOLEAN NOT NULL,
  answers JSONB NOT NULL,
  taken_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_learning_attempts_assignment ON learning.attempts (assignment_id, taken_at);
CREATE INDEX idx_learning_attempts_tenant ON learning.attempts (tenant_id);

ALTER TABLE learning.courses ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.lessons ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.certificates ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.lesson_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.attempts ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON learning.courses FOR SELECT TO authenticated
  USING (hr.is_manager(tenant_id) OR (status = 'published' AND hr.is_member(tenant_id)));
CREATE POLICY tenant_rows ON learning.lessons FOR SELECT TO authenticated
  USING (hr.is_manager(tenant_id) OR (hr.is_member(tenant_id) AND EXISTS (
    SELECT 1 FROM learning.courses c WHERE c.id = course_id AND c.status = 'published')));
-- Answers are for owners and admins only; learners get the quiz through learning.take
CREATE POLICY tenant_rows ON learning.questions FOR SELECT TO authenticated USING (hr.is_manager(tenant_id));
CREATE POLICY tenant_rows ON learning.certificates FOR SELECT TO authenticated USING (hr.can_see_employee(tenant_id, employee_id));
CREATE POLICY tenant_rows ON learning.assignments FOR SELECT TO authenticated USING (hr.can_see_employee(tenant_id, employee_id));
CREATE POLICY tenant_rows ON learning.lesson_progress FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM learning.assignments a WHERE a.id = assignment_id AND hr.can_see_employee(a.tenant_id, a.employee_id)));
CREATE POLICY tenant_rows ON learning.attempts FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM learning.assignments a WHERE a.id = assignment_id AND hr.can_see_employee(a.tenant_id, a.employee_id)));
GRANT SELECT ON learning.courses, learning.lessons, learning.questions, learning.certificates, learning.assignments,
  learning.lesson_progress, learning.attempts TO authenticated;

CREATE FUNCTION learning.require_manager(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT hr.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only owners and admins can do that';
  END IF;
END;
$$;

CREATE FUNCTION learning.course_of(p_tenant UUID, p_course UUID)
RETURNS learning.courses
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c learning.courses;
BEGIN
  SELECT * INTO c FROM learning.courses WHERE id = p_course AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Course not found';
  END IF;
  RETURN c;
END;
$$;

-- An assignment the signed-in person may open: their own, or any for owners and admins
CREATE FUNCTION learning.assignment_of(p_tenant UUID, p_assignment UUID, p_own_only BOOLEAN)
RETURNS learning.assignments
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments;
BEGIN
  SELECT * INTO a FROM learning.assignments WHERE id = p_assignment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Training not found';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.employees e JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id
      WHERE e.id = a.employee_id AND e.user_id = auth.uid()) THEN
    RETURN a;
  END IF;
  IF NOT p_own_only AND hr.can_see_employee(p_tenant, a.employee_id) THEN
    RETURN a;
  END IF;
  IF p_own_only AND hr.can_see_employee(p_tenant, a.employee_id) THEN
    RAISE EXCEPTION 'Only the person taking the training can do that';
  END IF;
  RAISE EXCEPTION 'Training not found';
END;
$$;

CREATE FUNCTION learning.state_of(p_assignment learning.assignments)
RETURNS TEXT
LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_assignment.status = 'completed' THEN 'completed' WHEN p_assignment.status = 'cancelled' THEN 'cancelled'
    WHEN p_assignment.due_date < current_date THEN 'overdue'
    WHEN p_assignment.due_date <= current_date + 7 THEN 'due_soon'
    WHEN p_assignment.started_at IS NOT NULL THEN 'in_progress' ELSE 'not_started' END;
$$;

CREATE FUNCTION learning.overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  manager BOOLEAN := hr.is_manager(p_tenant);
BEGIN
  IF NOT hr.is_member(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN json_build_object(
    'is_manager', manager,
    'courses', CASE WHEN manager THEN coalesce((SELECT json_agg(json_build_object('id', c.id, 'title', c.title, 'summary', c.summary,
        'status', c.status, 'is_required', c.is_required, 'pass_mark', c.pass_mark, 'valid_months', c.valid_months,
        'lessons', (SELECT count(*) FROM learning.lessons WHERE course_id = c.id),
        'questions', (SELECT count(*) FROM learning.questions WHERE course_id = c.id),
        'assigned', (SELECT count(*) FROM learning.assignments WHERE course_id = c.id AND status <> 'cancelled'),
        'completed', (SELECT count(*) FROM learning.assignments WHERE course_id = c.id AND status = 'completed'),
        'overdue', (SELECT count(*) FROM learning.assignments WHERE course_id = c.id AND status = 'assigned' AND due_date < current_date))
        ORDER BY CASE c.status WHEN 'published' THEN 0 WHEN 'draft' THEN 1 ELSE 2 END, c.title)
      FROM learning.courses c WHERE c.tenant_id = p_tenant), '[]'::json) END,
    'mine', learning.my_training(p_tenant),
    'totals', CASE WHEN manager THEN (SELECT json_build_object(
        'open', count(*) FILTER (WHERE status = 'assigned'),
        'overdue', count(*) FILTER (WHERE status = 'assigned' AND due_date < current_date),
        'completed_30', count(*) FILTER (WHERE status = 'completed' AND completed_at > now() - interval '30 days'),
        'expiring', (SELECT count(*) FROM learning.certificates x WHERE x.tenant_id = p_tenant AND x.expires_on BETWEEN current_date AND current_date + 30
          AND NOT EXISTS (SELECT 1 FROM learning.certificates y WHERE y.employee_id = x.employee_id AND y.course_id = x.course_id AND y.issued_on > x.issued_on)))
      FROM learning.assignments WHERE tenant_id = p_tenant) END
  );
END;
$$;

CREATE FUNCTION learning.my_training(p_tenant UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'employee_id', (SELECT id FROM hr.my_employee(p_tenant)),
    'assignments', coalesce((SELECT json_agg(json_build_object('id', a.id, 'course_id', c.id, 'title', c.title, 'summary', c.summary,
        'due_date', a.due_date, 'state', learning.state_of(a), 'completed_at', a.completed_at, 'is_renewal', a.renews_certificate_id IS NOT NULL,
        'lessons', (SELECT count(*) FROM learning.lessons WHERE course_id = c.id),
        'done', (SELECT count(*) FROM learning.lesson_progress WHERE assignment_id = a.id))
        ORDER BY a.status = 'completed', a.due_date)
      FROM learning.assignments a JOIN learning.courses c ON c.id = a.course_id
      WHERE a.tenant_id = p_tenant AND a.status <> 'cancelled' AND a.employee_id = (SELECT id FROM hr.my_employee(p_tenant))), '[]'::json),
    'certificates', coalesce((SELECT json_agg(json_build_object('id', x.id, 'course', c.title, 'number', x.number, 'issued_on', x.issued_on,
        'expires_on', x.expires_on) ORDER BY x.issued_on DESC)
      FROM learning.certificates x JOIN learning.courses c ON c.id = x.course_id
      WHERE x.tenant_id = p_tenant AND x.employee_id = (SELECT id FROM hr.my_employee(p_tenant))), '[]'::json));
$$;

CREATE FUNCTION learning.course(p_tenant UUID, p_course UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c learning.courses;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  c := learning.course_of(p_tenant, p_course);
  RETURN json_build_object(
    'course', row_to_json(c),
    'lessons', coalesce((SELECT json_agg(row_to_json(l) ORDER BY l.position) FROM learning.lessons l WHERE l.course_id = c.id), '[]'::json),
    'questions', coalesce((SELECT json_agg(row_to_json(q) ORDER BY q.position) FROM learning.questions q WHERE q.course_id = c.id), '[]'::json),
    'assignments', coalesce((SELECT json_agg(json_build_object('id', a.id, 'employee_id', e.id, 'first_name', e.first_name,
        'last_name', e.last_name, 'job_title', e.job_title, 'department', d.name, 'due_date', a.due_date, 'status', a.status,
        'state', learning.state_of(a), 'completed_at', a.completed_at, 'completed_how', a.completed_how,
        'is_renewal', a.renews_certificate_id IS NOT NULL,
        'done', (SELECT count(*) FROM learning.lesson_progress WHERE assignment_id = a.id),
        'best_score', (SELECT max(score) FROM learning.attempts WHERE assignment_id = a.id),
        'certificate', (SELECT json_build_object('id', x.id, 'number', x.number, 'expires_on', x.expires_on) FROM learning.certificates x WHERE x.assignment_id = a.id))
        ORDER BY a.status = 'cancelled', a.status = 'completed', a.due_date, e.first_name)
      FROM learning.assignments a JOIN hr.employees e ON e.id = a.employee_id LEFT JOIN hr.departments d ON d.id = e.department_id
      WHERE a.course_id = c.id), '[]'::json)
  );
END;
$$;

CREATE FUNCTION learning.save_course(p_tenant UUID, p_course UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row_id UUID := p_course;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_pass INT := nullif(p_data->>'pass_mark', '')::int;
  v_valid INT := nullif(p_data->>'valid_months', '')::int;
  v_renew INT := coalesce(nullif(p_data->>'renew_days_before', '')::int, 30);
  v_due INT := coalesce(nullif(p_data->>'default_due_days', '')::int, 14);
BEGIN
  PERFORM learning.require_manager(p_tenant);
  IF length(v_title) = 0 OR length(v_title) > 160 THEN
    RAISE EXCEPTION 'Enter a course title of up to 160 characters';
  END IF;
  IF length(p_data->>'summary') > 2000 THEN
    RAISE EXCEPTION 'Keep the summary under 2,000 characters';
  END IF;
  IF v_pass IS NOT NULL AND v_pass NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'The pass mark is a percentage from 1 to 100';
  END IF;
  IF v_valid IS NOT NULL AND v_valid NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Certificates last from 1 to 120 months';
  END IF;
  IF v_renew NOT BETWEEN 1 AND 180 THEN
    RAISE EXCEPTION 'Start renewal between 1 and 180 days before expiry';
  END IF;
  IF v_due NOT BETWEEN 1 AND 365 THEN
    RAISE EXCEPTION 'Give people between 1 and 365 days';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO learning.courses (tenant_id, title, summary, is_required, pass_mark, valid_months, renew_days_before, default_due_days, created_by)
      VALUES (p_tenant, v_title, nullif(btrim(p_data->>'summary'), ''), coalesce((p_data->>'is_required')::boolean, false),
        v_pass, v_valid, v_renew, v_due, auth.uid())
      RETURNING id INTO row_id;
  ELSE
    UPDATE learning.courses SET title = v_title, summary = nullif(btrim(p_data->>'summary'), ''),
        is_required = coalesce((p_data->>'is_required')::boolean, is_required), pass_mark = v_pass, valid_months = v_valid,
        renew_days_before = v_renew, default_due_days = v_due, updated_at = now()
      WHERE id = row_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Course not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(c) FROM learning.courses c WHERE id = row_id);
END;
$$;

CREATE FUNCTION learning.set_course_status(p_tenant UUID, p_course UUID, p_status TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c learning.courses;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  c := learning.course_of(p_tenant, p_course);
  IF p_status NOT IN ('draft', 'published', 'archived') THEN
    RAISE EXCEPTION 'Choose draft, published or archived';
  END IF;
  IF p_status = 'published' THEN
    IF NOT EXISTS (SELECT 1 FROM learning.lessons WHERE course_id = c.id) THEN
      RAISE EXCEPTION 'Add at least one lesson before publishing';
    END IF;
    IF c.pass_mark IS NOT NULL AND NOT EXISTS (SELECT 1 FROM learning.questions WHERE course_id = c.id) THEN
      RAISE EXCEPTION 'This course has a pass mark, so add quiz questions first (or clear the pass mark)';
    END IF;
  END IF;
  IF p_status = 'archived' THEN
    UPDATE learning.assignments SET status = 'cancelled' WHERE course_id = c.id AND status = 'assigned';
  END IF;
  UPDATE learning.courses SET status = p_status, updated_at = now() WHERE id = c.id;
  RETURN (SELECT row_to_json(x) FROM learning.courses x WHERE id = c.id);
END;
$$;

CREATE FUNCTION learning.delete_course(p_tenant UUID, p_course UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM learning.require_manager(p_tenant);
  PERFORM learning.course_of(p_tenant, p_course);
  IF EXISTS (SELECT 1 FROM learning.assignments WHERE course_id = p_course) THEN
    RAISE EXCEPTION 'People have been given this course, so archive it instead';
  END IF;
  DELETE FROM learning.courses WHERE id = p_course;
END;
$$;

CREATE FUNCTION learning.save_lesson(p_tenant UUID, p_course UUID, p_lesson UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row_id UUID := p_lesson;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_video TEXT := nullif(btrim(coalesce(p_data->>'video_url', '')), '');
  v_minutes INT := nullif(p_data->>'minutes', '')::int;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  PERFORM learning.course_of(p_tenant, p_course);
  IF length(v_title) = 0 OR length(v_title) > 160 THEN
    RAISE EXCEPTION 'Enter a lesson title of up to 160 characters';
  END IF;
  IF v_video IS NOT NULL AND (v_video !~* '^https://' OR length(v_video) > 500) THEN
    RAISE EXCEPTION 'The video link must start with https://';
  END IF;
  IF length(p_data->>'body') > 50000 THEN
    RAISE EXCEPTION 'The lesson text is too long';
  END IF;
  IF v_minutes IS NOT NULL AND v_minutes NOT BETWEEN 1 AND 600 THEN
    RAISE EXCEPTION 'Minutes must be from 1 to 600';
  END IF;
  IF nullif(btrim(p_data->>'body'), '') IS NULL AND v_video IS NULL THEN
    RAISE EXCEPTION 'Add some text or a video link';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO learning.lessons (tenant_id, course_id, position, title, body, video_url, minutes)
      VALUES (p_tenant, p_course, coalesce((SELECT max(position) FROM learning.lessons WHERE course_id = p_course), 0) + 1,
        v_title, nullif(btrim(p_data->>'body'), ''), v_video, v_minutes)
      RETURNING id INTO row_id;
  ELSE
    UPDATE learning.lessons SET title = v_title, body = nullif(btrim(p_data->>'body'), ''), video_url = v_video, minutes = v_minutes
      WHERE id = row_id AND course_id = p_course;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Lesson not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(l) FROM learning.lessons l WHERE id = row_id);
END;
$$;

CREATE FUNCTION learning.move_lesson(p_tenant UUID, p_lesson UUID, p_up BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  me learning.lessons;
  other learning.lessons;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  SELECT * INTO me FROM learning.lessons WHERE id = p_lesson AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Lesson not found';
  END IF;
  SELECT * INTO other FROM learning.lessons WHERE course_id = me.course_id
    AND CASE WHEN p_up THEN position < me.position ELSE position > me.position END
    ORDER BY CASE WHEN p_up THEN -position ELSE position END LIMIT 1;
  IF FOUND THEN
    UPDATE learning.lessons SET position = other.position WHERE id = me.id;
    UPDATE learning.lessons SET position = me.position WHERE id = other.id;
  END IF;
END;
$$;

CREATE FUNCTION learning.delete_lesson(p_tenant UUID, p_lesson UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM learning.require_manager(p_tenant);
  DELETE FROM learning.lessons WHERE id = p_lesson AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Lesson not found';
  END IF;
END;
$$;

CREATE FUNCTION learning.save_question(p_tenant UUID, p_course UUID, p_question UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  row_id UUID := p_question;
  v_prompt TEXT := btrim(coalesce(p_data->>'prompt', ''));
  v_options JSONB;
  v_answer INT := nullif(p_data->>'answer', '')::int;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  PERFORM learning.course_of(p_tenant, p_course);
  IF length(v_prompt) = 0 OR length(v_prompt) > 1000 THEN
    RAISE EXCEPTION 'Write the question, up to 1,000 characters';
  END IF;
  IF jsonb_typeof(p_data->'options') <> 'array' THEN
    RAISE EXCEPTION 'Add the answers to choose from';
  END IF;
  SELECT coalesce(jsonb_agg(btrim(x) ORDER BY n), '[]'::jsonb) INTO v_options
    FROM jsonb_array_elements_text(p_data->'options') WITH ORDINALITY AS t(x, n) WHERE btrim(x) <> '';
  IF jsonb_array_length(v_options) NOT BETWEEN 2 AND 6 THEN
    RAISE EXCEPTION 'Give between 2 and 6 answers to choose from';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_options) x WHERE length(x) > 300) THEN
    RAISE EXCEPTION 'Keep each answer under 300 characters';
  END IF;
  IF v_answer IS NULL OR v_answer < 0 OR v_answer >= jsonb_array_length(v_options) THEN
    RAISE EXCEPTION 'Choose the right answer';
  END IF;
  IF row_id IS NULL THEN
    INSERT INTO learning.questions (tenant_id, course_id, position, prompt, options, answer)
      VALUES (p_tenant, p_course, coalesce((SELECT max(position) FROM learning.questions WHERE course_id = p_course), 0) + 1,
        v_prompt, v_options, v_answer)
      RETURNING id INTO row_id;
  ELSE
    UPDATE learning.questions SET prompt = v_prompt, options = v_options, answer = v_answer WHERE id = row_id AND course_id = p_course;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Question not found';
    END IF;
  END IF;
  RETURN (SELECT row_to_json(q) FROM learning.questions q WHERE id = row_id);
END;
$$;

CREATE FUNCTION learning.delete_question(p_tenant UUID, p_question UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM learning.require_manager(p_tenant);
  DELETE FROM learning.questions WHERE id = p_question AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Question not found';
  END IF;
END;
$$;

CREATE FUNCTION learning.notify_assigned(p_assignment learning.assignments)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT p_assignment.tenant_id, e.user_id, left('Training to do: ' || c.title, 200),
      'Due by ' || to_char(p_assignment.due_date, 'FMDD Mon YYYY'),
      '/saas/hr/learning/take/' || p_assignment.id, 'training:' || p_assignment.id
    FROM hr.employees e JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id
    JOIN learning.courses c ON c.id = p_assignment.course_id
    WHERE e.id = p_assignment.employee_id AND e.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- Give a published course to people and whole departments. People who already have it open are skipped.
CREATE FUNCTION learning.assign(p_tenant UUID, p_course UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c learning.courses;
  v_due DATE;
  added INT := 0;
  skipped INT := 0;
  person RECORD;
  a learning.assignments;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  c := learning.course_of(p_tenant, p_course);
  IF c.status <> 'published' THEN
    RAISE EXCEPTION 'Publish the course before giving it to people';
  END IF;
  v_due := coalesce(nullif(p_data->>'due_date', '')::date, current_date + c.default_due_days);
  IF v_due < current_date THEN
    RAISE EXCEPTION 'Choose a due date from today on';
  END IF;
  FOR person IN
    SELECT DISTINCT ON (e.id) e.id, CASE WHEN e.id::text IN (SELECT jsonb_array_elements_text(coalesce(p_data->'employee_ids', '[]'::jsonb)))
        THEN NULL ELSE e.department_id END AS via
    FROM hr.employees e
    WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
      AND (e.id::text IN (SELECT jsonb_array_elements_text(coalesce(p_data->'employee_ids', '[]'::jsonb)))
        OR e.department_id::text IN (SELECT jsonb_array_elements_text(coalesce(p_data->'department_ids', '[]'::jsonb))))
  LOOP
    INSERT INTO learning.assignments (tenant_id, course_id, employee_id, department_id, due_date, assigned_by)
      VALUES (p_tenant, c.id, person.id, person.via, v_due, auth.uid())
      ON CONFLICT (course_id, employee_id) WHERE status = 'assigned' DO NOTHING
      RETURNING * INTO a;
    IF FOUND THEN
      added := added + 1;
      PERFORM learning.notify_assigned(a);
    ELSE
      skipped := skipped + 1;
    END IF;
  END LOOP;
  IF added = 0 AND skipped = 0 THEN
    RAISE EXCEPTION 'Choose people or departments with someone in them';
  END IF;
  RETURN json_build_object('added', added, 'skipped', skipped, 'due_date', v_due);
END;
$$;

CREATE FUNCTION learning.update_assignment(p_tenant UUID, p_assignment UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  SELECT * INTO a FROM learning.assignments WHERE id = p_assignment AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Training not found';
  END IF;
  IF a.status <> 'assigned' THEN
    RAISE EXCEPTION 'This training is % already', a.status;
  END IF;
  IF p_data ? 'due_date' THEN
    IF nullif(p_data->>'due_date', '') IS NULL THEN
      RAISE EXCEPTION 'Choose a due date';
    END IF;
    UPDATE learning.assignments SET due_date = (p_data->>'due_date')::date WHERE id = a.id;
  END IF;
  IF coalesce((p_data->>'cancel')::boolean, false) THEN
    UPDATE learning.assignments SET status = 'cancelled' WHERE id = a.id;
  END IF;
END;
$$;

-- Finish an assignment when every lesson is done and the quiz (if any) is passed, and issue the certificate
CREATE FUNCTION learning.try_complete(p_assignment UUID, p_how TEXT, p_score INT)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments;
  c learning.courses;
  issued DATE := current_date;
  v_number TEXT;
  cert UUID;
BEGIN
  SELECT * INTO a FROM learning.assignments WHERE id = p_assignment FOR UPDATE;
  IF a.status <> 'assigned' THEN
    RETURN a.status = 'completed';
  END IF;
  SELECT * INTO c FROM learning.courses WHERE id = a.course_id;
  IF p_how = 'online' THEN
    IF EXISTS (SELECT 1 FROM learning.lessons l WHERE l.course_id = c.id
        AND NOT EXISTS (SELECT 1 FROM learning.lesson_progress p WHERE p.assignment_id = a.id AND p.lesson_id = l.id)) THEN
      RETURN false;
    END IF;
    IF c.pass_mark IS NOT NULL AND EXISTS (SELECT 1 FROM learning.questions WHERE course_id = c.id)
      AND NOT EXISTS (SELECT 1 FROM learning.attempts WHERE assignment_id = a.id AND passed) THEN
      RETURN false;
    END IF;
  END IF;
  UPDATE learning.assignments SET status = 'completed', completed_at = now(), completed_how = p_how,
      started_at = coalesce(started_at, now()) WHERE id = a.id;
  PERFORM pg_advisory_xact_lock(hashtextextended(a.tenant_id::text, 67));
  v_number := 'C-' || to_char(issued, 'YYYY') || '-' || lpad((
    SELECT coalesce(max(substring(number FROM '[0-9]+$')::int), 0) + 1 FROM learning.certificates
    WHERE tenant_id = a.tenant_id AND number LIKE 'C-' || to_char(issued, 'YYYY') || '-%')::text, 4, '0');
  INSERT INTO learning.certificates (tenant_id, course_id, employee_id, assignment_id, number, issued_on, expires_on, score)
    VALUES (a.tenant_id, c.id, a.employee_id, a.id, v_number, issued,
      CASE WHEN c.valid_months IS NOT NULL THEN (issued + make_interval(months => c.valid_months))::date END,
      coalesce(p_score, (SELECT max(score) FROM learning.attempts WHERE assignment_id = a.id)))
    RETURNING id INTO cert;
  RETURN true;
END;
$$;

-- The course for the person taking it (no answers), with their progress
CREATE FUNCTION learning.take(p_tenant UUID, p_assignment UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments := learning.assignment_of(p_tenant, p_assignment, false);
  c learning.courses;
  person hr.employees;
BEGIN
  SELECT * INTO c FROM learning.courses WHERE id = a.course_id;
  SELECT * INTO person FROM hr.employees WHERE id = a.employee_id;
  RETURN json_build_object(
    'assignment', json_build_object('id', a.id, 'due_date', a.due_date, 'status', a.status, 'state', learning.state_of(a),
      'completed_at', a.completed_at, 'completed_how', a.completed_how, 'is_mine', person.user_id = auth.uid(),
      'person', btrim(person.first_name || ' ' || person.last_name)),
    'course', json_build_object('id', c.id, 'title', c.title, 'summary', c.summary, 'pass_mark', c.pass_mark,
      'valid_months', c.valid_months, 'status', c.status),
    'lessons', coalesce((SELECT json_agg(json_build_object('id', l.id, 'title', l.title, 'body', l.body, 'video_url', l.video_url,
        'minutes', l.minutes, 'done', EXISTS (SELECT 1 FROM learning.lesson_progress p WHERE p.assignment_id = a.id AND p.lesson_id = l.id))
        ORDER BY l.position)
      FROM learning.lessons l WHERE l.course_id = c.id), '[]'::json),
    'questions', coalesce((SELECT json_agg(json_build_object('id', q.id, 'prompt', q.prompt, 'options', q.options) ORDER BY q.position)
      FROM learning.questions q WHERE q.course_id = c.id), '[]'::json),
    'attempts', coalesce((SELECT json_agg(json_build_object('score', score, 'passed', passed, 'taken_at', taken_at) ORDER BY taken_at)
      FROM learning.attempts WHERE assignment_id = a.id), '[]'::json),
    'certificate', (SELECT json_build_object('id', id, 'number', number, 'issued_on', issued_on, 'expires_on', expires_on)
      FROM learning.certificates WHERE assignment_id = a.id)
  );
END;
$$;

CREATE FUNCTION learning.complete_lesson(p_tenant UUID, p_assignment UUID, p_lesson UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments := learning.assignment_of(p_tenant, p_assignment, true);
BEGIN
  IF a.status <> 'assigned' THEN
    RETURN json_build_object('completed', a.status = 'completed');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM learning.lessons WHERE id = p_lesson AND course_id = a.course_id) THEN
    RAISE EXCEPTION 'Lesson not found';
  END IF;
  INSERT INTO learning.lesson_progress (tenant_id, assignment_id, lesson_id) VALUES (p_tenant, a.id, p_lesson)
    ON CONFLICT DO NOTHING;
  UPDATE learning.assignments SET started_at = coalesce(started_at, now()) WHERE id = a.id;
  RETURN json_build_object('completed', learning.try_complete(a.id, 'online', NULL));
END;
$$;

CREATE FUNCTION learning.submit_quiz(p_tenant UUID, p_assignment UUID, p_answers JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments := learning.assignment_of(p_tenant, p_assignment, true);
  c learning.courses;
  total INT;
  right_count INT;
  v_score INT;
  v_passed BOOLEAN;
  wrong JSONB;
BEGIN
  IF a.status <> 'assigned' THEN
    RAISE EXCEPTION 'This training is finished already';
  END IF;
  SELECT * INTO c FROM learning.courses WHERE id = a.course_id;
  SELECT count(*) INTO total FROM learning.questions WHERE course_id = c.id;
  IF total = 0 THEN
    RAISE EXCEPTION 'This course has no quiz';
  END IF;
  IF jsonb_typeof(p_answers) <> 'object' THEN
    RAISE EXCEPTION 'Answer the questions first';
  END IF;
  IF (SELECT count(*) FROM learning.attempts WHERE assignment_id = a.id AND taken_at > now() - interval '1 hour') >= 10 THEN
    RAISE EXCEPTION 'That''s a lot of tries. Take a break and read the lessons again, then try later.';
  END IF;
  SELECT count(*) FILTER (WHERE (p_answers->>q.id::text) ~ '^\d+$' AND (p_answers->>q.id::text)::int = q.answer),
    coalesce(jsonb_agg(q.id) FILTER (WHERE NOT ((p_answers->>q.id::text) ~ '^\d+$' AND (p_answers->>q.id::text)::int = q.answer)), '[]'::jsonb)
    INTO right_count, wrong
    FROM learning.questions q WHERE q.course_id = c.id;
  v_score := round(right_count * 100.0 / total);
  v_passed := v_score >= coalesce(c.pass_mark, 0);
  INSERT INTO learning.attempts (tenant_id, assignment_id, score, passed, answers) VALUES (p_tenant, a.id, v_score, v_passed, p_answers);
  UPDATE learning.assignments SET started_at = coalesce(started_at, now()) WHERE id = a.id;
  RETURN json_build_object('score', v_score, 'passed', v_passed, 'pass_mark', c.pass_mark, 'right', right_count, 'total', total,
    'wrong', wrong, 'completed', CASE WHEN v_passed THEN learning.try_complete(a.id, 'online', v_score) ELSE false END);
END;
$$;

-- Owners and admins record training done elsewhere (a classroom course, a first aid day)
CREATE FUNCTION learning.record_completion(p_tenant UUID, p_assignment UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a learning.assignments;
BEGIN
  PERFORM learning.require_manager(p_tenant);
  SELECT * INTO a FROM learning.assignments WHERE id = p_assignment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Training not found';
  END IF;
  IF a.status <> 'assigned' THEN
    RAISE EXCEPTION 'This training is % already', a.status;
  END IF;
  PERFORM learning.try_complete(a.id, 'recorded', NULL);
END;
$$;

CREATE FUNCTION learning.certificate(p_tenant UUID, p_certificate UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  x learning.certificates;
BEGIN
  SELECT * INTO x FROM learning.certificates WHERE id = p_certificate AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT hr.can_see_employee(p_tenant, x.employee_id) THEN
    RAISE EXCEPTION 'Certificate not found';
  END IF;
  RETURN json_build_object('id', x.id, 'number', x.number, 'issued_on', x.issued_on, 'expires_on', x.expires_on, 'score', x.score,
    'course', (SELECT title FROM learning.courses WHERE id = x.course_id),
    'person', (SELECT btrim(first_name || ' ' || last_name) FROM hr.employees WHERE id = x.employee_id),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'superseded', EXISTS (SELECT 1 FROM learning.certificates y WHERE y.employee_id = x.employee_id AND y.course_id = x.course_id AND y.issued_on > x.issued_on));
END;
$$;

-- Required training, person by person: who is fine, who is due, who is overdue or expired
CREATE FUNCTION learning.compliance(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM learning.require_manager(p_tenant);
  RETURN json_build_object(
    'courses', coalesce((SELECT json_agg(json_build_object('id', id, 'title', title, 'valid_months', valid_months) ORDER BY title)
      FROM learning.courses WHERE tenant_id = p_tenant AND is_required AND status = 'published'), '[]'::json),
    'people', coalesce((SELECT json_agg(json_build_object('employee_id', e.id, 'first_name', e.first_name, 'last_name', e.last_name,
        'job_title', e.job_title, 'department', d.name, 'cells', (
          SELECT json_object_agg(c.id, json_build_object(
            'state', CASE
              WHEN cert.expires_on IS NOT NULL AND cert.expires_on < current_date AND (a.id IS NULL OR a.due_date < current_date) THEN 'expired'
              WHEN a.id IS NOT NULL AND a.due_date < current_date THEN 'overdue'
              WHEN cert.id IS NOT NULL AND (cert.expires_on IS NULL OR cert.expires_on >= current_date)
                THEN CASE WHEN cert.expires_on IS NOT NULL AND cert.expires_on <= current_date + c.renew_days_before THEN 'expiring' ELSE 'done' END
              WHEN a.id IS NOT NULL THEN 'due'
              ELSE 'missing' END,
            'assignment_id', a.id, 'due_date', a.due_date, 'expires_on', cert.expires_on, 'issued_on', cert.issued_on))
          FROM learning.courses c
          LEFT JOIN LATERAL (SELECT * FROM learning.certificates x WHERE x.course_id = c.id AND x.employee_id = e.id ORDER BY issued_on DESC LIMIT 1) cert ON true
          LEFT JOIN LATERAL (SELECT * FROM learning.assignments y WHERE y.course_id = c.id AND y.employee_id = e.id AND y.status = 'assigned' LIMIT 1) a ON true
          WHERE c.tenant_id = p_tenant AND c.is_required AND c.status = 'published'))
        ORDER BY e.first_name, e.last_name)
      FROM hr.employees e LEFT JOIN hr.departments d ON d.id = e.department_id
      WHERE e.tenant_id = p_tenant AND e.start_date <= current_date AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::json)
  );
END;
$$;

-- Once a day: renewals for certificates about to expire, and in-app alerts for overdue training
CREATE FUNCTION learning.daily()
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  x RECORD;
  renewal learning.assignments;
  renewed INT := 0;
  alerted INT := 0;
BEGIN
  -- Latest certificate per person and course, expiring within the course's renewal window
  FOR x IN
    SELECT DISTINCT ON (c.employee_id, c.course_id) c.*, k.renew_days_before, k.title, k.status AS course_status
    FROM learning.certificates c JOIN learning.courses k ON k.id = c.course_id
    JOIN hr.employees e ON e.id = c.employee_id AND (e.end_date IS NULL OR e.end_date >= current_date)
    ORDER BY c.employee_id, c.course_id, c.issued_on DESC
  LOOP
    CONTINUE WHEN x.expires_on IS NULL OR x.course_status <> 'published' OR x.expires_on > current_date + x.renew_days_before;
    INSERT INTO learning.assignments (tenant_id, course_id, employee_id, due_date, renews_certificate_id)
      SELECT x.tenant_id, x.course_id, x.employee_id, greatest(x.expires_on, current_date + 7), x.id
      WHERE NOT EXISTS (SELECT 1 FROM learning.assignments WHERE renews_certificate_id = x.id)
      ON CONFLICT (course_id, employee_id) WHERE status = 'assigned' DO NOTHING
      RETURNING * INTO renewal;
    IF FOUND THEN
      renewed := renewed + 1;
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
        SELECT x.tenant_id, e.user_id, left('Time to renew: ' || x.title, 200),
          'Your certificate ' || CASE WHEN x.expires_on < current_date THEN 'expired on ' ELSE 'expires on ' END || to_char(x.expires_on, 'FMDD Mon YYYY'),
          '/saas/hr/learning/take/' || renewal.id, 'training-renew:' || x.id
        FROM hr.employees e JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id
        WHERE e.id = x.employee_id
        ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END IF;
  END LOOP;

  -- Overdue: tell the person once, and owners and admins once a week per company
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT a.tenant_id, e.user_id, left('Training overdue: ' || c.title, 200), 'It was due on ' || to_char(a.due_date, 'FMDD Mon YYYY'),
      '/saas/hr/learning/take/' || a.id, 'training-overdue:' || a.id
    FROM learning.assignments a JOIN learning.courses c ON c.id = a.course_id
    JOIN hr.employees e ON e.id = a.employee_id JOIN public.tenant_members m ON m.tenant_id = e.tenant_id AND m.user_id = e.user_id
    WHERE a.status = 'assigned' AND a.due_date < current_date
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS alerted = ROW_COUNT;

  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT o.tenant_id, m.user_id, o.n || CASE WHEN o.n = 1 THEN ' person is' ELSE ' people are' END || ' behind on training',
      'See who is overdue on required training', '/saas/hr/learning?tab=compliance',
      'training-overdue-week:' || to_char(current_date, 'IYYY-IW')
    FROM (SELECT tenant_id, count(DISTINCT employee_id) AS n FROM learning.assignments
          WHERE status = 'assigned' AND due_date < current_date GROUP BY tenant_id) o
    JOIN public.tenant_members m ON m.tenant_id = o.tenant_id AND m.role IN ('owner', 'admin')
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;

  RETURN json_build_object('renewals', renewed, 'overdue_alerts', alerted);
END;
$$;

-- =====================================================================================
-- Access
-- =====================================================================================
DO $$
DECLARE
  fn TEXT;
BEGIN
  -- Used only inside other functions, triggers, policies and the scheduler
  FOREACH fn IN ARRAY ARRAY['hr.default_rule_params(text)', 'hr.param_num(jsonb, text[], text, numeric, numeric)',
      'hr.check_rule_params(text, jsonb)', 'hr.item(text, text, text, numeric, numeric, numeric)',
      'hr.wage_of(jsonb, numeric, numeric, numeric, numeric)',
      'hr.gratuity_owed(text, jsonb, date, date, numeric, numeric, numeric, numeric)',
      'hr.uk_tax(text, numeric, jsonb, integer)', 'hr.bracket_tax(jsonb, numeric)',
      'hr.rule_calc(uuid, uuid, date, date, text, numeric, numeric, numeric, numeric)',
      'hr.apply_rule_pack()', 'hr.write_line_items()', 'hr.ensure_account(uuid, text, text, text)', 'hr.on_pay_run_status()',
      'hr.gratuity_entry_id(uuid)',
      'hr.require_job(uuid, uuid)', 'hr.require_applicant(uuid, uuid)', 'hr.require_recruiter(uuid)', 'hr.member_name(uuid)',
      'hr.applicant_log(hr.applicants, text)', 'hr.alert_recruiters(uuid, uuid, text, text, text, text)',
      'hr.applicant_card(hr.applicants)', 'hr.stage_word(text)', 'hr.fill_letter(text, jsonb)', 'hr.default_offer_text()',
      'learning.require_manager(uuid)', 'learning.course_of(uuid, uuid)', 'learning.assignment_of(uuid, uuid, boolean)',
      'learning.state_of(learning.assignments)', 'learning.notify_assigned(learning.assignments)',
      'learning.try_complete(uuid, text, integer)', 'learning.daily()', 'learning.my_training(uuid)']
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn);
  END LOOP;
  -- Called by signed-in people; each checks membership and role itself
  FOREACH fn IN ARRAY ARRAY['hr.payroll_setup(uuid)', 'hr.add_rule_pack(uuid, text)', 'hr.save_rule_pack(uuid, uuid, jsonb)',
      'hr.delete_rule_pack(uuid, uuid)', 'hr.save_payroll_profile(uuid, uuid, jsonb)', 'hr.save_payroll_company(uuid, jsonb)',
      'hr.preview_pay(uuid, uuid, date)', 'hr.payslip_detail(uuid, uuid)', 'hr.pay_run_files(uuid, uuid)',
      'hr.can_see_job(uuid, uuid)', 'hr.can_read_cv_file(text)', 'hr.recruiting(uuid)', 'hr.save_careers(uuid, jsonb)',
      'hr.save_job(uuid, uuid, jsonb)', 'hr.set_job_status(uuid, uuid, text)', 'hr.delete_job(uuid, uuid)',
      'hr.job_board(uuid, uuid)', 'hr.applicant_detail(uuid, uuid)', 'hr.add_applicant(uuid, uuid, jsonb)',
      'hr.move_applicant(uuid, uuid, text, text)', 'hr.add_applicant_note(uuid, uuid, text)',
      'hr.schedule_interview(uuid, uuid, jsonb)', 'hr.set_interview_status(uuid, uuid, text)',
      'hr.save_scorecard(uuid, uuid, jsonb)', 'hr.save_offer_template(uuid, uuid, text, text)',
      'hr.delete_offer_template(uuid, uuid)', 'hr.make_offer(uuid, uuid, jsonb)', 'hr.set_offer_status(uuid, uuid, text)',
      'hr.hire_applicant(uuid, uuid, jsonb)',
      'learning.overview(uuid)', 'learning.course(uuid, uuid)', 'learning.save_course(uuid, uuid, jsonb)',
      'learning.set_course_status(uuid, uuid, text)', 'learning.delete_course(uuid, uuid)',
      'learning.save_lesson(uuid, uuid, uuid, jsonb)', 'learning.move_lesson(uuid, uuid, boolean)', 'learning.delete_lesson(uuid, uuid)',
      'learning.save_question(uuid, uuid, uuid, jsonb)', 'learning.delete_question(uuid, uuid)', 'learning.assign(uuid, uuid, jsonb)',
      'learning.update_assignment(uuid, uuid, jsonb)', 'learning.take(uuid, uuid)', 'learning.complete_lesson(uuid, uuid, uuid)',
      'learning.submit_quiz(uuid, uuid, jsonb)', 'learning.record_completion(uuid, uuid)', 'learning.certificate(uuid, uuid)',
      'learning.compliance(uuid)']
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', fn);
  END LOOP;
  -- The public careers page
  FOREACH fn IN ARRAY ARRAY['workforce.careers_page(text)', 'workforce.careers_job(text, uuid)',
      'workforce.careers_apply(text, uuid, jsonb)', 'workforce.can_upload_cv(text)',
      'workforce.careers_attach_cv(uuid, text, text, text)']
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', fn);
  END LOOP;
END;
$$;

SELECT cron.schedule('learning-daily', '25 6 * * *', 'SELECT learning.daily()');
NOTIFY pgrst, 'reload schema';
