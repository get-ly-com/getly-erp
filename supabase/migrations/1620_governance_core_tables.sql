-- Governance OS Phase 1: Predictive + Self-Enforcing Core
-- Migration 1620: Core governance tables (regulations, compliance rules, audit trails)

CREATE SCHEMA IF NOT EXISTS governance;

-- Regulations table: All 189×1,350 regulatory rules
CREATE TABLE governance.regulations (
  id BIGSERIAL PRIMARY KEY,
  country_code VARCHAR(2) NOT NULL,
  industry_id BIGINT NOT NULL,
  regulation_name VARCHAR(255) NOT NULL,
  regulation_body VARCHAR(100) NOT NULL, -- e.g., "FDA", "GDPR", "CBDT"
  rule_description TEXT NOT NULL,
  effective_date DATE NOT NULL,
  expiration_date DATE,
  severity SMALLINT CHECK (severity BETWEEN 1 AND 5), -- 1=advisory, 5=criminal
  enforcement_body VARCHAR(100),
  penalty_range_min NUMERIC(15,2),
  penalty_range_max NUMERIC(15,2),
  executable_code TEXT, -- JSON: compliance rule as executable code
  last_updated TIMESTAMP DEFAULT NOW(),
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(country_code, industry_id, regulation_name)
);

-- Compliance rules: Executable compliance code per industry per country
CREATE TABLE governance.compliance_rules (
  id BIGSERIAL PRIMARY KEY,
  country_code VARCHAR(2) NOT NULL,
  industry_id BIGINT NOT NULL,
  rule_name VARCHAR(255) NOT NULL,
  rule_code TEXT NOT NULL, -- JSON: executable rule
  rule_version INT DEFAULT 1,
  compiled_at TIMESTAMP,
  compiled_by VARCHAR(100),
  status VARCHAR(20) DEFAULT 'draft', -- draft, compiled, deployed, failed
  last_executed TIMESTAMP,
  execution_count INT DEFAULT 0,
  error_log TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(country_code, industry_id, rule_name, rule_version)
);

-- Transaction audit trail: Every transaction + compliance check
CREATE TABLE governance.transaction_audit_trail (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  transaction_id BIGINT NOT NULL,
  transaction_type VARCHAR(50), -- invoice, expense, payroll, etc.
  transaction_amount NUMERIC(15,2),
  country_code VARCHAR(2),
  industry_id BIGINT,
  compliance_checks_run TEXT[], -- array of rule names checked
  violations_found TEXT[], -- array of violations
  compliance_score SMALLINT, -- 0-100
  compliance_status VARCHAR(20), -- compliant, violation, review, blocked
  evidence_token VARCHAR(500), -- cryptographic compliance proof
  audit_timestamp TIMESTAMP DEFAULT NOW(),
  auditor_id BIGINT,
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_transaction (transaction_id),
  INDEX idx_compliance_status (compliance_status)
);

-- Violation predictions: 90-day forward violations (ML predictions)
CREATE TABLE governance.violation_predictions (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  predicted_violation_type VARCHAR(100),
  violation_severity SMALLINT,
  estimated_violation_date DATE,
  days_ahead INT,
  confidence_score SMALLINT, -- 0-100
  prevention_actions TEXT[], -- recommended actions
  predicted_penalty NUMERIC(15,2),
  model_version VARCHAR(20),
  status VARCHAR(20) DEFAULT 'predicted', -- predicted, prevented, occurred
  prevention_applied TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_tenant_days_ahead (tenant_id, days_ahead)
);

-- Control evidence: Cryptographic compliance tokens
CREATE TABLE governance.control_evidence (
  id BIGSERIAL PRIMARY KEY,
  tenant_id BIGINT NOT NULL,
  company_id BIGINT NOT NULL,
  control_id VARCHAR(100),
  evidence_type VARCHAR(50), -- compliance_token, audit_proof, control_execution
  evidence_hash VARCHAR(500), -- SHA-256 cryptographic hash
  evidence_data TEXT, -- JSON: control evidence
  verification_status VARCHAR(20) DEFAULT 'generated', -- generated, verified, challenged
  verified_by BIGINT,
  verified_at TIMESTAMP,
  token_expires_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_evidence_hash (evidence_hash)
);

-- Indexes for performance
CREATE INDEX idx_regulations_country_industry ON governance.regulations(country_code, industry_id);
CREATE INDEX idx_compliance_rules_country_industry ON governance.compliance_rules(country_code, industry_id);
CREATE INDEX idx_audit_trail_tenant ON governance.transaction_audit_trail(tenant_id);
CREATE INDEX idx_violations_predicted_days ON governance.violation_predictions(tenant_id, days_ahead DESC);

-- RLS (Row Level Security) policies
ALTER TABLE governance.regulations ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.compliance_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.transaction_audit_trail ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.violation_predictions ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.control_evidence ENABLE ROW LEVEL SECURITY;

CREATE POLICY governance_regulations_read ON governance.regulations FOR SELECT USING (TRUE);
CREATE POLICY governance_compliance_rules_tenant ON governance.compliance_rules FOR ALL USING (TRUE);
CREATE POLICY governance_audit_trail_tenant ON governance.transaction_audit_trail FOR SELECT USING (tenant_id = auth.uid()::bigint OR auth.role() = 'authenticated');
CREATE POLICY governance_violations_tenant ON governance.violation_predictions FOR SELECT USING (tenant_id = auth.uid()::bigint OR auth.role() = 'authenticated');
CREATE POLICY governance_evidence_tenant ON governance.control_evidence FOR ALL USING (tenant_id = auth.uid()::bigint OR auth.role() = 'authenticated');
