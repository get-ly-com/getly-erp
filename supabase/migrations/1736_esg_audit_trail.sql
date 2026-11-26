-- Phase 7: ESG Transparency - Audit Trail & Verification Records

CREATE TABLE supply_chain.esg_audit_trail (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  passport_id uuid REFERENCES supply_chain.passports(id) ON DELETE SET NULL,

  -- Audit details
  audit_type text NOT NULL CHECK (audit_type IN ('claim_verification', 'score_update', 'certification_audit', 'facility_inspection', 'document_review', 'third_party_assessment')),
  claim_category text NOT NULL CHECK (claim_category IN ('environmental', 'social', 'governance', 'general')),

  -- Claim being audited
  claim_text text NOT NULL,
  claim_date timestamptz,

  -- Verification process
  verification_status text NOT NULL DEFAULT 'pending' CHECK (verification_status IN ('pending', 'in_progress', 'verified', 'disputed', 'unverifiable')),
  verification_method text, -- 'document_review', 'site_visit', 'third_party', 'self_reported'
  evidence_provided text,
  evidence_attachments jsonb DEFAULT '[]'::jsonb, -- Array of attachment URLs/file IDs

  -- Findings
  finding_text text,
  impact_score numeric CHECK (impact_score >= 0 AND impact_score <= 100),
  risk_level text CHECK (risk_level IN ('low', 'medium', 'high', 'critical')),

  -- Resolution
  corrective_action text,
  action_deadline date,
  action_status text CHECK (action_status IN ('open', 'in_progress', 'completed', 'closed')),

  -- Audit metadata
  auditor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  auditor_organization text,
  audit_start_date timestamptz NOT NULL DEFAULT now(),
  audit_completion_date timestamptz,

  -- Verification by third party
  third_party_auditor text,
  third_party_certification text,

  -- Notes
  internal_notes text,
  public_summary text,

  -- Timestamps
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,

  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_audit_trail_tenant ON supply_chain.esg_audit_trail(tenant_id);
CREATE INDEX idx_audit_trail_supplier ON supply_chain.esg_audit_trail(supplier_id);
CREATE INDEX idx_audit_trail_passport ON supply_chain.esg_audit_trail(passport_id);
CREATE INDEX idx_audit_trail_type ON supply_chain.esg_audit_trail(audit_type);
CREATE INDEX idx_audit_trail_status ON supply_chain.esg_audit_trail(verification_status);
CREATE INDEX idx_audit_trail_risk ON supply_chain.esg_audit_trail(risk_level);
CREATE INDEX idx_audit_trail_auditor ON supply_chain.esg_audit_trail(auditor_id);
CREATE INDEX idx_audit_trail_date ON supply_chain.esg_audit_trail(audit_start_date DESC);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_audit_trail_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER audit_trail_update_timestamp
BEFORE UPDATE ON supply_chain.esg_audit_trail
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_audit_trail_timestamp();

-- Verification history table
CREATE TABLE supply_chain.verification_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  passport_id uuid NOT NULL REFERENCES supply_chain.passports(id) ON DELETE CASCADE,

  -- Verification details
  verification_round integer NOT NULL,
  verification_date timestamptz NOT NULL,
  verified_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,

  -- Results
  total_suppliers_audited integer,
  suppliers_verified integer,
  suppliers_failed integer,
  issues_found integer,

  -- Scores at time of verification
  esg_score_at_verification numeric,
  transparency_score_at_verification numeric,

  -- Notes
  verification_notes text,
  next_verification_date timestamptz,

  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_verification_history_tenant ON supply_chain.verification_history(tenant_id);
CREATE INDEX idx_verification_history_passport ON supply_chain.verification_history(passport_id);
CREATE INDEX idx_verification_history_date ON supply_chain.verification_history(verification_date DESC);
CREATE INDEX idx_verification_history_verified_by ON supply_chain.verification_history(verified_by);
