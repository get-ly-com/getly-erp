-- Migration 1658: Compliance token sales & licensing revenue

CREATE TABLE governance.token_sales (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  token_id uuid NOT NULL REFERENCES governance.compliance_tokens(id) ON DELETE CASCADE,
  buyer_company_id uuid NOT NULL,
  buyer_tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  sale_price numeric(10,2) NOT NULL,
  quantity int NOT NULL DEFAULT 1,
  total_sale_amount numeric(15,2) NOT NULL,
  sale_date date NOT NULL DEFAULT CURRENT_DATE,
  valid_until date NOT NULL,
  verification_count int DEFAULT 0,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'expired', 'revoked', 'sold_out')),
  buyer_use_case text, -- e.g., 'customer_verification', 'vendor_onboarding', 'regulatory_filing'
  created_at timestamp DEFAULT now(),
  FOREIGN KEY (buyer_tenant_id, buyer_company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE
);

CREATE INDEX idx_token_sales_issuer ON governance.token_sales(tenant_id);
CREATE INDEX idx_token_sales_buyer ON governance.token_sales(buyer_tenant_id, buyer_company_id);
CREATE INDEX idx_token_sales_status ON governance.token_sales(status);
CREATE INDEX idx_token_sales_valid ON governance.token_sales(valid_until);

-- RPC: Create token sale
CREATE OR REPLACE FUNCTION rpc_create_token_sale(
  p_tenant uuid,
  p_token_id uuid,
  p_buyer_tenant_id uuid,
  p_buyer_company_id uuid,
  p_quantity int,
  p_use_case text
) RETURNS json AS $$
DECLARE
  v_token governance.compliance_tokens%ROWTYPE;
  v_sale_id uuid;
  v_sale_amount numeric;
BEGIN
  -- Get token
  SELECT * INTO v_token
  FROM governance.compliance_tokens
  WHERE id = p_token_id AND tenant_id = p_tenant AND can_be_sold = true;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Token not found or not for sale';
  END IF;

  IF v_token.valid_until < CURRENT_DATE THEN
    RAISE EXCEPTION 'Token has expired';
  END IF;

  v_sale_amount := v_token.sale_price * p_quantity;

  INSERT INTO governance.token_sales (
    tenant_id,
    token_id,
    buyer_tenant_id,
    buyer_company_id,
    sale_price,
    quantity,
    total_sale_amount,
    valid_until,
    buyer_use_case
  ) VALUES (
    p_tenant,
    p_token_id,
    p_buyer_tenant_id,
    p_buyer_company_id,
    v_token.sale_price,
    p_quantity,
    v_sale_amount,
    v_token.valid_until,
    p_use_case
  )
  RETURNING id INTO v_sale_id;

  -- Update token sales tracking
  UPDATE governance.compliance_tokens
  SET
    total_sales = total_sales + p_quantity,
    total_revenue = total_revenue + v_sale_amount
  WHERE id = p_token_id;

  RETURN json_build_object(
    'sale_id', v_sale_id,
    'quantity', p_quantity,
    'unit_price', v_token.sale_price,
    'total_amount', v_sale_amount,
    'buyer_use_case', p_use_case,
    'valid_until', v_token.valid_until
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_create_token_sale TO authenticated;

-- RPC: Verify token (buyer verifies compliance)
CREATE OR REPLACE FUNCTION rpc_verify_compliance_token(
  p_token_value text,
  p_verification_type text
) RETURNS json AS $$
DECLARE
  v_token governance.compliance_tokens%ROWTYPE;
  v_sale governance.token_sales%ROWTYPE;
  v_verified boolean;
BEGIN
  -- Find token by value
  SELECT * INTO v_token
  FROM governance.compliance_tokens
  WHERE token_value = p_token_value
    AND valid_from <= CURRENT_DATE
    AND valid_until >= CURRENT_DATE;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'verified', false,
      'reason', 'Token not found, expired, or not yet valid'
    );
  END IF;

  -- Verify signature
  IF v_token.verification_signature IS NOT NULL THEN
    v_verified := encode(digest(
      v_token.token_value || v_token.token_type || v_token.created_at::text,
      'sha512'
    ), 'hex') = v_token.verification_signature;
  ELSE
    v_verified := true;
  END IF;

  IF v_verified THEN
    -- Update verification count
    UPDATE governance.compliance_tokens
    SET verification_count = verification_count + 1
    WHERE id = v_token.id;

    -- Update sale verification count if applicable
    UPDATE governance.token_sales
    SET verification_count = verification_count + 1
    WHERE token_id = v_token.id
      AND status = 'active'
    LIMIT 1;
  END IF;

  RETURN json_build_object(
    'verified', v_verified,
    'token_type', v_token.token_type,
    'issued_by_tenant', v_token.tenant_id,
    'verification_level', v_token.verification_level,
    'valid_until', v_token.valid_until,
    'verification_count', (SELECT verification_count FROM governance.compliance_tokens WHERE id = v_token.id)
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_verify_compliance_token TO authenticated;
