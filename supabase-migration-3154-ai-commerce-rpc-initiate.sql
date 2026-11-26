-- Migration 3154: RPC Function - Initiate Transaction

CREATE OR REPLACE FUNCTION ai_commerce.initiate_transaction(
  p_initiator_id UUID,
  p_responder_id UUID,
  p_transaction_type TEXT,
  p_requirements JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_transaction_id UUID;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Validate companies belong to tenant
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_initiator_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Initiator company not found in tenant';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = p_responder_id AND tenant_id = v_tenant_id) THEN
    RAISE EXCEPTION 'Responder company not found in tenant';
  END IF;

  -- Create transaction
  INSERT INTO ai_commerce.autonomous_transactions (
    tenant_id, initiator_company_id, responder_company_id,
    transaction_type, initial_requirements, negotiation_status
  ) VALUES (
    v_tenant_id, p_initiator_id, p_responder_id,
    p_transaction_type, p_requirements, 'proposed'
  ) RETURNING id INTO v_transaction_id;

  -- Log initial offer as round 0
  INSERT INTO ai_commerce.negotiation_rounds (
    transaction_id, round_num, initiator_offer, initiator_reasoning
  ) VALUES (
    v_transaction_id, 0, p_requirements, 'Initial proposal'
  );

  RETURN v_transaction_id;
END;
$$;

GRANT EXECUTE ON FUNCTION ai_commerce.initiate_transaction TO authenticated;
