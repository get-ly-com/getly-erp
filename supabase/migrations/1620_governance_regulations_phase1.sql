-- Governance OS Phase 1: Regulations and Compliance Rules
-- Migration 1620: Core governance tables for predictive violations and self-enforcing rules
-- Applied: 2026-11-26

CREATE SCHEMA IF NOT EXISTS governance;
GRANT USAGE ON SCHEMA governance TO authenticated;

-- Regulations: Federal/Country-specific regulations mapped to 189 countries
CREATE TABLE IF NOT EXISTS governance.regulations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT,
  jurisdiction TEXT NOT NULL, -- e.g., 'US', 'UK', 'DE', 'AE', 'SG', etc.
  industry_code TEXT, -- mapped to 1,350 industries
  regulation_type TEXT NOT NULL CHECK (regulation_type IN ('tax', 'labor', 'financial', 'data', 'environmental', 'health', 'trade', 'other')),
  effective_date DATE,
  expiry_date DATE,
  enforcement_level TEXT CHECK (enforcement_level IN ('mandatory', 'recommended', 'aspirational')),
  penalty_amount NUMERIC,
  penalty_currency TEXT,
  penalty_type TEXT, -- 'fine', 'revocation', 'audit', 'warning'
  source_url TEXT,
  status TEXT CHECK (status IN ('active', 'draft', 'archived', 'pending')) DEFAULT 'active',
  metadata JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, code, jurisdiction)
);

-- Compliance Rules: Auto-generated executable rules from regulations
CREATE TABLE IF NOT EXISTS governance.compliance_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  regulation_id UUID NOT NULL REFERENCES governance.regulations(id) ON DELETE CASCADE,
  rule_code TEXT NOT NULL,
  rule_name TEXT NOT NULL,
  rule_description TEXT,
  rule_type TEXT CHECK (rule_type IN ('approval', 'transaction', 'report', 'audit', 'exception')),
  compiled_code TEXT, -- PostgreSQL/JSON rule definition
  threshold_amount NUMERIC,
  threshold_unit TEXT,
  approval_required BOOLEAN DEFAULT FALSE,
  escalation_path TEXT[], -- ['manager', 'director', 'cfo', 'board']
  violation_severity TEXT CHECK (violation_severity IN ('critical', 'high', 'medium', 'low')),
  auto_enforcement BOOLEAN DEFAULT TRUE, -- Auto-block or auto-approve
  status TEXT CHECK (status IN ('active', 'inactive', 'paused')) DEFAULT 'active',
  last_compiled_at TIMESTAMP,
  metadata JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, rule_code)
);

-- Violation Predictions: AI-predicted violations 90 days ahead
CREATE TABLE IF NOT EXISTS governance.violation_predictions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID,
  regulation_id UUID REFERENCES governance.regulations(id) ON DELETE SET NULL,
  rule_id UUID REFERENCES governance.compliance_rules(id) ON DELETE SET NULL,
  prediction_date DATE NOT NULL,
  days_ahead_to_violation INT, -- e.g., 45 means violation will occur in 45 days
  violation_type TEXT NOT NULL,
  violation_description TEXT,
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 100),
  predicted_impact TEXT, -- 'financial', 'operational', 'reputational'
  prevention_actions TEXT[], -- Auto-suggested remediation steps
  estimated_cost_to_remediate NUMERIC,
  status TEXT CHECK (status IN ('open', 'remediated', 'dismissed', 'triggered')) DEFAULT 'open',
  triggered_actual_violation_id UUID,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Transaction Audit Trail: Real-time compliance verification
CREATE TABLE IF NOT EXISTS governance.transaction_audit_trail (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  transaction_id UUID NOT NULL,
  transaction_type TEXT, -- 'approval', 'expense', 'purchase', 'payroll', etc.
  transaction_amount NUMERIC,
  transaction_currency TEXT,
  rules_checked TEXT[], -- Rules applied to this transaction
  compliance_status TEXT CHECK (compliance_status IN ('approved', 'blocked', 'flagged', 'exception')) DEFAULT 'approved',
  rules_violated TEXT[],
  approval_chain TEXT[], -- ['manager_approved', 'director_approved', 'cfo_approved']
  approval_timestamps TIMESTAMP[],
  evidence_tokens TEXT[], -- Cryptographic compliance tokens
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Control Evidence: Cryptographic proof of control execution
CREATE TABLE IF NOT EXISTS governance.control_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL,
  evidence_type TEXT NOT NULL CHECK (evidence_type IN ('token', 'approval', 'report', 'audit', 'scan')),
  evidence_data JSONB NOT NULL,
  cryptographic_hash TEXT, -- SHA-256 hash of evidence
  verification_token TEXT, -- Unique token for instant verification
  verified_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  verified_at TIMESTAMP,
  status TEXT CHECK (status IN ('pending', 'verified', 'expired')) DEFAULT 'pending',
  expires_at TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE governance.regulations ENABLE ROW LEVEL SECURITY;
CREATE POLICY governance_regulations_view ON governance.regulations FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));
CREATE POLICY governance_regulations_insert ON governance.regulations FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'compliance')));

ALTER TABLE governance.compliance_rules ENABLE ROW LEVEL SECURITY;
CREATE POLICY governance_rules_view ON governance.compliance_rules FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));
CREATE POLICY governance_rules_insert ON governance.compliance_rules FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'compliance')));

ALTER TABLE governance.violation_predictions ENABLE ROW LEVEL SECURITY;
CREATE POLICY governance_predictions_view ON governance.violation_predictions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));

ALTER TABLE governance.transaction_audit_trail ENABLE ROW LEVEL SECURITY;
CREATE POLICY governance_audit_trail_view ON governance.transaction_audit_trail FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));

ALTER TABLE governance.control_evidence ENABLE ROW LEVEL SECURITY;
CREATE POLICY governance_evidence_view ON governance.control_evidence FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));

-- Indexes for performance
CREATE INDEX idx_governance_regulations_tenant_jurisdiction ON governance.regulations(tenant_id, jurisdiction);
CREATE INDEX idx_governance_regulations_industry ON governance.regulations(industry_code);
CREATE INDEX idx_governance_rules_tenant_status ON governance.compliance_rules(tenant_id, status);
CREATE INDEX idx_governance_predictions_tenant_days ON governance.violation_predictions(tenant_id, days_ahead_to_violation);
CREATE INDEX idx_governance_audit_transaction ON governance.transaction_audit_trail(tenant_id, transaction_id);
CREATE INDEX idx_governance_evidence_control ON governance.control_evidence(tenant_id, control_id);

-- Grant permissions
GRANT SELECT ON ALL TABLES IN SCHEMA governance TO authenticated;
GRANT INSERT, UPDATE ON governance.violation_predictions TO authenticated;
GRANT INSERT ON governance.transaction_audit_trail TO authenticated;
GRANT INSERT ON governance.control_evidence TO authenticated;
