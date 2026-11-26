-- Phase 4: Bank Partnership Configuration
-- Migration 1827: Bank API integrations and revenue sharing
-- Revenue model: 2% of interest on loans approved via Getly certificates
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS compliance_insurance.bank_partnerships (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_name TEXT NOT NULL UNIQUE,
  bank_code TEXT NOT NULL UNIQUE,
  api_endpoint TEXT NOT NULL,
  api_version TEXT DEFAULT '1.0',
  revenue_share_percent DECIMAL(5,2) NOT NULL DEFAULT 2.0 CHECK (revenue_share_percent > 0 AND revenue_share_percent <= 100),
  verification_integration TEXT NOT NULL CHECK (verification_integration IN ('async', 'sync', 'webhook')),
  certificate_acceptance_rules JSONB NOT NULL, -- {min_score: 60, countries: ['US', 'GB', 'CA'], accept_expired: false}
  api_key_encrypted TEXT,
  api_secret_encrypted TEXT,
  verification_callback_url TEXT,
  rate_limit_per_hour INT DEFAULT 1000,
  is_active BOOLEAN DEFAULT true,
  total_loans_verified INT DEFAULT 0,
  total_interest_earned DECIMAL(15,2) DEFAULT 0,
  last_verification_date TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_bank_partnerships_active ON compliance_insurance.bank_partnerships(is_active);
CREATE INDEX idx_bank_partnerships_code ON compliance_insurance.bank_partnerships(bank_code);

-- Bank partnership transaction log
CREATE TABLE IF NOT EXISTS compliance_insurance.bank_partnership_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_id UUID NOT NULL REFERENCES compliance_insurance.bank_partnerships(id) ON DELETE CASCADE,
  certificate_id UUID NOT NULL REFERENCES compliance_insurance.compliance_certificates(id) ON DELETE CASCADE,
  loan_amount DECIMAL(15,2) NOT NULL,
  interest_rate DECIMAL(5,2) NOT NULL,
  interest_earned DECIMAL(15,2) NOT NULL,
  getly_revenue_share DECIMAL(15,2) NOT NULL,
  loan_date DATE NOT NULL,
  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'completed', 'defaulted', 'cancelled')),
  transaction_hash TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_bank_transactions_bank ON compliance_insurance.bank_partnership_transactions(bank_id);
CREATE INDEX idx_bank_transactions_cert ON compliance_insurance.bank_partnership_transactions(certificate_id);
CREATE INDEX idx_bank_transactions_date ON compliance_insurance.bank_partnership_transactions(loan_date);
CREATE INDEX idx_bank_transactions_status ON compliance_insurance.bank_partnership_transactions(status);

-- Pre-configured top 10 banks
INSERT INTO compliance_insurance.bank_partnerships (bank_name, bank_code, api_endpoint, certificate_acceptance_rules, verification_integration, is_active) VALUES
('Citibank', 'CITI', 'https://api.citibank.com/v1/lending/verify-compliance', '{"min_score": 60, "countries": ["US", "GB", "CA", "AU", "SG"], "accept_expired": false, "max_cert_age_days": 90}', 'sync', true),
('HSBC', 'HSBC', 'https://api.hsbc.com/v2/corporate-banking/verify-cert', '{"min_score": 65, "countries": ["GB", "HK", "SG", "US"], "accept_expired": false}', 'async', true),
('JPMorgan Chase', 'JPM', 'https://api.jpmorganchase.com/v1/treasury/verify-compliance', '{"min_score": 70, "countries": ["US"], "accept_expired": false}', 'sync', true),
('Goldman Sachs', 'GS', 'https://api.goldmansachs.com/v1/lending/verify', '{"min_score": 75, "countries": ["US", "GB", "JP"], "accept_expired": false}', 'sync', true),
('Bank of America', 'BAC', 'https://api.bofa.com/v2/lending/verify-certificate', '{"min_score": 60, "countries": ["US"], "accept_expired": false}', 'webhook', true),
('Wells Fargo', 'WFC', 'https://api.wellsfargo.com/v1/commercial/verify-compliance', '{"min_score": 65, "countries": ["US"], "accept_expired": false}', 'async', true),
('Deutsche Bank', 'DB', 'https://api.deutschebank.com/v1/lending/verify-cert', '{"min_score": 70, "countries": ["DE", "GB", "US", "CH"], "accept_expired": false}', 'sync', true),
('Barclays', 'BARC', 'https://api.barclays.com/v2/corporate/verify-compliance', '{"min_score": 65, "countries": ["GB", "US"], "accept_expired": false}', 'async', true),
('ING', 'ING', 'https://api.ing.com/v1/lending/verify', '{"min_score": 60, "countries": ["NL", "BE", "DE", "GB"], "accept_expired": false}', 'sync', true),
('Santander', 'SANTANDER', 'https://api.santander.com/v1/lending/verify-cert', '{"min_score": 60, "countries": ["ES", "PT", "MX", "BR", "CL"], "accept_expired": false}', 'webhook', true);

-- Grant table permissions
GRANT SELECT ON compliance_insurance.bank_partnerships TO authenticated;
GRANT SELECT ON compliance_insurance.bank_partnership_transactions TO authenticated;
