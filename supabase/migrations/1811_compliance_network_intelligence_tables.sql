-- Migration 1811: Network Intelligence Phase 1 - Core Tables
-- Applied: 2026-11-26
-- Builds regulatory pattern tracking, transaction analysis, and compliance intelligence

CREATE SCHEMA IF NOT EXISTS compliance_network;

-- Table 1: Regulatory Patterns from Network
-- Tracks proven compliance patterns across all companies
CREATE TABLE compliance_network.regulatory_patterns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  country text NOT NULL,
  industry text NOT NULL,
  pattern_type text NOT NULL CHECK (pattern_type IN ('tax_filing', 'audit_response', 'regulatory_submission', 'compliance_control', 'exemption_claim')),
  compliance_outcome text NOT NULL CHECK (compliance_outcome IN ('passed', 'failed', 'pending_resolution', 'conditional_approval')),
  success_rate numeric NOT NULL DEFAULT 0 CHECK (success_rate >= 0 AND success_rate <= 1),
  total_cases integer NOT NULL DEFAULT 0,
  passed_cases integer NOT NULL DEFAULT 0,
  audit_history jsonb DEFAULT '[]'::jsonb,
  json_metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, country, industry, pattern_type)
);

CREATE INDEX idx_regulatory_patterns_tenant ON compliance_network.regulatory_patterns(tenant_id);
CREATE INDEX idx_regulatory_patterns_country ON compliance_network.regulatory_patterns(country);
CREATE INDEX idx_regulatory_patterns_industry ON compliance_network.regulatory_patterns(industry);
CREATE INDEX idx_regulatory_patterns_outcome ON compliance_network.regulatory_patterns(compliance_outcome);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION compliance_network.update_regulatory_patterns_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER regulatory_patterns_update_timestamp
BEFORE UPDATE ON compliance_network.regulatory_patterns
FOR EACH ROW
EXECUTE FUNCTION compliance_network.update_regulatory_patterns_timestamp();

-- Table 2: Transaction Patterns Analysis
-- Stores analyzed transaction patterns and their compliance implications
CREATE TABLE compliance_network.transaction_patterns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  pattern_hash text NOT NULL,
  pattern_name text NOT NULL,
  jurisdiction_route text NOT NULL,
  tax_impact numeric NOT NULL,
  compliance_risk numeric NOT NULL CHECK (compliance_risk >= 0 AND compliance_risk <= 1),
  frequency integer NOT NULL DEFAULT 0,
  ai_confidence numeric NOT NULL CHECK (ai_confidence >= 0 AND ai_confidence <= 1),
  sample_transactions jsonb DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, pattern_hash)
);

CREATE INDEX idx_transaction_patterns_tenant ON compliance_network.transaction_patterns(tenant_id);
CREATE INDEX idx_transaction_patterns_hash ON compliance_network.transaction_patterns(pattern_hash);
CREATE INDEX idx_transaction_patterns_risk ON compliance_network.transaction_patterns(compliance_risk);

CREATE OR REPLACE FUNCTION compliance_network.update_transaction_patterns_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER transaction_patterns_update_timestamp
BEFORE UPDATE ON compliance_network.transaction_patterns
FOR EACH ROW
EXECUTE FUNCTION compliance_network.update_transaction_patterns_timestamp();

-- Table 3: Audit Feedback Logs
-- Tracks audit outcomes and resolutions to train the network
CREATE TABLE compliance_network.audit_feedback_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  transaction_id text NOT NULL,
  audit_outcome text NOT NULL CHECK (audit_outcome IN ('passed', 'failed', 'exception', 'approved_with_conditions')),
  audit_findings text,
  resolution text,
  learning_applied text,
  confidence_score numeric DEFAULT 0.5,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_audit_feedback_tenant ON compliance_network.audit_feedback_logs(tenant_id);
CREATE INDEX idx_audit_feedback_company ON compliance_network.audit_feedback_logs(company_id);
CREATE INDEX idx_audit_feedback_outcome ON compliance_network.audit_feedback_logs(audit_outcome);

CREATE OR REPLACE FUNCTION compliance_network.update_audit_feedback_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER audit_feedback_update_timestamp
BEFORE UPDATE ON compliance_network.audit_feedback_logs
FOR EACH ROW
EXECUTE FUNCTION compliance_network.update_audit_feedback_timestamp();

-- RLS Policies
ALTER TABLE compliance_network.regulatory_patterns ENABLE ROW LEVEL SECURITY;
CREATE POLICY select_regulatory_patterns ON compliance_network.regulatory_patterns
  FOR SELECT USING (tenant_id = auth.uid()::text::uuid);

ALTER TABLE compliance_network.transaction_patterns ENABLE ROW LEVEL SECURITY;
CREATE POLICY select_transaction_patterns ON compliance_network.transaction_patterns
  FOR SELECT USING (tenant_id = auth.uid()::text::uuid);

ALTER TABLE compliance_network.audit_feedback_logs ENABLE ROW LEVEL SECURITY;
CREATE POLICY select_audit_feedback ON compliance_network.audit_feedback_logs
  FOR SELECT USING (tenant_id = auth.uid()::text::uuid);
