-- Migration 3252: Tax Filing & Compliance Verification

CREATE TABLE payroll_tax.tax_filing_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  tax_period TEXT NOT NULL,
  filing_type TEXT NOT NULL CHECK (filing_type IN ('income', 'payroll', 'vat', 'gst')),
  calculated_tax NUMERIC(14, 2),
  submitted_at TIMESTAMP,
  submission_hash TEXT UNIQUE,
  verification_status TEXT DEFAULT 'pending' CHECK (verification_status IN ('pending', 'approved', 'rejected')),
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_tax_filing_company ON payroll_tax.tax_filing_submissions(company_id);
CREATE INDEX idx_tax_filing_country ON payroll_tax.tax_filing_submissions(country_id);
CREATE INDEX idx_tax_filing_period ON payroll_tax.tax_filing_submissions(tax_period);
CREATE INDEX idx_tax_filing_status ON payroll_tax.tax_filing_submissions(verification_status);

CREATE TABLE payroll_tax.compliance_verification_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  regulation_id TEXT NOT NULL,
  verification_method TEXT NOT NULL CHECK (verification_method IN ('automated_check', 'document_review')),
  compliance_status TEXT NOT NULL CHECK (compliance_status IN ('compliant', 'needs_correction', 'violation')),
  last_verified_at TIMESTAMP,
  next_audit_date DATE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_compliance_company ON payroll_tax.compliance_verification_log(company_id);
CREATE INDEX idx_compliance_country ON payroll_tax.compliance_verification_log(country_id);
CREATE INDEX idx_compliance_status ON payroll_tax.compliance_verification_log(compliance_status);

CREATE TABLE payroll_tax.violation_corrections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  country_id TEXT NOT NULL,
  violation_type TEXT NOT NULL,
  violation_detected_at TIMESTAMP,
  correction_applied TEXT,
  correction_success BOOLEAN DEFAULT FALSE,
  human_review_required BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_violation_company ON payroll_tax.violation_corrections(company_id);
CREATE INDEX idx_violation_country ON payroll_tax.violation_corrections(country_id);
CREATE INDEX idx_violation_type ON payroll_tax.violation_corrections(violation_type);

ALTER TABLE payroll_tax.tax_filing_submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.compliance_verification_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE payroll_tax.violation_corrections ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tax_filing_via_company" ON payroll_tax.tax_filing_submissions
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "compliance_verification_via_company" ON payroll_tax.compliance_verification_log
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "violation_corrections_via_company" ON payroll_tax.violation_corrections
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
