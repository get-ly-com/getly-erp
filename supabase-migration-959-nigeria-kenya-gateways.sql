-- 959: Built-in gateways for Nigeria and Kenya (Nigeria already had Paystack, Flutterwave, dLocal;
-- Kenya had M-Pesa, Paystack, Flutterwave, dLocal). Applied with the same DO-patch of save_card_connector as 955/956.
--   monnify  NG   hosted checkout (bank transfer, cards, USSD); config: api_key, contract_code; secret: secret key
--   pesapal  KE UG TZ RW MW ZM ZW   hosted checkout (M-Pesa, Airtel, cards); config: consumer_key; secret: consumer secret

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'monnify', 'pesapal', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'monnify', 'pesapal', 'custom'));

UPDATE core.payment_partners SET adapter = 'monnify', note = 'Built in: paste your API key, secret key and contract code.', methods = ARRAY['pay_link','bank_transfer'] WHERE code = 'monnify';
UPDATE core.payment_partners SET adapter = 'pesapal', note = 'Built in: paste your consumer key and consumer secret.' WHERE code = 'pesapal';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'sslcommerz', 'bkash', 'paymob', 'custom'$q$, $q$'sslcommerz', 'bkash', 'paymob', 'monnify', 'pesapal', 'custom'$q$);
  d := replace(d, $q$  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$,
$q$  IF p_provider = 'monnify' THEN
    IF coalesce(v_config->>'api_key', '') !~ '^MK_(TEST|PROD)_' THEN RAISE EXCEPTION 'Add your Monnify API key (it starts with MK_TEST_ or MK_PROD_)'; END IF;
    IF (p_mode = 'test') <> (v_config->>'api_key' ~ '^MK_TEST_') THEN RAISE EXCEPTION 'Use a Monnify MK_TEST_ key in test mode and an MK_PROD_ key in live mode'; END IF;
    IF coalesce(v_config->>'contract_code', '') !~ '^\d{4,20}$' THEN RAISE EXCEPTION 'Add your Monnify contract code (numbers only)'; END IF;
  END IF;
  IF p_provider = 'pesapal' AND coalesce(v_config->>'consumer_key', '') = '' THEN RAISE EXCEPTION 'Add your Pesapal consumer key'; END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$);
  IF position('monnify' IN d) = 0 OR position('Pesapal consumer key' IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
