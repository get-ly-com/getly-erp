-- Layer 7: Self-Healing Governance - Healing Actions & Cryptographic Verification

-- Self-Healing Actions
CREATE TABLE governance.self_healing_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  violation_id TEXT NOT NULL,
  violation_type TEXT NOT NULL,
  anomaly_id UUID REFERENCES governance.anomaly_detection_logs(id) ON DELETE SET NULL,
  auto_fix_attempted BOOLEAN DEFAULT false,
  fix_action_applied TEXT,
  fix_success BOOLEAN DEFAULT false,
  success_confidence NUMERIC(3,2) CHECK (success_confidence >= 0 AND success_confidence <= 1),
  human_override_applied BOOLEAN DEFAULT false,
  human_override_reason TEXT,
  override_by UUID,
  override_at TIMESTAMP,
  fix_metadata JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Cryptographic Audit Signatures
CREATE TABLE governance.cryptographic_audit_signatures (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL,
  action_hash TEXT NOT NULL UNIQUE,
  actor TEXT NOT NULL CHECK (actor IN ('system', 'user', 'api')),
  change_data JSONB NOT NULL,
  signature_public_key TEXT NOT NULL,
  signature_value TEXT NOT NULL,
  verification_status TEXT NOT NULL CHECK (verification_status IN ('verified', 'unverified', 'failed')),
  verified_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

-- Compliance Verification Cache
CREATE TABLE governance.compliance_verification_cache (
  company_id UUID PRIMARY KEY,
  country_id UUID,
  last_verification_at TIMESTAMP,
  verification_status TEXT CHECK (verification_status IN ('compliant', 'needs_correction', 'violation')),
  next_verification_due_at TIMESTAMP,
  violation_count INTEGER DEFAULT 0,
  correction_count INTEGER DEFAULT 0,
  cache_data JSONB DEFAULT '{}'::jsonb,
  updated_at TIMESTAMP DEFAULT now()
);

-- Violation Remediation Tracking
CREATE TABLE governance.violation_remediation_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  violation_id TEXT NOT NULL,
  violation_description TEXT,
  remediation_steps JSONB NOT NULL DEFAULT '[]'::jsonb,
  remediation_deadline TIMESTAMP,
  remediation_status TEXT NOT NULL CHECK (remediation_status IN ('pending', 'in_progress', 'completed', 'failed')),
  status_updated_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Create indexes for performance
CREATE INDEX idx_self_healing_violation_id ON governance.self_healing_actions(violation_id);
CREATE INDEX idx_self_healing_anomaly_id ON governance.self_healing_actions(anomaly_id);
CREATE INDEX idx_self_healing_success ON governance.self_healing_actions(fix_success);
CREATE INDEX idx_self_healing_created_at ON governance.self_healing_actions(created_at DESC);

CREATE INDEX idx_crypto_signature_transaction ON governance.cryptographic_audit_signatures(transaction_id);
CREATE INDEX idx_crypto_signature_actor ON governance.cryptographic_audit_signatures(actor);
CREATE INDEX idx_crypto_signature_verification ON governance.cryptographic_audit_signatures(verification_status);
CREATE INDEX idx_crypto_signature_created_at ON governance.cryptographic_audit_signatures(created_at DESC);

CREATE INDEX idx_compliance_cache_country ON governance.compliance_verification_cache(country_id);
CREATE INDEX idx_compliance_cache_status ON governance.compliance_verification_cache(verification_status);
CREATE INDEX idx_compliance_cache_next_due ON governance.compliance_verification_cache(next_verification_due_at);

CREATE INDEX idx_remediation_company ON governance.violation_remediation_tracking(company_id);
CREATE INDEX idx_remediation_violation ON governance.violation_remediation_tracking(violation_id);
CREATE INDEX idx_remediation_status ON governance.violation_remediation_tracking(remediation_status);
CREATE INDEX idx_remediation_deadline ON governance.violation_remediation_tracking(remediation_deadline);

-- Enable RLS
ALTER TABLE governance.self_healing_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.cryptographic_audit_signatures ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.compliance_verification_cache ENABLE ROW LEVEL SECURITY;
ALTER TABLE governance.violation_remediation_tracking ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY self_healing_tenant_policy ON governance.self_healing_actions
  USING (true);

CREATE POLICY crypto_signature_read_policy ON governance.cryptographic_audit_signatures
  FOR SELECT USING (true);

CREATE POLICY crypto_signature_write_policy ON governance.cryptographic_audit_signatures
  FOR INSERT USING (current_setting('app.user_role') IN ('admin', 'system'));

CREATE POLICY compliance_cache_policy ON governance.compliance_verification_cache
  USING (company_id = current_setting('app.current_company_id', true)::uuid);

CREATE POLICY remediation_tracking_policy ON governance.violation_remediation_tracking
  USING (company_id = current_setting('app.current_company_id', true)::uuid);
