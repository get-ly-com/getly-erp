-- 6971: the rest of the Stripe Billing gaps, on each company's own gateway
--   1. Tiered usage pricing (volume or graduated) on usage add-ons
--   2. Plan-change invoices are charged to the saved card straight away
--   3. Account credit: staff add credit, and credit notes on subscription invoices
--   4. Gateway events: disputes and refunds on subscription charges (Stripe, checked against the company's own key)
--   5. Pricing table: a public page where a customer picks a plan and signs up
--   6. Failed-payment recovery report
BEGIN;

-- ---------------------------------------------------------------- 1. tiered usage
ALTER TABLE billing.addons
  ADD COLUMN IF NOT EXISTS tier_mode TEXT NOT NULL DEFAULT 'flat',
  ADD COLUMN IF NOT EXISTS tiers JSONB NOT NULL DEFAULT '{}'::jsonb;
DO $$ BEGIN
  ALTER TABLE billing.addons ADD CONSTRAINT addons_tier_mode_ok CHECK (tier_mode IN ('flat', 'volume', 'graduated'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- tiers: {"USD": [{"up_to": 100, "unit_price": 0.10}, {"up_to": null, "unit_price": 0.05}]}
-- volume: every unit at the price of the tier the total lands in. graduated: each tier's units at that tier's price.
CREATE OR REPLACE FUNCTION billing.usage_charge(p_addon billing.addons, p_currency text, p_qty numeric)
RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  t JSONB;
  lower_bound NUMERIC := 0;
  upper_bound NUMERIC;
  total NUMERIC := 0;
BEGIN
  IF coalesce(p_qty, 0) <= 0 THEN RETURN 0; END IF;
  IF p_addon.tier_mode = 'flat' THEN
    RETURN round(p_qty * (p_addon.prices->>p_currency)::numeric, 2);
  END IF;
  FOR t IN SELECT x FROM jsonb_array_elements(p_addon.tiers->p_currency) x LOOP
    upper_bound := nullif(t->>'up_to', '')::numeric;
    IF p_addon.tier_mode = 'volume' THEN
      IF upper_bound IS NULL OR p_qty <= upper_bound THEN
        RETURN round(p_qty * (t->>'unit_price')::numeric, 2);
      END IF;
    ELSE
      total := total + greatest(least(p_qty, coalesce(upper_bound, p_qty)) - lower_bound, 0) * (t->>'unit_price')::numeric;
      EXIT WHEN upper_bound IS NULL OR p_qty <= upper_bound;
      lower_bound := upper_bound;
    END IF;
  END LOOP;
  RETURN round(total, 2);
END;
$$;

CREATE OR REPLACE FUNCTION billing.save_addon_tiers(p_tenant uuid, p_addon uuid, p_mode text, p_tiers jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cur TEXT;
  t JSONB;
  prev NUMERIC;
  n INT;
  i INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.addons WHERE id = p_addon AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Add-on not found'; END IF;
  IF p_mode NOT IN ('flat', 'volume', 'graduated') THEN RAISE EXCEPTION 'Choose flat, volume or graduated pricing'; END IF;
  IF p_mode <> 'flat' THEN
    IF jsonb_typeof(p_tiers) <> 'object' OR p_tiers = '{}'::jsonb THEN RAISE EXCEPTION 'Add at least one price tier'; END IF;
    FOR cur IN SELECT jsonb_object_keys(p_tiers) LOOP
      IF cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use three-letter currency codes'; END IF;
      n := jsonb_array_length(p_tiers->cur);
      IF n < 1 OR n > 20 THEN RAISE EXCEPTION 'Use 1 to 20 tiers for %', cur; END IF;
      prev := 0;
      FOR i IN 0 .. n - 1 LOOP
        t := p_tiers->cur->i;
        IF coalesce(t->>'unit_price', '') !~ '^\d+(\.\d+)?$' THEN RAISE EXCEPTION 'Each tier needs a price of zero or more'; END IF;
        IF i = n - 1 THEN
          IF nullif(t->>'up_to', '') IS NOT NULL THEN RAISE EXCEPTION 'The last tier must have no upper limit'; END IF;
        ELSE
          IF coalesce(t->>'up_to', '') !~ '^\d+(\.\d+)?$' OR (t->>'up_to')::numeric <= prev THEN
            RAISE EXCEPTION 'Each tier must end higher than the one before';
          END IF;
          prev := (t->>'up_to')::numeric;
        END IF;
      END LOOP;
    END LOOP;
  END IF;
  UPDATE billing.addons SET tier_mode = p_mode, tiers = CASE WHEN p_mode = 'flat' THEN '{}'::jsonb ELSE p_tiers END
    WHERE id = p_addon AND tenant_id = p_tenant;
  RETURN jsonb_build_object('tier_mode', p_mode, 'tiers', CASE WHEN p_mode = 'flat' THEN '{}'::jsonb ELSE p_tiers END);
END;
$$;

CREATE OR REPLACE FUNCTION billing.addon_tiers_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'plan', p.name, 'unit_label', a.unit_label,
      'prices', a.prices, 'tier_mode', a.tier_mode, 'tiers', a.tiers) ORDER BY p.name, a.name)
    FROM billing.addons a JOIN billing.plans p ON p.id = a.plan_id WHERE a.tenant_id = p_tenant AND a.is_active), '[]'::jsonb);
END;
$$;

-- run_due: price usage through usage_charge. Patched from the live definition so nothing else in it changes.
DO $patch$
DECLARE
  src TEXT := pg_get_functiondef('billing.run_due(uuid, date, boolean)'::regprocedure);
  old_part TEXT := $o$'quantity', u.total, 'unit_price', (a.prices->>sub.currency)::numeric, 'tax_rate_id', p.tax_rate_id)), '[]')$o$;
  new_part TEXT := $n$'quantity', CASE WHEN a.tier_mode = 'flat' THEN u.total ELSE 1 END, 'unit_price', CASE WHEN a.tier_mode = 'flat' THEN (a.prices->>sub.currency)::numeric ELSE billing.usage_charge(a, sub.currency, u.total) END, 'tax_rate_id', p.tax_rate_id)), '[]')$n$;
  old_where TEXT := $o$WHERE a.prices ? sub.currency;$o$;
  new_where TEXT := $n$WHERE (a.tier_mode = 'flat' AND a.prices ? sub.currency) OR (a.tier_mode <> 'flat' AND a.tiers ? sub.currency);$n$;
BEGIN
  IF position(old_part IN src) = 0 OR position(old_where IN src) = 0 THEN
    RAISE EXCEPTION 'billing.run_due changed since 6971 was written; update the patch';
  END IF;
  EXECUTE replace(replace(src, old_part, new_part), old_where, new_where);
END;
$patch$;

-- ---------------------------------------------------------------- 2. charge plan changes now
CREATE OR REPLACE FUNCTION billing.kick_on_proration()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.kind = 'proration' AND NEW.invoice_id IS NOT NULL THEN
    BEGIN
      PERFORM billing.kick_charges();
    EXCEPTION WHEN OTHERS THEN NULL;  -- the hourly run still picks it up
    END;
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION billing.kick_on_proration() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS subscription_invoices_kick ON billing.subscription_invoices;
CREATE TRIGGER subscription_invoices_kick AFTER INSERT OR UPDATE OF invoice_id ON billing.subscription_invoices
  FOR EACH ROW EXECUTE FUNCTION billing.kick_on_proration();

-- ---------------------------------------------------------------- 3. credit
CREATE TABLE IF NOT EXISTS billing.credit_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('added', 'removed', 'credit_note')),
  amount NUMERIC(14,2) NOT NULL,
  reason TEXT,
  invoice_id UUID,
  credit_note_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS billing_credit_entries_sub ON billing.credit_entries (subscription_id, created_at DESC);
ALTER TABLE billing.credit_entries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.credit_entries FROM anon, authenticated;

CREATE OR REPLACE FUNCTION billing.adjust_credit(p_tenant uuid, p_sub uuid, p_amount numeric, p_reason text)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  amt NUMERIC := round(p_amount, 2);
  bal NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(amt, 0) = 0 OR abs(amt) > 1000000 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF coalesce(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Say why'; END IF;
  UPDATE billing.subscriptions SET credit_balance = credit_balance + amt
    WHERE id = p_sub AND tenant_id = p_tenant RETURNING credit_balance INTO bal;
  IF bal IS NULL THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  IF bal < 0 THEN RAISE EXCEPTION 'That would take the credit below zero'; END IF;
  INSERT INTO billing.credit_entries (tenant_id, subscription_id, kind, amount, reason, created_by)
    VALUES (p_tenant, p_sub, CASE WHEN amt > 0 THEN 'added' ELSE 'removed' END, amt, left(p_reason, 500), auth.uid());
  PERFORM billing.log_event(p_sub, CASE WHEN amt > 0 THEN 'credit_added' ELSE 'credit_removed' END,
    jsonb_build_object('amount', amt, 'reason', left(p_reason, 500), 'balance', bal), 'team', now());
  RETURN bal;
END;
$$;

CREATE OR REPLACE FUNCTION billing.sub_credit_note(p_tenant uuid, p_sub uuid, p_invoice uuid, p_amount numeric, p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  note UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM billing.subscription_invoices WHERE subscription_id = p_sub AND invoice_id = p_invoice AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That invoice is not on this subscription';
  END IF;
  IF coalesce(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'Say why'; END IF;
  note := accounting.create_credit_note(p_tenant, p_invoice, current_date, p_amount, p_reason);
  INSERT INTO billing.credit_entries (tenant_id, subscription_id, kind, amount, reason, invoice_id, credit_note_id, created_by)
    VALUES (p_tenant, p_sub, 'credit_note', round(p_amount, 2), left(p_reason, 500), p_invoice, note, auth.uid());
  PERFORM billing.log_event(p_sub, 'credit_note', jsonb_build_object('amount', round(p_amount, 2), 'reason', left(p_reason, 500),
    'invoice_id', p_invoice, 'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = p_invoice)), 'team', now());
  RETURN note;
END;
$$;

CREATE OR REPLACE FUNCTION billing.credit_info(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  RETURN jsonb_build_object(
    'balance', sub.credit_balance, 'currency', sub.currency,
    'open_invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number,
        'owed', i.amount - i.amount_paid - i.amount_credited) ORDER BY i.invoice_date DESC)
      FROM billing.subscription_invoices si JOIN accounting.invoices i ON i.id = si.invoice_id
      WHERE si.subscription_id = p_sub AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0), '[]'::jsonb),
    'history', coalesce((SELECT jsonb_agg(h ORDER BY h->>'at' DESC) FROM (
        SELECT jsonb_build_object('at', e.created_at, 'kind', e.kind, 'amount', e.amount, 'reason', e.reason,
          'invoice_number', i.invoice_number) h
        FROM billing.credit_entries e LEFT JOIN accounting.invoices i ON i.id = e.invoice_id WHERE e.subscription_id = p_sub
        UNION ALL
        SELECT jsonb_build_object('at', ev.at, 'kind', 'used', 'amount', -(ev.detail->>'credit_used')::numeric,
          'reason', 'Used on invoice', 'invoice_number', ev.detail->>'invoice_number')
        FROM billing.events ev WHERE ev.subscription_id = p_sub AND ev.kind = 'invoiced' AND coalesce((ev.detail->>'credit_used')::numeric, 0) > 0
        UNION ALL
        SELECT jsonb_build_object('at', ev.at, 'kind', 'plan_change', 'amount', -(ev.detail->>'net')::numeric,
          'reason', 'Unused time from a cheaper plan change', 'invoice_number', NULL)
        FROM billing.events ev WHERE ev.subscription_id = p_sub AND ev.kind IN ('downgraded', 'changed', 'upgraded')
          AND coalesce((ev.detail->>'net')::numeric, 0) < 0
      ) x(h)), '[]'::jsonb));
END;
$$;

-- ---------------------------------------------------------------- 4. gateway events
CREATE TABLE IF NOT EXISTS billing.gateway_hooks (
  tenant_id UUID PRIMARY KEY,
  token TEXT NOT NULL UNIQUE,
  last_event_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS billing.charge_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  charge_id UUID REFERENCES billing.charges(id) ON DELETE SET NULL,
  subscription_id UUID,
  invoice_id UUID,
  provider_event TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('dispute_opened', 'dispute_won', 'dispute_lost', 'refunded')),
  amount NUMERIC(14,2),
  currency TEXT,
  reason TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider_event)
);
ALTER TABLE billing.charges
  ADD COLUMN IF NOT EXISTS dispute_status TEXT,
  ADD COLUMN IF NOT EXISTS refunded_amount NUMERIC(14,2) NOT NULL DEFAULT 0;
ALTER TABLE billing.gateway_hooks ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.charge_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.gateway_hooks, billing.charge_events FROM anon, authenticated;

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
  RETURN jsonb_build_object('token', h.token, 'last_event_at', h.last_event_at, 'provider', gw.provider,
    'supported', coalesce(gw.provider = 'stripe', false),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('at', e.created_at, 'kind', e.kind, 'amount', e.amount, 'currency', e.currency,
        'reason', e.reason, 'subscription', 'SUB-' || lpad(s.number::text, 4, '0'), 'subscription_id', s.id, 'invoice_number', i.invoice_number)
        ORDER BY e.created_at DESC)
      FROM (SELECT * FROM billing.charge_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) e
      LEFT JOIN billing.subscriptions s ON s.id = e.subscription_id LEFT JOIN accounting.invoices i ON i.id = e.invoice_id), '[]'::jsonb));
END;
$$;

-- Server side (payments key). The route fetches the event back from the gateway with the company's own key before calling this.
CREATE OR REPLACE FUNCTION public.subhook_tenant(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  t UUID;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_token, '') !~ '^[0-9a-f]{48}$' THEN RETURN NULL; END IF;
  SELECT tenant_id INTO t FROM billing.gateway_hooks WHERE token = p_token;
  IF t IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('tenant_id', t, 'gateway', scheduler.gateway_of(t));
END;
$$;

CREATE OR REPLACE FUNCTION public.subhook_event(p_key text, p_tenant uuid, p_event text, p_kind text, p_ref text,
  p_amount numeric, p_currency text, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  ch billing.charges;
  ev UUID;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_kind NOT IN ('dispute_opened', 'dispute_won', 'dispute_lost', 'refunded') THEN RAISE EXCEPTION 'Unknown event kind'; END IF;
  UPDATE billing.gateway_hooks SET last_event_at = now() WHERE tenant_id = p_tenant;
  SELECT * INTO ch FROM billing.charges WHERE tenant_id = p_tenant AND ref = p_ref AND status = 'charged' ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('matched', false); END IF;
  INSERT INTO billing.charge_events (tenant_id, charge_id, subscription_id, invoice_id, provider_event, kind, amount, currency, reason)
    VALUES (p_tenant, ch.id, ch.subscription_id, ch.invoice_id, left(p_event, 200), p_kind, round(p_amount, 2), upper(left(p_currency, 3)), left(p_reason, 300))
    ON CONFLICT (tenant_id, provider_event) DO NOTHING RETURNING id INTO ev;
  IF ev IS NULL THEN RETURN jsonb_build_object('matched', true, 'duplicate', true); END IF;
  IF p_kind = 'refunded' THEN
    UPDATE billing.charges SET refunded_amount = greatest(refunded_amount, round(p_amount, 2)) WHERE id = ch.id;
  ELSE
    UPDATE billing.charges SET dispute_status = replace(p_kind, 'dispute_', '') WHERE id = ch.id;
  END IF;
  PERFORM billing.log_event(ch.subscription_id, 'card_' || p_kind, jsonb_build_object('amount', round(p_amount, 2), 'currency', upper(left(p_currency, 3)),
    'reason', left(p_reason, 300), 'invoice_id', ch.invoice_id,
    'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = ch.invoice_id)), 'billing', now());
  RETURN jsonb_build_object('matched', true, 'duplicate', false);
END;
$$;

-- ---------------------------------------------------------------- 5. pricing table
CREATE TABLE IF NOT EXISTS billing.pricing_tables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL UNIQUE,
  token TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL DEFAULT 'Choose your plan',
  intro TEXT,
  currency TEXT NOT NULL,
  plan_ids UUID[] NOT NULL DEFAULT '{}',
  is_active BOOLEAN NOT NULL DEFAULT false,
  signups INT NOT NULL DEFAULT 0,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE billing.pricing_tables ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.pricing_tables FROM anon, authenticated;

CREATE OR REPLACE FUNCTION billing.pricing_plans(p_tenant uuid, p_currency text, p_ids uuid[])
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'description', p.description,
      'interval_unit', p.interval_unit, 'interval_count', p.interval_count, 'trial_days', p.trial_days,
      'price', pp.price, 'setup_fee', pp.setup_fee) ORDER BY pp.price, p.name), '[]'::jsonb)
  FROM billing.plans p JOIN billing.plan_prices pp ON pp.plan_id = p.id AND pp.currency = p_currency
  WHERE p.tenant_id = p_tenant AND p.is_active AND p.id = ANY (p_ids);
$$;
REVOKE ALL ON FUNCTION billing.pricing_plans(uuid, text, uuid[]) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.pricing_table_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pt billing.pricing_tables;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO pt FROM billing.pricing_tables WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'table', CASE WHEN pt.id IS NULL THEN NULL ELSE jsonb_build_object('token', pt.token, 'title', pt.title, 'intro', pt.intro,
      'currency', pt.currency, 'plan_ids', to_jsonb(pt.plan_ids), 'is_active', pt.is_active, 'signups', pt.signups) END,
    'base_currency', accounting.base_currency(p_tenant),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name,
        'prices', (SELECT jsonb_object_agg(pp.currency, pp.price) FROM billing.plan_prices pp WHERE pp.plan_id = p.id)) ORDER BY p.name)
      FROM billing.plans p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::jsonb),
    'gateway_ok', EXISTS (SELECT 1 FROM commerce.card_connectors c WHERE c.tenant_id = p_tenant AND c.is_active AND c.secret_id IS NOT NULL
      AND scheduler.card_saver_ok(c.provider)));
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
  INSERT INTO billing.pricing_tables (tenant_id, token, title, intro, currency, plan_ids, is_active, updated_by)
    VALUES (p_tenant, encode(extensions.gen_random_bytes(16), 'hex'),
      left(coalesce(nullif(btrim(p_data->>'title'), ''), 'Choose your plan'), 120), left(nullif(btrim(p_data->>'intro'), ''), 600),
      cur, ids, coalesce((p_data->>'is_active')::boolean, false), auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET title = EXCLUDED.title, intro = EXCLUDED.intro, currency = EXCLUDED.currency,
      plan_ids = EXCLUDED.plan_ids, is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN billing.pricing_table_get(p_tenant);
END;
$$;

-- Public page (anon): what to show
CREATE OR REPLACE FUNCTION public.subprice_info(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  pt billing.pricing_tables;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO pt FROM billing.pricing_tables WHERE token = p_token AND is_active;
  IF NOT FOUND OR public.is_test_company(pt.tenant_id) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('company', (SELECT t.name FROM public.tenants t WHERE t.id = pt.tenant_id),
    'title', pt.title, 'intro', pt.intro, 'currency', pt.currency,
    'plans', billing.pricing_plans(pt.tenant_id, pt.currency, pt.plan_ids));
END;
$$;
REVOKE ALL ON FUNCTION public.subprice_info(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subprice_info(text) TO anon, authenticated;

-- Server side (payments key): customer signs up. Card is saved next on the existing /billing/<portal token> page.
CREATE OR REPLACE FUNCTION public.subprice_signup(p_key text, p_token text, p_plan uuid, p_name text, p_email text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = billing, pg_temp AS $$
DECLARE
  pt billing.pricing_tables;
  pl billing.plans;
  price billing.plan_prices;
  cust UUID;
  em TEXT := lower(btrim(coalesce(p_email, '')));
  nm TEXT := btrim(coalesce(p_name, ''));
  next_number INT;
  new_id UUID;
  tok TEXT := encode(extensions.gen_random_bytes(32), 'hex');
  trial INT;
  starts DATE := current_date;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO pt FROM billing.pricing_tables WHERE token = p_token AND is_active;
  IF NOT FOUND OR public.is_test_company(pt.tenant_id) THEN RAISE EXCEPTION 'This pricing page is not available'; END IF;
  IF NOT (p_plan = ANY (pt.plan_ids)) THEN RAISE EXCEPTION 'Choose a plan'; END IF;
  SELECT * INTO pl FROM billing.plans WHERE id = p_plan AND tenant_id = pt.tenant_id AND is_active;
  SELECT * INTO price FROM billing.plan_prices WHERE plan_id = p_plan AND currency = pt.currency;
  IF pl.id IS NULL OR price.id IS NULL THEN RAISE EXCEPTION 'That plan is no longer available'; END IF;
  IF length(nm) < 2 OR length(nm) > 120 THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(em) > 200 THEN RAISE EXCEPTION 'Enter a valid email'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(pt.tenant_id::text, 5601));
  -- one sign-up per email per plan per day, so a double click doesn't make two subscriptions
  SELECT s.portal_token INTO tok FROM billing.subscriptions s
    JOIN accounting.customers c ON c.id = s.customer_id
    JOIN billing.subscription_lines l ON l.subscription_id = s.id AND l.plan_id = p_plan
    WHERE s.tenant_id = pt.tenant_id AND lower(c.email) = em AND s.status IN ('trial', 'active', 'past_due')
      AND s.created_at > now() - interval '1 day' AND s.created_by IS NULL
    LIMIT 1;
  -- never hand back the earlier sign-up's private page: anyone who knew the email could open it
  IF tok IS NOT NULL THEN RAISE EXCEPTION 'This email already signed up for that plan today. Use the page from your first sign-up, or contact the company'; END IF;
  tok := encode(extensions.gen_random_bytes(32), 'hex');

  SELECT id INTO cust FROM accounting.customers WHERE tenant_id = pt.tenant_id AND lower(email) = em AND is_active ORDER BY created_at LIMIT 1;
  IF cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email) VALUES (pt.tenant_id, nm, em) RETURNING id INTO cust;
  END IF;

  trial := coalesce(pl.trial_days, 0);
  SELECT coalesce(max(number), 0) + 1 INTO next_number FROM billing.subscriptions WHERE tenant_id = pt.tenant_id;
  INSERT INTO billing.subscriptions (tenant_id, number, customer_id, currency, interval_unit, interval_count, status,
      start_date, trial_end, billing_day, next_billing_date, auto_renew, pay_link, due_days, notes, portal_token, autopay)
    VALUES (pt.tenant_id, next_number, cust, pt.currency, pl.interval_unit, pl.interval_count,
      CASE WHEN trial > 0 THEN 'trial' ELSE 'active' END, starts, CASE WHEN trial > 0 THEN starts + trial END,
      extract(day FROM starts + trial)::int, starts + trial, true, 'online', (billing.settings_for(pt.tenant_id)).due_days,
      'Signed up on the pricing page', tok, true)
    RETURNING id INTO new_id;
  INSERT INTO billing.subscription_lines (tenant_id, subscription_id, plan_id, quantity, unit_price, setup_fee)
    VALUES (pt.tenant_id, new_id, p_plan, 1, price.price, price.setup_fee);
  UPDATE billing.pricing_tables SET signups = signups + 1 WHERE id = pt.id;
  PERFORM billing.log_event(new_id, CASE WHEN trial > 0 THEN 'trial_started' ELSE 'created' END,
    jsonb_build_object('source', 'pricing_page', 'plan', pl.name, 'trial_days', trial), 'customer', now());
  RETURN jsonb_build_object('portal_token', tok, 'existing', false);
END;
$$;

REVOKE ALL ON FUNCTION public.subhook_tenant(text, text), public.subhook_event(text, uuid, text, text, text, numeric, text, text),
  public.subprice_signup(text, text, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.subhook_tenant(text, text), public.subhook_event(text, uuid, text, text, text, numeric, text, text),
  public.subprice_signup(text, text, uuid, text, text) TO anon, authenticated;

-- ---------------------------------------------------------------- 6. recovery report
CREATE OR REPLACE FUNCTION billing.recovery_report(p_tenant uuid, p_months int)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  since DATE := (date_trunc('month', current_date) - make_interval(months => least(greatest(coalesce(p_months, 6), 1), 24) - 1))::date;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  RETURN (
    WITH failed AS (
      SELECT a.invoice_id, min(a.attempted_at) first_fail,
        (array_agg(a.decline_code ORDER BY a.attempted_at))[1] code, count(*) tries
      FROM billing.payment_attempts a
      WHERE a.tenant_id = p_tenant AND a.outcome = 'failed' AND a.attempted_at >= since
      GROUP BY a.invoice_id
    ), f AS (
      SELECT f.*, i.amount, i.currency, i.status,
        billing.to_base(p_tenant, i.currency, i.amount) base_amount,
        (i.status = 'paid') recovered,
        EXISTS (SELECT 1 FROM billing.charges c WHERE c.invoice_id = f.invoice_id AND c.status = 'charged') by_card,
        (SELECT max(paid_at) FROM accounting.online_payments op WHERE op.invoice_id = f.invoice_id AND op.status = 'paid') paid_at
      FROM failed f JOIN accounting.invoices i ON i.id = f.invoice_id
    )
    SELECT jsonb_build_object(
      'since', since, 'currency', accounting.base_currency(p_tenant),
      'failed_count', count(*), 'failed_amount', coalesce(sum(base_amount), 0),
      'recovered_count', count(*) FILTER (WHERE recovered),
      'recovered_amount', coalesce(sum(base_amount) FILTER (WHERE recovered), 0),
      'recovered_by_card', count(*) FILTER (WHERE recovered AND by_card),
      'still_open_amount', coalesce(sum(base_amount) FILTER (WHERE status IN ('sent', 'partial')), 0),
      'lost_amount', coalesce(sum(base_amount) FILTER (WHERE status NOT IN ('paid', 'sent', 'partial')), 0),
      'recovery_rate', CASE WHEN count(*) > 0 THEN round(100.0 * count(*) FILTER (WHERE recovered) / count(*), 1) END,
      'by_month', coalesce((SELECT jsonb_agg(m ORDER BY m->>'month') FROM (
          SELECT jsonb_build_object('month', to_char(date_trunc('month', first_fail), 'YYYY-MM'), 'failed', count(*),
            'recovered', count(*) FILTER (WHERE recovered), 'failed_amount', sum(base_amount),
            'recovered_amount', coalesce(sum(base_amount) FILTER (WHERE recovered), 0)) m
          FROM f GROUP BY date_trunc('month', first_fail)) x), '[]'::jsonb),
      'by_reason', coalesce((SELECT jsonb_agg(r ORDER BY (r->>'failed')::int DESC) FROM (
          SELECT jsonb_build_object('code', coalesce(code, 'other'), 'failed', count(*), 'recovered', count(*) FILTER (WHERE recovered),
            'avg_tries', round(avg(tries), 1)) r
          FROM f GROUP BY coalesce(code, 'other')) y), '[]'::jsonb),
      'disputes', (SELECT jsonb_build_object('open', count(*) FILTER (WHERE kind = 'dispute_opened'),
          'won', count(*) FILTER (WHERE kind = 'dispute_won'), 'lost', count(*) FILTER (WHERE kind = 'dispute_lost'),
          'refunded', coalesce(sum(amount) FILTER (WHERE kind = 'refunded'), 0))
        FROM billing.charge_events WHERE tenant_id = p_tenant AND created_at >= since),
      'card_charges', (SELECT jsonb_build_object('charged', count(*) FILTER (WHERE status = 'charged'),
          'declined', count(*) FILTER (WHERE status IN ('needs_customer', 'failed')))
        FROM billing.charges WHERE tenant_id = p_tenant AND created_at >= since))
    FROM f);
END;
$$;

REVOKE ALL ON FUNCTION billing.usage_charge(billing.addons, text, numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION billing.save_addon_tiers(uuid, uuid, text, jsonb), billing.addon_tiers_list(uuid),
  billing.adjust_credit(uuid, uuid, numeric, text), billing.sub_credit_note(uuid, uuid, uuid, numeric, text), billing.credit_info(uuid, uuid),
  billing.gateway_hook_info(uuid, boolean), billing.pricing_table_get(uuid), billing.pricing_table_save(uuid, jsonb),
  billing.recovery_report(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.save_addon_tiers(uuid, uuid, text, jsonb), billing.addon_tiers_list(uuid),
  billing.adjust_credit(uuid, uuid, numeric, text), billing.sub_credit_note(uuid, uuid, uuid, numeric, text), billing.credit_info(uuid, uuid),
  billing.gateway_hook_info(uuid, boolean), billing.pricing_table_get(uuid), billing.pricing_table_save(uuid, jsonb),
  billing.recovery_report(uuid, int) TO authenticated;

UPDATE sysadmin.server_keys SET scopes = scopes || ARRAY['public.subhook_', 'public.subprice_']
  WHERE name = 'payments' AND NOT ('public.subhook_' = ANY (scopes));

COMMIT;
