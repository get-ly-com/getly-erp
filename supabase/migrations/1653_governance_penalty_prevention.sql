-- Migration 1653: Penalty prevention tracking & audit savings

CREATE TABLE governance.penalty_prevention_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid NOT NULL REFERENCES governance.compliance_insurance_policies(id) ON DELETE CASCADE,
  penalty_type text NOT NULL CHECK (penalty_type IN ('regulatory_fine', 'audit_adjustment', 'compliance_violation', 'audit_cost_savings')),
  original_penalty_amount numeric(15,2) NOT NULL,
  prevented_amount numeric(15,2) NOT NULL,
  regulation_reference text NOT NULL,
  country_code text NOT NULL,
  industry_id uuid,
  description text,
  prevention_method text NOT NULL CHECK (prevention_method IN ('predictive_model', 'auto_enforcement', 'audit_evidence', 'ecosystem_governance')),
  detected_at timestamp NOT NULL DEFAULT now(),
  prevented_at timestamp,
  status text NOT NULL DEFAULT 'prevented' CHECK (status IN ('prevented', 'partial', 'claimed', 'verified')),
  created_at timestamp DEFAULT now(),
  verified_at timestamp,
  verified_by uuid REFERENCES auth.users(id),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE
);

CREATE INDEX idx_penalty_prevention_policy ON governance.penalty_prevention_records(policy_id);
CREATE INDEX idx_penalty_prevention_tenant ON governance.penalty_prevention_records(tenant_id, company_id);
CREATE INDEX idx_penalty_prevention_status ON governance.penalty_prevention_records(status);
CREATE INDEX idx_penalty_prevention_month ON governance.penalty_prevention_records(DATE_TRUNC('month', detected_at));

-- RPC: Track penalties prevented
CREATE OR REPLACE FUNCTION rpc_track_penalties_prevented(
  p_tenant uuid,
  p_company_id uuid,
  p_policy_id uuid,
  p_penalty_amount numeric,
  p_regulation_ref text,
  p_country_code text,
  p_industry_id uuid,
  p_description text,
  p_prevention_method text
) RETURNS json AS $$
DECLARE
  v_record_id uuid;
  v_policy governance.compliance_insurance_policies%ROWTYPE;
BEGIN
  SELECT * INTO v_policy
  FROM governance.compliance_insurance_policies
  WHERE id = p_policy_id AND tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Policy not found';
  END IF;

  INSERT INTO governance.penalty_prevention_records (
    tenant_id,
    company_id,
    policy_id,
    penalty_type,
    original_penalty_amount,
    prevented_amount,
    regulation_reference,
    country_code,
    industry_id,
    description,
    prevention_method,
    prevented_at
  ) VALUES (
    p_tenant,
    p_company_id,
    p_policy_id,
    'regulatory_fine',
    p_penalty_amount,
    p_penalty_amount,
    p_regulation_ref,
    p_country_code,
    p_industry_id,
    p_description,
    p_prevention_method,
    now()
  )
  RETURNING id INTO v_record_id;

  -- Update policy metrics
  UPDATE governance.compliance_insurance_policies
  SET
    total_violations_prevented = total_violations_prevented + 1,
    total_penalties_prevented = total_penalties_prevented + p_penalty_amount,
    updated_at = now()
  WHERE id = p_policy_id;

  RETURN json_build_object(
    'record_id', v_record_id,
    'penalty_prevented', p_penalty_amount,
    'policy_updated', true,
    'timestamp', now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_track_penalties_prevented TO authenticated;
