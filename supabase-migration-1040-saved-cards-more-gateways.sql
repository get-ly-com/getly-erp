-- 1040: Saved cards for no-show and late-cancel fees on more gateways than Stripe.
-- 981 let visitors save a card only when the company's gateway was Stripe. Now Adyen, Tap and Mollie can
-- save one too, each on the gateway's own hosted page, and fees are charged merchant-initiated
-- through the same queue. Rules kept from 981: the visitor agrees to wording that names the fees (and now
-- names the company's gateway), a card is only ever charged on the gateway AND mode it was saved with, and
-- gateway keys and card ids never reach the browser (server functions need the server key).
-- Each gateway's ids are checked against its own format instead of only Stripe's cus_/pm_/pi_.
-- Other gateways have no hosted page that saves a card without charging it (Checkout.com, Moyasar, Square,
-- PayPal cards) or add a 36-hour notice to every charge (Razorpay), so the booking pages still show nothing for them. Keep scheduler.card_saver_ok in step with cardSaverFor in
-- frontend/lib/savedCards.ts.

ALTER TABLE scheduler.card_setups ADD COLUMN IF NOT EXISTS provider_ref text;
ALTER TABLE scheduler.saved_cards ADD COLUMN IF NOT EXISTS agreement_ref text;

-- Gateways that can save a card for later merchant-initiated fees
CREATE OR REPLACE FUNCTION scheduler.card_saver_ok(p_provider text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
  SELECT coalesce(p_provider, '') IN ('stripe', 'adyen', 'tap', 'mollie');
$function$;

CREATE OR REPLACE FUNCTION scheduler.card_saver_name(p_provider text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
  SELECT CASE p_provider WHEN 'stripe' THEN 'Stripe' WHEN 'adyen' THEN 'Adyen'
    WHEN 'tap' THEN 'Tap' WHEN 'mollie' THEN 'Mollie' END;
$function$;

-- Is this id in the gateway's own format? kind: session, provider_ref, customer, method, agreement, payment.
-- A NULL agreement is fine except for Tap, which needs its payment agreement to charge off-session.
CREATE OR REPLACE FUNCTION scheduler.card_ref_ok(p_provider text, p_kind text, p_value text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_kind = 'agreement' AND p_value IS NULL THEN p_provider IS DISTINCT FROM 'tap'
    WHEN p_kind = 'provider_ref' AND p_value IS NULL THEN p_provider = 'stripe'
    WHEN p_value IS NULL THEN false
    WHEN p_provider = 'stripe' THEN CASE p_kind
      WHEN 'session' THEN p_value ~ '^cs_[A-Za-z0-9_]{8,200}$'
      WHEN 'customer' THEN p_value ~ '^cus_[A-Za-z0-9]{6,100}$'
      WHEN 'method' THEN p_value ~ '^pm_[A-Za-z0-9]{6,100}$'
      WHEN 'payment' THEN p_value ~ '^pi_[A-Za-z0-9]{6,100}$'
      ELSE false END
    WHEN p_kind = 'session' THEN p_value ~ '^gs_[0-9a-f]{32}$'
    WHEN p_provider = 'adyen' THEN CASE p_kind
      WHEN 'provider_ref' THEN p_value ~ '^PL[A-Z0-9]{8,40}$'
      WHEN 'customer' THEN p_value ~ '^getly-[0-9a-f]{32}$'
      WHEN 'method' THEN p_value ~ '^[A-Za-z0-9]{8,64}$'
      WHEN 'agreement' THEN false
      WHEN 'payment' THEN p_value ~ '^[A-Z0-9]{16}$'
      ELSE false END
    WHEN p_provider = 'tap' THEN CASE p_kind
      WHEN 'provider_ref' THEN p_value ~ '^auth_[A-Za-z0-9]{6,64}$'
      WHEN 'customer' THEN p_value ~ '^cus_[A-Za-z0-9]{6,64}$'
      WHEN 'method' THEN p_value ~ '^card_[A-Za-z0-9]{6,64}$'
      WHEN 'agreement' THEN p_value ~ '^payment_agreement_[A-Za-z0-9]{6,64}$'
      WHEN 'payment' THEN p_value ~ '^chg_[A-Za-z0-9]{6,64}$'
      ELSE false END
    WHEN p_provider = 'mollie' THEN CASE p_kind
      WHEN 'provider_ref' THEN p_value ~ '^tr_[A-Za-z0-9]{4,64}$'
      WHEN 'customer' THEN p_value ~ '^cst_[A-Za-z0-9]{4,64}$'
      WHEN 'method' THEN p_value ~ '^mdt_[A-Za-z0-9]{4,64}$'
      WHEN 'agreement' THEN false
      WHEN 'payment' THEN p_value ~ '^tr_[A-Za-z0-9]{4,64}$'
      ELSE false END
    ELSE false END;
$function$;

-- Wording the customer agrees to now names the company's gateway (unchanged for Stripe)
CREATE OR REPLACE FUNCTION scheduler.card_consent_text(p_booking uuid)
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT 'I allow ' || t.name || ' to save my card with '
    || coalesce((SELECT scheduler.card_saver_name(c.provider) FROM commerce.card_connectors c WHERE c.tenant_id = b.tenant_id AND c.is_active LIMIT 1), 'their payment provider')
    || ' and charge it '
    || concat_ws(' or ',
         CASE WHEN coalesce(sv.no_show_fee, 0) > 0 THEN 'a no-show fee of ' || trim(to_char(sv.no_show_fee, 'FM999999990.00')) || ' ' || coalesce(st.base_currency, 'USD') END,
         CASE WHEN coalesce(sv.late_cancel_fee, 0) > 0 THEN 'a late cancellation fee of ' || trim(to_char(sv.late_cancel_fee, 'FM999999990.00')) || ' ' || coalesce(st.base_currency, 'USD')
           || ' (cancelling less than ' || coalesce(sv.late_cancel_hours, 24) || ' hours before)' END)
    || ' for ' || sv.name || ' and later bookings with them, under their cancellation policy. I can ask them to remove the card at any time.'
  FROM scheduler.bookings b
  JOIN scheduler.services sv ON sv.id = b.service_id
  JOIN public.tenants t ON t.id = b.tenant_id
  LEFT JOIN accounting.settings st ON st.tenant_id = b.tenant_id
  WHERE b.id = p_booking;
$function$;

-- Booking page: may this visitor save a card, and is one saved already? (no secrets)
CREATE OR REPLACE FUNCTION public.savecard_info(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  sv scheduler.services;
  gw RECORD;
  card scheduler.saved_cards;
BEGIN
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id
    WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO sv FROM scheduler.services WHERE id = b.service_id;
  SELECT c.provider, c.mode INTO gw FROM commerce.card_connectors c WHERE c.tenant_id = b.tenant_id AND c.is_active AND c.secret_id IS NOT NULL;
  SELECT * INTO card FROM scheduler.saved_cards s WHERE s.tenant_id = b.tenant_id AND s.contact_id = b.contact_id AND s.revoked_at IS NULL
    ORDER BY s.created_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'offer', coalesce(b.status = 'booked' AND b.contact_id IS NOT NULL AND scheduler.card_saver_ok(gw.provider)
      AND (coalesce(sv.no_show_fee, 0) > 0 OR coalesce(sv.late_cancel_fee, 0) > 0), false),
    'test_mode', coalesce(gw.mode = 'test', false),
    'gateway', CASE WHEN scheduler.card_saver_ok(gw.provider) THEN scheduler.card_saver_name(gw.provider) END,
    -- Tap saves a card with a small hold that it releases by itself
    'hold', coalesce(gw.provider = 'tap', false),
    'consent', scheduler.card_consent_text(b.id),
    'saved', CASE WHEN card.id IS NOT NULL THEN jsonb_build_object('brand', card.brand, 'last4', card.last4,
      'exp', CASE WHEN card.exp_month IS NOT NULL THEN lpad(card.exp_month::text, 2, '0') || '/' || card.exp_year END) END);
END;
$function$;

-- Server: everything needed to start saving a card. The earlier customer id is reused only when it was made
-- on the same gateway and mode (a test customer doesn't exist in live, nor a Stripe one at Tap).
CREATE OR REPLACE FUNCTION public.savecard_context(p_key text, p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  info JSONB;
  gw JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  info := public.savecard_info(p_token);
  IF info IS NULL THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF NOT coalesce((info->>'offer')::boolean, false) THEN RAISE EXCEPTION 'Saving a card isn''t available for this booking'; END IF;
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id WHERE k.token = p_token;
  gw := scheduler.gateway_of(b.tenant_id);
  RETURN info || jsonb_build_object(
    'tenant_id', b.tenant_id, 'booking_id', b.id, 'contact_id', b.contact_id,
    'company', (SELECT name FROM public.tenants WHERE id = b.tenant_id),
    'customer_name', b.customer_name, 'customer_email', b.customer_email, 'customer_phone', b.customer_phone,
    'currency', lower(coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = b.tenant_id), 'USD')),
    'customer_ref', (SELECT s.customer_ref FROM scheduler.saved_cards s WHERE s.tenant_id = b.tenant_id AND s.contact_id = b.contact_id
       AND s.provider = gw->>'provider' AND s.mode = gw->>'mode' ORDER BY s.created_at DESC LIMIT 1),
    'gateway', gw);
END;
$function$;

-- Server: a setup was opened on the gateway. p_session is Stripe's cs_ id, or our own gs_ id for other
-- gateways (whose own object id is p_provider_ref).
DROP FUNCTION IF EXISTS public.savecard_started(text, text, text, text, text);
CREATE OR REPLACE FUNCTION public.savecard_started(p_key text, p_token text, p_session text, p_customer text, p_ip text, p_provider_ref text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  gw JSONB;
  v_provider TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id
    WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  gw := scheduler.gateway_of(b.tenant_id);
  v_provider := gw->>'provider';
  IF NOT scheduler.card_saver_ok(v_provider) THEN RAISE EXCEPTION 'Saving a card isn''t available for this booking'; END IF;
  IF NOT (scheduler.card_ref_ok(v_provider, 'session', p_session) AND scheduler.card_ref_ok(v_provider, 'customer', p_customer)
      AND scheduler.card_ref_ok(v_provider, 'provider_ref', p_provider_ref)) THEN
    RAISE EXCEPTION 'The gateway gave an unexpected answer';
  END IF;
  INSERT INTO scheduler.card_setups (session_ref, tenant_id, booking_id, provider, mode, customer_ref, consent_text, consent_ip, provider_ref)
  VALUES (p_session, b.tenant_id, b.id, v_provider, coalesce(gw->>'mode', 'test'), p_customer, scheduler.card_consent_text(b.id), left(p_ip, 64), p_provider_ref);
END;
$function$;

-- Server: the setup the visitor came back from, to check with the gateway
CREATE OR REPLACE FUNCTION public.savecard_setup(p_key text, p_token text, p_session text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  cs scheduler.card_setups;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT c.* INTO cs FROM scheduler.card_setups c
    JOIN scheduler.booking_tokens k ON k.booking_id = c.booking_id
    WHERE c.session_ref = p_session AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'That card setup wasn''t found'; END IF;
  RETURN jsonb_build_object('customer_ref', cs.customer_ref, 'completed', cs.completed_at IS NOT NULL,
    'provider', cs.provider, 'mode', cs.mode, 'provider_ref', cs.provider_ref,
    'gateway', scheduler.gateway_of(cs.tenant_id));
END;
$function$;

DROP FUNCTION IF EXISTS public.savecard_done(text, text, text, text, text, text, int, int);
CREATE OR REPLACE FUNCTION public.savecard_done(p_key text, p_token text, p_session text, p_method text,
  p_brand text, p_last4 text, p_exp_month int, p_exp_year int, p_agreement text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  cs scheduler.card_setups;
  b scheduler.bookings;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT c.* INTO cs FROM scheduler.card_setups c
    JOIN scheduler.booking_tokens k ON k.booking_id = c.booking_id
    WHERE c.session_ref = p_session AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token FOR UPDATE OF c;
  IF NOT FOUND THEN RAISE EXCEPTION 'That card setup wasn''t found'; END IF;
  IF NOT (scheduler.card_ref_ok(cs.provider, 'method', p_method) AND scheduler.card_ref_ok(cs.provider, 'agreement', p_agreement)) THEN
    RAISE EXCEPTION 'The gateway gave an unexpected answer';
  END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = cs.booking_id;
  IF cs.completed_at IS NULL THEN
    -- One card on file per customer: the new one replaces any earlier one
    UPDATE scheduler.saved_cards SET revoked_at = now() WHERE tenant_id = cs.tenant_id AND contact_id = b.contact_id AND revoked_at IS NULL;
    INSERT INTO scheduler.saved_cards (tenant_id, contact_id, booking_id, provider, mode, customer_ref, method_ref, agreement_ref, brand, last4,
        exp_month, exp_year, consent_text, consent_ip)
    VALUES (cs.tenant_id, b.contact_id, b.id, cs.provider, cs.mode, cs.customer_ref, p_method, p_agreement, left(p_brand, 30),
        CASE WHEN p_last4 ~ '^[0-9]{4}$' THEN p_last4 END,
        CASE WHEN p_exp_month BETWEEN 1 AND 12 THEN p_exp_month END, CASE WHEN p_exp_year BETWEEN 2000 AND 2200 THEN p_exp_year END,
        cs.consent_text, cs.consent_ip);
    UPDATE scheduler.card_setups SET completed_at = now() WHERE session_ref = cs.session_ref;
  END IF;
  RETURN public.savecard_info(p_token);
END;
$function$;

-- Server: claim queued fees with their card (now with its agreement id) and gateway
CREATE OR REPLACE FUNCTION public.feecharge_claim(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  out JSONB := '[]'::jsonb;
  f RECORD;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  FOR f IN
    SELECT sf.id FROM scheduler.studio_fees sf
    WHERE sf.charge_status = 'queued' OR (sf.charge_status = 'charging' AND sf.claimed_at < now() - interval '5 minutes')
    ORDER BY sf.created_at LIMIT 10 FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE scheduler.studio_fees SET charge_status = 'charging', claimed_at = now(), charge_attempts = charge_attempts + 1 WHERE id = f.id;
    out := out || (
      SELECT jsonb_build_array(jsonb_build_object(
        'fee_id', sf.id, 'kind', sf.kind, 'amount', sf.amount, 'attempt', sf.charge_attempts,
        'currency', lower(coalesce(st.base_currency, 'USD')),
        'description', CASE sf.kind WHEN 'no_show' THEN 'No-show fee' ELSE 'Late cancellation fee' END || ': ' || sv.name,
        'customer_ref', s.customer_ref, 'method_ref', s.method_ref, 'agreement_ref', s.agreement_ref,
        'card_provider', s.provider, 'card_mode', s.mode,
        'gateway', scheduler.gateway_of(sf.tenant_id)))
      FROM scheduler.studio_fees sf
      JOIN scheduler.bookings b ON b.id = sf.booking_id
      JOIN scheduler.services sv ON sv.id = b.service_id
      LEFT JOIN scheduler.saved_cards s ON s.id = sf.saved_card_id AND s.revoked_at IS NULL
      LEFT JOIN accounting.settings st ON st.tenant_id = sf.tenant_id
      WHERE sf.id = f.id);
  END LOOP;
  RETURN out;
END;
$function$;

-- Server: what happened. The payment reference is checked against the card's gateway, and the online
-- payment is recorded under that gateway ("tap:chg_..." and so on; Stripe stays "stripe:pi_...").
CREATE OR REPLACE FUNCTION public.feecharge_result(p_key text, p_fee uuid, p_status text, p_ref text, p_detail text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  sf scheduler.studio_fees;
  inv accounting.invoices;
  link accounting.payment_links;
  card scheduler.saved_cards;
  tok TEXT;
  session TEXT;
  v_provider TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO sf FROM scheduler.studio_fees WHERE id = p_fee FOR UPDATE;
  IF NOT FOUND OR sf.charge_status <> 'charging' THEN RAISE EXCEPTION 'That fee isn''t being charged'; END IF;
  IF p_status NOT IN ('charged', 'needs_customer', 'failed') THEN RAISE EXCEPTION 'Unknown result'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = sf.invoice_id;
  SELECT * INTO card FROM scheduler.saved_cards WHERE id = sf.saved_card_id;
  v_provider := coalesce(card.provider, 'stripe');
  SELECT * INTO link FROM accounting.payment_links WHERE invoice_id = sf.invoice_id ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN
    UPDATE accounting.invoices SET status = 'sent' WHERE id = sf.invoice_id AND status = 'draft';
    tok := encode(extensions.gen_random_bytes(32), 'hex');
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (sf.tenant_id, sf.invoice_id, tok) RETURNING * INTO link;
  END IF;
  IF p_status = 'charged' THEN
    IF NOT scheduler.card_ref_ok(v_provider, 'payment', p_ref) THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
    session := v_provider || ':' || p_ref;
    IF NOT EXISTS (SELECT 1 FROM accounting.online_payments WHERE session_id = session) THEN
      INSERT INTO accounting.online_payments (tenant_id, invoice_id, link_id, session_id, amount, currency, provider, mode, pay_url)
      VALUES (sf.tenant_id, sf.invoice_id, link.id, session, round(sf.amount, 2), upper(coalesce(inv.currency, 'USD')), v_provider,
        card.mode, NULL);
    END IF;
    PERFORM accounting.pay_checkout_paid(session, round(sf.amount, 2), upper(coalesce(inv.currency, 'USD')), p_ref);
    UPDATE scheduler.studio_fees SET charge_status = 'charged', charge_ref = p_ref, charge_detail = NULL, charged_at = now(),
      pay_token = link.token WHERE id = sf.id;
  ELSE
    UPDATE scheduler.studio_fees SET charge_status = p_status, charge_ref = nullif(p_ref, ''), charge_detail = left(p_detail, 300),
      pay_token = link.token WHERE id = sf.id;
  END IF;
  RETURN jsonb_build_object('status', p_status, 'pay_token', link.token);
END;
$function$;

REVOKE EXECUTE ON FUNCTION scheduler.card_saver_ok(text), scheduler.card_saver_name(text), scheduler.card_ref_ok(text, text, text)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.savecard_started(text, text, text, text, text, text),
  public.savecard_done(text, text, text, text, text, text, int, int, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.savecard_started(text, text, text, text, text, text),
  public.savecard_done(text, text, text, text, text, text, int, int, text) TO anon, authenticated;
