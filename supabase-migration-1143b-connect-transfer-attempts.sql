-- 1143b: transfer attempts. Stripe keeps the result of an idempotency key for 24 hours, refusals included,
-- so a payout Stripe refused (say, not enough balance) needs a new key to try again. A timeout or network
-- error is not counted: the next try reuses the same key, and Stripe returns the transfer if it was in fact
-- made, so a seller is never paid twice.
ALTER TABLE market.payouts ADD COLUMN IF NOT EXISTS transfer_attempts integer NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION market.connect_due(p_key text, p_tenant uuid, p_payout uuid DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', po.id, 'number', po.number, 'net', po.net, 'currency', po.currency,
      'seller', sl.name, 'account', sl.stripe_account_id, 'ready', sl.stripe_status = 'ready' AND sl.stripe_payouts_enabled, 'mode', sl.stripe_mode,
      'attempt', po.transfer_attempts) ORDER BY po.created_at)
    FROM market.payouts po JOIN market.sellers sl ON sl.id = po.seller_id
    WHERE po.tenant_id = p_tenant AND po.status = 'billed' AND po.transfer_status IN ('pending', 'failed')
      AND (p_payout IS NULL OR po.id = p_payout)), '[]'::jsonb);
END;
$function$;

DROP FUNCTION IF EXISTS market.connect_record(text, uuid, uuid, text, text);
CREATE OR REPLACE FUNCTION market.connect_record(p_key text, p_tenant uuid, p_payout uuid, p_transfer text, p_error text, p_definite boolean DEFAULT true)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  po market.payouts;
  v_account uuid := (market.settings_for(p_tenant)).connect_account_id;
  v_bill_paid boolean := false;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO po FROM market.payouts WHERE id = p_payout AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payout not found'; END IF;
  IF po.transfer_status = 'sent' THEN RETURN jsonb_build_object('status', 'sent', 'transfer', po.stripe_transfer_id, 'already', true); END IF;
  IF p_transfer IS NULL THEN
    UPDATE market.payouts SET transfer_status = 'failed', transfer_error = left(coalesce(p_error, 'Stripe refused the transfer'), 500),
      transfer_attempts = transfer_attempts + CASE WHEN coalesce(p_definite, true) THEN 1 ELSE 0 END
    WHERE id = p_payout;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  IF p_transfer !~ '^tr_[A-Za-z0-9]{6,64}$' THEN RAISE EXCEPTION 'That is not a Stripe transfer id'; END IF;
  UPDATE market.payouts SET transfer_status = 'sent', stripe_transfer_id = p_transfer, transfer_error = NULL, transferred_at = now() WHERE id = p_payout;
  IF v_account IS NOT NULL AND po.bill_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = po.bill_id AND b.status <> 'paid') THEN
    PERFORM accounting.record_payment(p_tenant, NULL, po.bill_id, v_account, current_date, po.net, 'Stripe transfer ' || p_transfer);
    v_bill_paid := true;
  END IF;
  RETURN jsonb_build_object('status', 'sent', 'transfer', p_transfer, 'bill_paid', v_bill_paid);
END;
$function$;
REVOKE ALL ON FUNCTION market.connect_record(text, uuid, uuid, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION market.connect_record(text, uuid, uuid, text, text, boolean) TO authenticated;
