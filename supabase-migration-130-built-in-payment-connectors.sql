-- Built-in card and wallet connectors for the biggest local partners, so a company only pastes its keys:
--   paystack     NG GH ZA KE CI   hosted checkout link          secret: sk_test_ / sk_live_
--   flutterwave  13 African       hosted payment link           secret: FLWSECK_TEST- / FLWSECK-
--   mpesa        KE TZ            STK push to the customer's phone (Daraja); secret holds consumer secret and passkey
--   mercadopago  AR BR MX CL CO PE UY  Checkout Pro link       secret: TEST- / APP_USR- access token
--   xendit       ID PH TH VN MY   invoice link                  secret: xnd_development_ / xnd_production_
--   moyasar      SA               invoice link (mada, Apple Pay) secret: sk_test_ / sk_live_
--   sumup        Europe, LatAm, US hosted checkout             secret: API key; config: merchant_code
--   adyen        global           payment link                  secret: API key; config: merchant_account, live_prefix
-- Everything else stays on "Your own API" (custom).

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen', 'custom'));
UPDATE core.payment_partners SET adapter = code, note = coalesce(note || ' ', '') || 'Built in: paste your keys.'
 WHERE code IN ('paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen') AND adapter = 'custom';

ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen', 'custom'));

CREATE OR REPLACE FUNCTION commerce.save_card_connector(p_tenant UUID, p_provider TEXT, p_mode TEXT, p_config JSONB, p_secret TEXT DEFAULT NULL, p_partner TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT true)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  old UUID;
  v_config JSONB := coalesce(p_config, '{}'::jsonb) - 'secret';
  v_has_secret BOOLEAN;
  v_prefix TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set up card payments';
  END IF;
  IF p_provider NOT IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen', 'custom') THEN
    RAISE EXCEPTION 'Choose a payment provider';
  END IF;
  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF p_provider = 'test' AND p_mode = 'live' THEN RAISE EXCEPTION 'The simulator only runs in test mode'; END IF;
  IF p_partner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.payment_partners WHERE code = p_partner) THEN RAISE EXCEPTION 'Unknown payment partner'; END IF;
  IF p_secret IS NOT NULL AND length(p_secret) > 4000 THEN RAISE EXCEPTION 'That key is too long'; END IF;

  -- Each provider's keys say whether they are test or live; refuse a mix-up before money moves
  v_prefix := CASE p_provider
    WHEN 'stripe' THEN CASE p_mode WHEN 'test' THEN '^(sk|rk)_test_' ELSE '^(sk|rk)_live_' END
    WHEN 'paystack' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END
    WHEN 'moyasar' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END
    WHEN 'flutterwave' THEN CASE p_mode WHEN 'test' THEN '^FLWSECK_TEST-' ELSE '^FLWSECK-' END
    WHEN 'mercadopago' THEN CASE p_mode WHEN 'test' THEN '^TEST-' ELSE '^APP_USR-' END
    WHEN 'xendit' THEN CASE p_mode WHEN 'test' THEN '^xnd_development_' ELSE '^xnd_production_' END
    ELSE NULL END;
  IF v_prefix IS NOT NULL AND p_secret IS NOT NULL AND p_secret <> '' AND p_secret !~ v_prefix THEN
    RAISE EXCEPTION 'That doesn’t look like a % % secret key. Check you copied the % key.', initcap(p_provider), p_mode, p_mode;
  END IF;

  IF p_provider = 'razorpay' AND coalesce(v_config->>'key_id', '') !~ ('^rzp_' || p_mode || '_') THEN
    RAISE EXCEPTION 'Use a Razorpay % key id (it starts with rzp_%_)', p_mode, p_mode;
  END IF;
  IF p_provider IN ('paystack', 'flutterwave') AND coalesce(v_config->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Add the email for receipts (the provider needs one for each payment)';
  END IF;
  IF p_provider = 'mpesa' THEN
    IF coalesce(v_config->>'consumer_key', '') = '' THEN RAISE EXCEPTION 'Add the Daraja consumer key'; END IF;
    IF coalesce(v_config->>'shortcode', '') !~ '^\d{5,7}$' THEN RAISE EXCEPTION 'The till or paybill number is 5 to 7 digits'; END IF;
    IF coalesce(v_config->>'kind', 'paybill') NOT IN ('paybill', 'till') THEN RAISE EXCEPTION 'Choose paybill or till'; END IF;
  END IF;
  IF p_provider = 'sumup' AND coalesce(v_config->>'merchant_code', '') !~ '^[A-Za-z0-9]{4,20}$' THEN RAISE EXCEPTION 'Add your SumUp merchant code'; END IF;
  IF p_provider = 'adyen' THEN
    IF coalesce(v_config->>'merchant_account', '') !~ '^[A-Za-z0-9_-]{2,80}$' THEN RAISE EXCEPTION 'Add your Adyen merchant account'; END IF;
    IF p_mode = 'live' AND coalesce(v_config->>'live_prefix', '') !~ '^[a-z0-9-]{4,80}$' THEN RAISE EXCEPTION 'Add your Adyen live URL prefix (from Customer Area > Developers > API URLs)'; END IF;
  END IF;
  IF p_provider = 'custom' THEN
    IF coalesce(v_config->>'create_url', '') !~ '^https://\S{4,}$' OR length(v_config->>'create_url') > 500 THEN RAISE EXCEPTION 'The create payment URL must start with https://'; END IF;
    IF coalesce(v_config->>'status_url', '') !~ '^https://\S{4,}$' OR length(v_config->>'status_url') > 500 OR position('{id}' IN v_config->>'status_url') = 0 THEN
      RAISE EXCEPTION 'The status URL must start with https:// and contain {id}';
    END IF;
    IF coalesce(v_config->>'auth_header', 'Authorization') !~ '^[A-Za-z0-9-]{1,60}$' THEN RAISE EXCEPTION 'The header name can only have letters, numbers and dashes'; END IF;
  END IF;

  INSERT INTO commerce.card_connectors (tenant_id, provider, partner, mode, config, is_active, updated_by, updated_at)
  VALUES (p_tenant, p_provider, p_partner, p_mode, v_config, coalesce(p_active, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET provider = EXCLUDED.provider, partner = EXCLUDED.partner, mode = EXCLUDED.mode, config = EXCLUDED.config,
    is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by, updated_at = now();

  SELECT secret_id INTO old FROM commerce.card_connectors WHERE tenant_id = p_tenant;
  IF p_secret = '' AND old IS NOT NULL THEN
    UPDATE commerce.card_connectors SET secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = old;
  ELSIF p_secret IS NOT NULL AND p_secret <> '' THEN
    IF old IS NOT NULL THEN PERFORM vault.update_secret(old, p_secret);
    ELSE UPDATE commerce.card_connectors SET secret_id = vault.create_secret(p_secret, 'card_connector_' || p_tenant, 'Card payment provider key') WHERE tenant_id = p_tenant;
    END IF;
  END IF;

  SELECT secret_id IS NOT NULL INTO v_has_secret FROM commerce.card_connectors WHERE tenant_id = p_tenant;
  IF p_provider <> 'test' AND NOT v_has_secret THEN RAISE EXCEPTION 'Add the secret key for this provider'; END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
