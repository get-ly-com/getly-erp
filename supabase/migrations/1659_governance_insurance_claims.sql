-- Migration 1659: Insurance claims & dispute resolution

CREATE TABLE governance.insurance_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  claim_type text NOT NULL CHECK (claim_type IN ('penalty_prevention', 'audit_savings', 'violation_correction', 'ecosystem_benefit')),
  claimed_amount numeric(15,2) NOT NULL,
  supporting_evidence_url text,
  supporting_documents jsonb, -- Array of document URLs/metadata
  claim_description text NOT NULL,
  submitted_at timestamp NOT NULL DEFAULT now(),
  submitted_by uuid REFERENCES auth.users(id),
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'under_review', 'approved', 'denied', 'appealed')),
  reviewer_id uuid REFERENCES auth.users(id),
  reviewed_at timestamp,
  review_notes text,
  approved_amount numeric(15,2),
  denial_reason text,
  appeal_count int DEFAULT 0,
  created_at timestamp DEFAULT now(),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE
);

CREATE INDEX idx_claims_policy ON governance.insurance_claims(policy_id);
CREATE INDEX idx_claims_status ON governance.insurance_claims(status);
CREATE INDEX idx_claims_submitted ON governance.insurance_claims(submitted_at);

-- RPC: Submit insurance claim
CREATE OR REPLACE FUNCTION rpc_submit_insurance_claim(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_id uuid,
  p_claim_type text,
  p_claimed_amount numeric,
  p_description text,
  p_evidence_url text DEFAULT NULL,
  p_documents jsonb DEFAULT NULL
) RETURNS json AS $$
DECLARE
  v_claim_id uuid;
  v_policy governance.compliance_insurance_policies%ROWTYPE;
BEGIN
  -- Verify policy exists
  SELECT * INTO v_policy
  FROM governance.compliance_insurance_policies
  WHERE id = p_policy_id AND tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Policy not found';
  END IF;

  IF v_policy.status != 'active' THEN
    RAISE EXCEPTION 'Policy is not active';
  END IF;

  INSERT INTO governance.insurance_claims (
    tenant_id,
    company_id,
    policy_id,
    claim_type,
    claimed_amount,
    claim_description,
    supporting_evidence_url,
    supporting_documents,
    submitted_by
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_id,
    p_claim_type,
    p_claimed_amount,
    p_description,
    p_evidence_url,
    p_documents,
    auth.uid()
  )
  RETURNING id INTO v_claim_id;

  RETURN json_build_object(
    'claim_id', v_claim_id,
    'claim_type', p_claim_type,
    'claimed_amount', p_claimed_amount,
    'status', 'submitted',
    'policy_id', p_policy_id
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_submit_insurance_claim TO authenticated;

-- RPC: Review and approve/deny claim
CREATE OR REPLACE FUNCTION rpc_review_insurance_claim(
  p_claim_id uuid,
  p_approved boolean,
  p_approved_amount numeric DEFAULT NULL,
  p_review_notes text DEFAULT NULL,
  p_denial_reason text DEFAULT NULL
) RETURNS json AS $$
DECLARE
  v_claim governance.insurance_claims%ROWTYPE;
  v_new_status text;
BEGIN
  SELECT * INTO v_claim
  FROM governance.insurance_claims
  WHERE id = p_claim_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Claim not found';
  END IF;

  v_new_status := CASE WHEN p_approved THEN 'approved' ELSE 'denied' END;

  UPDATE governance.insurance_claims
  SET
    status = v_new_status,
    reviewer_id = auth.uid(),
    reviewed_at = now(),
    review_notes = p_review_notes,
    approved_amount = CASE WHEN p_approved THEN p_approved_amount ELSE NULL END,
    denial_reason = CASE WHEN NOT p_approved THEN p_denial_reason ELSE NULL END
  WHERE id = p_claim_id;

  -- If approved, create penalty prevention record
  IF p_approved THEN
    INSERT INTO governance.penalty_prevention_records (
      tenant_id,
      company_id,
      policy_id,
      penalty_type,
      original_penalty_amount,
      prevented_amount,
      regulation_reference,
      country_code,
      description,
      prevention_method,
      prevented_at,
      status,
      verified_by
    ) VALUES (
      v_claim.tenant_id,
      v_claim.company_id,
      v_claim.policy_id,
      v_claim.claim_type,
      v_claim.claimed_amount,
      p_approved_amount,
      'claim_' || v_claim.id::text,
      'MULTI', -- Multi-country
      v_claim.claim_description,
      'insurance_claim',
      now(),
      'verified',
      auth.uid()
    );
  END IF;

  RETURN json_build_object(
    'claim_id', p_claim_id,
    'status', v_new_status,
    'approved_amount', p_approved_amount,
    'review_notes', p_review_notes,
    'reviewed_at', now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_review_insurance_claim TO authenticated;
