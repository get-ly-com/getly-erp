-- Migration 3157: RPC Function - Execute Self-Executing Contract

CREATE OR REPLACE FUNCTION ai_commerce.execute_self_executing_contract(p_contract_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tenant_id UUID;
  v_contract ai_commerce.self_executing_contracts%ROWTYPE;
  v_transaction ai_commerce.autonomous_transactions%ROWTYPE;
BEGIN
  v_tenant_id := auth.jwt() ->> 'tenant_id';

  SELECT * INTO v_contract FROM ai_commerce.self_executing_contracts WHERE id = p_contract_id;

  IF v_contract.id IS NULL THEN
    RAISE EXCEPTION 'Contract not found';
  END IF;

  SELECT * INTO v_transaction FROM ai_commerce.autonomous_transactions
  WHERE id = v_contract.transaction_id AND tenant_id = v_tenant_id;

  IF v_transaction.id IS NULL THEN
    RAISE EXCEPTION 'Transaction not found in tenant';
  END IF;

  IF v_transaction.negotiation_status != 'agreed' THEN
    RAISE EXCEPTION 'Transaction must be in agreed status to execute';
  END IF;

  -- Mark contract as executed
  UPDATE ai_commerce.self_executing_contracts
  SET is_self_executed = TRUE, executed_at = now()
  WHERE id = p_contract_id;

  -- Update transaction status
  UPDATE ai_commerce.autonomous_transactions
  SET negotiation_status = 'executing', updated_at = now()
  WHERE id = v_contract.transaction_id;

  -- Simulate payment/delivery execution
  -- In production, this would trigger accounting entries and fulfillment

  RETURN TRUE;
END;
$$;

GRANT EXECUTE ON FUNCTION ai_commerce.execute_self_executing_contract TO authenticated;
