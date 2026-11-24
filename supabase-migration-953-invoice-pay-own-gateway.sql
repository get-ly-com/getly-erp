-- 953: Invoice "Pay now" links take the money through the company's OWN payment gateway.
--
-- Before: invoice pay links only worked with Get-ly's platform Stripe key (never set), so no customer
-- could pay an invoice online. The till already used each company's own keys (commerce.card_connectors,
-- migrations 127/130). Now invoice links use the same connector, so a company pastes its own gateway
-- keys once (Shop settings > Card payments) and both the till and every invoice link work.
--
-- Also adds six more built-in gateways: paypal (global), mollie (EU), square (US CA GB AU JP IE FR ES),
-- tap (GCC + EG JO), paytabs (MENA), checkout (global). Anything else stays on "Your own API" (custom).
--
-- The public pay page has no signed-in user. Every function here needs the server key (vault
-- 'einvoice_server_key', held only by the Next.js server as EINVOICE_SERVER_KEY), so the browser can
-- never read a gateway key or mark an invoice paid. The server only records a payment after asking the
-- gateway itself whether that exact payment was paid.

-- 1. More built-in adapters -----------------------------------------------------------------------
ALTER TABLE core.payment_partners DROP CONSTRAINT IF EXISTS payment_partners_adapter_check;
ALTER TABLE core.payment_partners ADD CONSTRAINT payment_partners_adapter_check
  CHECK (adapter IN ('stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                     'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'custom'));

ALTER TABLE commerce.card_connectors DROP CONSTRAINT IF EXISTS card_connectors_provider_check;
ALTER TABLE commerce.card_connectors ADD CONSTRAINT card_connectors_provider_check
  CHECK (provider IN ('test', 'stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
                      'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'custom'));

UPDATE core.payment_partners SET adapter = 'square', note = 'Built in: paste your access token and location id.' WHERE code = 'square';
UPDATE core.payment_partners SET adapter = 'checkout', note = 'Built in: paste your secret key.' WHERE code = 'checkout_com';

INSERT INTO core.payment_partners (code, name, countries, methods, adapter, website, note) VALUES
  ('paypal', 'PayPal', ARRAY['US','GB','CA','AU','DE','FR','IT','ES','NL','BE','AT','IE','PT','PL','SE','DK','NO','FI','CH','JP','HK','SG','MX','BR','IL','NZ','AE','SA','EG','MA','ZA','IN','PH','MY','TH'],
     ARRAY['card','paypal','pay_later'], 'paypal', 'https://developer.paypal.com', 'Built in: paste your REST app client id and secret.'),
  ('mollie', 'Mollie', ARRAY['NL','BE','DE','FR','AT','CH','GB','IE','ES','IT','PT','PL','SE','DK','NO','FI','LU'],
     ARRAY['card','ideal','bancontact','sepa','klarna','apple_pay'], 'mollie', 'https://www.mollie.com', 'Built in: paste your API key.'),
  ('tap', 'Tap Payments', ARRAY['SA','AE','KW','BH','QA','OM','EG','JO'],
     ARRAY['card','mada','knet','benefit','apple_pay','stc_pay'], 'tap', 'https://www.tap.company', 'Built in: paste your secret key.'),
  ('paytabs', 'PayTabs', ARRAY['SA','AE','EG','OM','JO','IQ','KW','BH','QA'],
     ARRAY['card','mada','apple_pay','stc_pay','meeza'], 'paytabs', 'https://www.paytabs.com', 'Built in: paste your server key and profile id.')
ON CONFLICT (code) DO UPDATE SET adapter = EXCLUDED.adapter, note = EXCLUDED.note;

-- 2. Saving a connector: new providers, and pick the account card money lands in ----------------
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
                        'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'custom') THEN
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

-- 3. Which gateway took each invoice payment --------------------------------------------------------
ALTER TABLE accounting.online_payments ADD COLUMN IF NOT EXISTS provider TEXT;
ALTER TABLE accounting.online_payments ADD COLUMN IF NOT EXISTS mode TEXT;
ALTER TABLE accounting.online_payments ADD COLUMN IF NOT EXISTS pay_url TEXT;

-- 4. Server-only steps for the public pay page ------------------------------------------------------
-- Everything the server needs to take payment for one pay link: the invoice, what is owed, and the
-- company's gateway with its key. Never raises for "not set up"; it says why in 'not_ready'.
CREATE OR REPLACE FUNCTION accounting.paylink_context(p_key TEXT, p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  link accounting.payment_links;
  inv accounting.invoices;
  c commerce.card_connectors;
  v_secret TEXT;
  v_balance NUMERIC;
  v_account BOOLEAN;
  v_reason TEXT;
BEGIN
  SELECT * INTO link FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  PERFORM einvoice.require_server(p_key, NULL);

  SELECT * INTO inv FROM accounting.invoices WHERE id = link.invoice_id AND tenant_id = link.tenant_id;
  v_balance := CASE WHEN inv.status IN ('sent', 'partial') THEN greatest(inv.amount - inv.amount_paid - inv.amount_credited, 0) ELSE 0 END;
  v_account := EXISTS (
    SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
    WHERE s.tenant_id = link.tenant_id AND a.is_cash AND a.is_active);
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = link.tenant_id AND is_active;
  IF FOUND AND c.secret_id IS NOT NULL THEN
    SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id;
  END IF;

  v_reason := CASE
    WHEN c.tenant_id IS NULL THEN 'This company hasn’t connected a payment gateway yet.'
    WHEN c.provider = 'test' THEN 'This company is using the test simulator, which only works at the till.'
    WHEN v_secret IS NULL THEN 'This company’s payment gateway is missing its key.'
    WHEN NOT v_account THEN 'This company hasn’t chosen a bank account for online payments yet.'
    ELSE NULL END;

  RETURN jsonb_build_object(
    'tenant_id', link.tenant_id,
    'link_id', link.id,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = link.tenant_id),
    'invoice_number', inv.invoice_number,
    'customer_name', inv.customer_name,
    'customer_email', inv.customer_email,
    'currency', upper(inv.currency),
    'balance', v_balance,
    'status', CASE
      WHEN inv.status = 'void' THEN 'void'
      WHEN inv.status = 'paid' OR inv.amount - inv.amount_paid - inv.amount_credited <= 0 THEN 'paid'
      WHEN inv.status IN ('sent', 'partial') THEN 'open'
      ELSE 'closed' END,
    'not_ready', v_reason,
    'gateway', CASE WHEN v_reason IS NULL THEN jsonb_build_object(
      'provider', c.provider, 'partner', c.partner, 'mode', c.mode, 'config', c.config, 'secret', v_secret) END
  );
END;
$$;

-- Logs a payment the server just started at the gateway
CREATE OR REPLACE FUNCTION accounting.paylink_started(p_key TEXT, p_token TEXT, p_provider TEXT, p_mode TEXT, p_ref TEXT, p_amount NUMERIC, p_currency TEXT, p_pay_url TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  link accounting.payment_links;
  v_id UUID;
BEGIN
  SELECT * INTO link FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This payment link is not available'; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_ref, '') = '' OR length(p_ref) > 200 THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
  INSERT INTO accounting.online_payments (tenant_id, invoice_id, link_id, session_id, amount, currency, provider, mode, pay_url)
  VALUES (link.tenant_id, link.invoice_id, link.id, left(p_provider, 30) || ':' || p_ref, round(p_amount, 2), upper(p_currency),
          left(p_provider, 30), p_mode, left(p_pay_url, 1000))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- Payments on this link still waiting for the gateway to say "paid" (newest first, last 7 days)
CREATE OR REPLACE FUNCTION accounting.paylink_pending(p_key TEXT, p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE link accounting.payment_links;
BEGIN
  SELECT * INTO link FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('session', o.session_id, 'provider', o.provider, 'amount', o.amount, 'currency', o.currency) ORDER BY o.created_at DESC)
    FROM (SELECT * FROM accounting.online_payments
           WHERE link_id = link.id AND status = 'open' AND provider IS NOT NULL AND created_at > now() - interval '7 days'
           ORDER BY created_at DESC LIMIT 5) o), '[]'::jsonb);
END;
$$;

-- The gateway confirmed this exact payment was paid: record it on the invoice (safe to repeat)
CREATE OR REPLACE FUNCTION accounting.paylink_paid(p_key TEXT, p_token TEXT, p_session TEXT, p_reference TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  link accounting.payment_links;
  o accounting.online_payments;
BEGIN
  SELECT * INTO link FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This payment link is not available'; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO o FROM accounting.online_payments WHERE session_id = p_session AND link_id = link.id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  RETURN accounting.pay_checkout_paid(o.session_id, o.amount, o.currency, coalesce(nullif(p_reference, ''), split_part(o.session_id, ':', 2)));
END;
$$;

REVOKE ALL ON FUNCTION accounting.paylink_context(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.paylink_started(TEXT, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.paylink_pending(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.paylink_paid(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.paylink_context(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.paylink_started(TEXT, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.paylink_pending(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.paylink_paid(TEXT, TEXT, TEXT, TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- 953b: the invoice details the pay page shows (amount, dates, tax), server key only
CREATE OR REPLACE FUNCTION accounting.paylink_info(p_key TEXT, p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token) THEN RETURN NULL; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN accounting.pay_link_info(p_token);
END;
$$;
REVOKE ALL ON FUNCTION accounting.paylink_info(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.paylink_info(TEXT, TEXT) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';
