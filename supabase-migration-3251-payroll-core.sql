-- Layer 6: Universal Payroll & Tax (3251-3300)
-- Migration 3251: Core Payroll & Tax Tables

CREATE SCHEMA IF NOT EXISTS payroll_tax;

CREATE TABLE payroll_tax.payroll_ledgers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL,
  pay_period TEXT NOT NULL,
  gross_salary NUMERIC(14, 2) NOT NULL,
  taxes_by_country JSONB DEFAULT '{}',
  deductions JSONB DEFAULT '{}',
  net_pay NUMERIC(14, 2),
  payment_status TEXT NOT NULL DEFAULT 'calculated' CHECK (payment_status IN ('calculated', 'verified', 'paid', 'failed')),
  paid_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_payroll_company ON payroll_tax.payroll_ledgers(company_id);
CREATE INDEX idx_payroll_employee ON payroll_tax.payroll_ledgers(employee_id);
CREATE INDEX idx_payroll_period ON payroll_tax.payroll_ledgers(pay_period);
CREATE INDEX idx_payroll_status ON payroll_tax.payroll_ledgers(payment_status);
CREATE INDEX idx_payroll_tenant ON payroll_tax.payroll_ledgers(tenant_id);

CREATE TABLE payroll_tax.employee_tax_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL,
  country_of_work TEXT NOT NULL,
  tax_id TEXT,
  tax_filing_status TEXT,
  special_deductions JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (employee_id, country_of_work)
);

CREATE INDEX idx_employee_profile_company ON payroll_tax.employee_tax_profiles(company_id);
CREATE INDEX idx_employee_profile_employee ON payroll_tax.employee_tax_profiles(employee_id);
CREATE INDEX idx_employee_profile_country ON payroll_tax.employee_tax_profiles(country_of_work);

CREATE TABLE payroll_tax.country_tax_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country_id TEXT NOT NULL UNIQUE,
  tax_rate_income NUMERIC(5, 4),
  tax_rate_payroll NUMERIC(5, 4),
  deduction_limits JSONB DEFAULT '{}',
  filing_frequency TEXT NOT NULL CHECK (filing_frequency IN ('monthly', 'quarterly', 'annual')),
  mandatory_reporting_requirements TEXT,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_tax_rules_country ON payroll_tax.country_tax_rules(country_id);

ALTER TABLE payroll_tax.payroll_ledgers ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.employee_tax_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.country_tax_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "payroll_ledgers_tenant_isolation" ON payroll_tax.payroll_ledgers
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id');

CREATE POLICY "employee_tax_profiles_via_company" ON payroll_tax.employee_tax_profiles
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "country_tax_rules_public" ON payroll_tax.country_tax_rules
  FOR SELECT USING (true);
