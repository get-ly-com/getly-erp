-- 963: Built-in gateways for Malaysia and Singapore (MY had Stripe, Razorpay, Xendit, 2C2P, dLocal, PayPal;
-- SG had Stripe, Adyen, Checkout.com, 2C2P, PayPal).
--   billplz  MY        bills (FPX online banking, DuitNow, cards); config: collection_id; secret: API secret key
--   hitpay   SG MY PH  payment requests (PayNow, GrabPay, cards); secret: business API key
-- Same DO-patch of commerce.save_card_connector as 955-962.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                     'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                      'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'custom'));

UPDATE core.payment_partners SET adapter = 'billplz', note = 'Built in: paste your API secret key and collection id.' WHERE code = 'billplz';
UPDATE core.payment_partners SET adapter = 'hitpay', note = 'Built in: paste your business API key.' WHERE code = 'hitpay';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'paymongo', 'twoc2p', 'custom'$q$, $q$'paymongo', 'twoc2p', 'billplz', 'hitpay', 'custom'$q$);
  d := replace(d, $q$  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$,
$q$  IF p_provider = 'billplz' AND coalesce(v_config->>'collection_id', '') !~ '^[A-Za-z0-9_-]{4,40}$' THEN RAISE EXCEPTION 'Add your Billplz collection id'; END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$);
  IF position('hitpay' IN d) = 0 OR position('Billplz collection id' IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
