-- 6973: the third round of Stripe Billing gaps for subscriptions, on each company's OWN payment gateway.
--  A. Usage reported by the company's own app with an ErpJoy API key (write scope), safe to retry with a request id
--  B. Prepaid units: a customer buys a block of usage up front; new usage uses it up before anything is billed
--  C. Early usage bills no longer restart tiered prices: the regular bill continues from the tier already reached
--  D. Quote to subscription: plans attached to a CRM quote start a subscription when the quote is accepted and invoiced
--  E. Customer self-service on the subscription page: billing details, bills to view and print, pause and resume
--  F. Subscription events to the company's own webhooks (created, updated, paused, resumed, cancelled, invoiced, payment failed)
--  G. Setup check for the Subscriptions overview: the bank account card payments go into, the gateway webhook
BEGIN;

-- ============ B + C. columns on usage, prepaid balances ============
ALTER TABLE billing.usage
  ADD COLUMN IF NOT EXISTS early_period DATE,                     -- billed early within the period that ends on this date
  ADD COLUMN IF NOT EXISTS prepaid_qty NUMERIC NOT NULL DEFAULT 0, -- part of this usage paid for by prepaid units
  ADD COLUMN IF NOT EXISTS external_id TEXT;                       -- the company app's own request id, for safe retries
CREATE UNIQUE INDEX IF NOT EXISTS usage_external_id_key ON billing.usage (subscription_id, external_id) WHERE external_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS billing.prepaid_balances (
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  addon_id UUID NOT NULL REFERENCES billing.addons(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  units_left NUMERIC NOT NULL DEFAULT 0 CHECK (units_left >= 0),
  units_bought NUMERIC NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (subscription_id, addon_id)
);
ALTER TABLE billing.prepaid_balances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.prepaid_balances FROM PUBLIC, anon, authenticated;

-- What usage costs on a bill. Tiered add-ons continue from what was already billed early in the same period.
CREATE OR REPLACE FUNCTION billing.usage_price(p_addon billing.addons, p_currency text, p_sub uuid, p_period_end date, p_qty numeric)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE prior NUMERIC;
BEGIN
  IF p_addon.tier_mode = 'flat' THEN RETURN billing.usage_charge(p_addon, p_currency, p_qty); END IF;
  SELECT coalesce(sum(quantity - prepaid_qty), 0) INTO prior FROM billing.usage
    WHERE subscription_id = p_sub AND addon_id = p_addon.id AND early_period = p_period_end AND invoice_id IS NOT NULL;
  -- never below zero: a volume price that drops after an early bill does not turn into a refund line
  RETURN greatest(billing.usage_charge(p_addon, p_currency, prior + p_qty) - billing.usage_charge(p_addon, p_currency, prior), 0);
END;
$$;

CREATE OR REPLACE FUNCTION billing.usage_unbilled(p_sub uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(billing.usage_price(a, s.currency, s.id, s.next_billing_date, u.total)), 0)
  FROM billing.subscriptions s
  JOIN (SELECT addon_id, sum(quantity - prepaid_qty) total FROM billing.usage WHERE subscription_id = p_sub AND invoice_id IS NULL GROUP BY addon_id) u ON true
  JOIN billing.addons a ON a.id = u.addon_id
  WHERE s.id = p_sub AND u.total > 0 AND ((a.tier_mode = 'flat' AND a.prices ? s.currency) OR (a.tier_mode <> 'flat' AND a.tiers ? s.currency));
$$;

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
      'unit_price', CASE WHEN a.tier_mode = 'flat' THEN (a.prices->>sub.currency)::numeric
                         ELSE billing.usage_price(a, sub.currency, sub.id, sub.next_billing_date, u.total) END,
      'tax_rate_id', p.tax_rate_id)), '[]')
    INTO lines
    FROM (SELECT addon_id, sum(quantity - prepaid_qty) total FROM billing.usage WHERE subscription_id = sub.id AND invoice_id IS NULL GROUP BY addon_id) u
    JOIN billing.addons a ON a.id = u.addon_id JOIN billing.plans p ON p.id = a.plan_id
    WHERE u.total > 0 AND ((a.tier_mode = 'flat' AND a.prices ? sub.currency) OR (a.tier_mode <> 'flat' AND a.tiers ? sub.currency));
  IF jsonb_array_length(lines) = 0 THEN RETURN NULL; END IF;
  INSERT INTO billing.subscription_invoices (tenant_id, subscription_id, kind, period_key, period_start, period_end)
    VALUES (sub.tenant_id, sub.id, 'usage', 'usage-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'), sub.current_period_start, sub.next_billing_date)
    RETURNING id INTO slot;
  invoice := accounting.issue_invoice_from_lines(sub.tenant_id, sub.customer_id, current_date, current_date + sub.due_days, sub.currency,
    NULL, NULL, lines, format('Subscription SUB-%s usage', lpad(sub.number::text, 4, '0')), true);
  UPDATE billing.usage SET invoice_id = invoice, early_period = sub.next_billing_date WHERE subscription_id = sub.id AND invoice_id IS NULL;
  UPDATE billing.subscription_invoices SET invoice_id = invoice WHERE id = slot;
  IF sub.pay_link = 'online' THEN PERFORM billing.attach_link(sub.tenant_id, invoice); END IF;
  PERFORM billing.log_event(sub.id, 'usage_billed', jsonb_build_object('invoice_id', invoice,
    'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = invoice),
    'amount', (SELECT amount FROM accounting.invoices WHERE id = invoice), 'threshold', sub.usage_threshold), 'billing', now());
  RETURN invoice;
END;
$$;

-- The regular billing run: usage after prepaid units, priced from the tier already reached
DO $patch$
DECLARE
  def TEXT := pg_get_functiondef('billing.run_due(uuid,date,boolean)'::regprocedure);
  old_price TEXT := 'billing.usage_charge(a, sub.currency, u.total)';
  old_sum TEXT := 'SELECT addon_id, sum(quantity) AS total FROM billing.usage';
  old_group TEXT := 'GROUP BY addon_id) u';
BEGIN
  IF strpos(def, 'billing.usage_price(') > 0 THEN RETURN; END IF;  -- already patched
  IF strpos(def, old_price) = 0 OR strpos(def, old_sum) = 0 THEN
    RAISE EXCEPTION 'billing.run_due changed: usage lines not found, patch it by hand';
  END IF;
  def := replace(def, old_price, 'billing.usage_price(a, sub.currency, sub.id, sub.next_billing_date, u.total)');
  def := replace(def, old_sum, 'SELECT addon_id, sum(quantity - prepaid_qty) AS total FROM billing.usage');
  def := replace(def, old_group, 'GROUP BY addon_id HAVING sum(quantity - prepaid_qty) > 0) u');
  EXECUTE def;
END
$patch$;

-- New usage takes prepaid units first; deleting unbilled usage gives them back
CREATE OR REPLACE FUNCTION billing.usage_take_prepaid()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE left_now NUMERIC;
BEGIN
  NEW.prepaid_qty := 0;
  IF NEW.quantity <= 0 OR NEW.invoice_id IS NOT NULL THEN RETURN NEW; END IF;
  SELECT units_left INTO left_now FROM billing.prepaid_balances
    WHERE subscription_id = NEW.subscription_id AND addon_id = NEW.addon_id FOR UPDATE;
  IF coalesce(left_now, 0) <= 0 THEN RETURN NEW; END IF;
  NEW.prepaid_qty := least(left_now, NEW.quantity);
  UPDATE billing.prepaid_balances SET units_left = units_left - NEW.prepaid_qty, updated_at = now()
    WHERE subscription_id = NEW.subscription_id AND addon_id = NEW.addon_id;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS usage_take_prepaid ON billing.usage;
CREATE TRIGGER usage_take_prepaid BEFORE INSERT ON billing.usage FOR EACH ROW EXECUTE FUNCTION billing.usage_take_prepaid();

CREATE OR REPLACE FUNCTION billing.usage_give_back_prepaid()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF OLD.invoice_id IS NULL AND OLD.prepaid_qty > 0 THEN
    UPDATE billing.prepaid_balances SET units_left = units_left + OLD.prepaid_qty, updated_at = now()
      WHERE subscription_id = OLD.subscription_id AND addon_id = OLD.addon_id;
  END IF;
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS usage_give_back_prepaid ON billing.usage;
CREATE TRIGGER usage_give_back_prepaid AFTER DELETE ON billing.usage FOR EACH ROW EXECUTE FUNCTION billing.usage_give_back_prepaid();

CREATE OR REPLACE FUNCTION billing.prepaid_list(p_tenant uuid, p_sub uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('addon_id', a.id, 'name', a.name, 'unit_label', a.unit_label,
      'units_left', coalesce(b.units_left, 0), 'units_bought', coalesce(b.units_bought, 0)) ORDER BY a.name)
    FROM billing.addons a JOIN billing.subscription_lines l ON l.plan_id = a.plan_id AND l.subscription_id = sub.id
    LEFT JOIN billing.prepaid_balances b ON b.subscription_id = sub.id AND b.addon_id = a.id
    WHERE a.is_active OR b.units_left > 0), '[]'::jsonb);
END;
$$;

-- Sell a block of units. A price above zero makes an invoice now (with a pay link when the subscription uses them).
CREATE OR REPLACE FUNCTION billing.prepaid_add(p_tenant uuid, p_sub uuid, p_addon uuid, p_units numeric, p_price numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions;
  a billing.addons;
  pl billing.plans;
  invoice UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  IF sub.status NOT IN ('trial', 'active', 'past_due', 'paused') THEN RAISE EXCEPTION 'This subscription has ended'; END IF;
  SELECT a2.* INTO a FROM billing.addons a2 JOIN billing.subscription_lines l ON l.plan_id = a2.plan_id AND l.subscription_id = sub.id
    WHERE a2.id = p_addon AND a2.tenant_id = p_tenant;
  IF a.id IS NULL THEN RAISE EXCEPTION 'That usage add-on is not on this subscription'; END IF;
  IF p_units IS NULL OR p_units <= 0 OR p_units > 1000000000 THEN RAISE EXCEPTION 'Enter how many units, above zero'; END IF;
  IF p_price IS NULL OR p_price < 0 OR p_price > 100000000 THEN RAISE EXCEPTION 'Enter a price of zero or more'; END IF;
  SELECT * INTO pl FROM billing.plans WHERE id = a.plan_id;
  IF p_price > 0 THEN
    invoice := accounting.issue_invoice_from_lines(sub.tenant_id, sub.customer_id, current_date, current_date + sub.due_days, sub.currency, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', format('Prepaid %s: %s %s', a.name, rtrim(to_char(p_units, 'FM999999999990.###'), '.'), a.unit_label),
        'quantity', 1, 'unit_price', round(p_price, 2), 'tax_rate_id', pl.tax_rate_id)),
      format('Subscription SUB-%s prepaid units', lpad(sub.number::text, 4, '0')), true);
    IF sub.pay_link = 'online' THEN PERFORM billing.attach_link(sub.tenant_id, invoice); END IF;
  END IF;
  INSERT INTO billing.prepaid_balances (subscription_id, addon_id, tenant_id, units_left, units_bought)
    VALUES (sub.id, a.id, sub.tenant_id, p_units, p_units)
    ON CONFLICT (subscription_id, addon_id) DO UPDATE
      SET units_left = billing.prepaid_balances.units_left + p_units, units_bought = billing.prepaid_balances.units_bought + p_units, updated_at = now();
  PERFORM billing.log_event(sub.id, 'prepaid_added', jsonb_build_object('addon', a.name, 'units', p_units, 'price', round(p_price, 2),
    'invoice_id', invoice, 'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = invoice)), 'team', now());
  RETURN billing.prepaid_list(p_tenant, p_sub);
END;
$$;

-- ============ A. usage from the company's own app (API key) ============
CREATE OR REPLACE FUNCTION public.sub_api_usage(p_api_key text, p_subscription text, p_addon text, p_quantity numeric,
  p_request_id text DEFAULT NULL, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k integrations.api_keys;
  sub billing.subscriptions;
  a billing.addons;
  ref TEXT := btrim(coalesce(p_subscription, ''));
  req TEXT := nullif(btrim(coalesce(p_request_id, '')), '');
  row_id UUID;
  covered NUMERIC;
  was_there BOOLEAN := false;
BEGIN
  IF coalesce(p_api_key, '') = '' OR length(p_api_key) > 200 THEN RAISE EXCEPTION 'Send your ErpJoy API key' USING ERRCODE = '28000'; END IF;
  SELECT * INTO k FROM integrations.api_keys x WHERE x.key_hash = encode(extensions.digest(p_api_key, 'sha256'), 'hex');
  IF k.id IS NULL OR k.revoked_at IS NOT NULL OR (k.expires_at IS NOT NULL AND k.expires_at < now()) THEN
    RAISE EXCEPTION 'That API key isn''t valid' USING ERRCODE = '28000';
  END IF;
  IF k.scope IS DISTINCT FROM 'write' THEN RAISE EXCEPTION 'This API key can only read. Use a key with write access' USING ERRCODE = '42501'; END IF;
  IF k.resources IS NOT NULL AND cardinality(k.resources) > 0 AND NOT ('subscriptions' = ANY (k.resources)) THEN
    RAISE EXCEPTION 'This API key is not allowed to report subscription usage' USING ERRCODE = '42501';
  END IF;
  IF req IS NOT NULL AND (length(req) > 100 OR req !~ '^[A-Za-z0-9_.:-]+$') THEN RAISE EXCEPTION 'id: up to 100 letters, digits, - _ . or :'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity > 1000000000 THEN RAISE EXCEPTION 'quantity must be above zero'; END IF;

  SELECT * INTO sub FROM billing.subscriptions s WHERE s.tenant_id = k.tenant_id AND (
      (ref ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' AND s.id = ref::uuid)
      OR (ref ~* '^(SUB-)?[0-9]{1,9}$' AND s.number = regexp_replace(ref, '^SUB-', '', 'i')::int));
  IF NOT FOUND THEN RAISE EXCEPTION 'Subscription % not found', left(ref, 40); END IF;

  IF req IS NOT NULL THEN
    SELECT id, prepaid_qty INTO row_id, covered FROM billing.usage WHERE subscription_id = sub.id AND external_id = req;
    IF row_id IS NOT NULL THEN was_there := true; END IF;
  END IF;

  IF NOT was_there THEN
    IF sub.status NOT IN ('trial', 'active', 'past_due') THEN RAISE EXCEPTION 'Subscription SUB-% is %', lpad(sub.number::text, 4, '0'), sub.status; END IF;
    SELECT a2.* INTO a FROM billing.addons a2 JOIN billing.subscription_lines l ON l.plan_id = a2.plan_id AND l.subscription_id = sub.id
      WHERE a2.is_active AND (a2.id::text = btrim(coalesce(p_addon, '')) OR lower(a2.name) = lower(btrim(coalesce(p_addon, ''))))
      ORDER BY a2.name LIMIT 1;
    IF a.id IS NULL THEN RAISE EXCEPTION 'No usage add-on called % on this subscription', left(coalesce(p_addon, ''), 60); END IF;
    INSERT INTO billing.usage (tenant_id, subscription_id, addon_id, quantity, note, external_id)
      VALUES (sub.tenant_id, sub.id, a.id, p_quantity, left(coalesce(p_note, 'Reported by API key ' || k.prefix), 500), req)
      ON CONFLICT (subscription_id, external_id) WHERE external_id IS NOT NULL DO NOTHING
      RETURNING id, prepaid_qty INTO row_id, covered;
    IF row_id IS NULL THEN  -- the same id arrived twice at the same moment
      SELECT id, prepaid_qty INTO row_id, covered FROM billing.usage WHERE subscription_id = sub.id AND external_id = req;
      was_there := true;
    END IF;
    UPDATE integrations.api_keys SET last_used_at = now() WHERE id = k.id;
  END IF;

  RETURN jsonb_build_object('id', row_id, 'duplicate', was_there, 'subscription', 'SUB-' || lpad(sub.number::text, 4, '0'),
    'prepaid_used', coalesce(covered, 0), 'unbilled', billing.usage_unbilled(sub.id), 'currency', sub.currency);
END;
$$;

-- ============ D. quote to subscription ============
CREATE TABLE IF NOT EXISTS billing.quote_plans (
  quote_id UUID PRIMARY KEY REFERENCES crm.quotes(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  currency TEXT NOT NULL,
  lines JSONB NOT NULL,                     -- checked lines (plan, quantity, price) as they were when attached
  covers_first BOOLEAN NOT NULL DEFAULT true, -- the quote's invoice pays the first period
  subscription_id UUID REFERENCES billing.subscriptions(id) ON DELETE SET NULL,
  error TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE billing.quote_plans ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.quote_plans FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.quote_plans_get(p_tenant uuid, p_quote uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE q billing.quote_plans;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT * INTO q FROM billing.quote_plans WHERE quote_id = p_quote AND tenant_id = p_tenant;
  RETURN jsonb_build_object('lines', coalesce(q.lines, '[]'::jsonb), 'covers_first', coalesce(q.covers_first, true), 'currency', coalesce(q.currency, accounting.base_currency(p_tenant)),
    'subscription_id', q.subscription_id, 'error', q.error,
    'subscription_number', (SELECT 'SUB-' || lpad(number::text, 4, '0') FROM billing.subscriptions WHERE id = q.subscription_id),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', pr.price) ORDER BY p.name)
      FROM billing.plans p JOIN billing.plan_prices pr ON pr.plan_id = p.id AND pr.currency = accounting.base_currency(p_tenant)
      WHERE p.tenant_id = p_tenant AND p.is_active), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION billing.quote_plans_save(p_tenant uuid, p_quote uuid, p_lines jsonb, p_covers_first boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  qt crm.quotes;
  cur TEXT := accounting.base_currency(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO qt FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF EXISTS (SELECT 1 FROM billing.quote_plans WHERE quote_id = p_quote AND subscription_id IS NOT NULL) THEN
    RAISE EXCEPTION 'The subscription from this quote has already started';
  END IF;
  IF qt.status NOT IN ('draft', 'sent') THEN RAISE EXCEPTION 'Only a draft or sent quote can start a subscription'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    DELETE FROM billing.quote_plans WHERE quote_id = p_quote;
  ELSE
    INSERT INTO billing.quote_plans (quote_id, tenant_id, currency, lines, covers_first, created_by)
      VALUES (p_quote, p_tenant, cur, billing.check_lines(p_tenant, cur, p_lines), coalesce(p_covers_first, true), auth.uid())
      ON CONFLICT (quote_id) DO UPDATE SET lines = EXCLUDED.lines, covers_first = EXCLUDED.covers_first, error = NULL;
  END IF;
  RETURN billing.quote_plans_get(p_tenant, p_quote);
END;
$$;

-- When the accepted quote gets its invoice, the subscription starts. A problem is saved on the link, never blocks the quote.
CREATE OR REPLACE FUNCTION billing.quote_start_subscription()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q billing.quote_plans;
  cust UUID;
  first JSONB;
  next_number INT;
  new_id UUID;
  next_bill DATE;
BEGIN
  SELECT * INTO q FROM billing.quote_plans WHERE quote_id = NEW.id AND subscription_id IS NULL FOR UPDATE;
  IF NOT FOUND THEN RETURN NEW; END IF;
  BEGIN
    SELECT customer_id INTO cust FROM accounting.invoices WHERE id = NEW.invoice_id;
    IF cust IS NULL THEN RAISE EXCEPTION 'The quote''s invoice has no customer'; END IF;
    first := q.lines->0;
    next_bill := CASE WHEN q.covers_first
      THEN billing.add_interval(current_date, first->>'interval_unit', (first->>'interval_count')::int, extract(day FROM current_date)::int)
      ELSE current_date END;
    PERFORM pg_advisory_xact_lock(hashtextextended(q.tenant_id::text, 5601));
    SELECT coalesce(max(number), 0) + 1 INTO next_number FROM billing.subscriptions WHERE tenant_id = q.tenant_id;
    INSERT INTO billing.subscriptions (tenant_id, number, customer_id, currency, interval_unit, interval_count, status, start_date,
        billing_day, current_period_start, next_billing_date, periods_billed, auto_renew, pay_link, due_days, notes, portal_token, created_by)
      VALUES (q.tenant_id, next_number, cust, q.currency, first->>'interval_unit', (first->>'interval_count')::int, 'active', current_date,
        extract(day FROM current_date)::int, current_date, next_bill, CASE WHEN q.covers_first THEN 1 ELSE 0 END, true, 'online',
        (billing.settings_for(q.tenant_id)).due_days, 'Started from quote ' || NEW.quote_number, encode(extensions.gen_random_bytes(32), 'hex'), q.created_by)
      RETURNING id INTO new_id;
    INSERT INTO billing.subscription_lines (tenant_id, subscription_id, plan_id, quantity, unit_price, setup_fee, setup_billed)
      SELECT q.tenant_id, new_id, (l->>'plan_id')::uuid, (l->>'quantity')::int, (l->>'unit_price')::numeric,
        coalesce((l->>'setup_fee')::numeric, 0), q.covers_first
      FROM jsonb_array_elements(q.lines) l;
    UPDATE billing.quote_plans SET subscription_id = new_id, error = NULL WHERE quote_id = q.quote_id;
    PERFORM billing.log_event(new_id, 'created', jsonb_build_object('source', 'quote', 'quote', NEW.quote_number,
      'first_period_on_quote', q.covers_first), 'team', now());
  EXCEPTION WHEN others THEN
    UPDATE billing.quote_plans SET error = left(SQLERRM, 300) WHERE quote_id = q.quote_id;
  END;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS quote_start_subscription ON crm.quotes;
CREATE TRIGGER quote_start_subscription AFTER UPDATE OF invoice_id ON crm.quotes FOR EACH ROW
  WHEN (OLD.invoice_id IS NULL AND NEW.invoice_id IS NOT NULL AND NEW.status = 'accepted')
  EXECUTE FUNCTION billing.quote_start_subscription();

-- ============ E. customer self-service ============
ALTER TABLE billing.settings
  ADD COLUMN IF NOT EXISTS portal_pause BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS portal_details BOOLEAN NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION billing.portal_sub(p_token text)
RETURNS billing.subscriptions LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions;
BEGIN
  SELECT * INTO sub FROM billing.subscriptions WHERE portal_token = p_token AND coalesce(p_token, '') ~ '^[0-9a-f]{64}$';
  IF NOT FOUND THEN RAISE EXCEPTION 'This billing page is not available'; END IF;
  RETURN sub;
END;
$$;

CREATE OR REPLACE FUNCTION public.sub_portal_account(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions := billing.portal_sub(p_token);
  conf billing.settings := billing.settings_for(sub.tenant_id);
  c accounting.customers;
BEGIN
  SELECT * INTO c FROM accounting.customers WHERE id = sub.customer_id;
  RETURN jsonb_build_object(
    'details', jsonb_build_object('name', c.name, 'email', c.email, 'address', c.address, 'tax_number', c.tax_number),
    'can_edit', conf.portal_details,
    'can_pause', conf.portal_pause AND sub.status IN ('trial', 'active', 'paused'),
    'status', sub.status,
    'bills', coalesce((SELECT jsonb_agg(b ORDER BY b->>'date' DESC) FROM (
      SELECT jsonb_build_object('id', i.id, 'number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date), 'due', i.due_date,
        'amount', i.amount, 'currency', i.currency, 'status', i.status,
        'balance', greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0),
        'pay_token', CASE WHEN i.status IN ('sent', 'partial', 'overdue') THEN (SELECT token FROM accounting.payment_links pl WHERE pl.invoice_id = i.id) END) b
      FROM billing.subscription_invoices si JOIN accounting.invoices i ON i.id = si.invoice_id
      WHERE si.subscription_id = sub.id AND i.status NOT IN ('draft', 'void')
      ORDER BY coalesce(i.invoice_date, i.created_at::date) DESC LIMIT 36) x), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION public.sub_portal_update_details(p_token text, p_name text, p_email text, p_address text, p_tax_number text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions := billing.portal_sub(p_token);
  em TEXT := lower(btrim(coalesce(p_email, '')));
  nm TEXT := btrim(coalesce(p_name, ''));
BEGIN
  IF NOT (billing.settings_for(sub.tenant_id)).portal_details THEN RAISE EXCEPTION 'Please contact us to change your details'; END IF;
  IF length(nm) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'Enter your name or company name'; END IF;
  IF em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(em) > 254 THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF length(coalesce(p_address, '')) > 600 THEN RAISE EXCEPTION 'The address is too long'; END IF;
  IF length(coalesce(p_tax_number, '')) > 40 THEN RAISE EXCEPTION 'The tax number is too long'; END IF;
  UPDATE accounting.customers SET name = nm, email = em, address = nullif(btrim(coalesce(p_address, '')), ''),
      tax_number = nullif(btrim(coalesce(p_tax_number, '')), '')
    WHERE id = sub.customer_id AND tenant_id = sub.tenant_id;
  PERFORM billing.log_event(sub.id, 'details_changed', jsonb_build_object('email', em), 'customer', now());
  RETURN public.sub_portal_account(p_token);
END;
$$;

CREATE OR REPLACE FUNCTION public.sub_portal_pause(p_token text, p_pause boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions := billing.portal_sub(p_token);
  next_date DATE;
BEGIN
  IF NOT (billing.settings_for(sub.tenant_id)).portal_pause THEN RAISE EXCEPTION 'Please contact us to pause your subscription'; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE id = sub.id FOR UPDATE;
  IF p_pause THEN
    IF sub.status NOT IN ('trial', 'active') THEN RAISE EXCEPTION 'This subscription can''t be paused right now. Please contact us.'; END IF;
    UPDATE billing.subscriptions SET status = 'paused', paused_at = now() WHERE id = sub.id;
    PERFORM billing.log_event(sub.id, 'paused', jsonb_build_object('note', 'Paused by the customer'), 'customer', now());
  ELSE
    IF sub.status <> 'paused' THEN RAISE EXCEPTION 'This subscription isn''t paused'; END IF;
    next_date := greatest(sub.next_billing_date, current_date);
    UPDATE billing.subscriptions SET
        status = CASE WHEN trial_end IS NOT NULL AND trial_end > current_date AND periods_billed = 0 THEN 'trial' ELSE 'active' END,
        paused_at = NULL, next_billing_date = next_date,
        billing_day = CASE WHEN next_date <> sub.next_billing_date THEN extract(day FROM next_date)::int ELSE billing_day END
      WHERE id = sub.id;
    PERFORM billing.log_event(sub.id, 'resumed', jsonb_build_object('next_billing_date', next_date,
      'paused_days', current_date - sub.paused_at::date, 'by', 'customer'), 'customer', now());
  END IF;
  RETURN public.sub_portal_account(p_token);
END;
$$;

-- One bill, for viewing and printing (or saving as PDF) from the subscription page
CREATE OR REPLACE FUNCTION public.sub_portal_invoice(p_token text, p_invoice uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions := billing.portal_sub(p_token);
  i accounting.invoices;
  c accounting.customers;
BEGIN
  SELECT inv.* INTO i FROM accounting.invoices inv JOIN billing.subscription_invoices si ON si.invoice_id = inv.id
    WHERE inv.id = p_invoice AND si.subscription_id = sub.id AND inv.status NOT IN ('draft', 'void');
  IF i.id IS NULL THEN RAISE EXCEPTION 'Bill not found'; END IF;
  SELECT * INTO c FROM accounting.customers WHERE id = i.customer_id;
  RETURN jsonb_build_object('number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date), 'due', i.due_date,
    'status', i.status, 'currency', i.currency, 'subtotal', i.subtotal, 'tax', i.tax_amount, 'amount', i.amount,
    'paid', coalesce(i.amount_paid, 0), 'credited', coalesce(i.amount_credited, 0), 'description', i.description,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = i.tenant_id),
    'customer', jsonb_build_object('name', coalesce(c.name, i.customer_name), 'email', coalesce(c.email, i.customer_email), 'address', c.address, 'tax_number', c.tax_number),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('description', l->>'description', 'quantity', l->'quantity',
        'unit_price', l->'unit_price', 'amount', coalesce(l->'amount', to_jsonb(round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)))))
      FROM jsonb_array_elements(coalesce(i.line_items, '[]'::jsonb)) l), '[]'::jsonb),
    'pay_token', CASE WHEN i.status IN ('sent', 'partial', 'overdue') THEN (SELECT token FROM accounting.payment_links pl WHERE pl.invoice_id = i.id) END);
END;
$$;

CREATE OR REPLACE FUNCTION billing.portal_options(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE conf billing.settings;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  conf := billing.settings_for(p_tenant);
  RETURN jsonb_build_object('pause', conf.portal_pause, 'details', conf.portal_details);
END;
$$;

CREATE OR REPLACE FUNCTION billing.portal_options_save(p_tenant uuid, p_pause boolean, p_details boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO billing.settings (tenant_id, portal_pause, portal_details) VALUES (p_tenant, coalesce(p_pause, false), coalesce(p_details, true))
    ON CONFLICT (tenant_id) DO UPDATE SET portal_pause = coalesce(p_pause, false), portal_details = coalesce(p_details, true), updated_at = now();
  RETURN billing.portal_options(p_tenant);
END;
$$;

-- ============ F. subscription events to the company's own webhooks ============
CREATE OR REPLACE FUNCTION integrations.event_names()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT ARRAY['invoice.created', 'invoice.paid', 'contact.created', 'lead.created',
    'deal.won', 'deal.lost', 'leave.approved', 'payrun.approved',
    'booking.created', 'booking.cancelled', 'chat.started', 'chat.handed_over', 'social.posted',
    'bill.created', 'agent.proposal',
    'subscription.created', 'subscription.updated', 'subscription.paused', 'subscription.resumed', 'subscription.cancelled',
    'subscription.invoiced', 'subscription.payment_failed', 'subscription.payment_recovered'];
$$;

CREATE OR REPLACE FUNCTION billing.event_to_webhook()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ev_name TEXT := CASE
    WHEN NEW.kind IN ('created', 'trial_started') THEN 'subscription.created'
    WHEN NEW.kind IN ('cancelled', 'expired') THEN 'subscription.cancelled'
    WHEN NEW.kind = 'paused' THEN 'subscription.paused'
    WHEN NEW.kind IN ('resumed', 'reactivated') THEN 'subscription.resumed'
    WHEN NEW.kind IN ('invoiced', 'usage_billed') THEN 'subscription.invoiced'
    WHEN NEW.kind = 'past_due' THEN 'subscription.payment_failed'
    WHEN NEW.kind = 'recovered' THEN 'subscription.payment_recovered'
    WHEN NEW.kind IN ('trial_converted', 'upgraded', 'downgraded', 'changed', 'plan_changed', 'quantity_changed', 'coupon_applied',
                      'coupon_removed', 'cancel_scheduled', 'cancel_undone', 'details_changed', 'prepaid_added') THEN 'subscription.updated'
  END;
  sub billing.subscriptions;
BEGIN
  IF ev_name IS NULL THEN RETURN NULL; END IF;
  IF NOT EXISTS (SELECT 1 FROM integrations.webhooks w WHERE w.tenant_id = NEW.tenant_id AND w.enabled AND ev_name = ANY (w.events)) THEN RETURN NULL; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE id = NEW.subscription_id;
  PERFORM integrations.safe_enqueue(NEW.tenant_id, ev_name, jsonb_build_object(
    'subscription_id', sub.id, 'subscription', 'SUB-' || lpad(sub.number::text, 4, '0'), 'customer_id', sub.customer_id,
    'status', sub.status, 'currency', sub.currency, 'mrr', NEW.mrr_after, 'next_billing_date', sub.next_billing_date,
    'change', NEW.kind, 'by', NEW.actor, 'detail', NEW.detail));
  RETURN NULL;
EXCEPTION WHEN others THEN
  RAISE WARNING 'Subscription webhook % not queued: %', ev_name, SQLERRM;  -- a webhook problem never stops billing
  RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS event_to_webhook ON billing.events;
CREATE TRIGGER event_to_webhook AFTER INSERT ON billing.events FOR EACH ROW EXECUTE FUNCTION billing.event_to_webhook();

-- ============ G. setup check for the overview ============
CREATE OR REPLACE FUNCTION billing.setup_check(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE acct UUID;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  SELECT online_payment_account_id INTO acct FROM accounting.settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'card_account', acct,
    'card_account_name', (SELECT name FROM accounting.accounts WHERE id = acct),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name) ORDER BY a.name)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb),
    'gateway', accounting.paylink_gateway(p_tenant) IS NOT NULL,
    'webhook', EXISTS (SELECT 1 FROM billing.gateway_hooks h WHERE h.tenant_id = p_tenant AND h.last_event_at IS NOT NULL),
    'card_subscriptions', (SELECT count(*) FROM billing.subscriptions s WHERE s.tenant_id = p_tenant AND s.autopay AND s.status IN ('trial', 'active', 'past_due')));
END;
$$;

-- ============ grants ============
REVOKE ALL ON FUNCTION billing.usage_price(billing.addons, text, uuid, date, numeric), billing.usage_take_prepaid(), billing.usage_give_back_prepaid(),
  billing.quote_start_subscription(), billing.portal_sub(text), billing.event_to_webhook() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION billing.prepaid_list(uuid, uuid), billing.prepaid_add(uuid, uuid, uuid, numeric, numeric),
  billing.quote_plans_get(uuid, uuid), billing.quote_plans_save(uuid, uuid, jsonb, boolean),
  billing.portal_options(uuid), billing.portal_options_save(uuid, boolean, boolean), billing.setup_check(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.prepaid_list(uuid, uuid), billing.prepaid_add(uuid, uuid, uuid, numeric, numeric),
  billing.quote_plans_get(uuid, uuid), billing.quote_plans_save(uuid, uuid, jsonb, boolean),
  billing.portal_options(uuid), billing.portal_options_save(uuid, boolean, boolean), billing.setup_check(uuid) TO authenticated;
-- public: the API key or the 64-hex subscription link is the key, each function checks it
REVOKE ALL ON FUNCTION public.sub_api_usage(text, text, text, numeric, text, text), public.sub_portal_account(text),
  public.sub_portal_update_details(text, text, text, text, text), public.sub_portal_pause(text, boolean), public.sub_portal_invoice(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sub_api_usage(text, text, text, numeric, text, text), public.sub_portal_account(text),
  public.sub_portal_update_details(text, text, text, text, text), public.sub_portal_pause(text, boolean), public.sub_portal_invoice(text, uuid) TO anon, authenticated;

COMMIT;
