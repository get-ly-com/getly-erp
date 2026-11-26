-- Governance OS Phase 2: Ecosystem Governance + Tokenization
-- Migration 1630: Ecosystem partner network + compliance scoring + tokens

CREATE TABLE governance.ecosystem_partners (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  partner_id BIGINT NOT NULL,
  partner_name VARCHAR(255) NOT NULL,
  partner_type VARCHAR(20), -- vendor, supplier, customer, integrator
  country_code VARCHAR(2),
  industry_id BIGINT,
  onboarded_at TIMESTAMP DEFAULT NOW(),
  status VARCHAR(20) DEFAULT 'active', -- active, suspended, banned
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(tenant_id, partner_id)
);

-- Partner compliance scores: Real-time vendor compliance ranking
CREATE TABLE governance.partner_compliance_scores (
  id BIGSERIAL PRIMARY KEY,
  partner_id BIGINT NOT NULL REFERENCES governance.ecosystem_partners(id),
  compliance_score SMALLINT DEFAULT 100, -- 0-100
  violations_count INT DEFAULT 0,
  audit_findings INT DEFAULT 0,
  last_audit_date DATE,
  penalties_assessed NUMERIC(15,2) DEFAULT 0,
  penalties_avoided NUMERIC(15,2) DEFAULT 0,
  score_timestamp TIMESTAMP DEFAULT NOW(),
  score_valid_until TIMESTAMP,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_partner_score (partner_id, compliance_score DESC)
);

-- Compliance tokens: Cryptographic proof of compliance
CREATE TABLE governance.compliance_tokens (
  id BIGSERIAL PRIMARY KEY,
  token_id VARCHAR(500) NOT NULL UNIQUE,
  issuer_tenant_id BIGINT NOT NULL,
  issuer_company_id BIGINT NOT NULL,
  verification_type VARCHAR(50), -- compliance_certificate, audit_proof, control_verification
  validity_period INT DEFAULT 365, -- days
  issued_at TIMESTAMP DEFAULT NOW(),
  expires_at TIMESTAMP,
  token_data TEXT NOT NULL, -- JSON: compliance details
  token_hash VARCHAR(500), -- SHA-256
  status VARCHAR(20) DEFAULT 'valid', -- valid, revoked, expired, challenged
  revoked_at TIMESTAMP,
  revocation_reason TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_token_issuer (issuer_tenant_id),
  INDEX idx_token_hash (token_hash),
  INDEX idx_token_expires (expires_at)
);

-- Transaction verification: Zero-trust token verification
CREATE TABLE governance.transaction_verification (
  id BIGSERIAL PRIMARY KEY,
  transaction_id BIGINT NOT NULL,
  verifier_id BIGINT NOT NULL,
  token_id VARCHAR(500) NOT NULL,
  verification_method VARCHAR(50), -- cryptographic_hash, blockchain, digital_signature
  verification_result VARCHAR(20), -- verified, failed, pending, challenged
  verification_timestamp TIMESTAMP DEFAULT NOW(),
  verified_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_verification_result (verification_result),
  UNIQUE(transaction_id, token_id)
);

-- Supply chain network effects: Ecosystem graph
CREATE TABLE governance.supply_chain_network (
  id BIGSERIAL PRIMARY KEY,
  source_partner_id BIGINT NOT NULL,
  target_partner_id BIGINT NOT NULL,
  relationship_type VARCHAR(50), -- supplies_to, buys_from, integrates_with
  trust_score SMALLINT DEFAULT 100, -- 0-100
  interaction_count INT DEFAULT 1,
  last_interaction TIMESTAMP,
  network_path_length SMALLINT, -- hops in graph
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(source_partner_id, target_partner_id, relationship_type)
);

-- Industry benchmarks: Anonymous compliance leaderboards
CREATE TABLE governance.industry_benchmarks (
  id BIGSERIAL PRIMARY KEY,
  industry_id BIGINT NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  benchmark_period DATE NOT NULL, -- month/quarter
  rank INT NOT NULL, -- anonymized rank
  avg_compliance_score SMALLINT,
  median_compliance_score SMALLINT,
  avg_violations_per_company INT,
  total_penalties_assessed NUMERIC(15,2),
  total_penalties_avoided NUMERIC(15,2),
  participating_companies INT,
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(industry_id, country_code, benchmark_period, rank)
);

-- RLS policies
ALTER TABLE governance.ecosystem_partners ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.partner_compliance_scores ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.compliance_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.transaction_verification ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.supply_chain_network ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.industry_benchmarks ENABLE ROW LEVEL SECURITY;

CREATE POLICY ecosystem_partners_tenant ON governance.ecosystem_partners FOR SELECT USING (tenant_id = auth.uid()::bigint);
CREATE POLICY partner_scores_tenant ON governance.partner_compliance_scores FOR SELECT USING (TRUE);
CREATE POLICY tokens_issuer ON governance.compliance_tokens FOR ALL USING (issuer_tenant_id = auth.uid()::bigint);
CREATE POLICY verification_public ON governance.transaction_verification FOR SELECT USING (TRUE);
CREATE POLICY benchmarks_public ON governance.industry_benchmarks FOR SELECT USING (TRUE);
