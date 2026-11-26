-- 955: Built-in gateways for Pakistan and Turkey (no Stripe or PayPal there):
--   dlocal  PK TR + ~35 emerging markets (cards, local wallets such as JazzCash/Easypaisa where dLocal offers them)
--           config: login, country; secret: JSON {trans_key, secret_key}
--   iyzico  TR  hosted checkout form; config: api_key; secret: secret key (sandbox- prefix in test)
--   paytr   TR  hosted payment page; config: merchant_id; secret: JSON {merchant_key, merchant_salt}
-- JazzCash and Easypaisa direct checkout are not built in: their hosted forms post the merchant password
-- through the customer's browser. Use dLocal, or Your own API through a PSP.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'custom'));

UPDATE core.payment_partners SET adapter = 'dlocal', note = 'Built in: paste your X-Login, X-Trans-Key and secret key.' WHERE code = 'dlocal';
UPDATE core.payment_partners SET adapter = 'iyzico', note = 'Built in: paste your API key and secret key.' WHERE code = 'iyzico';
UPDATE core.payment_partners SET adapter = 'paytr', note = 'Built in: paste your merchant id, key and salt. Set the notification URL in PayTR to https://api.get-ly.com/api/paylink/paytr-notify', methods = ARRAY['pay_link'] WHERE code = 'paytr';
UPDATE core.payment_partners SET methods = ARRAY['pay_link','wallet'] WHERE code IN ('dlocal');
UPDATE core.payment_partners SET methods = ARRAY['pay_link'] WHERE code = 'iyzico';

CREATE OR REPLACE FUNCTION commerce.save_card_connector(p_tenant UUID, p_provider TEXT, p_mode TEXT, p_config JSONB, p_secret TEXT DEFAULT NULL, p_partner TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT true)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  old UUID;
  v_config JSONB := coalesce(p_config, '{}'::jsonb) - 'secret';
  v_has_secret BOOLEAN;
  v_prefix TEXT;
  v_account UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set up card payments';
  END IF;
  IF p_provider NOT IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                        'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'custom') THEN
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
    WHEN 'tap' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END
    WHEN 'mollie' THEN CASE p_mode WHEN 'test' THEN '^test_' ELSE '^live_' END
    WHEN 'checkout' THEN CASE p_mode WHEN 'test' THEN '^sk_sbox_' ELSE '^sk_' END
    WHEN 'flutterwave' THEN CASE p_mode WHEN 'test' THEN '^FLWSECK_TEST-' ELSE '^FLWSECK-' END
    WHEN 'mercadopago' THEN CASE p_mode WHEN 'test' THEN '^TEST-' ELSE '^APP_USR-' END
    WHEN 'xendit' THEN CASE p_mode WHEN 'test' THEN '^xnd_development_' ELSE '^xnd_production_' END
    ELSE NULL END;
  IF v_prefix IS NOT NULL AND p_secret IS NOT NULL AND p_secret <> '' AND p_secret !~ v_prefix THEN
    RAISE EXCEPTION 'That doesn’t look like a % % secret key. Check you copied the % key.', initcap(p_provider), p_mode, p_mode;
  END IF;
  IF p_provider = 'checkout' AND p_mode = 'live' AND coalesce(p_secret, '') ~ '^sk_sbox_' THEN
    RAISE EXCEPTION 'That is a Checkout.com sandbox key. Use your live key, or switch to test.';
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
  IF p_provider = 'paypal' AND coalesce(v_config->>'client_id', '') !~ '^[A-Za-z0-9_-]{20,128}$' THEN RAISE EXCEPTION 'Add your PayPal REST app client id'; END IF;
  IF p_provider = 'square' AND coalesce(v_config->>'location_id', '') !~ '^[A-Za-z0-9]{4,40}$' THEN RAISE EXCEPTION 'Add your Square location id (Square Dashboard > Locations)'; END IF;
  IF p_provider = 'paytabs' THEN
    IF coalesce(v_config->>'profile_id', '') !~ '^\d{3,10}$' THEN RAISE EXCEPTION 'Add your PayTabs profile id (numbers only)'; END IF;
    IF coalesce(v_config->>'region', '') NOT IN ('sa', 'ae', 'eg', 'om', 'jo', 'iq', 'global') THEN RAISE EXCEPTION 'Choose the PayTabs region your account was opened in'; END IF;
  END IF;
  IF p_provider = 'dlocal' THEN
    IF coalesce(v_config->>'login', '') !~ '^[A-Za-z0-9_-]{4,80}$' THEN RAISE EXCEPTION 'Add your dLocal X-Login'; END IF;
    IF coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Add the country you collect in as a 2-letter code, like PK or TR'; END IF;
  END IF;
  IF p_provider = 'iyzico' THEN
    IF coalesce(v_config->>'api_key', '') !~ '^[A-Za-z0-9_-]{8,120}$' THEN RAISE EXCEPTION 'Add your iyzico API key'; END IF;
    IF p_secret IS NOT NULL AND p_secret <> '' AND ((p_mode = 'test') <> (p_secret ~ '^sandbox-')) THEN
      RAISE EXCEPTION 'iyzico sandbox keys start with sandbox-. Use a sandbox key in test mode and a live key in live mode.';
    END IF;
  END IF;
  IF p_provider = 'paytr' AND coalesce(v_config->>'merchant_id', '') !~ '^\d{3,12}$' THEN RAISE EXCEPTION 'Add your PayTR merchant id (numbers only)'; END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Add your country as a 2-letter code, like AE or GB'; END IF;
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

  -- Invoice payments need an account for the money to land in. If none is chosen yet, use the
  -- company's main bank account (or its first cash account), so pay links work straight away.
  IF NOT EXISTS (
    SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
    WHERE s.tenant_id = p_tenant AND a.is_cash AND a.is_active
  ) THEN
    SELECT a.id INTO v_account FROM accounting.accounts a
     WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active
     ORDER BY (a.name ILIKE '%bank%') DESC, (a.name ILIKE '%petty%') ASC, a.code LIMIT 1;
    IF v_account IS NOT NULL THEN
      INSERT INTO accounting.settings (tenant_id, base_currency, online_payment_account_id)
      VALUES (p_tenant, accounting.base_currency(p_tenant), v_account)
      ON CONFLICT (tenant_id) DO UPDATE SET online_payment_account_id = EXCLUDED.online_payment_account_id;
    END IF;
  END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
