-- 6970 Subscription autopay: renewals and retries are charged to the customer's saved card,
-- on the company's OWN payment gateway (commerce.card_connectors, key in Vault). ErpJoy never holds a key of its own
-- for this and never sees a card number: the gateway's hosted page saves the card, we keep its ids, brand and last 4.
--
--   billing.saved_cards      one live card per customer (revoked when replaced or removed)
--   billing.card_setups      a hosted card page that was opened from the customer's subscription page
--   billing.charges          one row per charge try, so the same invoice + attempt is never charged twice
--   public.subcard_*         the customer's subscription page (/billing/:portal_token): save, see and remove a card
--   public.subcharge_claim / subcharge_result   the server runner (/api/billing/charge-subscriptions), server key only
--   billing.autopay_info / set_autopay / remove_card   staff, on the subscription screen
--   billing.kick_charges     pg_cron, hourly: wakes the runner when something is due
--
-- What gets charged: an open subscription invoice (sent/partial, balance > 0) on a subscription with autopay on,
-- not cancelled/expired/paused, whose customer has a card saved on the gateway and mode that is active now.
--   first try   - no charge row yet for that invoice
--   retry       - the latest payment attempt failed and its next_retry_on (from billing.retry_rules) is today or earlier
-- Every result is written to billing.payment_attempts, so the existing retry rules, dunning and final actions apply.
-- With no card or no gateway, nothing changes: the invoice and pay link work as before.

BEGIN;

ALTER TABLE billing.subscriptions ADD COLUMN IF NOT EXISTS autopay BOOLEAN NOT NULL DEFAULT true;

CREATE TABLE IF NOT EXISTS billing.saved_cards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  subscription_id UUID REFERENCES billing.subscriptions(id) ON DELETE SET NULL,   -- the page it was saved from
  provider TEXT NOT NULL,
  mode TEXT NOT NULL CHECK (mode IN ('test', 'live')),
  customer_ref TEXT NOT NULL,
  method_ref TEXT NOT NULL,
  agreement_ref TEXT,
  brand TEXT, last4 TEXT, exp_month INT, exp_year INT,
  consent_text TEXT NOT NULL,
  consented_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  consent_ip TEXT,
  revoked_at TIMESTAMPTZ,
  revoked_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS billing_saved_cards_live ON billing.saved_cards (tenant_id, customer_id) WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS billing.card_setups (
  session_ref TEXT PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  provider TEXT NOT NULL,
  mode TEXT NOT NULL,
  customer_ref TEXT NOT NULL,
  provider_ref TEXT,
  consent_text TEXT NOT NULL,
  consent_ip TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS billing.charges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  card_id UUID NOT NULL REFERENCES billing.saved_cards(id),
  try_no INT NOT NULL,
  amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
  currency TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'charging' CHECK (status IN ('charging', 'charged', 'needs_customer', 'failed')),
  ref TEXT,
  detail TEXT,
  claimed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (invoice_id, try_no)
);
CREATE INDEX IF NOT EXISTS billing_charges_sub ON billing.charges (subscription_id, created_at DESC);

ALTER TABLE billing.saved_cards ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.card_setups ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.charges ENABLE ROW LEVEL SECURITY;
-- No policies: only the SECURITY DEFINER functions below read or write these tables
REVOKE ALL ON billing.saved_cards, billing.card_setups, billing.charges FROM anon, authenticated;

-- record_attempt, split so the server runner can record a result without a signed-in user.
-- The staff entry point keeps its membership check and arguments exactly as before.
CREATE OR REPLACE FUNCTION billing.record_attempt_core(p_tenant uuid, p_sub uuid, p_invoice uuid, p_outcome text, p_decline_code text, p_note text, p_by uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, public AS $$
declare
  v_code text := case when p_outcome = 'failed' then coalesce(nullif(p_decline_code, ''), 'other') end;
  v_rule billing.retry_rules;
  v_last_ok timestamptz;
  v_first date;
  v_failed int;
  v_n int := 1;
  v_allowed int;
  v_next date;
  v_final text;
  v_id uuid;
begin
  if not exists (select 1 from billing.subscriptions where id = p_sub and tenant_id = p_tenant) then raise exception 'Subscription not found'; end if;
  if p_invoice is not null and not exists (select 1 from billing.subscription_invoices where subscription_id = p_sub and invoice_id = p_invoice) then
    raise exception 'That invoice is not on this subscription';
  end if;
  if coalesce(p_outcome, '') not in ('succeeded', 'failed') then raise exception 'Choose whether the payment went through'; end if;
  if v_code is not null and v_code not in ('insufficient_funds', 'card_declined', 'expired_card', 'do_not_honor', 'other') then
    raise exception 'Choose a decline reason';
  end if;
  if length(coalesce(p_note, '')) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_sub::text, 4061));

  select max(attempted_at) into v_last_ok from billing.payment_attempts
  where subscription_id = p_sub and invoice_id is not distinct from p_invoice and outcome = 'succeeded';
  select min(attempted_at)::date, count(*) into v_first, v_failed from billing.payment_attempts
  where subscription_id = p_sub and invoice_id is not distinct from p_invoice and outcome = 'failed'
    and (v_last_ok is null or attempted_at > v_last_ok);
  v_n := coalesce(v_failed, 0) + 1;

  if p_outcome = 'failed' then
    perform billing.seed_retry_rules(p_tenant);
    select * into v_rule from billing.retry_rules where tenant_id = p_tenant and decline_code = v_code;
    v_first := coalesce(v_first, current_date);
    v_allowed := least(v_rule.max_attempts, cardinality(v_rule.retry_days));
    if v_n - 1 < v_allowed then
      v_next := greatest(v_first + v_rule.retry_days[v_n], current_date + 1);
    else
      v_final := v_rule.final_action;
    end if;
  end if;

  insert into billing.payment_attempts (tenant_id, subscription_id, invoice_id, outcome, decline_code, attempt_no, next_retry_on, final_action, note, created_by)
  values (p_tenant, p_sub, p_invoice, p_outcome, v_code, v_n, v_next, v_final,
    nullif(btrim(coalesce(p_note, '')), ''), p_by)
  returning id into v_id;

  return jsonb_build_object('id', v_id, 'outcome', p_outcome, 'attempt_no', v_n, 'next_retry_on', v_next, 'final_action', v_final,
    'retries_left', case when p_outcome = 'failed' then greatest(v_allowed - v_n, 0) end);
end;
$$;
REVOKE ALL ON FUNCTION billing.record_attempt_core(uuid, uuid, uuid, text, text, text, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.record_attempt(p_tenant uuid, p_sub uuid, p_invoice uuid, p_outcome text, p_decline_code text, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, public AS $$
begin
  /*genome-track*/ BEGIN PERFORM platform.track('billing.record_attempt', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  perform accounting.require_member(p_tenant);
  return billing.record_attempt_core(p_tenant, p_sub, p_invoice, p_outcome, p_decline_code, p_note, auth.uid());
end;
$$;

-- The wording the customer agrees to, shown on the gateway's card page and kept with the card
CREATE OR REPLACE FUNCTION billing.card_consent_text(p_sub uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = billing, public AS $$
  SELECT format('I allow %s to charge this card for subscription %s (%s %s every %s) on each billing date, and to try again if a payment fails, until I cancel. I can remove this card from my subscription page at any time.',
    t.name, 'SUB-' || lpad(s.number::text, 4, '0'), upper(s.currency), to_char(billing.period_amount(s.id), 'FM999999999990.00'),
    CASE WHEN s.interval_count = 1 THEN s.interval_unit ELSE s.interval_count || ' ' || s.interval_unit || 's' END)
  FROM billing.subscriptions s JOIN public.tenants t ON t.id = s.tenant_id WHERE s.id = p_sub;
$$;
REVOKE ALL ON FUNCTION billing.card_consent_text(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.card_json(c billing.saved_cards)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN c.id IS NULL THEN NULL ELSE jsonb_build_object('brand', c.brand, 'last4', c.last4, 'mode', c.mode,
    'exp', CASE WHEN c.exp_month IS NOT NULL THEN lpad(c.exp_month::text, 2, '0') || '/' || c.exp_year END,
    'saved_at', c.created_at) END;
$$;

-- ---------- Customer's subscription page ----------
-- The public.* functions keep public OFF their search_path: sysadmin.server_entry_fn reads the schema-qualified
-- name from the call stack, and a function on the search_path is printed without its schema (so the payments
-- key's 'public.subcard_' / 'public.subcharge_' scopes would never match). Everything inside is schema-qualified.

CREATE OR REPLACE FUNCTION public.subcard_info(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  sub billing.subscriptions;
  gw RECORD;
  card billing.saved_cards;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT c.provider, c.mode INTO gw FROM commerce.card_connectors c WHERE c.tenant_id = sub.tenant_id AND c.is_active AND c.secret_id IS NOT NULL;
  SELECT * INTO card FROM billing.saved_cards s WHERE s.tenant_id = sub.tenant_id AND s.customer_id = sub.customer_id AND s.revoked_at IS NULL;
  RETURN jsonb_build_object(
    'offer', coalesce(sub.status IN ('trial', 'active', 'past_due', 'paused') AND scheduler.card_saver_ok(gw.provider)
      AND NOT public.is_test_company(sub.tenant_id), false),
    'autopay', sub.autopay,
    'test_mode', coalesce(gw.mode = 'test', false),
    'gateway', CASE WHEN scheduler.card_saver_ok(gw.provider) THEN scheduler.card_saver_name(gw.provider) END,
    'consent', billing.card_consent_text(sub.id),
    -- a card saved on another gateway or mode can't be charged now
    'saved', billing.card_json(card),
    'saved_usable', coalesce(card.provider = gw.provider AND card.mode = gw.mode, false),
    'trial_end', sub.trial_end,
    'open_balance', coalesce((SELECT sum(i.amount - i.amount_paid - i.amount_credited) FROM billing.subscription_invoices si
       JOIN accounting.invoices i ON i.id = si.invoice_id WHERE si.subscription_id = sub.id AND i.status IN ('sent', 'partial')), 0));
END;
$$;

CREATE OR REPLACE FUNCTION public.subcard_context(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  sub billing.subscriptions;
  info JSONB;
  gw JSONB;
  cust accounting.customers;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  info := public.subcard_info(p_token);
  IF info IS NULL THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  IF NOT coalesce((info->>'offer')::boolean, false) THEN RAISE EXCEPTION 'Saving a card isn''t available for this subscription'; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token;
  SELECT * INTO cust FROM accounting.customers WHERE id = sub.customer_id;
  gw := scheduler.gateway_of(sub.tenant_id);
  RETURN info || jsonb_build_object(
    'tenant_id', sub.tenant_id, 'subscription_id', sub.id, 'customer_id', sub.customer_id,
    'company', (SELECT name FROM public.tenants WHERE id = sub.tenant_id),
    'customer_name', cust.name, 'customer_email', cust.email, 'customer_phone', cust.phone,
    'currency', lower(sub.currency),
    'customer_ref', (SELECT s.customer_ref FROM billing.saved_cards s WHERE s.tenant_id = sub.tenant_id AND s.customer_id = sub.customer_id
       AND s.provider = gw->>'provider' AND s.mode = gw->>'mode' ORDER BY s.created_at DESC LIMIT 1),
    'gateway', gw);
END;
$$;

CREATE OR REPLACE FUNCTION public.subcard_started(p_key text, p_token text, p_session text, p_customer text, p_ip text, p_provider_ref text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  sub billing.subscriptions;
  gw JSONB;
  v_provider TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO sub FROM billing.subscriptions WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  gw := scheduler.gateway_of(sub.tenant_id);
  v_provider := gw->>'provider';
  IF NOT scheduler.card_saver_ok(v_provider) THEN RAISE EXCEPTION 'Saving a card isn''t available for this subscription'; END IF;
  IF NOT (scheduler.card_ref_ok(v_provider, 'session', p_session) AND scheduler.card_ref_ok(v_provider, 'customer', p_customer)
      AND scheduler.card_ref_ok(v_provider, 'provider_ref', p_provider_ref)) THEN
    RAISE EXCEPTION 'The gateway gave an unexpected answer';
  END IF;
  INSERT INTO billing.card_setups (session_ref, tenant_id, subscription_id, provider, mode, customer_ref, consent_text, consent_ip, provider_ref)
  VALUES (p_session, sub.tenant_id, sub.id, v_provider, coalesce(gw->>'mode', 'test'), p_customer, billing.card_consent_text(sub.id), left(p_ip, 64), p_provider_ref);
END;
$$;

CREATE OR REPLACE FUNCTION public.subcard_setup(p_key text, p_token text, p_session text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  cs billing.card_setups;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT c.* INTO cs FROM billing.card_setups c JOIN billing.subscriptions s ON s.id = c.subscription_id
    WHERE c.session_ref = p_session AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND s.portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'That card setup wasn''t found'; END IF;
  RETURN jsonb_build_object('customer_ref', cs.customer_ref, 'completed', cs.completed_at IS NOT NULL,
    'provider', cs.provider, 'mode', cs.mode, 'provider_ref', cs.provider_ref, 'gateway', scheduler.gateway_of(cs.tenant_id));
END;
$$;

CREATE OR REPLACE FUNCTION public.subcard_done(p_key text, p_token text, p_session text, p_method text, p_brand text, p_last4 text,
  p_exp_month integer, p_exp_year integer, p_agreement text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  cs billing.card_setups;
  sub billing.subscriptions;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT c.* INTO cs FROM billing.card_setups c JOIN billing.subscriptions s ON s.id = c.subscription_id
    WHERE c.session_ref = p_session AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND s.portal_token = p_token FOR UPDATE OF c;
  IF NOT FOUND THEN RAISE EXCEPTION 'That card setup wasn''t found'; END IF;
  IF NOT (scheduler.card_ref_ok(cs.provider, 'method', p_method) AND scheduler.card_ref_ok(cs.provider, 'agreement', p_agreement)) THEN
    RAISE EXCEPTION 'The gateway gave an unexpected answer';
  END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE id = cs.subscription_id;
  IF cs.completed_at IS NULL THEN
    UPDATE billing.saved_cards SET revoked_at = now() WHERE tenant_id = cs.tenant_id AND customer_id = sub.customer_id AND revoked_at IS NULL;
    INSERT INTO billing.saved_cards (tenant_id, customer_id, subscription_id, provider, mode, customer_ref, method_ref, agreement_ref, brand, last4,
        exp_month, exp_year, consent_text, consent_ip)
    VALUES (cs.tenant_id, sub.customer_id, sub.id, cs.provider, cs.mode, cs.customer_ref, p_method, p_agreement, left(p_brand, 30),
        CASE WHEN p_last4 ~ '^[0-9]{4}$' THEN p_last4 END,
        CASE WHEN p_exp_month BETWEEN 1 AND 12 THEN p_exp_month END, CASE WHEN p_exp_year BETWEEN 2000 AND 2200 THEN p_exp_year END,
        cs.consent_text, cs.consent_ip);
    UPDATE billing.card_setups SET completed_at = now() WHERE session_ref = cs.session_ref;
    -- A card added in answer to a failed payment is tried on the next run, not on the old retry date
    UPDATE billing.payment_attempts a SET next_retry_on = current_date
      WHERE a.subscription_id = sub.id AND a.outcome = 'failed' AND a.next_retry_on > current_date
        AND a.id = (SELECT b.id FROM billing.payment_attempts b WHERE b.subscription_id = a.subscription_id
                    AND b.invoice_id IS NOT DISTINCT FROM a.invoice_id ORDER BY b.attempted_at DESC LIMIT 1);
  END IF;
  RETURN public.subcard_info(p_token);
END;
$$;

-- The customer takes their card off; renewals then go back to invoice + pay link
CREATE OR REPLACE FUNCTION public.subcard_remove(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  sub billing.subscriptions;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  UPDATE billing.saved_cards SET revoked_at = now() WHERE tenant_id = sub.tenant_id AND customer_id = sub.customer_id AND revoked_at IS NULL;
  RETURN public.subcard_info(p_token);
END;
$$;

REVOKE ALL ON FUNCTION public.subcard_context(text, text), public.subcard_started(text, text, text, text, text, text),
  public.subcard_setup(text, text, text), public.subcard_done(text, text, text, text, text, text, integer, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subcard_info(text), public.subcard_remove(text) TO anon, authenticated;
-- the server-key functions are called by the app server with the anon client and check the key themselves
GRANT EXECUTE ON FUNCTION public.subcard_context(text, text), public.subcard_started(text, text, text, text, text, text),
  public.subcard_setup(text, text, text), public.subcard_done(text, text, text, text, text, text, integer, integer, text) TO anon, authenticated;

-- ---------- Server runner ----------

-- Up to 10 invoices due a charge now, claimed so two runs never charge the same one
CREATE OR REPLACE FUNCTION public.subcharge_claim(p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  out JSONB := '[]'::jsonb;
  d RECORD;
  v_id UUID;
  v_try INT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  -- A run that died mid-charge: close it as a failed attempt so the retry rules pick the invoice up again.
  -- Before a retry, check the gateway's dashboard if this shows up: the lost try may have gone through.
  FOR d IN
    UPDATE billing.charges SET status = 'failed', detail = 'The run stopped before the gateway answered. Check the payment provider before the retry.', finished_at = now()
    WHERE status = 'charging' AND claimed_at < now() - interval '10 minutes'
    RETURNING tenant_id, subscription_id, invoice_id
  LOOP
    PERFORM billing.record_attempt_core(d.tenant_id, d.subscription_id, d.invoice_id, 'failed', 'other',
      'The automatic charge stopped before the payment provider answered.', NULL);
  END LOOP;

  FOR d IN
    WITH open_inv AS (
      SELECT s.id sub_id, s.tenant_id, s.number, s.customer_id, i.id inv_id, i.invoice_number, i.currency,
        round(i.amount - i.amount_paid - i.amount_credited, 2) balance
      FROM billing.subscriptions s
      JOIN billing.subscription_invoices si ON si.subscription_id = s.id
      JOIN accounting.invoices i ON i.id = si.invoice_id
      WHERE s.autopay AND s.status IN ('trial', 'active', 'past_due')
        AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
        AND NOT public.is_test_company(s.tenant_id)
    ), latest AS (
      SELECT DISTINCT ON (a.invoice_id) a.invoice_id, a.outcome, a.next_retry_on, a.attempted_at
      FROM billing.payment_attempts a JOIN open_inv o ON o.inv_id = a.invoice_id
      ORDER BY a.invoice_id, a.attempted_at DESC
    )
    SELECT o.*, c.id card_id, c.provider, c.mode, c.customer_ref, c.method_ref, c.agreement_ref
    FROM open_inv o
    JOIN billing.saved_cards c ON c.tenant_id = o.tenant_id AND c.customer_id = o.customer_id AND c.revoked_at IS NULL
    JOIN commerce.card_connectors g ON g.tenant_id = o.tenant_id AND g.is_active AND g.secret_id IS NOT NULL
      AND g.provider = c.provider AND g.mode = c.mode
    LEFT JOIN latest l ON l.invoice_id = o.inv_id
    WHERE NOT EXISTS (SELECT 1 FROM billing.charges x WHERE x.invoice_id = o.inv_id AND x.status = 'charging')
      AND (
        -- first try
        (l.invoice_id IS NULL AND NOT EXISTS (SELECT 1 FROM billing.charges x WHERE x.invoice_id = o.inv_id))
        -- retry the retry rules asked for, once per failed attempt
        OR (l.outcome = 'failed' AND l.next_retry_on IS NOT NULL AND l.next_retry_on <= current_date
            AND NOT EXISTS (SELECT 1 FROM billing.charges x WHERE x.invoice_id = o.inv_id AND x.created_at > l.attempted_at))
      )
    ORDER BY o.inv_id
    LIMIT 10
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(d.inv_id::text, 6970));
    IF EXISTS (SELECT 1 FROM billing.charges WHERE invoice_id = d.inv_id AND status = 'charging') THEN CONTINUE; END IF;
    SELECT coalesce(max(try_no), 0) + 1 INTO v_try FROM billing.charges WHERE invoice_id = d.inv_id;
    INSERT INTO billing.charges (tenant_id, subscription_id, invoice_id, card_id, try_no, amount, currency)
    VALUES (d.tenant_id, d.sub_id, d.inv_id, d.card_id, v_try, d.balance, upper(coalesce(d.currency, 'USD')))
    RETURNING id INTO v_id;
    out := out || jsonb_build_array(jsonb_build_object(
      'charge_id', v_id, 'try', v_try, 'amount', d.balance, 'currency', lower(coalesce(d.currency, 'USD')),
      'description', format('Subscription %s, invoice %s', 'SUB-' || lpad(d.number::text, 4, '0'), d.invoice_number),
      'customer_ref', d.customer_ref, 'method_ref', d.method_ref, 'agreement_ref', d.agreement_ref,
      'card_provider', d.provider, 'card_mode', d.mode,
      'gateway', scheduler.gateway_of(d.tenant_id)));
  END LOOP;
  RETURN out;
END;
$$;

-- The gateway's answer. Paid: the invoice is paid like an online payment. Not paid: a failed payment attempt,
-- so the company's retry rules set the next try (or the final pause/cancel decision) and dunning emails go out.
CREATE OR REPLACE FUNCTION public.subcharge_result(p_key text, p_charge uuid, p_status text, p_ref text, p_detail text, p_decline text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  ch billing.charges;
  card billing.saved_cards;
  inv accounting.invoices;
  link accounting.payment_links;
  session TEXT;
  v_code TEXT;
  booked JSON;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO ch FROM billing.charges WHERE id = p_charge FOR UPDATE;
  IF NOT FOUND OR ch.status <> 'charging' THEN RAISE EXCEPTION 'That charge isn''t running'; END IF;
  IF p_status NOT IN ('charged', 'needs_customer', 'failed') THEN RAISE EXCEPTION 'Unknown result'; END IF;
  SELECT * INTO card FROM billing.saved_cards WHERE id = ch.card_id;
  SELECT * INTO inv FROM accounting.invoices WHERE id = ch.invoice_id;
  SELECT * INTO link FROM accounting.payment_links WHERE invoice_id = ch.invoice_id ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (ch.tenant_id, ch.invoice_id, encode(extensions.gen_random_bytes(32), 'hex'))
    RETURNING * INTO link;
  END IF;

  IF p_status = 'charged' THEN
    IF NOT scheduler.card_ref_ok(card.provider, 'payment', p_ref) THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
    session := card.provider || ':' || p_ref;
    IF NOT EXISTS (SELECT 1 FROM accounting.online_payments WHERE session_id = session) THEN
      INSERT INTO accounting.online_payments (tenant_id, invoice_id, link_id, session_id, amount, currency, provider, mode, pay_url)
      VALUES (ch.tenant_id, ch.invoice_id, link.id, session, ch.amount, upper(coalesce(inv.currency, ch.currency)), card.provider, card.mode, NULL);
    END IF;
    -- Records the payment on the invoice, or holds it for review (e.g. no account chosen for card payments)
    booked := accounting.pay_checkout_paid(session, ch.amount, upper(coalesce(inv.currency, ch.currency)), p_ref);
    UPDATE billing.charges SET status = 'charged', ref = p_ref, finished_at = now(),
      detail = CASE WHEN booked->>'status' = 'review' THEN left('Charged, but not recorded on the invoice: '
        || coalesce((SELECT note FROM accounting.online_payments WHERE session_id = session), 'check it in Online payments'), 300) END
      WHERE id = ch.id;
    PERFORM billing.record_attempt_core(ch.tenant_id, ch.subscription_id, ch.invoice_id, 'succeeded', NULL,
      format('Charged to %s ending %s', coalesce(card.brand, 'card'), coalesce(card.last4, '????')), NULL);
  ELSE
    v_code := CASE WHEN p_decline IN ('insufficient_funds', 'card_declined', 'expired_card', 'do_not_honor') THEN p_decline ELSE 'other' END;
    UPDATE billing.charges SET status = p_status, ref = nullif(p_ref, ''), detail = left(p_detail, 300), finished_at = now() WHERE id = ch.id;
    PERFORM billing.record_attempt_core(ch.tenant_id, ch.subscription_id, ch.invoice_id, 'failed', v_code, left(coalesce(p_detail, ''), 500), NULL);
  END IF;
  RETURN jsonb_build_object('status', p_status, 'pay_token', link.token);
END;
$$;
REVOKE ALL ON FUNCTION public.subcharge_claim(text), public.subcharge_result(text, uuid, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subcharge_claim(text), public.subcharge_result(text, uuid, text, text, text, text) TO anon, authenticated;

-- Wakes the runner only when something is due (same server key and header as the fee runner)
CREATE OR REPLACE FUNCTION billing.kick_charges()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, public AS $$
DECLARE
  k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM billing.subscriptions s
    JOIN billing.saved_cards c ON c.tenant_id = s.tenant_id AND c.customer_id = s.customer_id AND c.revoked_at IS NULL
    JOIN billing.subscription_invoices si ON si.subscription_id = s.id
    JOIN accounting.invoices i ON i.id = si.invoice_id
    WHERE s.autopay AND s.status IN ('trial', 'active', 'past_due') AND i.status IN ('sent', 'partial')) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/billing/charge-subscriptions',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000);
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION billing.kick_charges() FROM PUBLIC, anon, authenticated;

-- ---------- Staff ----------

CREATE OR REPLACE FUNCTION billing.autopay_info(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, public AS $$
DECLARE
  sub billing.subscriptions;
  card billing.saved_cards;
  gw RECORD;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  SELECT * INTO card FROM billing.saved_cards WHERE tenant_id = p_tenant AND customer_id = sub.customer_id AND revoked_at IS NULL;
  SELECT c.provider, c.mode INTO gw FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active AND c.secret_id IS NOT NULL;
  RETURN jsonb_build_object(
    'autopay', sub.autopay,
    'gateway', CASE WHEN gw.provider IS NOT NULL THEN coalesce(scheduler.card_saver_name(gw.provider), gw.provider) END,
    'gateway_mode', gw.mode,
    'gateway_can_save', scheduler.card_saver_ok(gw.provider),
    'card', billing.card_json(card),
    'card_usable', coalesce(card.provider = gw.provider AND card.mode = gw.mode, false),
    'portal_token', sub.portal_token,
    -- without it a successful charge is held for review instead of paying the invoice (accounting.pay_checkout_paid)
    'books_account_set', EXISTS (SELECT 1 FROM accounting.settings st WHERE st.tenant_id = p_tenant AND st.online_payment_account_id IS NOT NULL),
    'charges', coalesce((SELECT jsonb_agg(jsonb_build_object('at', x.created_at, 'amount', x.amount, 'currency', x.currency, 'status', x.status,
        'detail', x.detail, 'invoice_number', i.invoice_number, 'try', x.try_no) ORDER BY x.created_at DESC)
      FROM (SELECT * FROM billing.charges WHERE subscription_id = p_sub ORDER BY created_at DESC LIMIT 10) x
      JOIN accounting.invoices i ON i.id = x.invoice_id), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION billing.set_autopay(p_tenant uuid, p_sub uuid, p_on boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, public AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.subscriptions SET autopay = coalesce(p_on, true) WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  RETURN billing.autopay_info(p_tenant, p_sub);
END;
$$;

CREATE OR REPLACE FUNCTION billing.remove_card(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, public AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.saved_cards c SET revoked_at = now(), revoked_by = auth.uid()
    FROM billing.subscriptions s WHERE s.id = p_sub AND s.tenant_id = p_tenant
      AND c.tenant_id = s.tenant_id AND c.customer_id = s.customer_id AND c.revoked_at IS NULL;
  RETURN billing.autopay_info(p_tenant, p_sub);
END;
$$;

REVOKE ALL ON FUNCTION billing.autopay_info(uuid, uuid), billing.set_autopay(uuid, uuid, boolean), billing.remove_card(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.autopay_info(uuid, uuid), billing.set_autopay(uuid, uuid, boolean), billing.remove_card(uuid, uuid) TO authenticated;

-- The app server calls the subcard_/subcharge_ functions with the payments service key (migrations 3212, 3213)
UPDATE sysadmin.server_keys SET scopes = scopes || ARRAY['public.subcard_', 'public.subcharge_']
  WHERE name = 'payments' AND NOT ('public.subcharge_' = ANY (scopes));

-- Hourly, 30 minutes after the daily billing run makes the day's invoices
SELECT cron.unschedule('subscription-autopay') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'subscription-autopay');
SELECT cron.schedule('subscription-autopay', '15 * * * *', 'SELECT billing.kick_charges()');

COMMIT;
