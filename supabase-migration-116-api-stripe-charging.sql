-- Developer API: charge the month's usage to a card on file, with Stripe.
-- A company saves a card once (Stripe Checkout in setup mode). On the 1st of each month (UTC) the
-- integration service bills last month's usage as a Stripe invoice that charges that card.
-- Past the free allowance a card is required, and an unpaid API bill pauses the API (402) until
-- it is paid. Stripe keys live only in the integration service's environment.

ALTER TABLE integrations.api_billing
  ADD COLUMN IF NOT EXISTS stripe_customer_id TEXT,
  ADD COLUMN IF NOT EXISTS card_brand TEXT,
  ADD COLUMN IF NOT EXISTS card_last4 TEXT,
  ADD COLUMN IF NOT EXISTS card_exp TEXT,
  ADD COLUMN IF NOT EXISTS card_added_at TIMESTAMPTZ;
CREATE UNIQUE INDEX IF NOT EXISTS idx_integrations_api_billing_customer ON integrations.api_billing (stripe_customer_id) WHERE stripe_customer_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS integrations.api_charges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  month DATE NOT NULL,
  reads BIGINT NOT NULL,
  writes BIGINT NOT NULL,
  amount_cents INT NOT NULL CHECK (amount_cents >= 0),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'failed', 'waived')),
  stripe_invoice_id TEXT,
  hosted_invoice_url TEXT,
  error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, month)
);
-- Card enforcement stays off until Stripe keys are in place, so nobody is blocked with no way to pay
CREATE TABLE IF NOT EXISTS integrations.api_billing_config (
  id BOOLEAN PRIMARY KEY DEFAULT true CHECK (id),
  card_required BOOLEAN NOT NULL DEFAULT false
);
INSERT INTO integrations.api_billing_config (id) VALUES (true) ON CONFLICT DO NOTHING;
ALTER TABLE integrations.api_billing_config ENABLE ROW LEVEL SECURITY;

CREATE INDEX IF NOT EXISTS idx_integrations_api_charges_invoice ON integrations.api_charges (stripe_invoice_id);
ALTER TABLE integrations.api_charges ENABLE ROW LEVEL SECURITY;

-- ---- Service-role steps used by the integration service ----

-- Who to bill: the company's Stripe customer (if any) and a contact email
CREATE OR REPLACE FUNCTION integrations.api_billing_customer(p_tenant UUID)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'tenant_id', t.id,
    'name', t.name,
    'customer', b.stripe_customer_id,
    'email', (SELECT u.email FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
              WHERE m.tenant_id = t.id AND m.role = 'owner' ORDER BY m.created_at LIMIT 1))
  FROM public.tenants t LEFT JOIN integrations.api_billing b ON b.tenant_id = t.id
  WHERE t.id = p_tenant;
$$;

CREATE OR REPLACE FUNCTION integrations.api_billing_set_customer(p_tenant UUID, p_customer TEXT)
RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO integrations.api_billing (tenant_id, stripe_customer_id) VALUES (p_tenant, p_customer)
  ON CONFLICT (tenant_id) DO UPDATE SET stripe_customer_id = excluded.stripe_customer_id, updated_at = now();
$$;

CREATE OR REPLACE FUNCTION integrations.api_billing_set_card(p_customer TEXT, p_brand TEXT, p_last4 TEXT, p_exp TEXT)
RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE integrations.api_billing SET card_brand = left(p_brand, 20), card_last4 = left(p_last4, 4),
    card_exp = left(p_exp, 7), card_added_at = now(), updated_at = now()
  WHERE stripe_customer_id = p_customer;
$$;

-- Companies with a bill for a finished month that hasn't been started yet
CREATE OR REPLACE FUNCTION integrations.api_charges_due()
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(json_agg(x), '[]'::json) FROM (
    SELECT u.tenant_id, date_trunc('month', u.day)::date AS month, sum(u.reads) AS reads, sum(u.writes) AS writes,
      round(integrations.api_cost(sum(u.reads), sum(u.writes)))::int AS amount_cents,
      b.stripe_customer_id AS customer, b.card_last4
    FROM integrations.api_usage u
    LEFT JOIN integrations.api_billing b ON b.tenant_id = u.tenant_id
    WHERE u.day < date_trunc('month', now() AT TIME ZONE 'UTC')::date
      AND u.day >= (date_trunc('month', now() AT TIME ZONE 'UTC') - interval '3 months')::date
    GROUP BY u.tenant_id, date_trunc('month', u.day), b.stripe_customer_id, b.card_last4
  ) x WHERE x.amount_cents > 0
    AND NOT EXISTS (SELECT 1 FROM integrations.api_charges c WHERE c.tenant_id = x.tenant_id AND c.month = x.month);
$$;

-- Records a bill and what Stripe said. Safe to repeat.
CREATE OR REPLACE FUNCTION integrations.api_charge_record(p_tenant UUID, p_month DATE, p_reads BIGINT, p_writes BIGINT,
  p_amount INT, p_status TEXT, p_invoice TEXT, p_url TEXT, p_error TEXT)
RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO integrations.api_charges (tenant_id, month, reads, writes, amount_cents, status, stripe_invoice_id, hosted_invoice_url, error)
    VALUES (p_tenant, p_month, p_reads, p_writes, p_amount, p_status, p_invoice, p_url, left(p_error, 300))
  ON CONFLICT (tenant_id, month) DO UPDATE SET status = excluded.status,
    stripe_invoice_id = coalesce(excluded.stripe_invoice_id, integrations.api_charges.stripe_invoice_id),
    hosted_invoice_url = coalesce(excluded.hosted_invoice_url, integrations.api_charges.hosted_invoice_url),
    error = excluded.error, updated_at = now()
  WHERE integrations.api_charges.status <> 'paid';
$$;

-- Stripe webhook: an invoice was paid or failed
CREATE OR REPLACE FUNCTION integrations.api_charge_update(p_invoice TEXT, p_status TEXT, p_url TEXT, p_error TEXT)
RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE integrations.api_charges SET status = p_status, hosted_invoice_url = coalesce(p_url, hosted_invoice_url),
    error = CASE WHEN p_status = 'paid' THEN NULL ELSE left(p_error, 300) END, updated_at = now()
  WHERE stripe_invoice_id = p_invoice AND p_status IN ('paid', 'failed') AND (status <> 'paid' OR p_status = 'paid');
$$;

-- ---- Enforcement: card required past the free tier, unpaid bills pause the API ----
CREATE OR REPLACE FUNCTION integrations.api_allowed(p_key TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  company UUID;
  b integrations.api_billing;
  spent NUMERIC;
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}$' THEN
    RETURN json_build_object('allowed', true);
  END IF;
  SELECT x.tenant_id INTO company FROM integrations.api_keys x
    WHERE x.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex') AND x.revoked_at IS NULL;
  IF company IS NULL THEN
    RETURN json_build_object('allowed', true);
  END IF;
  IF EXISTS (SELECT 1 FROM integrations.api_charges c WHERE c.tenant_id = company AND c.status = 'failed') THEN
    RETURN json_build_object('allowed', false,
      'error', 'Your last API bill could not be charged. Update the card at app.get-ly.com/saas/api to keep using the API.');
  END IF;
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = company;
  spent := integrations.api_month_cents(company);
  IF spent > 0 AND b.card_last4 IS NULL AND (SELECT card_required FROM integrations.api_billing_config) THEN
    RETURN json_build_object('allowed', false,
      'error', 'You have used this month''s free API calls. Add a card at app.get-ly.com/saas/api to keep going.');
  END IF;
  IF b.spend_limit_cents IS NOT NULL AND spent >= b.spend_limit_cents THEN
    RETURN json_build_object('allowed', false,
      'error', format('This company reached its monthly API spend limit of $%s. An owner or admin can raise it at app.get-ly.com/saas/api.', to_char(b.spend_limit_cents / 100.0, 'FM999999990.00')));
  END IF;
  RETURN json_build_object('allowed', true);
END;
$$;

-- The dashboard also shows the card and real charges
CREATE OR REPLACE FUNCTION integrations.api_payment_info(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b integrations.api_billing;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'card', CASE WHEN b.card_last4 IS NULL THEN NULL ELSE json_build_object('brand', b.card_brand, 'last4', b.card_last4, 'exp', b.card_exp, 'added_at', b.card_added_at) END,
    'charges', (SELECT coalesce(json_agg(c ORDER BY c.month DESC), '[]'::json) FROM (
      SELECT x.month, x.reads, x.writes, x.amount_cents, x.status, x.hosted_invoice_url, x.error, x.created_at
      FROM integrations.api_charges x WHERE x.tenant_id = p_tenant ORDER BY x.month DESC LIMIT 24) c));
END;
$$;

DO $$
DECLARE fn TEXT;
BEGIN
  FOREACH fn IN ARRAY ARRAY['integrations.api_billing_customer(uuid)', 'integrations.api_billing_set_customer(uuid, text)',
    'integrations.api_billing_set_card(text, text, text, text)', 'integrations.api_charges_due()',
    'integrations.api_charge_record(uuid, date, bigint, bigint, integer, text, text, text, text)',
    'integrations.api_charge_update(text, text, text, text)', 'integrations.api_allowed(text)']
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', fn);
  END LOOP;
  REVOKE EXECUTE ON FUNCTION integrations.api_payment_info(uuid) FROM PUBLIC, anon;
  GRANT EXECUTE ON FUNCTION integrations.api_payment_info(uuid) TO authenticated;
END;
$$;
