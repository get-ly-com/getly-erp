-- Phase 4: Insurance Partnership Configuration
-- Migration 1828: Insurance company integrations and revenue sharing
-- Revenue model: 1% of premiums on policies issued via Getly certificates
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS compliance_insurance.insurance_partnerships (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  insurance_name TEXT NOT NULL UNIQUE,
  insurance_code TEXT NOT NULL UNIQUE,
  api_endpoint TEXT NOT NULL,
  api_version TEXT DEFAULT '1.0',
  premium_reduction_percent DECIMAL(5,2) NOT NULL DEFAULT 40.0 CHECK (premium_reduction_percent > 0 AND premium_reduction_percent <= 100),
  revenue_share_percent DECIMAL(5,2) NOT NULL DEFAULT 1.0 CHECK (revenue_share_percent > 0 AND revenue_share_percent <= 100),
  risk_score_integration TEXT NOT NULL CHECK (risk_score_integration IN ('api', 'webhook', 'batch')),
  certificate_validation JSONB NOT NULL, -- {min_score: 70, max_cert_age_days: 90, country_restrictions: []}
  api_key_encrypted TEXT,
  api_secret_encrypted TEXT,
  webhook_url TEXT,
  rate_limit_per_hour INT DEFAULT 500,
  is_active BOOLEAN DEFAULT true,
  total_policies_issued INT DEFAULT 0,
  total_premiums_earned DECIMAL(15,2) DEFAULT 0,
  last_policy_date TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_insurance_partnerships_active ON compliance_insurance.insurance_partnerships(is_active);
CREATE INDEX idx_insurance_partnerships_code ON compliance_insurance.insurance_partnerships(insurance_code);

-- Insurance partnership transaction log (policies enabled by Getly verification)
CREATE TABLE IF NOT EXISTS compliance_insurance.insurance_partnership_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  insurer_id UUID NOT NULL REFERENCES compliance_insurance.insurance_partnerships(id) ON DELETE CASCADE,
  certificate_id UUID NOT NULL REFERENCES compliance_insurance.compliance_certificates(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  policy_number TEXT NOT NULL,
  base_premium DECIMAL(15,2) NOT NULL,
  discount_percent DECIMAL(5,2) NOT NULL,
  final_premium DECIMAL(15,2) NOT NULL,
  getly_revenue_share DECIMAL(15,2) NOT NULL,
  coverage_start_date DATE NOT NULL,
  coverage_end_date DATE NOT NULL,
  policy_status TEXT DEFAULT 'active' CHECK (policy_status IN ('active', 'claimed', 'expired', 'cancelled')),
  transaction_hash TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_insurance_transactions_insurer ON compliance_insurance.insurance_partnership_transactions(insurer_id);
CREATE INDEX idx_insurance_transactions_cert ON compliance_insurance.insurance_partnership_transactions(certificate_id);
CREATE INDEX idx_insurance_transactions_company ON compliance_insurance.insurance_partnership_transactions(company_id);
CREATE INDEX idx_insurance_transactions_status ON compliance_insurance.insurance_partnership_transactions(policy_status);

-- Pre-configured top 5 insurers
INSERT INTO compliance_insurance.insurance_partnerships (insurance_name, insurance_code, api_endpoint, certificate_validation, risk_score_integration, is_active) VALUES
('Allianz', 'ALLIANZ', 'https://api.allianz.com/v1/insurance/verify-compliance', '{"min_score": 70, "max_cert_age_days": 90, "country_restrictions": []}', 'api', true),
('AIG', 'AIG', 'https://api.aig.com/v2/risk-management/score', '{"min_score": 65, "max_cert_age_days": 90, "country_restrictions": ["IRAN", "NORTH_KOREA"]}', 'webhook', true),
('Berkshire Hathaway', 'BRK', 'https://api.berkshirehathaway.com/v1/enterprise-risk/verify', '{"min_score": 75, "max_cert_age_days": 90, "country_restrictions": []}', 'api', true),
('Zurich', 'ZURICH', 'https://api.zurich.com/v1/corporate/compliance-verify', '{"min_score": 70, "max_cert_age_days": 90, "country_restrictions": []}', 'batch', true),
('Swiss Re', 'SRE', 'https://api.swissre.com/v2/risk/verify-compliance', '{"min_score": 68, "max_cert_age_days": 90, "country_restrictions": []}', 'api', true);

-- Grant table permissions
GRANT SELECT ON compliance_insurance.insurance_partnerships TO authenticated;
GRANT SELECT ON compliance_insurance.insurance_partnership_transactions TO authenticated;
