-- 981: Saved cards for no-show and late-cancellation fees.
-- A customer who books a service with a no-show or late-cancel fee can save a card on the company's own
-- Stripe page (Checkout in setup mode), agreeing to text that names both fees. Get-ly keeps only Stripe's
-- customer and payment method ids plus brand and last 4 digits, never the card number. When a fee invoice is
-- raised (staff mark a no-show, or anyone cancels late) and the customer has a saved card, the fee is queued
-- and a server route charges it off-session through the company's gateway. If the bank wants the customer to
-- authenticate, or declines, the invoice stays open with a pay link for staff to send.
-- Server-only functions need the server key (einvoice_server_key), so the browser can never read a gateway
-- key or a card token.

CREATE TABLE IF NOT EXISTS scheduler.saved_cards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL,
  booking_id uuid,
  provider text NOT NULL,
  mode text NOT NULL CHECK (mode IN ('test', 'live')),
  customer_ref text NOT NULL,
  method_ref text NOT NULL,
  brand text,
  last4 text CHECK (last4 IS NULL OR last4 ~ '^[0-9]{4}$'),
  exp_month int,
  exp_year int,
  consent_text text NOT NULL,
  consented_at timestamptz NOT NULL DEFAULT now(),
  consent_ip text,
  revoked_at timestamptz,
  revoked_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS saved_cards_contact ON scheduler.saved_cards (tenant_id, contact_id) WHERE revoked_at IS NULL;
ALTER TABLE scheduler.saved_cards ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.saved_cards FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS scheduler.card_setups (
  session_ref text PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  booking_id uuid NOT NULL,
  provider text NOT NULL,
  mode text NOT NULL,
  customer_ref text NOT NULL,
  consent_text text NOT NULL,
  consent_ip text,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);
ALTER TABLE scheduler.card_setups ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.card_setups FROM PUBLIC, anon, authenticated;

ALTER TABLE scheduler.studio_fees
  ADD COLUMN IF NOT EXISTS charge_status text NOT NULL DEFAULT 'none'
    CHECK (charge_status IN ('none', 'queued', 'charging', 'charged', 'needs_customer', 'failed')),
  ADD COLUMN IF NOT EXISTS saved_card_id uuid,
  ADD COLUMN IF NOT EXISTS charge_ref text,
  ADD COLUMN IF NOT EXISTS charge_detail text,
  ADD COLUMN IF NOT EXISTS charge_attempts int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS charged_at timestamptz,
  ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
  ADD COLUMN IF NOT EXISTS pay_token text;

-- The company's active gateway, with its key (server use only)
CREATE OR REPLACE FUNCTION scheduler.gateway_of(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  c commerce.card_connectors;
  v_secret TEXT;
BEGIN
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR c.secret_id IS NULL THEN RETURN NULL; END IF;
  SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id;
  IF v_secret IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('provider', c.provider, 'partner', c.partner, 'mode', c.mode, 'config', c.config, 'secret', v_secret);
END;
$function$;

-- Wording the customer agrees to
CREATE OR REPLACE FUNCTION scheduler.card_consent_text(p_booking uuid)
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT 'I allow ' || t.name || ' to save my card with Stripe and charge it '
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
    'offer', b.status = 'booked' AND b.contact_id IS NOT NULL AND gw.provider = 'stripe'
      AND (coalesce(sv.no_show_fee, 0) > 0 OR coalesce(sv.late_cancel_fee, 0) > 0),
    'test_mode', gw.mode = 'test',
    'consent', scheduler.card_consent_text(b.id),
    'saved', CASE WHEN card.id IS NOT NULL THEN jsonb_build_object('brand', card.brand, 'last4', card.last4,
      'exp', CASE WHEN card.exp_month IS NOT NULL THEN lpad(card.exp_month::text, 2, '0') || '/' || card.exp_year END) END);
END;
$function$;

-- Server: everything needed to start saving a card
CREATE OR REPLACE FUNCTION public.savecard_context(p_key text, p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  info JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  info := public.savecard_info(p_token);
  IF info IS NULL THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF NOT coalesce((info->>'offer')::boolean, false) THEN RAISE EXCEPTION 'Saving a card isn''t available for this booking'; END IF;
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id WHERE k.token = p_token;
  RETURN info || jsonb_build_object(
    'tenant_id', b.tenant_id, 'booking_id', b.id,
    'company', (SELECT name FROM public.tenants WHERE id = b.tenant_id),
    'customer_name', b.customer_name, 'customer_email', b.customer_email,
    'currency', lower(coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = b.tenant_id), 'USD')),
    'customer_ref', (SELECT s.customer_ref FROM scheduler.saved_cards s WHERE s.tenant_id = b.tenant_id AND s.contact_id = b.contact_id
       AND s.provider = 'stripe' ORDER BY s.created_at DESC LIMIT 1),
    'gateway', scheduler.gateway_of(b.tenant_id));
END;
$function$;

CREATE OR REPLACE FUNCTION public.savecard_started(p_key text, p_token text, p_session text, p_customer text, p_ip text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  b scheduler.bookings;
  gw JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id
    WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF coalesce(p_session, '') !~ '^cs_[A-Za-z0-9_]{8,200}$' OR coalesce(p_customer, '') !~ '^cus_[A-Za-z0-9]{6,100}$' THEN
    RAISE EXCEPTION 'The gateway gave an unexpected answer';
  END IF;
  gw := scheduler.gateway_of(b.tenant_id);
  INSERT INTO scheduler.card_setups (session_ref, tenant_id, booking_id, provider, mode, customer_ref, consent_text, consent_ip)
  VALUES (p_session, b.tenant_id, b.id, 'stripe', coalesce(gw->>'mode', 'test'), p_customer, scheduler.card_consent_text(b.id), left(p_ip, 64));
END;
$function$;

-- Server: the setup the visitor came back from, to check with Stripe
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
  RETURN jsonb_build_object('customer_ref', cs.customer_ref, 'completed', cs.completed_at IS NOT NULL, 'gateway', scheduler.gateway_of(cs.tenant_id));
END;
$function$;

CREATE OR REPLACE FUNCTION public.savecard_done(p_key text, p_token text, p_session text, p_method text,
  p_brand text, p_last4 text, p_exp_month int, p_exp_year int)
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
  IF coalesce(p_method, '') !~ '^pm_[A-Za-z0-9]{6,100}$' THEN RAISE EXCEPTION 'The gateway gave an unexpected answer'; END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = cs.booking_id;
  IF cs.completed_at IS NULL THEN
    -- One card on file per customer: the new one replaces any earlier one
    UPDATE scheduler.saved_cards SET revoked_at = now() WHERE tenant_id = cs.tenant_id AND contact_id = b.contact_id AND revoked_at IS NULL;
    INSERT INTO scheduler.saved_cards (tenant_id, contact_id, booking_id, provider, mode, customer_ref, method_ref, brand, last4,
        exp_month, exp_year, consent_text, consent_ip)
    VALUES (cs.tenant_id, b.contact_id, b.id, cs.provider, cs.mode, cs.customer_ref, p_method, left(p_brand, 30),
        CASE WHEN p_last4 ~ '^[0-9]{4}$' THEN p_last4 END, p_exp_month, p_exp_year, cs.consent_text, cs.consent_ip);
    UPDATE scheduler.card_setups SET completed_at = now() WHERE session_ref = cs.session_ref;
  END IF;
  RETURN public.savecard_info(p_token);
END;
$function$;

-- Queue a fee for charging when its customer has a saved card on the company's current gateway
CREATE OR REPLACE FUNCTION scheduler.queue_fee_charge()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  card scheduler.saved_cards;
BEGIN
  IF NEW.invoice_id IS NULL OR NEW.amount <= 0 OR NEW.charge_status <> 'none' THEN RETURN NEW; END IF;
  SELECT s.* INTO card FROM scheduler.saved_cards s
    JOIN scheduler.bookings b ON b.contact_id = s.contact_id AND b.tenant_id = s.tenant_id
    JOIN commerce.card_connectors c ON c.tenant_id = s.tenant_id AND c.is_active AND c.provider = s.provider AND c.mode = s.mode
    WHERE b.id = NEW.booking_id AND s.revoked_at IS NULL
    ORDER BY s.created_at DESC LIMIT 1;
  IF FOUND THEN
    NEW.charge_status := 'queued';
    NEW.saved_card_id := card.id;
  END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS studio_fees_queue_charge ON scheduler.studio_fees;
CREATE TRIGGER studio_fees_queue_charge BEFORE INSERT ON scheduler.studio_fees FOR EACH ROW EXECUTE FUNCTION scheduler.queue_fee_charge();

-- Wake the charging route when something is queued
CREATE OR REPLACE FUNCTION scheduler.kick_fee_charges()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (SELECT 1 FROM scheduler.studio_fees WHERE charge_status = 'queued'
      OR (charge_status = 'charging' AND claimed_at < now() - interval '5 minutes')) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/scheduler/charge-fees',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.after_fee_queued()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.charge_status = 'queued' THEN
    PERFORM scheduler.kick_fee_charges();
  END IF;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS studio_fees_kick_charge ON scheduler.studio_fees;
CREATE TRIGGER studio_fees_kick_charge AFTER INSERT OR UPDATE OF charge_status ON scheduler.studio_fees
  FOR EACH ROW WHEN (NEW.charge_status = 'queued') EXECUTE FUNCTION scheduler.after_fee_queued();

-- Server: claim queued fees with their card and gateway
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
        'customer_ref', s.customer_ref, 'method_ref', s.method_ref, 'card_provider', s.provider, 'card_mode', s.mode,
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

-- Server: what happened. Paid fees are recorded on their invoice like any online payment; otherwise the
-- invoice gets a pay link for staff to send.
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
  tok TEXT;
  session TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO sf FROM scheduler.studio_fees WHERE id = p_fee FOR UPDATE;
  IF NOT FOUND OR sf.charge_status <> 'charging' THEN RAISE EXCEPTION 'That fee isn''t being charged'; END IF;
  IF p_status NOT IN ('charged', 'needs_customer', 'failed') THEN RAISE EXCEPTION 'Unknown result'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = sf.invoice_id;
  SELECT * INTO link FROM accounting.payment_links WHERE invoice_id = sf.invoice_id ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN
    UPDATE accounting.invoices SET status = 'sent' WHERE id = sf.invoice_id AND status = 'draft';
    tok := encode(extensions.gen_random_bytes(32), 'hex');
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (sf.tenant_id, sf.invoice_id, tok) RETURNING * INTO link;
  END IF;
  IF p_status = 'charged' THEN
    IF coalesce(p_ref, '') !~ '^pi_[A-Za-z0-9]{6,100}$' THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
    session := 'stripe:' || p_ref;
    IF NOT EXISTS (SELECT 1 FROM accounting.online_payments WHERE session_id = session) THEN
      INSERT INTO accounting.online_payments (tenant_id, invoice_id, link_id, session_id, amount, currency, provider, mode, pay_url)
      VALUES (sf.tenant_id, sf.invoice_id, link.id, session, round(sf.amount, 2), upper(coalesce(inv.currency, 'USD')), 'stripe',
        (SELECT s.mode FROM scheduler.saved_cards s WHERE s.id = sf.saved_card_id), NULL);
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

-- Staff: card on file for a customer, fee charge states, retry and remove
CREATE OR REPLACE FUNCTION scheduler.fee_charges(p_tenant uuid)
RETURNS json
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('fee_id', sf.id, 'booking_id', sf.booking_id, 'kind', sf.kind, 'amount', sf.amount,
      'customer', b.customer_name, 'when', b.starts_at, 'status', sf.charge_status, 'detail', sf.charge_detail, 'pay_token', sf.pay_token,
      'card', CASE WHEN s.id IS NOT NULL THEN coalesce(initcap(s.brand), 'Card') || ' ending ' || coalesce(s.last4, '????') END,
      'charged_at', sf.charged_at) ORDER BY sf.created_at DESC)
    FROM scheduler.studio_fees sf
    JOIN scheduler.bookings b ON b.id = sf.booking_id
    LEFT JOIN scheduler.saved_cards s ON s.id = sf.saved_card_id
    WHERE sf.tenant_id = p_tenant AND sf.created_at > now() - interval '90 days'), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.retry_fee_charge(p_tenant uuid, p_fee uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  sf scheduler.studio_fees;
  card scheduler.saved_cards;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO sf FROM scheduler.studio_fees WHERE id = p_fee AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Fee not found'; END IF;
  IF sf.charge_status IN ('charged', 'charging', 'queued') THEN RAISE EXCEPTION 'This fee is already charged or being charged'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = sf.invoice_id AND (i.status IN ('paid', 'void') OR i.amount - i.amount_paid - i.amount_credited <= 0)) THEN
    RAISE EXCEPTION 'This fee''s invoice is already paid or voided';
  END IF;
  SELECT s.* INTO card FROM scheduler.saved_cards s JOIN scheduler.bookings b ON b.contact_id = s.contact_id AND b.tenant_id = s.tenant_id
    WHERE b.id = sf.booking_id AND s.revoked_at IS NULL ORDER BY s.created_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'This customer has no saved card. Send the pay link instead.'; END IF;
  UPDATE scheduler.studio_fees SET charge_status = 'queued', saved_card_id = card.id, charge_detail = NULL WHERE id = sf.id;
  RETURN json_build_object('queued', true);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.saved_card_of(p_tenant uuid, p_contact uuid)
RETURNS json
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  RETURN (SELECT json_build_object('id', s.id, 'brand', s.brand, 'last4', s.last4, 'exp_month', s.exp_month, 'exp_year', s.exp_year,
      'mode', s.mode, 'consented_at', s.consented_at, 'consent', s.consent_text)
    FROM scheduler.saved_cards s WHERE s.tenant_id = p_tenant AND s.contact_id = p_contact AND s.revoked_at IS NULL
    ORDER BY s.created_at DESC LIMIT 1);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.remove_saved_card(p_tenant uuid, p_card uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  UPDATE scheduler.saved_cards SET revoked_at = now(), revoked_by = auth.uid() WHERE id = p_card AND tenant_id = p_tenant AND revoked_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Card not found'; END IF;
  UPDATE scheduler.studio_fees SET charge_status = 'none', saved_card_id = NULL WHERE saved_card_id = p_card AND charge_status = 'queued';
  RETURN json_build_object('removed', true);
END;
$function$;

REVOKE EXECUTE ON FUNCTION scheduler.gateway_of(uuid), scheduler.card_consent_text(uuid), scheduler.queue_fee_charge(),
  scheduler.kick_fee_charges(), scheduler.after_fee_queued() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.savecard_context(text, text), public.savecard_started(text, text, text, text, text),
  public.savecard_setup(text, text, text), public.savecard_done(text, text, text, text, text, text, int, int),
  public.feecharge_claim(text), public.feecharge_result(text, uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.savecard_context(text, text), public.savecard_started(text, text, text, text, text),
  public.savecard_setup(text, text, text), public.savecard_done(text, text, text, text, text, text, int, int),
  public.feecharge_claim(text), public.feecharge_result(text, uuid, text, text, text) TO anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.savecard_info(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.savecard_info(text) TO anon, authenticated;
REVOKE EXECUTE ON FUNCTION scheduler.fee_charges(uuid), scheduler.retry_fee_charge(uuid, uuid), scheduler.saved_card_of(uuid, uuid),
  scheduler.remove_saved_card(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.fee_charges(uuid), scheduler.retry_fee_charge(uuid, uuid), scheduler.saved_card_of(uuid, uuid),
  scheduler.remove_saved_card(uuid, uuid) TO authenticated;

-- 981b: "offer" is false, not empty, when the company has no gateway key
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('public.savecard_info(text)'::regprocedure);
BEGIN
  IF position('''offer'', coalesce(' IN def) = 0 THEN
    def := replace(def, E'''offer'', b.status = ''booked''', E'''offer'', coalesce(b.status = ''booked''');
    def := replace(def, E'OR coalesce(sv.late_cancel_fee, 0) > 0),\n', E'OR coalesce(sv.late_cancel_fee, 0) > 0), false),\n');
    def := replace(def, E'''test_mode'', gw.mode = ''test'',', E'''test_mode'', coalesce(gw.mode = ''test'', false),');
    IF position('''offer'', coalesce(' IN def) = 0 THEN RAISE EXCEPTION '981b: could not patch public.savecard_info'; END IF;
    EXECUTE def;
  END IF;
END;
$migration$;
