-- Governance OS Phase 2: Ecosystem Governance
-- Migration 1621: Supplier/vendor compliance network and tokenization
-- Applied: 2026-11-26

-- Compliance Ecosystem Partners
CREATE TABLE IF NOT EXISTS governance.ecosystem_partners (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_type TEXT NOT NULL CHECK (partner_type IN ('supplier', 'vendor', 'customer', 'partner', 'contractor')),
  partner_name TEXT NOT NULL,
  partner_email TEXT,
  partner_country TEXT,
  partner_industry TEXT,
  compliance_status TEXT CHECK (compliance_status IN ('compliant', 'non-compliant', 'at-risk', 'pending', 'suspended')) DEFAULT 'pending',
  compliance_score NUMERIC CHECK (compliance_score >= 0 AND compliance_score <= 100),
  last_verified_at TIMESTAMP,
  verification_expires_at TIMESTAMP,
  metadata JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, partner_email)
);

-- Compliance Tokens: Cryptographic proof of compliance for ecosystem verification
CREATE TABLE IF NOT EXISTS governance.compliance_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ecosystem_partner_id UUID REFERENCES governance.ecosystem_partners(id) ON DELETE CASCADE,
  token_type TEXT NOT NULL CHECK (token_type IN ('compliance_cert', 'audit_proof', 'verification_scan')),
  token_value TEXT NOT NULL UNIQUE, -- Cryptographic token
  compliance_score INT CHECK (compliance_score >= 0 AND compliance_score <= 100),
  verification_timestamp TIMESTAMP NOT NULL,
  expires_at TIMESTAMP,
  issued_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  issued_by_name TEXT,
  status TEXT CHECK (status IN ('active', 'expired', 'revoked')) DEFAULT 'active',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Industry Compliance Benchmarking: Anonymous compliance scores by industry
CREATE TABLE IF NOT EXISTS governance.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,
  average_compliance_score NUMERIC,
  median_compliance_score NUMERIC,
  highest_compliance_score NUMERIC,
  lowest_compliance_score NUMERIC,
  total_companies_benchmarked INT,
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, industry_code, jurisdiction)
);

-- Compliance Network Leaderboard: Visible to all (ranked anonymously)
CREATE TABLE IF NOT EXISTS governance.compliance_leaderboard (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_rank INT,
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,
  compliance_score NUMERIC,
  company_name_hash TEXT, -- Hash to maintain anonymity
  verification_count INT,
  audit_pass_rate NUMERIC,
  violation_count INT,
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, industry_code, jurisdiction, company_rank)
);

-- Governance Network Events: Track ecosystem governance activities
CREATE TABLE IF NOT EXISTS governance.network_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL CHECK (event_type IN ('partner_joined', 'compliance_verified', 'token_issued', 'violation_detected', 'compliance_improved', 'audit_passed')),
  ecosystem_partner_id UUID REFERENCES governance.ecosystem_partners(id) ON DELETE SET NULL,
  event_data JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_ecosystem_partners_tenant_status ON governance.ecosystem_partners(tenant_id, compliance_status);
CREATE INDEX idx_ecosystem_partners_country ON governance.ecosystem_partners(partner_country);
CREATE INDEX idx_compliance_tokens_tenant_active ON governance.compliance_tokens(tenant_id, status);
CREATE INDEX idx_compliance_tokens_expires ON governance.compliance_tokens(expires_at);
CREATE INDEX idx_benchmarks_industry_jurisdiction ON governance.industry_benchmarks(industry_code, jurisdiction);
CREATE INDEX idx_leaderboard_industry_jurisdiction_score ON governance.compliance_leaderboard(industry_code, jurisdiction, compliance_score DESC);
CREATE INDEX idx_network_events_tenant_type ON governance.network_events(tenant_id, event_type);

-- RLS Policies
ALTER TABLE governance.ecosystem_partners ENABLE ROW LEVEL SECURITY;
CREATE POLICY ecosystem_partners_view ON governance.ecosystem_partners FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));
CREATE POLICY ecosystem_partners_insert ON governance.ecosystem_partners FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

ALTER TABLE governance.compliance_tokens ENABLE ROW LEVEL SECURITY;
CREATE POLICY compliance_tokens_view ON governance.compliance_tokens FOR SELECT
  USING (TRUE); -- Public verification
CREATE POLICY compliance_tokens_insert ON governance.compliance_tokens FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'compliance')));

ALTER TABLE governance.industry_benchmarks ENABLE ROW LEVEL SECURITY;
CREATE POLICY benchmarks_view ON governance.industry_benchmarks FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

ALTER TABLE governance.compliance_leaderboard ENABLE ROW LEVEL SECURITY;
CREATE POLICY leaderboard_view ON governance.compliance_leaderboard FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

-- Grant permissions
GRANT SELECT ON governance.compliance_tokens TO authenticated;
GRANT SELECT ON governance.industry_benchmarks TO authenticated;
GRANT SELECT ON governance.compliance_leaderboard TO authenticated;
