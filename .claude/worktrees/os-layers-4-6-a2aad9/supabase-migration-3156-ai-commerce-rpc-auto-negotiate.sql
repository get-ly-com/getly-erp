-- Migration 3156: RPC Function - Auto Negotiate

CREATE OR REPLACE FUNCTION ai_commerce.auto_negotiate(p_transaction_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_transaction ai_commerce.autonomous_transactions%ROWTYPE;
  v_round_num INTEGER;
  v_max_rounds INTEGER := 20;
  v_timeout_minutes INTEGER := 60;
  v_result JSONB;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  SELECT * INTO v_transaction FROM ai_commerce.autonomous_transactions
  WHERE id = p_transaction_id AND tenant_id = v_tenant_id;

  IF v_transaction.id IS NULL THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  SELECT MAX(round_num) INTO v_round_num FROM ai_commerce.negotiation_rounds
  WHERE transaction_id = p_transaction_id;

  v_round_num := COALESCE(v_round_num, 0);

  -- Simulate negotiation rounds until agreement or timeout
  WHILE v_round_num < v_max_rounds LOOP
    -- Check for timeout
    IF (NOW() - v_transaction.created_at) > (v_timeout_minutes || ' minutes')::INTERVAL THEN
      UPDATE ai_commerce.autonomous_transactions
      SET negotiation_status = 'failed', updated_at = now()
      WHERE id = p_transaction_id;
      RETURN jsonb_build_object('status', 'timeout', 'round', v_round_num);
    END IF;

    -- Auto-generate counter-offer (simplified logic)
    INSERT INTO ai_commerce.negotiation_rounds (
      transaction_id, round_num, initiator_offer, initiator_reasoning
    ) VALUES (
      p_transaction_id, v_round_num + 1,
      jsonb_build_object('price', 1000 + (v_round_num * 50)),
      'Auto-negotiation round ' || (v_round_num + 1)
    );

    v_round_num := v_round_num + 1;

    -- Check if agreement reached (simplified - would have AI logic)
    IF v_round_num >= 3 THEN
      UPDATE ai_commerce.autonomous_transactions
      SET negotiation_status = 'agreed', final_price = 1000 + (v_round_num * 50), updated_at = now()
      WHERE id = p_transaction_id;
      RETURN jsonb_build_object('status', 'agreed', 'round', v_round_num, 'final_price', 1000 + (v_round_num * 50));
    END IF;
  END LOOP;

  -- Max rounds reached
  UPDATE ai_commerce.autonomous_transactions
  SET negotiation_status = 'failed', updated_at = now()
  WHERE id = p_transaction_id;

  RETURN jsonb_build_object('status', 'max_rounds_reached', 'rounds', v_round_num);
END;
$$;

GRANT EXECUTE ON FUNCTION ai_commerce.auto_negotiate TO authenticated;
