-- Governance OS Phase 4: Insurance Model and Outcome-Based Pricing
-- Migration 1623: Compliance scoring, insurance policies, and revenue tracking
-- Applied: 2026-11-26

-- Compliance Score Cards: Real-time compliance scoring for each company
CREATE TABLE IF NOT EXISTS governance.compliance_scorecards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL,
  scoring_period DATE NOT NULL,
  overall_score NUMERIC CHECK (overall_score >= 0 AND overall_score <= 100),
  regulatory_compliance_score NUMERIC,
  audit_readiness_score NUMERIC,
  violation_prevention_score NUMERIC,
  violation_count INT DEFAULT 0,
  prevented_violations_count INT DEFAULT 0,
  audit_findings_count INT DEFAULT 0,
  total_potential_penalties NUMERIC,
  estimated_penalties_prevented NUMERIC,
  scorecard_rank_in_industry INT,
  scorecard_percentile NUMERIC,
  status TEXT CHECK (status IN ('current', 'archived')) DEFAULT 'current',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, company_id, scoring_period)
);

-- Compliance Insurance Policies: Outcome-based insurance for compliance
CREATE TABLE IF NOT EXISTS governance.compliance_insurance_policies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_id TEXT NOT NULL UNIQUE,
  company_id UUID NOT NULL,
  policy_type TEXT NOT NULL CHECK (policy_type IN ('passive', 'active', 'enterprise')),
  coverage_tier TEXT CHECK (coverage_tier IN ('basic', 'professional', 'enterprise')),
  base_monthly_fee NUMERIC,
  outcome_based_fee_rate NUMERIC, -- e.g., 0.20 = 20% of compliance penalties prevented
  insurance_coverage_limit NUMERIC,
  deductible NUMERIC,
  compliance_threshold INT, -- e.g., must maintain 75+ score
  status TEXT CHECK (status IN ('active', 'paused', 'cancelled')) DEFAULT 'active',
  start_date DATE NOT NULL,
  end_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Compliance Certificates: Issued certificates proving compliance
CREATE TABLE IF NOT EXISTS governance.compliance_certificates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  certificate_id TEXT NOT NULL UNIQUE,
  company_id UUID NOT NULL,
  certificate_type TEXT NOT NULL CHECK (certificate_type IN ('compliance', 'audit_pass', 'industry_standard', 'country_verified')),
  compliance_score INT,
  issued_date DATE NOT NULL,
  expiry_date DATE,
  certificate_hash TEXT UNIQUE, -- SHA-256 hash for verification
  verification_url TEXT, -- URL to verify certificate
  certificate_pdf_url TEXT,
  can_be_resold BOOLEAN DEFAULT TRUE,
  status TEXT CHECK (status IN ('active', 'expired', 'revoked')) DEFAULT 'active',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Certificate Sales and Licensing: Track revenue from certificates
CREATE TABLE IF NOT EXISTS governance.certificate_licenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  certificate_id UUID NOT NULL REFERENCES governance.compliance_certificates(id) ON DELETE CASCADE,
  licensee_company_id UUID,
  licensee_name TEXT,
  license_type TEXT CHECK (license_type IN ('self', 'partner', 'reseller')),
  monthly_license_fee NUMERIC,
  license_start_date DATE NOT NULL,
  license_end_date DATE,
  status TEXT CHECK (status IN ('active', 'expired', 'suspended')) DEFAULT 'active',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Compliance Revenue Tracking: Track all revenue sources
CREATE TABLE IF NOT EXISTS governance.revenue_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue_type TEXT NOT NULL CHECK (revenue_type IN ('subscription', 'insurance', 'certificate_sale', 'certificate_license', 'advisory', 'other')),
  source_company_id UUID,
  source_description TEXT,
  amount NUMERIC NOT NULL,
  currency TEXT DEFAULT 'USD',
  invoice_date DATE NOT NULL,
  payment_status TEXT CHECK (payment_status IN ('pending', 'paid', 'failed', 'refunded')) DEFAULT 'pending',
  related_insurance_policy_id UUID REFERENCES governance.compliance_insurance_policies(id) ON DELETE SET NULL,
  related_certificate_id UUID REFERENCES governance.compliance_certificates(id) ON DELETE SET NULL,
  metadata JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Compliance Penalty Prevention Events: Track prevented penalties
CREATE TABLE IF NOT EXISTS governance.penalty_prevention_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL,
  prevention_date DATE NOT NULL,
  regulation_id UUID REFERENCES governance.regulations(id) ON DELETE SET NULL,
  violation_type TEXT,
  penalty_amount NUMERIC,
  penalty_currency TEXT,
  penalty_type TEXT, -- 'fine', 'audit_cost', 'remediation_cost'
  prevention_method TEXT, -- 'predictive_alert', 'auto_enforcement', 'audit_evidence'
  insurance_payout_amount NUMERIC DEFAULT 0,
  status TEXT CHECK (status IN ('approved', 'pending', 'denied')) DEFAULT 'approved',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_compliance_scorecards_tenant_period ON governance.compliance_scorecards(tenant_id, scoring_period DESC);
CREATE INDEX idx_compliance_scorecards_score ON governance.compliance_scorecards(overall_score DESC);
CREATE INDEX idx_insurance_policies_tenant_status ON governance.compliance_insurance_policies(tenant_id, status);
CREATE INDEX idx_certificates_tenant_type ON governance.compliance_certificates(tenant_id, certificate_type);
CREATE INDEX idx_certificates_expiry ON governance.compliance_certificates(expiry_date);
CREATE INDEX idx_certificate_licenses_active ON governance.certificate_licenses(status);
CREATE INDEX idx_revenue_tracking_tenant_type ON governance.revenue_tracking(tenant_id, revenue_type);
CREATE INDEX idx_revenue_tracking_date ON governance.revenue_tracking(invoice_date DESC);
CREATE INDEX idx_penalty_prevention_tenant ON governance.penalty_prevention_events(tenant_id);
CREATE INDEX idx_penalty_prevention_amount ON governance.penalty_prevention_events(penalty_amount DESC);

-- RLS Policies
ALTER TABLE governance.compliance_scorecards ENABLE ROW LEVEL SECURITY;
CREATE POLICY scorecards_view ON governance.compliance_scorecards FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));

ALTER TABLE governance.compliance_insurance_policies ENABLE ROW LEVEL SECURITY;
CREATE POLICY insurance_view ON governance.compliance_insurance_policies FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE governance.compliance_certificates ENABLE ROW LEVEL SECURITY;
CREATE POLICY certificates_view ON governance.compliance_certificates FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

ALTER TABLE governance.revenue_tracking ENABLE ROW LEVEL SECURITY;
CREATE POLICY revenue_view ON governance.revenue_tracking FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Grant permissions
GRANT SELECT ON governance.compliance_scorecards TO authenticated;
GRANT SELECT ON governance.compliance_insurance_policies TO authenticated;
GRANT SELECT ON governance.compliance_certificates TO authenticated;
