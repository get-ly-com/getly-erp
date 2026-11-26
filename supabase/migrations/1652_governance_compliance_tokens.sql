-- Migration 1652: Compliance tokens & certificates

CREATE TABLE governance.compliance_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  policy_id uuid REFERENCES governance.compliance_insurance_policies(id) ON DELETE SET NULL,
  token_type text NOT NULL CHECK (token_type IN ('compliance_certificate', 'audit_ready', 'ecosystem_verified')),
  token_value text NOT NULL UNIQUE, -- Cryptographic hash
  verification_level int NOT NULL DEFAULT 100, -- 0-100 confidence score
  valid_from date NOT NULL DEFAULT CURRENT_DATE,
  valid_until date NOT NULL,
  issued_by uuid REFERENCES auth.users(id),
  can_be_sold boolean DEFAULT false,
  sale_price numeric(10,2),
  total_sales int DEFAULT 0,
  total_revenue numeric(15,2) DEFAULT 0,
  verification_signature text, -- Cryptographic signature
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  CHECK (valid_until > valid_from)
);

CREATE INDEX idx_compliance_tokens_tenant_company ON governance.compliance_tokens(tenant_id, company_id);
CREATE INDEX idx_compliance_tokens_type ON governance.compliance_tokens(token_type);
CREATE INDEX idx_compliance_tokens_valid ON governance.compliance_tokens(valid_from, valid_until);
CREATE INDEX idx_compliance_tokens_sellable ON governance.compliance_tokens(can_be_sold) WHERE can_be_sold = true;

-- RPC: Generate compliance token
CREATE OR REPLACE FUNCTION rpc_issue_compliance_certificate(
  p_tenant uuid,
  p_company_id uuid,
  p_certificate_type text,
  p_validity_days int,
  p_can_sell boolean DEFAULT false,
  p_sale_price numeric DEFAULT 0
) RETURNS json AS $$
DECLARE
  v_token_id uuid;
  v_token_value text;
  v_signature text;
  v_valid_until date;
BEGIN
  v_token_value := encode(digest(
    p_company_id::text || now()::text || random()::text,
    'sha256'
  ), 'hex');

  v_signature := encode(digest(
    v_token_value || p_certificate_type || now()::text,
    'sha512'
  ), 'hex');

  v_valid_until := CURRENT_DATE + (p_validity_days || ' days')::interval;

  INSERT INTO governance.compliance_tokens (
    tenant_id,
    company_id,
    token_type,
    token_value,
    verification_level,
    valid_until,
    issued_by,
    can_be_sold,
    sale_price,
    verification_signature
  ) VALUES (
    p_tenant,
    p_company_id,
    p_certificate_type,
    v_token_value,
    100,
    v_valid_until,
    auth.uid(),
    p_can_sell,
    CASE WHEN p_can_sell THEN p_sale_price ELSE NULL END,
    v_signature
  )
  RETURNING id INTO v_token_id;

  RETURN json_build_object(
    'token_id', v_token_id,
    'token_type', p_certificate_type,
    'token_value', v_token_value,
    'valid_until', v_valid_until,
    'can_be_sold', p_can_sell,
    'sale_price', CASE WHEN p_can_sell THEN p_sale_price ELSE NULL END,
    'created_at', now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_issue_compliance_certificate TO authenticated;
