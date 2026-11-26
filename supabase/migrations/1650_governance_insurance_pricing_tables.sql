-- Governance OS Phase 4: Insurance Model + Outcome-Based Pricing
-- Migration 1650: Insurance policies + pricing metrics + revenue calculation

CREATE TABLE governance.compliance_insurance_policies (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  policy_name VARCHAR(255) NOT NULL,
  pricing_tier VARCHAR(20), -- passive, active, enterprise
  coverage_type VARCHAR(50), -- violation_prevention, penalty_insurance, audit_support
  monthly_base_fee NUMERIC(10,2),
  coverage_amount NUMERIC(15,2), -- max coverage per year
  deductible NUMERIC(10,2) DEFAULT 0,
  coverage_start_date DATE,
  coverage_end_date DATE,
  status VARCHAR(20) DEFAULT 'active', -- active, suspended, expired, cancelled
  stripe_subscription_id VARCHAR(255),
  penalty_prevented_this_period NUMERIC(15,2) DEFAULT 0,
  claims_filed INT DEFAULT 0,
  claims_paid NUMERIC(15,2) DEFAULT 0,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_status (status)
);

-- Compliance tokens sold: Certificates + licensing revenue
CREATE TABLE governance.compliance_tokens_sold (
  id BIGSERIAL PRIMARY KEY,
  token_id VARCHAR(500) NOT NULL UNIQUE,
  issuer_tenant_id BIGINT NOT NULL,
  buyer_tenant_id BIGINT,
  certificate_type VARCHAR(50), -- compliance_verification, audit_proof, industry_certification
  certificate_name VARCHAR(255),
  validity_days INT DEFAULT 365,
  price NUMERIC(10,2),
  status VARCHAR(20) DEFAULT 'sold', -- sold, active, expired, revoked
  sold_at TIMESTAMP DEFAULT NOW(),
  expires_at TIMESTAMP,
  revenue_recognized NUMERIC(10,2),
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_issuer (issuer_tenant_id),
  INDEX idx_expires_at (expires_at)
);

-- Penalty prevention records: Fines avoided + revenue attribution
CREATE TABLE governance.penalty_prevention_records (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  regulation_ref VARCHAR(255),
  violation_prevented_type VARCHAR(100),
  predicted_penalty_amount NUMERIC(15,2),
  penalty_tier SMALLINT, -- 1-5
  prevention_method VARCHAR(100), -- predictive_alert, auto_prevention, manual_override
  prevented_at TIMESTAMP DEFAULT NOW(),
  verification_proof TEXT, -- JSON: proof of prevention
  status VARCHAR(20) DEFAULT 'verified', -- verified, pending_verification, disputed
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_prevented_at (prevented_at DESC)
);

-- Outcome pricing metrics: All revenue calculation metrics
CREATE TABLE governance.outcome_pricing_metrics (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  billing_period_start DATE NOT NULL,
  billing_period_end DATE NOT NULL,
  pricing_tier VARCHAR(20),

  -- Metric: Violations prevented
  violations_prevented_count INT DEFAULT 0,
  violations_prevented_revenue NUMERIC(10,2) DEFAULT 0, -- $100 per violation

  -- Metric: Audit savings
  estimated_audit_hours_saved INT DEFAULT 0,
  audit_savings_value NUMERIC(10,2) DEFAULT 0, -- $200/hour

  -- Metric: Penalties avoided
  penalties_prevented_amount NUMERIC(15,2) DEFAULT 0,
  penalties_avoided_percentage NUMERIC(5,2) DEFAULT 0, -- 5-20%
  penalties_avoided_revenue NUMERIC(10,2) DEFAULT 0,

  -- Total outcome revenue this period
  total_outcome_revenue NUMERIC(10,2) DEFAULT 0,
  base_fee NUMERIC(10,2),
  total_billed NUMERIC(10,2),

  -- Compliance score (0-100)
  compliance_score SMALLINT DEFAULT 100,

  -- Status
  status VARCHAR(20) DEFAULT 'calculated', -- calculated, verified, invoiced, paid
  invoiced_at TIMESTAMP,
  paid_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_company_period (tenant_id, company_id, billing_period_end DESC)
);

-- Revenue calculation logs: Audit trail of all revenue calculations
CREATE TABLE governance.revenue_calculation_logs (
  id BIGSERIAL PRIMARY KEY,
  metric_id BIGINT NOT NULL REFERENCES governance.outcome_pricing_metrics(id),
  calculation_step VARCHAR(100), -- violations_counted, audit_savings_calculated, penalties_verified
  calculated_value NUMERIC(10,2),
  verification_status VARCHAR(20), -- pending, verified, disputed
  verified_by BIGINT,
  verified_at TIMESTAMP,
  notes TEXT,
  created_at TIMESTAMP DEFAULT NOW()
);

-- Subscription contracts: Pricing tier contracts
CREATE TABLE governance.subscription_contracts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  contract_start_date DATE,
  contract_end_date DATE,
  pricing_tier VARCHAR(20), -- passive, active, enterprise

  -- Passive tier: $5K/month base + $100 per violation
  passive_base_monthly NUMERIC(10,2) DEFAULT 5000,
  passive_per_violation NUMERIC(10,2) DEFAULT 100,

  -- Active tier: $20K/month + 20% audit savings + 5% penalties
  active_base_monthly NUMERIC(10,2) DEFAULT 20000,
  active_audit_savings_percent NUMERIC(5,2) DEFAULT 0.20,
  active_penalties_avoided_percent NUMERIC(5,2) DEFAULT 0.05,

  -- Enterprise: 15% fines prevented + ecosystem governance
  enterprise_fine_prevention_percent NUMERIC(5,2) DEFAULT 0.15,
  enterprise_ecosystem_governance BOOLEAN DEFAULT FALSE,
  enterprise_white_label BOOLEAN DEFAULT FALSE,

  -- Insurance add-on
  insurance_enabled BOOLEAN DEFAULT FALSE,
  insurance_coverage_amount NUMERIC(15,2),

  status VARCHAR(20) DEFAULT 'active', -- active, suspended, expired
  auto_renew BOOLEAN DEFAULT TRUE,
  cancellation_notice_days INT DEFAULT 30,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_company (tenant_id, company_id)
);

-- RLS policies
ALTER TABLE governance.compliance_insurance_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.compliance_tokens_sold ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.penalty_prevention_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.outcome_pricing_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.revenue_calculation_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.subscription_contracts ENABLE ROW LEVEL SECURITY;

CREATE POLICY insurance_policies_tenant ON governance.compliance_insurance_policies FOR ALL USING (tenant_id = auth.uid()::bigint);
CREATE POLICY tokens_sold_issuer ON governance.compliance_tokens_sold FOR SELECT USING (issuer_tenant_id = auth.uid()::bigint);
CREATE POLICY penalty_records_tenant ON governance.penalty_prevention_records FOR SELECT USING (tenant_id = auth.uid()::bigint);
CREATE POLICY pricing_metrics_tenant ON governance.outcome_pricing_metrics FOR ALL USING (tenant_id = auth.uid()::bigint);
CREATE POLICY calculation_logs_tenant ON governance.revenue_calculation_logs FOR SELECT USING (EXISTS (SELECT 1 FROM governance.outcome_pricing_metrics WHERE id = metric_id AND tenant_id = auth.uid()::bigint));
CREATE POLICY contracts_tenant ON governance.subscription_contracts FOR ALL USING (tenant_id = auth.uid()::bigint);
