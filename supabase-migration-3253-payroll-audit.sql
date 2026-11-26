-- Migration 3253: Payroll Audit Trail

CREATE TABLE payroll_tax.payroll_audit_trail (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  action TEXT NOT NULL,
  modified_fields JSONB,
  modified_by TEXT NOT NULL,
  modification_timestamp TIMESTAMP DEFAULT now(),
  change_hash TEXT UNIQUE,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_audit_company ON payroll_tax.payroll_audit_trail(company_id);
CREATE INDEX idx_audit_action ON payroll_tax.payroll_audit_trail(action);
CREATE INDEX idx_audit_timestamp ON payroll_tax.payroll_audit_trail(modification_timestamp DESC);

ALTER TABLE payroll_tax.payroll_audit_trail ENABLE ROW LEVEL SECURITY;

CREATE POLICY "audit_trail_via_company" ON payroll_tax.payroll_audit_trail
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
