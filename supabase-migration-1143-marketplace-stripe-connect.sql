-- 1143: Stripe Connect payouts for the marketplace.
-- Each seller can get a Stripe Express connected account on the company's own Stripe account (the one
-- already saved for card payments in commerce.card_connectors). When payouts run, a seller paid by
-- Stripe Connect gets a Stripe transfer of their net amount, and the payout's bill is marked paid from
-- the company's "Stripe balance" account. Everything Stripe-facing happens in /api/market/connect with the
-- server key, like card issuing; these functions only answer that server.

ALTER TABLE market.sellers
  ADD COLUMN IF NOT EXISTS stripe_account_id text,
  ADD COLUMN IF NOT EXISTS stripe_status text NOT NULL DEFAULT 'none',
  ADD COLUMN IF NOT EXISTS stripe_payouts_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS stripe_due text,
  ADD COLUMN IF NOT EXISTS stripe_mode text,
  ADD COLUMN IF NOT EXISTS stripe_checked_at timestamptz;
ALTER TABLE market.sellers DROP CONSTRAINT IF EXISTS sellers_stripe_status_check;
ALTER TABLE market.sellers ADD CONSTRAINT sellers_stripe_status_check CHECK (stripe_status IN ('none', 'onboarding', 'ready', 'restricted'));
ALTER TABLE market.sellers DROP CONSTRAINT IF EXISTS sellers_stripe_account_check;
ALTER TABLE market.sellers ADD CONSTRAINT sellers_stripe_account_check CHECK (stripe_account_id IS NULL OR stripe_account_id ~ '^acct_[A-Za-z0-9]{6,64}$');
ALTER TABLE market.sellers DROP CONSTRAINT IF EXISTS sellers_payout_method_check;
ALTER TABLE market.sellers ADD CONSTRAINT sellers_payout_method_check CHECK (payout_method IN ('bank_transfer', 'paypal', 'cheque', 'other', 'stripe_connect'));
CREATE UNIQUE INDEX IF NOT EXISTS sellers_stripe_account_unique ON market.sellers (tenant_id, stripe_account_id) WHERE stripe_account_id IS NOT NULL;

ALTER TABLE market.payouts
  ADD COLUMN IF NOT EXISTS transfer_status text,
  ADD COLUMN IF NOT EXISTS stripe_transfer_id text,
  ADD COLUMN IF NOT EXISTS transfer_error text,
  ADD COLUMN IF NOT EXISTS transferred_at timestamptz;
ALTER TABLE market.payouts DROP CONSTRAINT IF EXISTS payouts_transfer_status_check;
ALTER TABLE market.payouts ADD CONSTRAINT payouts_transfer_status_check CHECK (transfer_status IS NULL OR transfer_status IN ('pending', 'sent', 'failed'));
CREATE UNIQUE INDEX IF NOT EXISTS payouts_stripe_transfer_unique ON market.payouts (stripe_transfer_id) WHERE stripe_transfer_id IS NOT NULL;

ALTER TABLE market.settings ADD COLUMN IF NOT EXISTS connect_account_id uuid;

-- A payout already sent through Stripe can't be voided here (it would need a transfer reversal in Stripe)
CREATE OR REPLACE FUNCTION market.payout_guard()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status = 'void' AND OLD.status <> 'void' AND OLD.transfer_status = 'sent' THEN
    RAISE EXCEPTION 'This payout was already sent to the seller through Stripe (%). Reverse the transfer in Stripe first.', OLD.stripe_transfer_id;
  END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS payout_guard ON market.payouts;
CREATE TRIGGER payout_guard BEFORE UPDATE OF status ON market.payouts FOR EACH ROW EXECUTE FUNCTION market.payout_guard();

-- New payouts for sellers paid by Stripe Connect wait for their transfer
CREATE OR REPLACE FUNCTION market.payout_transfer_default()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.transfer_status IS NULL AND EXISTS (SELECT 1 FROM market.sellers s WHERE s.id = NEW.seller_id AND s.payout_method = 'stripe_connect') THEN
    NEW.transfer_status := 'pending';
  END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS payout_transfer_default ON market.payouts;
CREATE TRIGGER payout_transfer_default BEFORE INSERT ON market.payouts FOR EACH ROW EXECUTE FUNCTION market.payout_transfer_default();

-- Server side: the Stripe key, the seller and the settings for one Connect action (managers only)
CREATE OR REPLACE FUNCTION market.connect_context(p_key text, p_tenant uuid, p_seller uuid DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c commerce.card_connectors;
  sl market.sellers;
  v_secret text;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.provider <> 'stripe' OR c.secret_id IS NULL THEN
    RAISE EXCEPTION 'Stripe Connect uses your Stripe account. Connect Stripe as the card provider in Shop settings first.';
  END IF;
  SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id;
  IF p_seller IS NOT NULL THEN
    SELECT * INTO sl FROM market.sellers WHERE id = p_seller AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Seller not found'; END IF;
  END IF;
  RETURN jsonb_build_object('mode', c.mode, 'secret', v_secret, 'currency', accounting.base_currency(p_tenant),
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'country', (SELECT tc.country FROM core.tenant_countries tc WHERE tc.tenant_id = p_tenant ORDER BY tc.is_home DESC, tc.added_at LIMIT 1),
    'connect_account_id', (market.settings_for(p_tenant)).connect_account_id,
    'seller', CASE WHEN sl.id IS NULL THEN NULL ELSE jsonb_build_object('id', sl.id, 'name', sl.name, 'email', sl.email,
      'kyc_status', sl.kyc_status, 'status', sl.status, 'stripe_account_id', sl.stripe_account_id, 'stripe_mode', sl.stripe_mode) END);
END;
$function$;

-- Server side: save what Stripe says about the seller's connected account
CREATE OR REPLACE FUNCTION market.connect_save(p_key text, p_tenant uuid, p_seller uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  sl market.sellers;
  v_account text := nullif(p_data->>'account_id', '');
  v_status text := coalesce(p_data->>'status', 'onboarding');
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO sl FROM market.sellers WHERE id = p_seller AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Seller not found'; END IF;
  IF sl.stripe_account_id IS NOT NULL AND v_account IS DISTINCT FROM sl.stripe_account_id THEN
    RAISE EXCEPTION 'This seller already has Stripe account %', sl.stripe_account_id;
  END IF;
  UPDATE market.sellers SET
    stripe_account_id = coalesce(v_account, stripe_account_id),
    stripe_mode = coalesce(p_data->>'mode', stripe_mode),
    stripe_status = v_status,
    stripe_payouts_enabled = coalesce((p_data->>'transfers_active')::boolean, false),
    stripe_due = left(nullif(p_data->>'due', ''), 500),
    stripe_checked_at = now(),
    -- once Stripe says the account can receive transfers, pay this seller through Stripe Connect
    payout_method = CASE WHEN v_status = 'ready' THEN 'stripe_connect' ELSE payout_method END,
    payout_ready = CASE WHEN v_status = 'ready' THEN true ELSE payout_ready END
  WHERE id = p_seller
  RETURNING * INTO sl;
  RETURN jsonb_build_object('stripe_account_id', sl.stripe_account_id, 'stripe_status', sl.stripe_status, 'payout_method', sl.payout_method);
END;
$function$;

-- Server side: payouts waiting for (or retrying) their Stripe transfer
CREATE OR REPLACE FUNCTION market.connect_due(p_key text, p_tenant uuid, p_payout uuid DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', po.id, 'number', po.number, 'net', po.net, 'currency', po.currency,
      'seller', sl.name, 'account', sl.stripe_account_id, 'ready', sl.stripe_status = 'ready' AND sl.stripe_payouts_enabled, 'mode', sl.stripe_mode) ORDER BY po.created_at)
    FROM market.payouts po JOIN market.sellers sl ON sl.id = po.seller_id
    WHERE po.tenant_id = p_tenant AND po.status = 'billed' AND po.transfer_status IN ('pending', 'failed')
      AND (p_payout IS NULL OR po.id = p_payout)), '[]'::jsonb);
END;
$function$;

-- Server side: record a transfer result; a sent transfer pays the payout's bill from the Stripe balance account
CREATE OR REPLACE FUNCTION market.connect_record(p_key text, p_tenant uuid, p_payout uuid, p_transfer text, p_error text)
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
    UPDATE market.payouts SET transfer_status = 'failed', transfer_error = left(coalesce(p_error, 'Stripe refused the transfer'), 500) WHERE id = p_payout;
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

-- The account the company's Stripe balance is kept in (an asset account), chosen in Partners > Settings
CREATE OR REPLACE FUNCTION market.set_connect_account(p_tenant uuid, p_account uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_account IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.id = p_account AND a.tenant_id = p_tenant AND a.type = 'asset') THEN
    RAISE EXCEPTION 'Choose an asset account for your Stripe balance';
  END IF;
  INSERT INTO market.settings (tenant_id, connect_account_id) VALUES (p_tenant, p_account)
    ON CONFLICT (tenant_id) DO UPDATE SET connect_account_id = EXCLUDED.connect_account_id, updated_at = now();
  RETURN jsonb_build_object('connect_account_id', p_account);
END;
$function$;

REVOKE ALL ON FUNCTION market.connect_context(text, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.connect_save(text, uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.connect_due(text, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.connect_record(text, uuid, uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.set_connect_account(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION market.payout_transfer_default() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION market.connect_context(text, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION market.connect_save(text, uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION market.connect_due(text, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION market.connect_record(text, uuid, uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION market.set_connect_account(uuid, uuid) TO authenticated;

-- Show Stripe status on the sellers screen
DO $splice$
DECLARE d text := pg_get_functiondef('market.seller_data(uuid)'::regprocedure);
BEGIN
  IF position('stripe_status' IN d) > 0 THEN RETURN; END IF;
  d := replace(d, 'sl.kyc_status, sl.kyc_note, sl.kyc_reviewed_at,', 'sl.kyc_status, sl.kyc_note, sl.kyc_reviewed_at, sl.stripe_account_id, sl.stripe_status, sl.stripe_payouts_enabled, sl.stripe_due, sl.stripe_mode,');
  d := replace(d, 'b.status AS bill_status, po.created_at', 'b.status AS bill_status, po.created_at, po.transfer_status, po.stripe_transfer_id, po.transfer_error, po.transferred_at');
  d := replace(d, '''payout_account_id'', st.payout_account_id,', '''payout_account_id'', st.payout_account_id, ''connect_account_id'', st.connect_account_id, ''stripe_ready'', EXISTS (SELECT 1 FROM commerce.card_connectors cc WHERE cc.tenant_id = p_tenant AND cc.is_active AND cc.provider = ''stripe'' AND cc.secret_id IS NOT NULL),');
  IF position('stripe_status' IN d) = 0 OR position('transfer_status' IN d) = 0 OR position('stripe_ready' IN d) = 0 THEN RAISE EXCEPTION '1143: could not extend market.seller_data'; END IF;
  EXECUTE d;
END
$splice$;

-- Transfer attempts and safe retries: see supabase-migration-1143b-connect-transfer-attempts.sql
