-- GODMODE GOVERNANCE PHASE 2: ECOSYSTEM GOVERNANCE + TOKENIZATION (2300-2310)
-- Supply chain compliance network, cryptographic tokens, real-time vendor scoring, benchmarking

CREATE SCHEMA IF NOT EXISTS governance_ecosystem;

-- ============================================================================
-- PHASE 2: ECOSYSTEM PARTNER NETWORK
-- ============================================================================

-- Ecosystem partners (vendors, suppliers, customers)
CREATE TABLE governance_ecosystem.ecosystem_partners (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Partner identification
  partner_id VARCHAR NOT NULL,
  partner_name VARCHAR NOT NULL,
  partner_type VARCHAR NOT NULL, -- 'supplier', 'vendor', 'customer', 'partner'
  relationship_started_at TIMESTAMP DEFAULT now(),

  -- Industry & geography
  industry_code VARCHAR,
  industry_name VARCHAR,
  country_code VARCHAR,

  -- Compliance status
  is_active BOOLEAN DEFAULT TRUE,
  min_compliance_threshold NUMERIC DEFAULT 75, -- Auto-block if below
  auto_block_non_compliant BOOLEAN DEFAULT TRUE,

  -- Governance tier
  governance_tier VARCHAR DEFAULT 'standard', -- 'standard', 'premium', 'critical'
  verification_required BOOLEAN DEFAULT FALSE,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  UNIQUE(tenant_id, partner_id)
);

CREATE INDEX idx_partners_tenant ON governance_ecosystem.ecosystem_partners(tenant_id);
CREATE INDEX idx_partners_active ON governance_ecosystem.ecosystem_partners(is_active);
CREATE INDEX idx_partners_industry ON governance_ecosystem.ecosystem_partners(industry_code);

-- Real-time partner compliance scores
CREATE TABLE governance_ecosystem.partner_compliance_scores (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  partner_id UUID NOT NULL REFERENCES governance_ecosystem.ecosystem_partners(id) ON DELETE CASCADE,

  -- Compliance calculation
  compliance_score NUMERIC NOT NULL DEFAULT 0, -- 0-100
  score_calculated_at TIMESTAMP DEFAULT now(),
  next_recalc_at TIMESTAMP,

  -- Scoring breakdown
  regulatory_compliance NUMERIC DEFAULT 0, -- 0-100
  control_effectiveness NUMERIC DEFAULT 0, -- 0-100
  audit_readiness NUMERIC DEFAULT 0, -- 0-100
  violation_history_score NUMERIC DEFAULT 0, -- 0-100 (lower = more violations)

  -- Violations
  total_violations INT DEFAULT 0,
  violations_90days INT DEFAULT 0,
  violations_30days INT DEFAULT 0,

  -- Trend
  score_trend VARCHAR, -- 'improving', 'stable', 'declining'
  score_change_percentage NUMERIC,

  -- Leaderboard position
  rank_in_industry INT,
  rank_in_country INT,
  percentile_in_industry NUMERIC, -- 0-100

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  UNIQUE(partner_id)
);

CREATE INDEX idx_partner_scores_rank ON governance_ecosystem.partner_compliance_scores(rank_in_industry);
CREATE INDEX idx_partner_scores_percentile ON governance_ecosystem.partner_compliance_scores(percentile_in_industry DESC);

-- Cryptographic compliance tokens
CREATE TABLE governance_ecosystem.compliance_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Token issuer
  issuer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  issuer_name VARCHAR NOT NULL,

  -- Token details
  token_type VARCHAR NOT NULL, -- 'compliance_proof', 'audit_ready', 'certification', 'benchmark'
  token_value VARCHAR NOT NULL UNIQUE, -- Cryptographic hash
  token_public_key VARCHAR, -- Can be shared
  token_signature VARCHAR NOT NULL, -- Signature for verification

  -- What is being verified
  verification_target VARCHAR, -- 'company', 'transaction', 'audit_period', 'industry_standing'
  verification_data JSONB, -- {compliance_score: 95, audit_date: '2026-11-26', violations: 0}

  -- Validity
  issued_at TIMESTAMP DEFAULT now(),
  expires_at TIMESTAMP NOT NULL,
  revoked_at TIMESTAMP,
  is_revoked BOOLEAN DEFAULT FALSE,

  -- Verification count
  verification_count INT DEFAULT 0,
  last_verified_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_tokens_issuer ON governance_ecosystem.compliance_tokens(issuer_tenant_id);
CREATE INDEX idx_tokens_type ON governance_ecosystem.compliance_tokens(token_type);
CREATE INDEX idx_tokens_expires ON governance_ecosystem.compliance_tokens(expires_at DESC);
CREATE INDEX idx_tokens_public_key ON governance_ecosystem.compliance_tokens(token_public_key);

-- Transaction-level token verification
CREATE TABLE governance_ecosystem.transaction_verification (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Transaction being verified
  transaction_id VARCHAR NOT NULL,
  transaction_type VARCHAR NOT NULL, -- 'payment', 'order', 'contract', 'shipment'
  tenant_id UUID NOT NULL,

  -- Parties involved
  initiator_id UUID, -- Supplier/vendor doing the transaction
  receiver_id UUID, -- Customer receiving

  -- Token verification
  token_id UUID REFERENCES governance_ecosystem.compliance_tokens(id),
  token_verified BOOLEAN DEFAULT FALSE,
  verification_status VARCHAR, -- 'pending', 'verified', 'failed', 'expired'
  verification_error TEXT,

  -- Verification details
  verified_at TIMESTAMP,
  verified_by_entity VARCHAR,

  -- Transaction can proceed?
  can_proceed BOOLEAN DEFAULT FALSE,
  block_reason TEXT,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_tx_verification_tx ON governance_ecosystem.transaction_verification(transaction_id);
CREATE INDEX idx_tx_verification_verified ON governance_ecosystem.transaction_verification(token_verified);
CREATE INDEX idx_tx_verification_status ON governance_ecosystem.transaction_verification(verification_status);

-- Supply chain network graph
CREATE TABLE governance_ecosystem.supply_chain_network (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Network edge
  upstream_partner_id UUID NOT NULL REFERENCES governance_ecosystem.ecosystem_partners(id) ON DELETE CASCADE,
  downstream_partner_id UUID NOT NULL REFERENCES governance_ecosystem.ecosystem_partners(id) ON DELETE CASCADE,

  -- Relationship
  relationship_type VARCHAR NOT NULL, -- 'direct_supplier', 'raw_material', 'component', 'distributor', 'reseller'
  volume_annual NUMERIC, -- Annual transaction volume
  critical_supply BOOLEAN DEFAULT FALSE, -- Is this critical to business?

  -- Risk assessment
  supply_chain_risk_score NUMERIC DEFAULT 0, -- 0-100 (higher = more risky)
  diversification_level INT, -- How many alternatives exist
  concentration_percentage NUMERIC, -- % of this category sourced from this partner

  -- Network health
  avg_delivery_time_days INT,
  on_time_delivery_percentage NUMERIC,
  quality_issues INT,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  UNIQUE(upstream_partner_id, downstream_partner_id)
);

CREATE INDEX idx_supply_chain_upstream ON governance_ecosystem.supply_chain_network(upstream_partner_id);
CREATE INDEX idx_supply_chain_downstream ON governance_ecosystem.supply_chain_network(downstream_partner_id);
CREATE INDEX idx_supply_chain_risk ON governance_ecosystem.supply_chain_network(supply_chain_risk_score DESC);

-- ============================================================================
-- BENCHMARKING & LEADERBOARDS
-- ============================================================================

-- Industry benchmarks (anonymous compliance rankings)
CREATE TABLE governance_ecosystem.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Benchmark period
  benchmark_date DATE NOT NULL,
  industry_code VARCHAR NOT NULL,
  country_code VARCHAR,

  -- Rankings
  total_companies_ranked INT,
  avg_compliance_score NUMERIC,
  median_compliance_score NUMERIC,

  -- Distribution
  percentile_90_score NUMERIC, -- Top 10%
  percentile_75_score NUMERIC,
  percentile_50_score NUMERIC, -- Median
  percentile_25_score NUMERIC,
  percentile_10_score NUMERIC, -- Bottom 10%

  -- Trend
  avg_score_last_month NUMERIC,
  score_improvement_percentage NUMERIC, -- vs last month

  created_at TIMESTAMP DEFAULT now(),

  UNIQUE(benchmark_date, industry_code, country_code)
);

CREATE INDEX idx_benchmark_date ON governance_ecosystem.industry_benchmarks(benchmark_date DESC);
CREATE INDEX idx_benchmark_industry ON governance_ecosystem.industry_benchmarks(industry_code);

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT ALL ON SCHEMA governance_ecosystem TO authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA governance_ecosystem TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA governance_ecosystem TO authenticated;
