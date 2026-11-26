-- 964: Built-in KOMOJU for Japan and South Korea (JP had Stripe, Adyen, Square, 2C2P, PayPal; KR only PayPal).
--   komoju  JP KR  hosted session (JP: cards, konbini, PayPay, bank transfer; KR: Korean cards, KakaoPay, Naver Pay, Toss Pay, PAYCO)
--           secret: sk_test_ / sk_live_ secret key
-- Toss Payments, KakaoPay direct and PAY.JP need a browser widget or card token, so they stay on Your own API.
-- Same DO-patch of commerce.save_card_connector as 955-963.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                     'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'komoju', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                      'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'komoju', 'custom'));

UPDATE core.payment_partners SET adapter = 'komoju', note = 'Built in: paste your secret key.', methods = ARRAY['pay_link','wallet','bank_transfer'] WHERE code = 'komoju';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'billplz', 'hitpay', 'custom'$q$, $q$'billplz', 'hitpay', 'komoju', 'custom'$q$);
  d := replace(d, $q$    WHEN 'tap' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END$q$,
$q$    WHEN 'tap' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END
    WHEN 'komoju' THEN CASE p_mode WHEN 'test' THEN '^sk_test_' ELSE '^sk_live_' END$q$);
  IF position($q$WHEN 'komoju'$q$ IN d) = 0 OR position($q$'hitpay', 'komoju', 'custom'$q$ IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
