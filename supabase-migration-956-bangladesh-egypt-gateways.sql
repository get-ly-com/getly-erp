-- 956: Built-in gateways for Bangladesh and Egypt (applied with the same DO-patch of save_card_connector as 955)
--   sslcommerz  BD  hosted checkout; config: store_id; secret: store password
--   bkash       BD  tokenized checkout; config: username, app_key; secret: JSON {password, app_secret}
--   paymob      EG (+ KSA UAE OM PK)  unified checkout; config: public_key, integration_id, region; secret: JSON {secret_key, api_key}
-- Egypt already had Tap, PayTabs, dLocal and PayPal built in.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'custom'));

UPDATE core.payment_partners SET adapter = 'sslcommerz', note = 'Built in: paste your store id and store password.' WHERE code = 'sslcommerz';
UPDATE core.payment_partners SET adapter = 'bkash', note = 'Built in: paste your tokenized checkout username, password, app key and app secret.' WHERE code = 'bkash';
UPDATE core.payment_partners SET adapter = 'paymob', note = 'Built in: paste your public key, secret key, API key and card integration id.' WHERE code = 'paymob';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'dlocal', 'iyzico', 'paytr', 'custom'$q$, $q$'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'custom'$q$);
  d := replace(d, $q$  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$,
$q$  IF p_provider = 'sslcommerz' AND coalesce(v_config->>'store_id', '') !~ '^[A-Za-z0-9_-]{3,80}$' THEN RAISE EXCEPTION 'Add your SSLCommerz store id'; END IF;
  IF p_provider = 'bkash' THEN
    IF coalesce(v_config->>'username', '') = '' THEN RAISE EXCEPTION 'Add your bKash username'; END IF;
    IF coalesce(v_config->>'app_key', '') = '' THEN RAISE EXCEPTION 'Add your bKash app key'; END IF;
  END IF;
  IF p_provider = 'paymob' THEN
    IF coalesce(v_config->>'public_key', '') = '' THEN RAISE EXCEPTION 'Add your Paymob public key'; END IF;
    IF coalesce(v_config->>'integration_id', '') !~ '^\d{2,12}$' THEN RAISE EXCEPTION 'Add your Paymob card integration id (numbers only)'; END IF;
    IF coalesce(v_config->>'region', 'egypt') NOT IN ('egypt', 'ksa', 'uae', 'oman', 'pakistan') THEN RAISE EXCEPTION 'Choose your Paymob region'; END IF;
  END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$);
  IF position('sslcommerz' IN d) = 0 OR position('Paymob region' IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
