-- 962: Built-in gateways for the Philippines and Thailand (PH had Xendit, dLocal, PayPal; TH also Stripe).
--   paymongo  PH   hosted checkout session (cards, GCash, Maya, GrabPay, QR Ph); secret: sk_test_/sk_live_
--   twoc2p    TH SG MY ID PH VN MM KH HK JP   2C2P PGW 4.3 hosted payment page; config: merchant_id; secret: merchant secret key
-- Same DO-patch of commerce.save_card_connector as 955-961.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                     'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                      'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'custom'));

UPDATE core.payment_partners SET adapter = 'paymongo', note = 'Built in: paste your secret key.', methods = ARRAY['pay_link','wallet','qr'] WHERE code = 'paymongo';
UPDATE core.payment_partners SET adapter = 'twoc2p', note = 'Built in: paste your merchant id and secret key.' WHERE code = 'twoc2p';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'midtrans', 'vnpay', 'momo', 'custom'$q$, $q$'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'custom'$q$);
  d := replace(d, $q$    WHEN 'tap' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END$q$,
$q$    WHEN 'tap' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END
    WHEN 'paymongo' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END$q$);
  d := replace(d, $q$  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$,
$q$  IF p_provider = 'twoc2p' AND coalesce(v_config->>'merchant_id', '') !~ '^[A-Za-z0-9]{4,20}$' THEN RAISE EXCEPTION 'Add your 2C2P merchant id'; END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$);
  IF position('paymongo' IN d) = 0 OR position('2C2P merchant id' IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
