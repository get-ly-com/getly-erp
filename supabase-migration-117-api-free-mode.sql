-- Developer API: free mode until Stripe goes live.
-- While billing_live is false nobody is charged. Each company gets the free allowance per month
-- (10,000 reads, 1,000 writes) as a hard cap; past it, calls get 429 until the month resets (UTC).
-- Going live is one switch:  UPDATE integrations.api_billing_config SET billing_live = true, card_required = true;
-- Then the same allowance becomes the free tier and usage past it is charged to the card on file.

ALTER TABLE integrations.api_billing_config ADD COLUMN IF NOT EXISTS billing_live BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS live_since DATE;

CREATE OR REPLACE FUNCTION integrations.api_allowed(p_key TEXT, p_method TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  company UUID;
  b integrations.api_billing;
  cfg integrations.api_billing_config;
  spent NUMERIC;
  r BIGINT; w BIGINT;
  is_write BOOLEAN := upper(coalesce(p_method, 'GET')) = 'POST';
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}$' THEN
    RETURN json_build_object('allowed', true);
  END IF;
  SELECT x.tenant_id INTO company FROM integrations.api_keys x
    WHERE x.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex') AND x.revoked_at IS NULL;
  IF company IS NULL THEN
    RETURN json_build_object('allowed', true);
  END IF;
  SELECT * INTO cfg FROM integrations.api_billing_config;

  -- Free mode: the monthly allowance is a hard cap
  IF NOT coalesce(cfg.billing_live, false) THEN
    SELECT coalesce(sum(u.reads), 0), coalesce(sum(u.writes), 0) INTO r, w
      FROM integrations.api_usage u
      WHERE u.tenant_id = company AND u.day >= date_trunc('month', now() AT TIME ZONE 'UTC')::date;
    IF is_write AND w >= (integrations.api_prices()->>'free_writes')::int THEN
      RETURN json_build_object('allowed', false, 'status', 429, 'error',
        format('Free plan limit reached: %s writes this month. It resets on the 1st (UTC).', integrations.api_prices()->>'free_writes'));
    END IF;
    IF NOT is_write AND r >= (integrations.api_prices()->>'free_reads')::int THEN
      RETURN json_build_object('allowed', false, 'status', 429, 'error',
        format('Free plan limit reached: %s reads this month. It resets on the 1st (UTC).', integrations.api_prices()->>'free_reads'));
    END IF;
    RETURN json_build_object('allowed', true);
  END IF;

  -- Paid mode
  IF EXISTS (SELECT 1 FROM integrations.api_charges c WHERE c.tenant_id = company AND c.status = 'failed') THEN
    RETURN json_build_object('allowed', false, 'status', 402,
      'error', 'Your last API bill could not be charged. Update the card at app.get-ly.com/saas/api to keep using the API.');
  END IF;
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = company;
  spent := integrations.api_month_cents(company);
  IF spent > 0 AND b.card_last4 IS NULL AND cfg.card_required THEN
    RETURN json_build_object('allowed', false, 'status', 402,
      'error', 'You have used this month''s free API calls. Add a card at app.get-ly.com/saas/api to keep going.');
  END IF;
  IF b.spend_limit_cents IS NOT NULL AND spent >= b.spend_limit_cents THEN
    RETURN json_build_object('allowed', false, 'status', 402,
      'error', format('This company reached its monthly API spend limit of $%s. An owner or admin can raise it at app.get-ly.com/saas/api.', to_char(b.spend_limit_cents / 100.0, 'FM999999990.00')));
  END IF;
  RETURN json_build_object('allowed', true);
END;
$$;

-- Old one-argument form, kept for a gateway that hasn't been redeployed
CREATE OR REPLACE FUNCTION integrations.api_allowed(p_key TEXT)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT integrations.api_allowed(p_key, 'GET'); $$;

-- Nothing is billed in free mode, and free-mode months are never billed later
CREATE OR REPLACE FUNCTION integrations.api_charges_due()
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(json_agg(x), '[]'::json) FROM (
    SELECT u.tenant_id, date_trunc('month', u.day)::date AS month, sum(u.reads) AS reads, sum(u.writes) AS writes,
      round(integrations.api_cost(sum(u.reads), sum(u.writes)))::int AS amount_cents,
      b.stripe_customer_id AS customer, b.card_last4
    FROM integrations.api_usage u
    LEFT JOIN integrations.api_billing b ON b.tenant_id = u.tenant_id
    WHERE u.day < date_trunc('month', now() AT TIME ZONE 'UTC')::date
      AND u.day >= (date_trunc('month', now() AT TIME ZONE 'UTC') - interval '3 months')::date
      AND u.day >= (SELECT coalesce(c.live_since, 'infinity'::date) FROM integrations.api_billing_config c)
    GROUP BY u.tenant_id, date_trunc('month', u.day), b.stripe_customer_id, b.card_last4
  ) x WHERE x.amount_cents > 0
    AND NOT EXISTS (SELECT 1 FROM integrations.api_charges c WHERE c.tenant_id = x.tenant_id AND c.month = x.month);
$$;

-- When billing goes live, only usage from that day on can be billed
CREATE OR REPLACE FUNCTION integrations.api_billing_config_stamp()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF NEW.billing_live AND NOT coalesce(OLD.billing_live, false) THEN
    NEW.live_since := (now() AT TIME ZONE 'UTC')::date;
  ELSIF NOT NEW.billing_live THEN
    NEW.live_since := NULL;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS api_billing_config_stamp ON integrations.api_billing_config;
CREATE TRIGGER api_billing_config_stamp BEFORE UPDATE ON integrations.api_billing_config
  FOR EACH ROW EXECUTE FUNCTION integrations.api_billing_config_stamp();

-- The dashboard needs to know which mode it's in
CREATE OR REPLACE FUNCTION integrations.api_payment_info(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  b integrations.api_billing;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'billing_live', (SELECT billing_live FROM integrations.api_billing_config),
    'card', CASE WHEN b.card_last4 IS NULL THEN NULL ELSE json_build_object('brand', b.card_brand, 'last4', b.card_last4, 'exp', b.card_exp, 'added_at', b.card_added_at) END,
    'charges', (SELECT coalesce(json_agg(c ORDER BY c.month DESC), '[]'::json) FROM (
      SELECT x.month, x.reads, x.writes, x.amount_cents, x.status, x.hosted_invoice_url, x.error, x.created_at
      FROM integrations.api_charges x WHERE x.tenant_id = p_tenant ORDER BY x.month DESC LIMIT 24) c));
END;
$$;

REVOKE EXECUTE ON FUNCTION integrations.api_allowed(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_allowed(text, text) TO service_role;
REVOKE EXECUTE ON FUNCTION integrations.api_allowed(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_allowed(text) TO service_role;
REVOKE EXECUTE ON FUNCTION integrations.api_charges_due() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_charges_due() TO service_role;
