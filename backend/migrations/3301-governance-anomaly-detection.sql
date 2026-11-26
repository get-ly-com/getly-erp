-- Layer 7: Self-Healing Governance - Anomaly Detection & Fraud Prevention
-- Creates governance schema with anomaly detection, fraud rules, and compliance tracking

CREATE SCHEMA IF NOT EXISTS governance;

-- Anomaly Detection Logs
CREATE TABLE governance.anomaly_detection_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  transaction_id UUID,
  anomaly_type TEXT NOT NULL CHECK (anomaly_type IN ('high_variance', 'counterparty_risk', 'compliance_breach', 'fraud_signal')),
  severity TEXT NOT NULL CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  sigma_deviation NUMERIC(8,2) NOT NULL,
  detected_at TIMESTAMP NOT NULL DEFAULT now(),
  auto_fix_applied BOOLEAN DEFAULT false,
  fix_details JSONB DEFAULT '{}'::jsonb,
  human_review_required BOOLEAN DEFAULT false,
  reviewed_by UUID,
  reviewed_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Fraud Detection Rules
CREATE TABLE governance.fraud_detection_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_name TEXT NOT NULL UNIQUE,
  rule_logic JSONB NOT NULL,
  sigma_threshold NUMERIC(5,2) NOT NULL,
  severity_level TEXT NOT NULL CHECK (severity_level IN ('low', 'medium', 'high', 'critical')),
  auto_fix_policy TEXT NOT NULL CHECK (auto_fix_policy IN ('none', 'auto_reverse', 'auto_correct', 'flag_only')),
  is_active BOOLEAN DEFAULT true,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Compliance Audit Trail
CREATE TABLE governance.compliance_audit_trail (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  country_id UUID,
  regulation_id TEXT NOT NULL,
  audit_type TEXT NOT NULL CHECK (audit_type IN ('scheduled', 'triggered')),
  audit_result TEXT NOT NULL CHECK (audit_result IN ('pass', 'fail', 'warning')),
  violations_found INTEGER DEFAULT 0,
  corrections_applied INTEGER DEFAULT 0,
  audit_details JSONB DEFAULT '{}'::jsonb,
  audit_timestamp TIMESTAMP NOT NULL DEFAULT now(),
  created_at TIMESTAMP DEFAULT now()
);

-- Create indexes for performance
CREATE INDEX idx_anomaly_company_id ON governance.anomaly_detection_logs(company_id);
CREATE INDEX idx_anomaly_transaction_id ON governance.anomaly_detection_logs(transaction_id);
CREATE INDEX idx_anomaly_type ON governance.anomaly_detection_logs(anomaly_type);
CREATE INDEX idx_anomaly_severity ON governance.anomaly_detection_logs(severity);
CREATE INDEX idx_anomaly_detected_at ON governance.anomaly_detection_logs(detected_at DESC);
CREATE INDEX idx_anomaly_auto_fix_applied ON governance.anomaly_detection_logs(auto_fix_applied);

CREATE INDEX idx_fraud_rule_active ON governance.fraud_detection_rules(is_active);
CREATE INDEX idx_fraud_rule_severity ON governance.fraud_detection_rules(severity_level);

CREATE INDEX idx_compliance_company_id ON governance.compliance_audit_trail(company_id);
CREATE INDEX idx_compliance_country_id ON governance.compliance_audit_trail(country_id);
CREATE INDEX idx_compliance_regulation ON governance.compliance_audit_trail(regulation_id);
CREATE INDEX idx_compliance_audit_type ON governance.compliance_audit_trail(audit_type);
CREATE INDEX idx_compliance_timestamp ON governance.compliance_audit_trail(audit_timestamp DESC);

-- Enable RLS
ALTER TABLE governance.anomaly_detection_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.fraud_detection_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.compliance_audit_trail ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY anomaly_logs_tenant_policy ON governance.anomaly_detection_logs
  USING (company_id = current_setting('app.current_company_id', true)::uuid);

CREATE POLICY fraud_rules_read_policy ON governance.fraud_detection_rules
  FOR SELECT USING (true);

CREATE POLICY fraud_rules_write_policy ON governance.fraud_detection_rules
  FOR INSERT, UPDATE, DELETE USING (current_setting('app.user_role') = 'admin');

CREATE POLICY compliance_audit_tenant_policy ON governance.compliance_audit_trail
  USING (company_id = current_setting('app.current_company_id', true)::uuid);
