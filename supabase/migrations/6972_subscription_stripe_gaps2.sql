-- 6972: the next Stripe Billing gaps for subscriptions, on each company's OWN payment gateway.
--  1. Refunds and lost disputes post to the books (a credit note that pays the money back out of the bank account it came in to)
--  2. Gateway events from Adyen (signed), Mollie and Tap (fetched back), not only Stripe; settlement of bank debits
--  3. Pricing page sign-ups confirm the email address before anything is created
--  4. Customers switch plan themselves on their subscription page (plans the company allows)
--  5. Warning email before a saved card expires
--  6. Scheduled changes: future dates when the plans, quantities or a coupon change by themselves
--  7. Promo codes on the pricing page
--  8. Bank debit (SEPA, ACH, Bacs, BECS) through the company's own Stripe: charges wait as 'pending' until Stripe settles
--  9. What each plan includes (features and limits), readable by the company's own app with the subscription link
-- 10. Bill usage early once it passes an amount
-- 11. Test clock: shows what will happen to a subscription over the coming months, without billing anything
BEGIN;

-- ============ 1. refunds and lost disputes in the books ============
ALTER TABLE billing.charge_events
  ADD COLUMN IF NOT EXISTS credit_note_id UUID,
  ADD COLUMN IF NOT EXISTS posted_amount NUMERIC(14,2),
  ADD COLUMN IF NOT EXISTS post_error TEXT;

-- Money that went back to the customer, as a credit note paid out of the account the card payment was banked in
CREATE OR REPLACE FUNCTION billing.post_charge_reversal(p_event uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e billing.charge_events;
  ch billing.charges;
  card billing.saved_cards;
  inv accounting.invoices;
  pay accounting.payments;
  amt NUMERIC;
  note UUID;
BEGIN
  SELECT * INTO e FROM billing.charge_events WHERE id = p_event;
  IF e.kind NOT IN ('refunded', 'dispute_lost') OR e.charge_id IS NULL OR e.credit_note_id IS NOT NULL THEN RETURN; END IF;
  SELECT * INTO ch FROM billing.charges WHERE id = e.charge_id;
  SELECT * INTO card FROM billing.saved_cards WHERE id = ch.card_id;
  amt := round(coalesce(e.posted_amount, e.amount), 2);
  IF coalesce(amt, 0) <= 0 THEN RETURN; END IF;
  BEGIN
    SELECT * INTO inv FROM accounting.invoices WHERE id = ch.invoice_id FOR UPDATE;
    SELECT p.* INTO pay FROM accounting.online_payments op JOIN accounting.payments p ON p.id = op.payment_id
      WHERE op.session_id = card.provider || ':' || ch.ref AND p.voided_at IS NULL LIMIT 1;
    IF pay.id IS NULL THEN RAISE EXCEPTION 'The card payment isn''t recorded on the invoice, so the refund can''t be booked against it'; END IF;
    amt := least(amt, inv.amount_paid);
    IF amt <= 0 THEN RAISE EXCEPTION 'Nothing paid is left on invoice % to refund', inv.invoice_number; END IF;
    note := accounting.issue_credit(e.tenant_id, inv, current_date, amt,
      CASE e.kind WHEN 'refunded' THEN 'Card payment refunded at the payment provider' ELSE 'Card dispute lost: the bank took the payment back' END,
      pay.account_id, pay.exchange_rate);
    UPDATE billing.charge_events SET credit_note_id = note, posted_amount = amt, post_error = NULL WHERE id = e.id;
  EXCEPTION WHEN OTHERS THEN
    UPDATE billing.charge_events SET post_error = left(SQLERRM, 300) WHERE id = e.id;
  END;
END;
$$;
REVOKE ALL ON FUNCTION billing.post_charge_reversal(uuid) FROM PUBLIC, anon, authenticated;

-- Staff retry after fixing whatever stopped the booking
CREATE OR REPLACE FUNCTION billing.repost_charge_event(p_tenant uuid, p_event uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e billing.charge_events;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO e FROM billing.charge_events WHERE id = p_event AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  PERFORM billing.post_charge_reversal(e.id);
  SELECT * INTO e FROM billing.charge_events WHERE id = p_event;
  RETURN jsonb_build_object('credit_note_id', e.credit_note_id, 'error', e.post_error);
END;
$$;

-- ============ 2. events from every gateway, and bank-debit settlement ============
ALTER TABLE billing.gateway_hooks ADD COLUMN IF NOT EXISTS signing_key TEXT;
DO $$ BEGIN
  ALTER TABLE billing.gateway_hooks ADD CONSTRAINT gateway_hooks_key_ok CHECK (signing_key IS NULL OR signing_key ~ '^[0-9A-Fa-f]{32,128}$');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE OR REPLACE FUNCTION billing.gateway_hook_set_key(p_tenant uuid, p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF nullif(btrim(p_key), '') IS NOT NULL AND btrim(p_key) !~ '^[0-9A-Fa-f]{32,128}$' THEN
    RAISE EXCEPTION 'Paste the HMAC key from Adyen (letters A-F and numbers)';
  END IF;
  PERFORM billing.gateway_hook_info(p_tenant, true);
  UPDATE billing.gateway_hooks SET signing_key = nullif(btrim(p_key), '') WHERE tenant_id = p_tenant;
  RETURN billing.gateway_hook_info(p_tenant, false);
END;
$$;

-- gateway_hook_info: + which gateways are supported, whether an Adyen key is set, and booking results
CREATE OR REPLACE FUNCTION billing.gateway_hook_info(p_tenant uuid, p_create boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  h billing.gateway_hooks;
  gw RECORD;
BEGIN
  IF p_create THEN PERFORM accounting.require_member(p_tenant); ELSE PERFORM billing.require_reader(p_tenant); END IF;
  IF p_create THEN
    INSERT INTO billing.gateway_hooks (tenant_id, token) VALUES (p_tenant, encode(extensions.gen_random_bytes(24), 'hex'))
      ON CONFLICT (tenant_id) DO NOTHING;
  END IF;
  SELECT * INTO h FROM billing.gateway_hooks WHERE tenant_id = p_tenant;
  SELECT c.provider, c.mode INTO gw FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active AND c.secret_id IS NOT NULL;
  RETURN jsonb_build_object('token', h.token, 'last_event_at', h.last_event_at, 'provider', gw.provider, 'mode', gw.mode,
    'supported', coalesce(gw.provider IN ('stripe', 'adyen', 'mollie', 'tap'), false),
    'needs_key', coalesce(gw.provider = 'adyen', false), 'key_set', h.signing_key IS NOT NULL,
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'at', e.created_at, 'kind', e.kind, 'amount', e.amount, 'currency', e.currency,
        'reason', e.reason, 'subscription', 'SUB-' || lpad(s.number::text, 4, '0'), 'subscription_id', s.id, 'invoice_number', i.invoice_number,
        'credit_note', cn.credit_number, 'posted', e.posted_amount, 'post_error', e.post_error)
        ORDER BY e.created_at DESC)
      FROM (SELECT * FROM billing.charge_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) e
      LEFT JOIN billing.subscriptions s ON s.id = e.subscription_id LEFT JOIN accounting.invoices i ON i.id = e.invoice_id
      LEFT JOIN accounting.credit_notes cn ON cn.id = e.credit_note_id), '[]'::jsonb),
    'pending_bank', (SELECT count(*) FROM billing.charges WHERE tenant_id = p_tenant AND status = 'pending'));
END;
$$;

CREATE OR REPLACE FUNCTION public.subhook_tenant(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  h billing.gateway_hooks;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_token, '') !~ '^[0-9a-f]{48}$' THEN RETURN NULL; END IF;
  SELECT * INTO h FROM billing.gateway_hooks WHERE token = p_token;
  IF h.tenant_id IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('tenant_id', h.tenant_id, 'gateway', scheduler.gateway_of(h.tenant_id), 'signing_key', h.signing_key);
END;
$$;

-- p_cumulative: the amount is the total refunded so far (Stripe, Mollie), not this one refund (Adyen, Tap)
DROP FUNCTION IF EXISTS public.subhook_event(text, uuid, text, text, text, numeric, text, text);
CREATE OR REPLACE FUNCTION public.subhook_event(p_key text, p_tenant uuid, p_event text, p_kind text, p_ref text,
  p_amount numeric, p_currency text, p_reason text, p_cumulative boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  ch billing.charges;
  ev UUID;
  delta NUMERIC;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_kind NOT IN ('dispute_opened', 'dispute_won', 'dispute_lost', 'refunded') THEN RAISE EXCEPTION 'Unknown event kind'; END IF;
  UPDATE billing.gateway_hooks SET last_event_at = now() WHERE tenant_id = p_tenant;
  SELECT * INTO ch FROM billing.charges WHERE tenant_id = p_tenant AND ref = p_ref AND status = 'charged' ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('matched', false); END IF;
  delta := CASE WHEN p_kind = 'refunded' AND p_cumulative THEN round(p_amount, 2) - ch.refunded_amount ELSE round(p_amount, 2) END;
  IF p_kind = 'refunded' AND delta <= 0 THEN RETURN jsonb_build_object('matched', true, 'duplicate', true); END IF;
  INSERT INTO billing.charge_events (tenant_id, charge_id, subscription_id, invoice_id, provider_event, kind, amount, currency, reason, posted_amount)
    VALUES (p_tenant, ch.id, ch.subscription_id, ch.invoice_id, left(p_event, 200), p_kind, round(p_amount, 2), upper(left(p_currency, 3)), left(p_reason, 300),
      CASE WHEN p_kind = 'refunded' THEN delta END)
    ON CONFLICT (tenant_id, provider_event) DO NOTHING RETURNING id INTO ev;
  IF ev IS NULL THEN RETURN jsonb_build_object('matched', true, 'duplicate', true); END IF;
  IF p_kind = 'refunded' THEN
    UPDATE billing.charges SET refunded_amount = refunded_amount + delta WHERE id = ch.id;
  ELSE
    UPDATE billing.charges SET dispute_status = replace(p_kind, 'dispute_', '') WHERE id = ch.id;
  END IF;
  PERFORM billing.post_charge_reversal(ev);
  PERFORM billing.log_event(ch.subscription_id, 'card_' || p_kind, jsonb_build_object('amount', round(p_amount, 2), 'currency', upper(left(p_currency, 3)),
    'reason', left(p_reason, 300), 'invoice_id', ch.invoice_id,
    'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = ch.invoice_id)), 'billing', now());
  RETURN jsonb_build_object('matched', true, 'duplicate', false);
END;
$$;

-- Bank debits: the gateway takes days to say whether the money arrived
ALTER TABLE billing.charges DROP CONSTRAINT IF EXISTS charges_status_check;
ALTER TABLE billing.charges ADD CONSTRAINT charges_status_check CHECK (status IN ('charging', 'pending', 'charged', 'needs_customer', 'failed'));

CREATE OR REPLACE FUNCTION public.subcharge_pending(p_key text, p_charge uuid, p_ref text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE ch billing.charges;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO ch FROM billing.charges WHERE id = p_charge FOR UPDATE;
  IF NOT FOUND OR ch.status <> 'charging' THEN RAISE EXCEPTION 'That charge isn''t running'; END IF;
  IF coalesce(p_ref, '') !~ '^pi_[A-Za-z0-9]{8,80}$' THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
  UPDATE billing.charges SET status = 'pending', ref = p_ref, finished_at = now(),
    detail = 'Bank debit sent. The bank takes a few days to confirm it.' WHERE id = ch.id;
  PERFORM billing.log_event(ch.subscription_id, 'bank_debit_sent', jsonb_build_object('amount', ch.amount, 'currency', ch.currency, 'invoice_id', ch.invoice_id), 'billing', now());
  RETURN jsonb_build_object('pending', true);
END;
$$;

-- The gateway said the bank debit arrived or failed: finish it the same way as a card charge
CREATE OR REPLACE FUNCTION public.subhook_settle(p_key text, p_tenant uuid, p_ref text, p_ok boolean, p_detail text, p_decline text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE ch billing.charges;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO ch FROM billing.charges WHERE tenant_id = p_tenant AND ref = p_ref AND status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('matched', false); END IF;
  UPDATE billing.charges SET status = 'charging' WHERE id = ch.id;
  PERFORM public.subcharge_result(p_key, ch.id, CASE WHEN p_ok THEN 'charged' ELSE 'failed' END, p_ref,
    CASE WHEN p_ok THEN NULL ELSE left(coalesce(nullif(p_detail, ''), 'The bank debit failed'), 300) END, CASE WHEN p_ok THEN NULL ELSE coalesce(p_decline, 'other') END);
  RETURN jsonb_build_object('matched', true, 'ok', p_ok);
END;
$$;

-- ============ 8. which bank debits a company offers (Stripe only) ============
ALTER TABLE billing.settings ADD COLUMN IF NOT EXISTS bank_debit TEXT[] NOT NULL DEFAULT '{}';
DO $$ BEGIN
  ALTER TABLE billing.settings ADD CONSTRAINT settings_bank_debit_ok
    CHECK (bank_debit <@ ARRAY['sepa_debit', 'us_bank_account', 'bacs_debit', 'au_becs_debit']::text[]);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE OR REPLACE FUNCTION billing.bank_debit_save(p_tenant uuid, p_methods text[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m TEXT[] := coalesce((SELECT array_agg(DISTINCT x) FROM unnest(p_methods) x), '{}');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT (m <@ ARRAY['sepa_debit', 'us_bank_account', 'bacs_debit', 'au_becs_debit']) THEN RAISE EXCEPTION 'Unknown bank debit'; END IF;
  IF cardinality(m) > 0 AND NOT EXISTS (SELECT 1 FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active AND secret_id IS NOT NULL AND provider = 'stripe') THEN
    RAISE EXCEPTION 'Bank debits need the company''s own Stripe account connected in Shop settings';
  END IF;
  INSERT INTO billing.settings (tenant_id, bank_debit) VALUES (p_tenant, m)
    ON CONFLICT (tenant_id) DO UPDATE SET bank_debit = EXCLUDED.bank_debit, updated_at = now();
  RETURN billing.bank_debit_info(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION billing.bank_debit_info(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'methods', to_jsonb(coalesce((SELECT bank_debit FROM billing.settings WHERE tenant_id = p_tenant), '{}'::text[])),
    'stripe', EXISTS (SELECT 1 FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active AND secret_id IS NOT NULL AND provider = 'stripe'),
    'hook_ready', EXISTS (SELECT 1 FROM billing.gateway_hooks WHERE tenant_id = p_tenant AND last_event_at IS NOT NULL),
    'pending', (SELECT count(*) FROM billing.charges WHERE tenant_id = p_tenant AND status = 'pending'));
END;
$$;

-- What the customer's save-a-card page may offer besides a card (no secrets)
CREATE OR REPLACE FUNCTION public.subcard_methods(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE sub billing.subscriptions;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN '[]'::jsonb; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;
  IF NOT EXISTS (SELECT 1 FROM commerce.card_connectors WHERE tenant_id = sub.tenant_id AND is_active AND secret_id IS NOT NULL AND provider = 'stripe') THEN
    RETURN '[]'::jsonb;
  END IF;
  -- each bank debit works in one currency
  RETURN coalesce((SELECT jsonb_agg(m) FROM unnest((SELECT bank_debit FROM billing.settings WHERE tenant_id = sub.tenant_id)) m
    WHERE (m = 'sepa_debit' AND sub.currency = 'EUR') OR (m = 'us_bank_account' AND sub.currency = 'USD')
       OR (m = 'bacs_debit' AND sub.currency = 'GBP') OR (m = 'au_becs_debit' AND sub.currency = 'AUD')), '[]'::jsonb);
END;
$$;

-- ============ 3 + 7. pricing page: confirm the email first; promo codes ============
ALTER TABLE billing.pricing_tables ADD COLUMN IF NOT EXISTS allow_promo BOOLEAN NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS billing.pricing_signups (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  table_id UUID NOT NULL REFERENCES billing.pricing_tables(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  promo_code TEXT,
  token TEXT NOT NULL UNIQUE CHECK (token ~ '^[0-9a-f]{64}$'),
  subscription_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  confirmed_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS billing_pricing_signups_email ON billing.pricing_signups (tenant_id, email, created_at DESC);
ALTER TABLE billing.pricing_signups ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.pricing_signups FROM anon, authenticated;

-- A coupon that may be used by a new subscription in this currency (the same checks as billing.apply_coupon)
CREATE OR REPLACE FUNCTION billing.coupon_usable(p_tenant uuid, p_code text, p_currency text)
RETURNS billing.coupons LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.coupons;
BEGIN
  SELECT * INTO c FROM billing.coupons WHERE tenant_id = p_tenant AND code = upper(btrim(coalesce(p_code, '')));
  IF NOT FOUND OR NOT c.is_active THEN RAISE EXCEPTION 'That code isn''t valid'; END IF;
  IF c.valid_until IS NOT NULL AND c.valid_until < current_date THEN RAISE EXCEPTION 'That code has run out'; END IF;
  IF c.max_redemptions IS NOT NULL AND (SELECT count(*) FROM billing.subscription_coupons WHERE coupon_id = c.id) >= c.max_redemptions THEN
    RAISE EXCEPTION 'That code has been used the most times it can be';
  END IF;
  IF c.discount_type = 'fixed' AND c.currency <> p_currency THEN RAISE EXCEPTION 'That code is for prices in %', c.currency; END IF;
  RETURN c;
END;
$$;
REVOKE ALL ON FUNCTION billing.coupon_usable(uuid, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.coupon_words(c billing.coupons)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN c.discount_type = 'fixed' THEN c.currency || ' ' || to_char(c.amount_off, 'FM999999990.00') ELSE rtrim(rtrim(c.percent_off::text, '0'), '.') || '%' END
    || ' off ' || CASE c.duration WHEN 'once' THEN 'the first bill' WHEN 'repeating' THEN 'the first ' || c.duration_periods || ' bills' ELSE 'every bill' END;
$$;

-- Attach a coupon to a subscription (no staff check: callers check who may)
CREATE OR REPLACE FUNCTION billing.coupon_attach(p_sub uuid, p_coupon billing.coupons, p_actor text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub;
  UPDATE billing.subscription_coupons SET removed_at = now() WHERE subscription_id = p_sub AND removed_at IS NULL;
  INSERT INTO billing.subscription_coupons (tenant_id, subscription_id, coupon_id, remaining)
    VALUES (sub.tenant_id, p_sub, p_coupon.id, CASE p_coupon.duration WHEN 'once' THEN 1 WHEN 'repeating' THEN p_coupon.duration_periods ELSE NULL END);
  PERFORM billing.log_event(p_sub, 'coupon_applied', jsonb_build_object('code', p_coupon.code, 'name', p_coupon.name), p_actor, now());
END;
$$;
REVOKE ALL ON FUNCTION billing.coupon_attach(uuid, billing.coupons, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.subprice_info(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  pt billing.pricing_tables;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO pt FROM billing.pricing_tables WHERE token = p_token AND is_active;
  IF NOT FOUND OR public.is_test_company(pt.tenant_id) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('company', (SELECT t.name FROM public.tenants t WHERE t.id = pt.tenant_id),
    'title', pt.title, 'intro', pt.intro, 'currency', pt.currency, 'allow_promo', pt.allow_promo,
    'plans', billing.pricing_plans(pt.tenant_id, pt.currency, pt.plan_ids));
END;
$$;

-- What a promo code gives, before signing up
CREATE OR REPLACE FUNCTION public.subprice_promo(p_token text, p_code text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  pt billing.pricing_tables;
  c billing.coupons;
BEGIN
  SELECT * INTO pt FROM billing.pricing_tables WHERE token = p_token AND is_active AND p_token ~ '^[0-9a-f]{32}$';
  IF NOT FOUND OR NOT pt.allow_promo THEN RAISE EXCEPTION 'Codes aren''t taken on this page'; END IF;
  c := billing.coupon_usable(pt.tenant_id, p_code, pt.currency);
  RETURN jsonb_build_object('code', c.code, 'name', c.name, 'words', billing.coupon_words(c));
END;
$$;

-- Step 1: check everything, keep the request, email a confirmation link. Nothing else is created yet.
DROP FUNCTION IF EXISTS public.subprice_signup(text, text, uuid, text, text);
CREATE OR REPLACE FUNCTION public.subprice_signup(p_key text, p_token text, p_plan uuid, p_name text, p_email text, p_promo text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  pt billing.pricing_tables;
  pl billing.plans;
  em TEXT := lower(btrim(coalesce(p_email, '')));
  nm TEXT := btrim(coalesce(p_name, ''));
  promo TEXT := nullif(upper(btrim(coalesce(p_promo, ''))), '');
  tok TEXT := encode(extensions.gen_random_bytes(32), 'hex');
  company TEXT;
  url TEXT;
  body TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO pt FROM billing.pricing_tables WHERE token = p_token AND is_active;
  IF NOT FOUND OR public.is_test_company(pt.tenant_id) THEN RAISE EXCEPTION 'This pricing page is not available'; END IF;
  IF NOT (p_plan = ANY (pt.plan_ids)) THEN RAISE EXCEPTION 'Choose a plan'; END IF;
  SELECT * INTO pl FROM billing.plans WHERE id = p_plan AND tenant_id = pt.tenant_id AND is_active;
  IF pl.id IS NULL OR NOT EXISTS (SELECT 1 FROM billing.plan_prices WHERE plan_id = p_plan AND currency = pt.currency) THEN
    RAISE EXCEPTION 'That plan is no longer available';
  END IF;
  IF length(nm) < 2 OR length(nm) > 120 THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(em) > 200 THEN RAISE EXCEPTION 'Enter a valid email'; END IF;
  IF promo IS NOT NULL THEN
    IF NOT pt.allow_promo THEN RAISE EXCEPTION 'Codes aren''t taken on this page'; END IF;
    PERFORM billing.coupon_usable(pt.tenant_id, promo, pt.currency);
  END IF;
  -- at most 3 confirmation emails to one address a day from one company
  IF (SELECT count(*) FROM billing.pricing_signups WHERE tenant_id = pt.tenant_id AND email = em AND created_at > now() - interval '1 day') >= 3 THEN
    RAISE EXCEPTION 'We already sent a confirmation to that email. Check your inbox';
  END IF;
  INSERT INTO billing.pricing_signups (tenant_id, table_id, plan_id, name, email, promo_code, token)
    VALUES (pt.tenant_id, pt.id, p_plan, nm, em, promo, tok);

  company := coalesce(marketing.company_name(pt.tenant_id), (SELECT t.name FROM public.tenants t WHERE t.id = pt.tenant_id), 'Our team');
  url := accounting.app_url() || '/billing/plans/' || pt.token || '?confirm=' || tok;
  body := 'Hi ' || split_part(nm, ' ', 1) || E',\n\nConfirm your email to start ' || pl.name || ' with ' || company || E':\n' || url
    || E'\n\nThe link works for 2 days. If you didn''t ask for this, ignore this email and nothing happens.';
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (pt.tenant_id, 'transactional', 'email', em, left(nm, 120), left('Confirm your email to start ' || pl.name, 200), body,
      '<p>Hi ' || replace(replace(replace(split_part(nm, ' ', 1), '&', '&amp;'), '<', '&lt;'), '>', '&gt;') || ',</p><p>Confirm your email to start '
        || replace(replace(pl.name, '&', '&amp;'), '<', '&lt;') || ' with ' || replace(replace(company, '&', '&amp;'), '<', '&lt;') || '.</p>'
        || '<p><a href="' || url || '" style="display:inline-block;padding:10px 18px;background:#111;color:#fff;border-radius:6px;text-decoration:none">Confirm and continue</a></p>'
        || '<p style="color:#666;font-size:13px">The link works for 2 days. If you didn''t ask for this, ignore this email and nothing happens.</p>', NULL);
  RETURN jsonb_build_object('sent', true);
END;
$$;

-- Step 2: the link in the email creates the customer and the subscription
CREATE OR REPLACE FUNCTION public.subprice_confirm(p_key text, p_confirm text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  su billing.pricing_signups;
  pt billing.pricing_tables;
  pl billing.plans;
  price billing.plan_prices;
  c billing.coupons;
  cust UUID;
  next_number INT;
  new_id UUID;
  tok TEXT;
  trial INT;
  starts DATE := current_date;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_confirm, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO su FROM billing.pricing_signups WHERE token = p_confirm FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  IF su.subscription_id IS NOT NULL THEN
    RETURN jsonb_build_object('portal_token', (SELECT portal_token FROM billing.subscriptions WHERE id = su.subscription_id), 'existing', true);
  END IF;
  IF su.created_at < now() - interval '2 days' THEN RAISE EXCEPTION 'This link has expired. Sign up again on the pricing page'; END IF;
  SELECT * INTO pt FROM billing.pricing_tables WHERE id = su.table_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'This pricing page is not available'; END IF;
  SELECT * INTO pl FROM billing.plans WHERE id = su.plan_id AND tenant_id = pt.tenant_id AND is_active;
  SELECT * INTO price FROM billing.plan_prices WHERE plan_id = su.plan_id AND currency = pt.currency;
  IF pl.id IS NULL OR price.id IS NULL THEN RAISE EXCEPTION 'That plan is no longer available'; END IF;
  IF su.promo_code IS NOT NULL THEN c := billing.coupon_usable(pt.tenant_id, su.promo_code, pt.currency); END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(pt.tenant_id::text, 5601));
  SELECT id INTO cust FROM accounting.customers WHERE tenant_id = pt.tenant_id AND lower(email) = su.email AND is_active ORDER BY created_at LIMIT 1;
  IF cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email) VALUES (pt.tenant_id, su.name, su.email) RETURNING id INTO cust;
  END IF;
  tok := encode(extensions.gen_random_bytes(32), 'hex');
  trial := coalesce(pl.trial_days, 0);
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM billing.subscriptions WHERE tenant_id = pt.tenant_id;
  INSERT INTO billing.subscriptions (tenant_id, number, customer_id, currency, interval_unit, interval_count, status,
      start_date, trial_end, billing_day, next_billing_date, auto_renew, pay_link, due_days, notes, portal_token, autopay)
    VALUES (pt.tenant_id, next_number, cust, pt.currency, pl.interval_unit, pl.interval_count,
      CASE WHEN trial > 0 THEN 'trial' ELSE 'active' END, starts, CASE WHEN trial > 0 THEN starts + trial END,
      extract(day FROM starts + trial)::int, starts + trial, true, 'online', (billing.settings_for(pt.tenant_id)).due_days,
      'Signed up on the pricing page (email confirmed)', tok, true)
    RETURNING id INTO new_id;
  INSERT INTO billing.subscription_lines (tenant_id, subscription_id, plan_id, quantity, unit_price, setup_fee)
    VALUES (pt.tenant_id, new_id, su.plan_id, 1, price.price, price.setup_fee);
  IF c.id IS NOT NULL THEN PERFORM billing.coupon_attach(new_id, c, 'customer'); END IF;
  UPDATE billing.pricing_signups SET subscription_id = new_id, confirmed_at = now() WHERE id = su.id;
  UPDATE billing.pricing_tables SET signups = signups + 1 WHERE id = pt.id;
  PERFORM billing.log_event(new_id, CASE WHEN trial > 0 THEN 'trial_started' ELSE 'created' END,
    jsonb_build_object('source', 'pricing_page', 'plan', pl.name, 'trial_days', trial, 'promo', su.promo_code), 'customer', now());
  RETURN jsonb_build_object('portal_token', tok, 'existing', false);
END;
$$;

CREATE OR REPLACE FUNCTION billing.pricing_table_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cur TEXT := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant)));
  ids UUID[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(array_agg(x::uuid), '{}') INTO ids FROM jsonb_array_elements_text(coalesce(p_data->'plan_ids', '[]')) x;
  IF cardinality(ids) > 6 THEN RAISE EXCEPTION 'Show at most 6 plans'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(ids) i WHERE NOT EXISTS (
      SELECT 1 FROM billing.plans p JOIN billing.plan_prices pp ON pp.plan_id = p.id AND pp.currency = cur
      WHERE p.id = i AND p.tenant_id = p_tenant AND p.is_active)) THEN
    RAISE EXCEPTION 'Every plan shown needs an active price in %', cur;
  END IF;
  IF coalesce((p_data->>'is_active')::boolean, false) AND cardinality(ids) = 0 THEN RAISE EXCEPTION 'Choose at least one plan'; END IF;
  INSERT INTO billing.pricing_tables (tenant_id, token, title, intro, currency, plan_ids, is_active, allow_promo, updated_by)
    VALUES (p_tenant, encode(extensions.gen_random_bytes(16), 'hex'),
      left(coalesce(nullif(btrim(p_data->>'title'), ''), 'Choose your plan'), 120), left(nullif(btrim(p_data->>'intro'), ''), 600),
      cur, ids, coalesce((p_data->>'is_active')::boolean, false), coalesce((p_data->>'allow_promo')::boolean, false), auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET title = EXCLUDED.title, intro = EXCLUDED.intro, currency = EXCLUDED.currency,
      plan_ids = EXCLUDED.plan_ids, is_active = EXCLUDED.is_active, allow_promo = EXCLUDED.allow_promo,
      updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN billing.pricing_table_get(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION billing.pricing_table_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pt billing.pricing_tables;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO pt FROM billing.pricing_tables WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'table', CASE WHEN pt.id IS NULL THEN NULL ELSE jsonb_build_object('token', pt.token, 'title', pt.title, 'intro', pt.intro,
      'currency', pt.currency, 'plan_ids', to_jsonb(pt.plan_ids), 'is_active', pt.is_active, 'signups', pt.signups,
      'allow_promo', pt.allow_promo,
      'waiting', (SELECT count(*) FROM billing.pricing_signups s WHERE s.table_id = pt.id AND s.subscription_id IS NULL AND s.created_at > now() - interval '2 days')) END,
    'base_currency', accounting.base_currency(p_tenant),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name,
        'prices', (SELECT jsonb_object_agg(pp.currency, pp.price) FROM billing.plan_prices pp WHERE pp.plan_id = p.id)) ORDER BY p.name)
      FROM billing.plans p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::jsonb),
    'gateway_ok', EXISTS (SELECT 1 FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active AND c.secret_id IS NOT NULL
      AND scheduler.card_saver_ok(c.provider)));
END;
$$;

-- ============ 4. customers switch plan themselves ============
ALTER TABLE billing.plans ADD COLUMN IF NOT EXISTS portal_switch BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION billing.plan_switch_set(p_tenant uuid, p_plan uuid, p_on boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.plans SET portal_switch = coalesce(p_on, false) WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  RETURN coalesce(p_on, false);
END;
$$;

-- Plans the customer may move a line to: switchable, same schedule, priced in the subscription's currency
CREATE OR REPLACE FUNCTION public.sub_portal_switch_options(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE sub billing.subscriptions;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  IF NOT FOUND OR sub.status NOT IN ('trial', 'active') THEN RETURN '[]'::jsonb; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('line_id', l.id, 'from', cp.name,
      'options', (SELECT coalesce(jsonb_agg(jsonb_build_object('plan_id', p.id, 'name', p.name, 'description', p.description,
          'unit_price', pp.price) ORDER BY pp.price), '[]'::jsonb)
        FROM billing.plans p JOIN billing.plan_prices pp ON pp.plan_id = p.id AND pp.currency = sub.currency
        WHERE p.tenant_id = sub.tenant_id AND p.is_active AND p.portal_switch AND p.id <> l.plan_id
          AND p.interval_unit = sub.interval_unit AND p.interval_count = sub.interval_count
          AND NOT EXISTS (SELECT 1 FROM billing.subscription_lines o WHERE o.subscription_id = sub.id AND o.plan_id = p.id))))
    FROM billing.subscription_lines l JOIN billing.plans cp ON cp.id = l.plan_id
    WHERE l.subscription_id = sub.id AND cp.portal_switch), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.sub_portal_switch(p_token text, p_line uuid, p_plan uuid, p_preview boolean)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  sub billing.subscriptions;
  lines JSONB;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token AND p_token ~ '^[0-9a-f]{64}$';
  IF NOT FOUND THEN RAISE EXCEPTION 'This billing page is not available'; END IF;
  IF sub.status NOT IN ('trial', 'active') THEN RAISE EXCEPTION 'Changes aren''t possible right now. Please contact us.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(public.sub_portal_switch_options(p_token)) o, jsonb_array_elements(o->'options') x
                 WHERE (o->>'line_id')::uuid = p_line AND (x->>'plan_id')::uuid = p_plan) THEN
    RAISE EXCEPTION 'That plan can''t be chosen here. Please contact us.';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('plan_id', CASE WHEN l.id = p_line THEN p_plan ELSE l.plan_id END, 'quantity', l.quantity))
    INTO lines FROM billing.subscription_lines l WHERE l.subscription_id = sub.id;
  RETURN billing.apply_change(sub.id, lines, current_date, coalesce(p_preview, false), 'customer');
END;
$$;

-- ============ 5. card expiring warning ============
ALTER TABLE billing.email_log DROP CONSTRAINT IF EXISTS email_log_kind_check;
ALTER TABLE billing.email_log ADD CONSTRAINT email_log_kind_check
  CHECK (kind IN ('trial_ending', 'renewal', 'payment_failed', 'plan_change', 'card_expiring'));

-- Daily: a saved card ends this month or next, and an autopay subscription still bills to it. Once per card per expiry.
CREATE OR REPLACE FUNCTION billing.card_expiry_emails()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD;
  n INT := 0;
  v_log UUID;
  url TEXT;
  company TEXT;
  body TEXT;
BEGIN
  FOR r IN
    SELECT DISTINCT ON (c.id) c.id card_id, c.brand, c.last4, c.exp_month, c.exp_year, s.id sub_id, s.tenant_id, s.portal_token,
      cu.name, lower(btrim(cu.email)) email
    FROM billing.saved_cards c
    JOIN billing.subscriptions s ON s.tenant_id = c.tenant_id AND s.customer_id = c.customer_id AND s.autopay
      AND s.status IN ('trial', 'active', 'past_due') AND NOT s.cancel_at_period_end
    JOIN accounting.customers cu ON cu.id = c.customer_id
    WHERE c.revoked_at IS NULL AND c.exp_year IS NOT NULL AND c.exp_month BETWEEN 1 AND 12
      AND (make_date(c.exp_year, c.exp_month, 1) + interval '1 month')::date BETWEEN current_date AND (date_trunc('month', current_date) + interval '2 months')::date
      AND NOT public.is_test_company(s.tenant_id) AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
    ORDER BY c.id, s.number
  LOOP
    INSERT INTO billing.email_log (tenant_id, subscription_id, kind, key, address)
      VALUES (r.tenant_id, r.sub_id, 'card_expiring', r.card_id::text || ':' || r.exp_year || '-' || r.exp_month, left(coalesce(r.email, ''), 254))
      ON CONFLICT (subscription_id, kind, key) DO NOTHING RETURNING id INTO v_log;
    CONTINUE WHEN v_log IS NULL;
    IF coalesce(r.email, '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
      UPDATE billing.email_log SET status = 'skipped', reason = 'The customer has no valid email address' WHERE id = v_log;
      CONTINUE;
    END IF;
    IF r.portal_token IS NULL THEN
      UPDATE billing.subscriptions SET portal_token = encode(extensions.gen_random_bytes(32), 'hex') WHERE id = r.sub_id RETURNING portal_token INTO r.portal_token;
    END IF;
    url := accounting.app_url() || '/billing/' || r.portal_token;
    company := coalesce(marketing.company_name(r.tenant_id), 'Our team');
    body := 'Hi ' || coalesce(nullif(split_part(btrim(coalesce(r.name, '')), ' ', 1), ''), 'there') || E',\n\nThe '
      || coalesce(initcap(r.brand), 'card') || ' ending ' || coalesce(r.last4, '····') || ' that pays your subscription with ' || company
      || ' expires at the end of ' || to_char(make_date(r.exp_year, r.exp_month, 1), 'FMMonth YYYY')
      || E'. Add your new card here so your subscription carries on without a break:\n' || url || E'\n\n' || company;
    INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
      VALUES (r.tenant_id, 'transactional', 'email', r.email, left(coalesce(r.name, ''), 120), 'Your card on file is about to expire', body,
        '<p>' || replace(replace(replace(body, '&', '&amp;'), '<', '&lt;'), E'\n', '<br>') || '</p>', NULL);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;
REVOKE ALL ON FUNCTION billing.card_expiry_emails() FROM PUBLIC, anon, authenticated;

-- ============ 6. scheduled changes ============
CREATE TABLE IF NOT EXISTS billing.schedule_phases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  starts_on DATE NOT NULL,
  lines JSONB,
  coupon_code TEXT,
  note TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'applied', 'failed', 'removed')),
  error TEXT,
  applied_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (lines IS NOT NULL OR coupon_code IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS billing_schedule_due ON billing.schedule_phases (starts_on) WHERE status = 'pending';
ALTER TABLE billing.schedule_phases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.schedule_phases FROM anon, authenticated;

CREATE OR REPLACE FUNCTION billing.schedule_list(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'starts_on', f.starts_on, 'status', f.status, 'error', f.error,
      'note', f.note, 'coupon_code', f.coupon_code, 'applied_at', f.applied_at,
      'lines', (SELECT jsonb_agg(jsonb_build_object('plan_id', p.id, 'name', p.name, 'quantity', (x->>'quantity')::int))
        FROM jsonb_array_elements(f.lines) x JOIN billing.plans p ON p.id = (x->>'plan_id')::uuid))
      ORDER BY f.starts_on, f.created_at)
    FROM billing.schedule_phases f WHERE f.subscription_id = p_sub AND f.tenant_id = p_tenant AND f.status <> 'removed'), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION billing.schedule_add(p_tenant uuid, p_sub uuid, p_date date, p_lines jsonb, p_coupon text, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
  lines JSONB;
  code TEXT := nullif(upper(btrim(coalesce(p_coupon, ''))), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  IF sub.status NOT IN ('trial', 'active', 'past_due', 'paused') THEN RAISE EXCEPTION 'This subscription has ended'; END IF;
  IF p_date IS NULL OR p_date <= current_date OR p_date > current_date + 1100 THEN RAISE EXCEPTION 'Choose a date after today, within 3 years'; END IF;
  IF (p_lines IS NULL OR jsonb_array_length(p_lines) = 0) AND code IS NULL THEN RAISE EXCEPTION 'Choose new plans or a coupon'; END IF;
  IF p_lines IS NOT NULL AND jsonb_array_length(p_lines) > 0 THEN
    lines := billing.check_lines(p_tenant, sub.currency, p_lines, sub.id);
    IF lines->0->>'interval_unit' <> sub.interval_unit OR (lines->0->>'interval_count')::int <> sub.interval_count THEN
      RAISE EXCEPTION 'The new plans must bill on the same schedule as this subscription';
    END IF;
    SELECT jsonb_agg(jsonb_build_object('plan_id', x->>'plan_id', 'quantity', (x->>'quantity')::int)) INTO lines FROM jsonb_array_elements(lines) x;
  END IF;
  IF code IS NOT NULL THEN PERFORM billing.coupon_usable(p_tenant, code, sub.currency); END IF;
  IF (SELECT count(*) FROM billing.schedule_phases WHERE subscription_id = p_sub AND status = 'pending') >= 12 THEN
    RAISE EXCEPTION 'A subscription can have at most 12 planned changes';
  END IF;
  INSERT INTO billing.schedule_phases (tenant_id, subscription_id, starts_on, lines, coupon_code, note, created_by)
    VALUES (p_tenant, p_sub, p_date, lines, code, left(nullif(btrim(p_note), ''), 300), auth.uid());
  PERFORM billing.log_event(p_sub, 'change_planned', jsonb_build_object('on', p_date, 'coupon', code), 'team', now());
  RETURN billing.schedule_list(p_tenant, p_sub);
END;
$$;

CREATE OR REPLACE FUNCTION billing.schedule_remove(p_tenant uuid, p_phase uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f billing.schedule_phases;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.schedule_phases SET status = 'removed' WHERE id = p_phase AND tenant_id = p_tenant AND status IN ('pending', 'failed') RETURNING * INTO f;
  IF f.id IS NULL THEN RAISE EXCEPTION 'That change has already happened or was removed'; END IF;
  RETURN billing.schedule_list(p_tenant, f.subscription_id);
END;
$$;

-- Daily, before the billing run: apply every change whose day has come
CREATE OR REPLACE FUNCTION billing.run_schedules()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  f billing.schedule_phases;
  sub billing.subscriptions;
  c billing.coupons;
  n INT := 0;
BEGIN
  FOR f IN SELECT * FROM billing.schedule_phases WHERE status = 'pending' AND starts_on <= current_date ORDER BY starts_on, created_at FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      SELECT * INTO sub FROM billing.subscriptions WHERE id = f.subscription_id;
      IF sub.status NOT IN ('trial', 'active', 'past_due') THEN RAISE EXCEPTION 'The subscription is %', sub.status; END IF;
      IF f.lines IS NOT NULL THEN PERFORM billing.apply_change(f.subscription_id, f.lines, f.starts_on, false, 'billing'); END IF;
      IF f.coupon_code IS NOT NULL THEN
        c := billing.coupon_usable(f.tenant_id, f.coupon_code, sub.currency);
        PERFORM billing.coupon_attach(f.subscription_id, c, 'billing');
      END IF;
      UPDATE billing.schedule_phases SET status = 'applied', applied_at = now(), error = NULL WHERE id = f.id;
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE billing.schedule_phases SET status = 'failed', error = left(SQLERRM, 300) WHERE id = f.id;
    END;
  END LOOP;
  RETURN n;
END;
$$;
REVOKE ALL ON FUNCTION billing.run_schedules() FROM PUBLIC, anon, authenticated;

-- ============ 9. what each plan includes ============
CREATE TABLE IF NOT EXISTS billing.plan_features (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  plan_id UUID NOT NULL REFERENCES billing.plans(id) ON DELETE CASCADE,
  key TEXT NOT NULL CHECK (key ~ '^[a-z][a-z0-9_]{0,39}$'),
  label TEXT NOT NULL CHECK (length(label) BETWEEN 1 AND 80),
  limit_value NUMERIC,          -- NULL = included, no limit; a number = up to that many (times the line's quantity)
  per_unit BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (plan_id, key)
);
ALTER TABLE billing.plan_features ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.plan_features FROM anon, authenticated;

CREATE OR REPLACE FUNCTION billing.plan_features_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'portal_switch', p.portal_switch,
      'features', coalesce((SELECT jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'limit', f.limit_value, 'per_unit', f.per_unit) ORDER BY f.label)
        FROM billing.plan_features f WHERE f.plan_id = p.id), '[]'::jsonb)) ORDER BY p.name)
    FROM billing.plans p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION billing.plan_features_save(p_tenant uuid, p_plan uuid, p_features jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.plans WHERE id = p_plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF jsonb_typeof(coalesce(p_features, '[]')) <> 'array' OR jsonb_array_length(coalesce(p_features, '[]')) > 50 THEN RAISE EXCEPTION 'Up to 50 features a plan'; END IF;
  DELETE FROM billing.plan_features WHERE plan_id = p_plan;
  FOR f IN SELECT x FROM jsonb_array_elements(coalesce(p_features, '[]')) x LOOP
    IF coalesce(f->>'key', '') !~ '^[a-z][a-z0-9_]{0,39}$' THEN
      RAISE EXCEPTION 'Feature codes use small letters, numbers and _ (like "users" or "api_calls")';
    END IF;
    IF nullif(f->>'limit', '') IS NOT NULL AND (f->>'limit') !~ '^\d+(\.\d+)?$' THEN RAISE EXCEPTION 'Limits are numbers of zero or more'; END IF;
    INSERT INTO billing.plan_features (tenant_id, plan_id, key, label, limit_value, per_unit)
      VALUES (p_tenant, p_plan, f->>'key', left(coalesce(nullif(btrim(f->>'label'), ''), f->>'key'), 80),
        nullif(f->>'limit', '')::numeric, coalesce((f->>'per_unit')::boolean, false))
      ON CONFLICT (plan_id, key) DO NOTHING;
  END LOOP;
  RETURN billing.plan_features_list(p_tenant);
END;
$$;

-- Everything a subscription includes: features from all its plans, limits added up (times quantity where per unit)
CREATE OR REPLACE FUNCTION billing.sub_features(p_sub uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('key', key, 'label', label, 'limit', lim) ORDER BY label), '[]'::jsonb) FROM (
    SELECT f.key, min(f.label) label,
      CASE WHEN bool_or(f.limit_value IS NULL) THEN NULL ELSE sum(f.limit_value * CASE WHEN f.per_unit THEN l.quantity ELSE 1 END) END lim
    FROM billing.subscription_lines l JOIN billing.plan_features f ON f.plan_id = l.plan_id
    WHERE l.subscription_id = p_sub GROUP BY f.key) x;
$$;
REVOKE ALL ON FUNCTION billing.sub_features(uuid) FROM PUBLIC, anon, authenticated;

-- For the customer's page and for the company's own app (it keeps the subscription link): what is switched on now
CREATE OR REPLACE FUNCTION public.sub_portal_features(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE sub billing.subscriptions;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('subscription', 'SUB-' || lpad(sub.number::text, 4, '0'), 'status', sub.status,
    'active', sub.status IN ('trial', 'active', 'past_due'),
    'features', CASE WHEN sub.status IN ('trial', 'active', 'past_due') THEN billing.sub_features(sub.id) ELSE '[]'::jsonb END);
END;
$$;

-- ============ 10. bill usage early ============
ALTER TABLE billing.subscriptions ADD COLUMN IF NOT EXISTS usage_threshold NUMERIC(14,2);
DO $$ BEGIN
  ALTER TABLE billing.subscriptions ADD CONSTRAINT subscriptions_usage_threshold_ok CHECK (usage_threshold IS NULL OR usage_threshold > 0);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
ALTER TABLE billing.subscription_invoices DROP CONSTRAINT IF EXISTS subscription_invoices_kind_check;
ALTER TABLE billing.subscription_invoices ADD CONSTRAINT subscription_invoices_kind_check CHECK (kind IN ('period', 'proration', 'usage'));

CREATE OR REPLACE FUNCTION billing.usage_unbilled(p_sub uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(billing.usage_charge(a, s.currency, u.total)), 0)
  FROM billing.subscriptions s
  JOIN (SELECT addon_id, sum(quantity) total FROM billing.usage WHERE subscription_id = p_sub AND invoice_id IS NULL GROUP BY addon_id) u ON true
  JOIN billing.addons a ON a.id = u.addon_id
  WHERE s.id = p_sub AND ((a.tier_mode = 'flat' AND a.prices ? s.currency) OR (a.tier_mode <> 'flat' AND a.tiers ? s.currency));
$$;
REVOKE ALL ON FUNCTION billing.usage_unbilled(uuid) FROM PUBLIC, anon;

-- Invoice the usage recorded so far now, instead of at the end of the period
CREATE OR REPLACE FUNCTION billing.bill_usage_now(p_sub uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
  lines JSONB;
  invoice UUID;
  slot UUID;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub FOR UPDATE;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', format('%s: %s %s (billed early)', a.name, rtrim(to_char(u.total, 'FM999999999990.###'), '.'), a.unit_label),
      'quantity', CASE WHEN a.tier_mode = 'flat' THEN u.total ELSE 1 END,
      'unit_price', CASE WHEN a.tier_mode = 'flat' THEN (a.prices->>sub.currency)::numeric ELSE billing.usage_charge(a, sub.currency, u.total) END,
      'tax_rate_id', p.tax_rate_id)), '[]')
    INTO lines
    FROM (SELECT addon_id, sum(quantity) total FROM billing.usage WHERE subscription_id = sub.id AND invoice_id IS NULL GROUP BY addon_id) u
    JOIN billing.addons a ON a.id = u.addon_id JOIN billing.plans p ON p.id = a.plan_id
    WHERE (a.tier_mode = 'flat' AND a.prices ? sub.currency) OR (a.tier_mode <> 'flat' AND a.tiers ? sub.currency);
  IF jsonb_array_length(lines) = 0 THEN RETURN NULL; END IF;
  INSERT INTO billing.subscription_invoices (tenant_id, subscription_id, kind, period_key, period_start, period_end)
    VALUES (sub.tenant_id, sub.id, 'usage', 'usage-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'), sub.current_period_start, sub.next_billing_date)
    RETURNING id INTO slot;
  invoice := accounting.issue_invoice_from_lines(sub.tenant_id, sub.customer_id, current_date, current_date + sub.due_days, sub.currency,
    NULL, NULL, lines, format('Subscription SUB-%s usage', lpad(sub.number::text, 4, '0')), true);
  UPDATE billing.usage SET invoice_id = invoice WHERE subscription_id = sub.id AND invoice_id IS NULL;
  UPDATE billing.subscription_invoices SET invoice_id = invoice WHERE id = slot;
  IF sub.pay_link = 'online' THEN PERFORM billing.attach_link(sub.tenant_id, invoice); END IF;
  PERFORM billing.log_event(sub.id, 'usage_billed', jsonb_build_object('invoice_id', invoice,
    'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = invoice),
    'amount', (SELECT amount FROM accounting.invoices WHERE id = invoice), 'threshold', sub.usage_threshold), 'billing', now());
  RETURN invoice;
END;
$$;
REVOKE ALL ON FUNCTION billing.bill_usage_now(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.usage_threshold_check()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE limit_amt NUMERIC;
BEGIN
  SELECT usage_threshold INTO limit_amt FROM billing.subscriptions WHERE id = NEW.subscription_id AND status IN ('trial', 'active', 'past_due');
  IF limit_amt IS NOT NULL AND billing.usage_unbilled(NEW.subscription_id) >= limit_amt THEN
    PERFORM billing.bill_usage_now(NEW.subscription_id);
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION billing.usage_threshold_check() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS usage_threshold ON billing.usage;
CREATE TRIGGER usage_threshold AFTER INSERT ON billing.usage FOR EACH ROW EXECUTE FUNCTION billing.usage_threshold_check();

CREATE OR REPLACE FUNCTION billing.usage_threshold_set(p_tenant uuid, p_sub uuid, p_amount numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_amount IS NOT NULL AND (p_amount <= 0 OR p_amount > 100000000) THEN RAISE EXCEPTION 'Enter an amount above zero, or leave it empty'; END IF;
  UPDATE billing.subscriptions SET usage_threshold = round(p_amount, 2) WHERE id = p_sub AND tenant_id = p_tenant RETURNING * INTO sub;
  IF sub.id IS NULL THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  PERFORM billing.log_event(p_sub, 'usage_threshold', jsonb_build_object('amount', sub.usage_threshold), 'team', now());
  RETURN billing.usage_threshold_info(p_tenant, p_sub);
END;
$$;

CREATE OR REPLACE FUNCTION billing.usage_threshold_info(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  RETURN jsonb_build_object('threshold', sub.usage_threshold, 'unbilled', billing.usage_unbilled(sub.id), 'currency', sub.currency,
    'has_usage', EXISTS (SELECT 1 FROM billing.addons a JOIN billing.subscription_lines l ON l.plan_id = a.plan_id WHERE l.subscription_id = sub.id AND a.is_active),
    'schedule', billing.schedule_list(p_tenant, p_sub), 'features', billing.sub_features(sub.id));
END;
$$;

-- A charge to the saved card follows straight away for usage bills too (6971 did plan changes)
CREATE OR REPLACE FUNCTION billing.kick_on_proration()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.kind IN ('proration', 'usage') AND NEW.invoice_id IS NOT NULL THEN
    BEGIN
      PERFORM billing.kick_charges();
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
  END IF;
  RETURN NULL;
END;
$$;

-- ============ 11. test clock (a forecast for one subscription; nothing is written) ============
CREATE OR REPLACE FUNCTION billing.test_clock(p_tenant uuid, p_sub uuid, p_months int)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
  months INT := least(greatest(coalesce(p_months, 12), 1), 36);
  until_d DATE;
  bill_on DATE;
  st TEXT;
  lines JSONB;
  amount NUMERIC;
  disc NUMERIC;
  c_type TEXT; c_pct NUMERIC; c_amt NUMERIC; c_left INT;
  credit NUMERIC;
  used NUMERIC;
  f RECORD;
  out JSONB := '[]';
  guard INT := 0;
  c billing.coupons;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  until_d := (current_date + make_interval(months => months))::date;
  st := sub.status;
  bill_on := sub.next_billing_date;
  credit := sub.credit_balance;
  SELECT jsonb_agg(jsonb_build_object('plan_id', l.plan_id, 'quantity', l.quantity, 'unit_price', l.unit_price)) INTO lines
    FROM billing.subscription_lines l WHERE l.subscription_id = sub.id;
  SELECT co.discount_type, co.percent_off, co.amount_off, sc.remaining INTO c_type, c_pct, c_amt, c_left
    FROM billing.subscription_coupons sc JOIN billing.coupons co ON co.id = sc.coupon_id
    WHERE sc.subscription_id = sub.id AND sc.removed_at IS NULL AND (sc.remaining IS NULL OR sc.remaining > 0) LIMIT 1;

  IF st NOT IN ('trial', 'active', 'past_due') THEN
    RETURN jsonb_build_object('status', st, 'until', until_d, 'steps', '[]'::jsonb, 'note', 'This subscription isn''t billing, so nothing will happen.');
  END IF;

  WHILE bill_on IS NOT NULL AND bill_on <= until_d AND guard < 200 LOOP
    guard := guard + 1;
    -- planned changes that start on or before this bill
    FOR f IN SELECT * FROM billing.schedule_phases WHERE subscription_id = sub.id AND status = 'pending' AND starts_on <= bill_on
             AND starts_on > coalesce((SELECT max((s->>'on')::date) FROM jsonb_array_elements(out) s WHERE s->>'kind' = 'change'), '-infinity'::date)
             ORDER BY starts_on LOOP
      IF f.lines IS NOT NULL THEN
        SELECT jsonb_agg(jsonb_build_object('plan_id', x->>'plan_id', 'quantity', (x->>'quantity')::int,
            'unit_price', (SELECT pp.price FROM billing.plan_prices pp WHERE pp.plan_id = (x->>'plan_id')::uuid AND pp.currency = sub.currency)))
          INTO lines FROM jsonb_array_elements(f.lines) x;
      END IF;
      IF f.coupon_code IS NOT NULL THEN
        SELECT * INTO c FROM billing.coupons WHERE tenant_id = sub.tenant_id AND code = f.coupon_code;
        c_type := c.discount_type; c_pct := c.percent_off; c_amt := c.amount_off;
        c_left := CASE c.duration WHEN 'once' THEN 1 WHEN 'repeating' THEN c.duration_periods ELSE NULL END;
      END IF;
      out := out || jsonb_build_object('on', f.starts_on, 'kind', 'change', 'text',
        concat_ws(', ', CASE WHEN f.lines IS NOT NULL THEN 'plans change to ' || (SELECT string_agg(p.name || CASE WHEN (x->>'quantity')::int > 1 THEN ' x ' || (x->>'quantity') ELSE '' END, ', ')
          FROM jsonb_array_elements(f.lines) x JOIN billing.plans p ON p.id = (x->>'plan_id')::uuid) END,
          CASE WHEN f.coupon_code IS NOT NULL THEN 'coupon ' || f.coupon_code || ' starts' END));
    END LOOP;

    IF sub.cancel_at_period_end THEN
      out := out || jsonb_build_object('on', bill_on, 'kind', 'end', 'text', 'The subscription ends (cancelled at period end)');
      EXIT;
    END IF;
    IF NOT sub.auto_renew AND sub.end_date IS NOT NULL AND bill_on >= sub.end_date THEN
      out := out || jsonb_build_object('on', sub.end_date, 'kind', 'end', 'text', 'The subscription runs out');
      EXIT;
    END IF;
    IF st = 'trial' THEN
      out := out || jsonb_build_object('on', bill_on, 'kind', 'trial_end', 'text', 'Trial ends and paid billing starts');
      st := 'active';
    END IF;

    SELECT coalesce(sum((x->>'quantity')::numeric * coalesce((x->>'unit_price')::numeric, 0)), 0) INTO amount FROM jsonb_array_elements(lines) x;
    disc := 0;
    IF c_type IS NOT NULL AND (c_left IS NULL OR c_left > 0) THEN
      disc := least(amount, CASE WHEN c_type = 'fixed' THEN c_amt ELSE round(amount * c_pct / 100, 2) END);
      c_left := CASE WHEN c_left IS NULL THEN NULL ELSE c_left - 1 END;
    END IF;
    amount := amount - disc;
    IF credit > 0 AND amount > 0 THEN
      used := least(credit, amount);
      out := out || jsonb_build_object('on', bill_on, 'kind', 'credit', 'text', 'Credit used: ' || sub.currency || ' ' || to_char(used, 'FM999999990.00'));
      amount := amount - used;
      credit := credit - used;
    END IF;
    out := out || jsonb_build_object('on', bill_on, 'kind', 'bill', 'amount', amount, 'discount', disc,
      'text', 'Bill for ' || sub.currency || ' ' || to_char(amount, 'FM999999990.00')
        || CASE WHEN disc > 0 THEN ' after ' || sub.currency || ' ' || to_char(disc, 'FM999999990.00') || ' off' ELSE '' END
        || CASE WHEN sub.autopay AND amount > 0 THEN ', charged to the saved card' ELSE '' END);
    bill_on := billing.add_interval(bill_on, sub.interval_unit, sub.interval_count, sub.billing_day);
  END LOOP;

  RETURN jsonb_build_object('status', sub.status, 'until', until_d, 'currency', sub.currency, 'steps', out,
    'total', (SELECT coalesce(sum((s->>'amount')::numeric), 0) FROM jsonb_array_elements(out) s WHERE s->>'kind' = 'bill'),
    'note', 'A forecast from today''s plans, coupons and planned changes. Usage and taxes are not included. Nothing is billed.');
END;
$$;

-- ============ grants, server-key scopes, daily jobs ============
REVOKE ALL ON FUNCTION billing.repost_charge_event(uuid, uuid), billing.gateway_hook_set_key(uuid, text), billing.gateway_hook_info(uuid, boolean),
  billing.bank_debit_save(uuid, text[]), billing.bank_debit_info(uuid), billing.pricing_table_save(uuid, jsonb), billing.pricing_table_get(uuid),
  billing.plan_switch_set(uuid, uuid, boolean), billing.schedule_list(uuid, uuid), billing.schedule_add(uuid, uuid, date, jsonb, text, text),
  billing.schedule_remove(uuid, uuid), billing.plan_features_list(uuid), billing.plan_features_save(uuid, uuid, jsonb),
  billing.usage_threshold_set(uuid, uuid, numeric), billing.usage_threshold_info(uuid, uuid), billing.test_clock(uuid, uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.repost_charge_event(uuid, uuid), billing.gateway_hook_set_key(uuid, text), billing.gateway_hook_info(uuid, boolean),
  billing.bank_debit_save(uuid, text[]), billing.bank_debit_info(uuid), billing.pricing_table_save(uuid, jsonb), billing.pricing_table_get(uuid),
  billing.plan_switch_set(uuid, uuid, boolean), billing.schedule_list(uuid, uuid), billing.schedule_add(uuid, uuid, date, jsonb, text, text),
  billing.schedule_remove(uuid, uuid), billing.plan_features_list(uuid), billing.plan_features_save(uuid, uuid, jsonb),
  billing.usage_threshold_set(uuid, uuid, numeric), billing.usage_threshold_info(uuid, uuid), billing.test_clock(uuid, uuid, int) TO authenticated;
REVOKE ALL ON FUNCTION billing.coupon_words(billing.coupons) FROM PUBLIC, anon;

-- server-key functions: callable over the API, but each checks the payments key itself
REVOKE ALL ON FUNCTION public.subhook_event(text, uuid, text, text, text, numeric, text, text, boolean), public.subcharge_pending(text, uuid, text),
  public.subhook_settle(text, uuid, text, boolean, text, text), public.subprice_signup(text, text, uuid, text, text, text),
  public.subprice_confirm(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subhook_event(text, uuid, text, text, text, numeric, text, text, boolean), public.subcharge_pending(text, uuid, text),
  public.subhook_settle(text, uuid, text, boolean, text, text), public.subprice_signup(text, text, uuid, text, text, text),
  public.subprice_confirm(text, text) TO anon, authenticated;
-- public customer-page functions (the 64-hex subscription link is the key)
REVOKE ALL ON FUNCTION public.subprice_promo(text, text), public.subcard_methods(text), public.sub_portal_switch_options(text),
  public.sub_portal_switch(text, uuid, uuid, boolean), public.sub_portal_features(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subprice_promo(text, text), public.subcard_methods(text), public.sub_portal_switch_options(text),
  public.sub_portal_switch(text, uuid, uuid, boolean), public.sub_portal_features(text) TO anon, authenticated;

UPDATE sysadmin.server_keys SET scopes = scopes || ARRAY['public.subcharge_pending']
  WHERE name = 'payments' AND NOT ('public.subcharge_pending' = ANY (scopes)) AND NOT ('public.subcharge_' = ANY (scopes));

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('subscription-schedules-daily', 'subscription-card-expiry-daily');
  PERFORM cron.schedule('subscription-schedules-daily', '30 5 * * *', 'SELECT billing.run_schedules()');
  PERFORM cron.schedule('subscription-card-expiry-daily', '40 6 * * *', 'SELECT billing.card_expiry_emails()');
END $$;

COMMIT;
