-- Migration 3155: RPC Function - Respond to Offer

CREATE OR REPLACE FUNCTION ai_commerce.respond_to_transaction_offer(
  p_transaction_id UUID,
  p_responder_company_id UUID,
  p_counter_offer JSONB,
  p_reasoning TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_round_num INTEGER;
  v_transaction ai_commerce.autonomous_transactions%ROWTYPE;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  -- Fetch transaction
  SELECT * INTO v_transaction FROM ai_commerce.autonomous_transactions
  WHERE id = p_transaction_id AND tenant_id = v_tenant_id;

  IF v_transaction.id IS NULL THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  IF v_transaction.responder_company_id != p_responder_company_id THEN
    RAISE EXCEPTION 'Only responder can respond to offer';
  END IF;

  -- Get current round number
  SELECT COALESCE(MAX(round_num), 0) + 1 INTO v_round_num
  FROM ai_commerce.negotiation_rounds WHERE transaction_id = p_transaction_id;

  -- Insert counter-offer
  INSERT INTO ai_commerce.negotiation_rounds (
    transaction_id, round_num, responder_offer, responder_reasoning
  ) VALUES (
    p_transaction_id, v_round_num, p_counter_offer, p_reasoning
  );

  -- Update transaction status to negotiating
  UPDATE ai_commerce.autonomous_transactions
  SET negotiation_status = 'negotiating', updated_at = now()
  WHERE id = p_transaction_id;

  RETURN p_transaction_id;
END;
$$;

GRANT EXECUTE ON FUNCTION ai_commerce.respond_to_transaction_offer TO authenticated;
