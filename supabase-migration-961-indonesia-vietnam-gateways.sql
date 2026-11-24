-- 961: Built-in gateways for Indonesia and Vietnam (both already had Xendit, dLocal and PayPal).
--   midtrans  ID  Snap hosted checkout (cards, QRIS, GoPay, ShopeePay, VA); secret: server key (SB-Mid-server- in sandbox)
--   vnpay     VN  signed redirect to VNPay; config: tmn_code; secret: hash secret
--   momo      VN  MoMo wallet checkout; config: partner_code, access_key; secret: secret key
-- Same DO-patch of commerce.save_card_connector as 955-959.

ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                     'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'custom'));
ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob',
                      'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'custom'));

UPDATE core.payment_partners SET adapter = 'midtrans', note = 'Built in: paste your server key.' WHERE code = 'midtrans';
UPDATE core.payment_partners SET adapter = 'vnpay', note = 'Built in: paste your terminal code (TmnCode) and hash secret.' WHERE code = 'vnpay';
UPDATE core.payment_partners SET adapter = 'momo', note = 'Built in: paste your partner code, access key and secret key.' WHERE code = 'momo_vn';

DO $do$
DECLARE d TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  d := replace(d, $q$'monnify', 'pesapal', 'custom'$q$, $q$'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'custom'$q$);
  d := replace(d, $q$  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$,
$q$  IF p_provider = 'midtrans' AND p_secret IS NOT NULL AND p_secret <> '' AND p_secret !~ (CASE p_mode WHEN 'test' THEN '^SB-Mid-server-' ELSE '^Mid-server-' END) THEN
    RAISE EXCEPTION 'Midtrans % server keys start with %', p_mode, CASE p_mode WHEN 'test' THEN 'SB-Mid-server-' ELSE 'Mid-server-' END;
  END IF;
  IF p_provider = 'vnpay' AND coalesce(v_config->>'tmn_code', '') !~ '^[A-Za-z0-9]{4,20}$' THEN RAISE EXCEPTION 'Add your VNPay terminal code (vnp_TmnCode)'; END IF;
  IF p_provider = 'momo' THEN
    IF coalesce(v_config->>'partner_code', '') !~ '^[A-Za-z0-9]{4,40}$' THEN RAISE EXCEPTION 'Add your MoMo partner code'; END IF;
    IF coalesce(v_config->>'access_key', '') = '' THEN RAISE EXCEPTION 'Add your MoMo access key'; END IF;
  END IF;
  IF p_provider = 'checkout' AND coalesce(v_config->>'country', '') !~ '^[A-Z]{2}$' THEN$q$);
  IF position('midtrans' IN d) = 0 OR position('MoMo partner code' IN d) = 0 THEN RAISE EXCEPTION 'save_card_connector patch did not apply'; END IF;
  EXECUTE d;
END
$do$;

NOTIFY pgrst, 'reload schema';
