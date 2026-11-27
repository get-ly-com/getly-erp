-- Migrations 3259-3300: Layer 6 Infrastructure, Views & Utilities (Combined)

CREATE TABLE payroll_tax.payroll_analytics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  metric_type TEXT NOT NULL,
  metric_value NUMERIC(18, 4),
  calculated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.tax_rate_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country_id TEXT NOT NULL,
  effective_date DATE NOT NULL,
  tax_rate_income NUMERIC(5, 4),
  tax_rate_payroll NUMERIC(5, 4),
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.filing_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  filing_frequency TEXT NOT NULL,
  next_filing_date DATE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.employee_deduction_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  deduction_type TEXT NOT NULL,
  deduction_percentage NUMERIC(5, 2),
  max_deduction NUMERIC(14, 2),
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.payroll_payment_method (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL,
  payment_method TEXT NOT NULL,
  bank_account TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.tax_filing_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  filing_year INTEGER NOT NULL,
  filing_data JSONB,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.compliance_exceptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  exception_type TEXT NOT NULL,
  exception_details JSONB,
  approved_by TEXT,
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.country_holiday_calendar (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country_id TEXT NOT NULL,
  holiday_date DATE NOT NULL,
  holiday_name TEXT,
  is_paid_holiday BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (country_id, holiday_date)
);

CREATE TABLE payroll_tax.payroll_processing_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  pay_period TEXT NOT NULL,
  processing_status TEXT DEFAULT 'queued',
  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE payroll_tax.tax_withholding_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  country_id TEXT NOT NULL UNIQUE,
  withholding_method TEXT NOT NULL,
  withholding_rules JSONB,
  created_at TIMESTAMP DEFAULT now()
);

-- Analytical Views
CREATE VIEW payroll_tax.payroll_summary AS
SELECT
  c.id as company_id,
  COUNT(DISTINCT pl.employee_id) as employee_count,
  SUM(pl.gross_salary) as total_gross_salary,
  SUM(pl.net_pay) as total_net_pay,
  ROUND(100.0 * COUNT(CASE WHEN pl.payment_status = 'paid' THEN 1 END) /
    NULLIF(COUNT(*), 0), 2) as payment_success_rate
FROM payroll_tax.payroll_ledgers pl
RIGHT JOIN public.companies c ON pl.company_id = c.id
GROUP BY c.id;

CREATE VIEW payroll_tax.country_tax_compliance_status AS
SELECT
  c.id as company_id,
  cvl.country_id,
  COALESCE(ROUND(100.0 * COUNT(CASE WHEN cvl.compliance_status = 'compliant' THEN 1 END) /
    NULLIF(COUNT(*), 0), 2), 0) as compliance_rate,
  COUNT(DISTINCT CASE WHEN cvl.compliance_status = 'violation' THEN 1 END) as violation_count
FROM payroll_tax.compliance_verification_log cvl
RIGHT JOIN public.companies c ON cvl.company_id = c.id
GROUP BY c.id, cvl.country_id;

CREATE VIEW payroll_tax.filing_submission_status AS
SELECT
  tfs.country_id,
  tfs.filing_type,
  tfs.tax_period,
  COUNT(*) as submission_count,
  COUNT(CASE WHEN tfs.verification_status = 'approved' THEN 1 END) as approved_count,
  COUNT(CASE WHEN tfs.verification_status = 'rejected' THEN 1 END) as rejected_count
FROM payroll_tax.tax_filing_submissions tfs
GROUP BY tfs.country_id, tfs.filing_type, tfs.tax_period;

-- Indexes
CREATE INDEX idx_payroll_analytics_company ON payroll_tax.payroll_analytics(company_id);
CREATE INDEX idx_tax_rate_history_country ON payroll_tax.tax_rate_history(country_id, effective_date DESC);
CREATE INDEX idx_filing_schedule_company ON payroll_tax.filing_schedule(company_id);
CREATE INDEX idx_deduction_config_company ON payroll_tax.employee_deduction_config(company_id);
CREATE INDEX idx_payment_method_employee ON payroll_tax.payroll_payment_method(employee_id);
CREATE INDEX idx_tax_filing_history_company ON payroll_tax.tax_filing_history(company_id);
CREATE INDEX idx_compliance_exceptions_company ON payroll_tax.compliance_exceptions(company_id);
CREATE INDEX idx_holiday_calendar_country ON payroll_tax.country_holiday_calendar(country_id);
CREATE INDEX idx_processing_queue_status ON payroll_tax.payroll_processing_queue(processing_status);
CREATE INDEX idx_withholding_config_country ON payroll_tax.tax_withholding_config(country_id);

-- RLS
ALTER TABLE payroll_tax.payroll_analytics ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.tax_rate_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.filing_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.employee_deduction_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.payroll_payment_method ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.tax_filing_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.compliance_exceptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.country_holiday_calendar ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.payroll_processing_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.tax_withholding_config ENABLE ROW LEVEL SECURITY;

-- Policies
CREATE POLICY "analytics_via_company" ON payroll_tax.payroll_analytics
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "tax_rate_public" ON payroll_tax.tax_rate_history FOR SELECT USING (true);

CREATE POLICY "filing_schedule_via_company" ON payroll_tax.filing_schedule
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "deduction_config_via_company" ON payroll_tax.employee_deduction_config
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "payment_method_via_company" ON payroll_tax.payroll_payment_method
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "filing_history_via_company" ON payroll_tax.tax_filing_history
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "exceptions_via_company" ON payroll_tax.compliance_exceptions
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "holiday_calendar_public" ON payroll_tax.country_holiday_calendar FOR SELECT USING (true);

CREATE POLICY "processing_queue_via_company" ON payroll_tax.payroll_processing_queue
  FOR ALL USING (company_id IN (SELECT id FROM public.companies WHERE tenant_id = auth.jwt() ->> 'tenant_id'));

CREATE POLICY "withholding_config_public" ON payroll_tax.tax_withholding_config FOR SELECT USING (true);
