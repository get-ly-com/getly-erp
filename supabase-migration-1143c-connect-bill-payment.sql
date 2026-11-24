-- 1143c: once Stripe has sent a payout, recording it must never be lost because of the bill.
-- Payout bills start as drafts and record_payment only pays approved bills from a cash account, so:
--  * the transfer is saved first, on its own;
--  * then the draft bill is approved (accounting.bulk_bills 'approve') and paid from the Stripe balance
--    account, inside a protected block: if that fails, the transfer stays recorded and the reason is shown.
--  * the Stripe balance account must be an active cash account (what record_payment accepts).

CREATE OR REPLACE FUNCTION market.connect_record(p_key text, p_tenant uuid, p_payout uuid, p_transfer text, p_error text, p_definite boolean DEFAULT true)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  po market.payouts;
  v_account uuid := (market.settings_for(p_tenant)).connect_account_id;
  v_bill_paid boolean := false;
  v_bill_error text;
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

  IF po.bill_id IS NULL THEN
    v_bill_error := 'This payout has no bill';
  ELSIF v_account IS NULL THEN
    v_bill_error := 'Choose the Stripe balance account in Partners settings, then mark the bill paid in Accounting';
  ELSE
    BEGIN
      IF EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = po.bill_id AND b.status = 'draft') THEN
        PERFORM accounting.bulk_bills(p_tenant, ARRAY[po.bill_id], 'approve');
      END IF;
      IF EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = po.bill_id AND b.status IN ('open', 'partial')) THEN
        PERFORM accounting.record_payment(p_tenant, NULL, po.bill_id, v_account, current_date, po.net, 'Stripe transfer ' || p_transfer);
        v_bill_paid := true;
      ELSIF NOT EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = po.bill_id AND b.status = 'paid') THEN
        v_bill_error := 'The bill could not be approved; approve and pay it in Accounting';
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_bill_error := 'Sent, but the bill was not marked paid: ' || SQLERRM;
    END;
  END IF;
  IF v_bill_error IS NOT NULL THEN
    UPDATE market.payouts SET transfer_error = left(v_bill_error, 500) WHERE id = p_payout;
  END IF;
  RETURN jsonb_build_object('status', 'sent', 'transfer', p_transfer, 'bill_paid', v_bill_paid, 'bill_error', v_bill_error);
END;
$function$;

CREATE OR REPLACE FUNCTION market.set_connect_account(p_tenant uuid, p_account uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_account IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = p_account AND a.tenant_id = p_tenant AND a.is_cash AND a.is_active) THEN
    RAISE EXCEPTION 'Choose a cash or bank account for your Stripe balance';
  END IF;
  INSERT INTO market.settings (tenant_id, connect_account_id) VALUES (p_tenant, p_account)
    ON CONFLICT (tenant_id) DO UPDATE SET connect_account_id = EXCLUDED.connect_account_id, updated_at = now();
  RETURN jsonb_build_object('connect_account_id', p_account);
END;
$function$;

-- 1143d: Partners settings shows the chosen Stripe balance account
DO $splice$
DECLARE d text := pg_get_functiondef('market.partner_data(uuid)'::regprocedure);
BEGIN
  IF position('connect_account_id' IN d) > 0 THEN RETURN; END IF;
  d := replace(d, '''settings'', json_build_object(''commission_account_id'', st.commission_account_id, ''payout_account_id'', st.payout_account_id,',
                  '''settings'', json_build_object(''commission_account_id'', st.commission_account_id, ''payout_account_id'', st.payout_account_id, ''connect_account_id'', st.connect_account_id,');
  IF position('connect_account_id' IN d) = 0 THEN RAISE EXCEPTION '1143d: could not extend market.partner_data'; END IF;
  EXECUTE d;
END
$splice$;

-- 1143e: market.settings_for builds a default row with ROW(...) for companies with no saved settings.
-- 1143 added connect_account_id, so that row was one column short and every marketplace function failed
-- for those companies ("cannot cast type record to market.settings"). The default row now has all columns.
CREATE OR REPLACE FUNCTION market.settings_for(p_tenant uuid)
 RETURNS market.settings
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce(
    (SELECT s FROM market.settings s WHERE s.tenant_id = p_tenant),
    ROW(p_tenant, NULL, NULL, 90, 12, 10, now(), NULL)::market.settings)
$function$;

-- 1143f: Partner apps lists Stripe Connect payouts as available to set up
UPDATE market.apps SET status = 'needs_setup',
  setup_path = '/saas/partners/sellers', setup_label = 'Open sellers',
  needs = 'Stripe as your card provider, with Connect switched on in your Stripe account',
  details = 'Each seller sets up their own Stripe Express account through Stripe''s hosted onboarding. Payout runs then send each seller''s money by Stripe transfer from your Stripe balance, and the payout bill is approved and paid in Accounting.'
WHERE key = 'stripe-connect';
