-- 1105: Built-in Tabby and Tamara, the two Gulf "buy now, pay later" checkouts.
--   tabby   SA AE KW BH QA     hosted checkout; secret key; merchant code in config; we capture once authorised
--   tamara  SA AE KW BH QA OM  hosted checkout; API token; we authorise and capture once approved
-- Both need the customer's email and mobile number, so the invoice pay page asks for the mobile.
-- Same DO-patch of commerce.save_card_connector as 955-964.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                     'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'komoju', 'tabby', 'tamara', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                      'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'komoju', 'tabby', 'tamara', 'custom'));

INSERT INTO core.payment_partners (code, name, countries, methods, adapter, website, note) VALUES
  ('tabby', 'Tabby', ARRAY['SA','AE','KW','BH','QA'], ARRAY['pay_link'], 'tabby', 'https://tabby.ai',
   'Pay later in 4 interest-free parts. Built in: paste your secret key and merchant code.'),
  ('tamara', 'Tamara', ARRAY['SA','AE','KW','BH','QA','OM'], ARRAY['pay_link'], 'tamara', 'https://tamara.co',
   'Pay later in instalments. Built in: paste your API token.')
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, countries = EXCLUDED.countries, methods = EXCLUDED.methods,
  adapter = EXCLUDED.adapter, website = EXCLUDED.website, note = EXCLUDED.note;

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'hitpay', 'komoju', 'custom'$q$, $q$'hitpay', 'komoju', 'tabby', 'tamara', 'custom'$q$);
  d := replace(d, $q$  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;$q$,
$q$  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF p_provider = 'tabby' AND coalesce(p_config->>'merchant_code', '') !~ '^[A-Za-z0-9_-]{2,64}$' THEN RAISE EXCEPTION 'Add your Tabby merchant code'; END IF;$q$);
  IF position($q$'komoju', 'tabby', 'tamara', 'custom'$q$ IN d) = 0 OR position($q$Add your Tabby merchant code$q$ IN d) = 0 THEN
    RAISE EXCEPTION 'save_card_connector patch did not apply';
  END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
