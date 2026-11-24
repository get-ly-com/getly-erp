-- Developer API: pay-as-you-go usage billing (Stripe / Twilio / OpenAI style).
-- Every successful public API call is metered per company per day. Each month a company gets a
-- free allowance, then pays per 1,000 calls. A company can set a monthly spend limit; once the
-- month's charges reach it, calls get 402 until the limit is raised or the month turns over.
-- Counters are kept separately from the request log, so the log's 2,000-a-day cap never loses
-- billable calls.

CREATE TABLE IF NOT EXISTS integrations.api_usage (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  key_id UUID NOT NULL REFERENCES integrations.api_keys(id) ON DELETE CASCADE,
  day DATE NOT NULL,
  reads INT NOT NULL DEFAULT 0,
  writes INT NOT NULL DEFAULT 0,
  refused INT NOT NULL DEFAULT 0,
  PRIMARY KEY (key_id, day)
);
CREATE INDEX IF NOT EXISTS idx_integrations_api_usage_tenant ON integrations.api_usage (tenant_id, day);
ALTER TABLE integrations.api_usage ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS manager_rows ON integrations.api_usage;
CREATE POLICY manager_rows ON integrations.api_usage FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
GRANT SELECT ON integrations.api_usage TO authenticated;

CREATE TABLE IF NOT EXISTS integrations.api_billing (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  spend_limit_cents INT CHECK (spend_limit_cents IS NULL OR spend_limit_cents BETWEEN 0 AND 100000000),
  alert_percent INT NOT NULL DEFAULT 80 CHECK (alert_percent BETWEEN 1 AND 100),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE integrations.api_billing ENABLE ROW LEVEL SECURITY;

-- Price list. Amounts in US cents.
CREATE OR REPLACE FUNCTION integrations.api_prices()
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'currency', 'USD',
    'free_reads', 10000,
    'free_writes', 1000,
    'read_cents_per_1000', 50,
    'write_cents_per_1000', 200
  );
$$;

-- Cost in cents of a month's reads and writes after the free allowance
CREATE OR REPLACE FUNCTION integrations.api_cost(p_reads BIGINT, p_writes BIGINT)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT round(
    greatest(p_reads - (integrations.api_prices()->>'free_reads')::int, 0) * (integrations.api_prices()->>'read_cents_per_1000')::numeric / 1000
    + greatest(p_writes - (integrations.api_prices()->>'free_writes')::int, 0) * (integrations.api_prices()->>'write_cents_per_1000')::numeric / 1000, 2);
$$;

-- The request log, plus the billing meter
CREATE OR REPLACE FUNCTION integrations.api_log(p_key text, p_method text, p_path text, p_status integer, p_ms integer)
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  k RECORD;
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}$' OR coalesce(p_method, '') NOT IN ('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS')
     OR coalesce(p_status, 0) NOT BETWEEN 100 AND 599 THEN
    RETURN;
  END IF;
  SELECT x.id, x.tenant_id INTO k FROM integrations.api_keys x
    WHERE x.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex') AND x.revoked_at IS NULL;
  IF k.id IS NULL THEN
    RETURN;
  END IF;

  -- Meter: only successful calls are billable
  INSERT INTO integrations.api_usage AS u (tenant_id, key_id, day, reads, writes, refused)
    VALUES (k.tenant_id, k.id, (now() AT TIME ZONE 'UTC')::date,
      CASE WHEN p_status < 400 AND p_method <> 'POST' THEN 1 ELSE 0 END,
      CASE WHEN p_status < 400 AND p_method = 'POST' THEN 1 ELSE 0 END,
      CASE WHEN p_status >= 400 THEN 1 ELSE 0 END)
  ON CONFLICT (key_id, day) DO UPDATE SET
    reads = u.reads + excluded.reads, writes = u.writes + excluded.writes, refused = u.refused + excluded.refused;

  IF (SELECT count(*) FROM integrations.api_requests r WHERE r.key_id = k.id AND r.at > now() - interval '1 day') >= 2000 THEN
    RETURN;
  END IF;
  INSERT INTO integrations.api_requests (tenant_id, key_id, method, path, status, duration_ms)
    VALUES (k.tenant_id, k.id, p_method, left(regexp_replace(coalesce(p_path, ''), '[^A-Za-z0-9/_.-]', '', 'g'), 200),
      p_status, CASE WHEN p_ms BETWEEN 0 AND 600000 THEN p_ms END);
END;
$function$;

-- This month's charges for a company, in cents
CREATE OR REPLACE FUNCTION integrations.api_month_cents(p_tenant UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT integrations.api_cost(coalesce(sum(u.reads), 0), coalesce(sum(u.writes), 0))
  FROM integrations.api_usage u
  WHERE u.tenant_id = p_tenant AND u.day >= date_trunc('month', now() AT TIME ZONE 'UTC')::date;
$$;

-- Gateway check before a call: is the company under its spend limit? Unknown keys pass here
-- (the key check itself answers 401).
CREATE OR REPLACE FUNCTION integrations.api_allowed(p_key TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  company UUID;
  cap INT;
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
  SELECT b.spend_limit_cents INTO cap FROM integrations.api_billing b WHERE b.tenant_id = company;
  IF cap IS NULL THEN
    RETURN json_build_object('allowed', true);
  END IF;
  spent := integrations.api_month_cents(company);
  IF spent >= cap THEN
    RETURN json_build_object('allowed', false,
      'error', format('This company reached its monthly API spend limit of $%s. An owner or admin can raise it at app.get-ly.com/saas/api.', to_char(cap / 100.0, 'FM999999990.00')));
  END IF;
  RETURN json_build_object('allowed', true);
END;
$$;

-- Everything the API dashboard shows: this month, the last 30 days, each key, past bills
CREATE OR REPLACE FUNCTION integrations.api_billing_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  month_start DATE := date_trunc('month', now() AT TIME ZONE 'UTC')::date;
  r BIGINT; w BIGINT; x BIGINT;
  b integrations.api_billing;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT coalesce(sum(u.reads), 0), coalesce(sum(u.writes), 0), coalesce(sum(u.refused), 0) INTO r, w, x
    FROM integrations.api_usage u WHERE u.tenant_id = p_tenant AND u.day >= month_start;
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'prices', integrations.api_prices(),
    'month', json_build_object('start', month_start, 'reads', r, 'writes', w, 'refused', x,
      'cost_cents', integrations.api_cost(r, w),
      'projected_cents', round(integrations.api_cost(r, w) * extract(day FROM (month_start + interval '1 month - 1 day'))
        / greatest(extract(day FROM now() AT TIME ZONE 'UTC'), 1), 2)),
    'spend_limit_cents', b.spend_limit_cents,
    'alert_percent', coalesce(b.alert_percent, 80),
    'daily', (SELECT coalesce(json_agg(d ORDER BY d.day), '[]'::json) FROM (
        SELECT g.day::date AS day, coalesce(sum(u.reads), 0) AS reads, coalesce(sum(u.writes), 0) AS writes, coalesce(sum(u.refused), 0) AS refused
        FROM generate_series((now() AT TIME ZONE 'UTC')::date - 29, (now() AT TIME ZONE 'UTC')::date, interval '1 day') g(day)
        LEFT JOIN integrations.api_usage u ON u.tenant_id = p_tenant AND u.day = g.day::date
        GROUP BY g.day) d),
    'keys', (SELECT coalesce(json_agg(k ORDER BY k.calls DESC), '[]'::json) FROM (
        SELECT a.id, a.name, a.prefix, a.scope, a.revoked_at, a.last_used_at,
          coalesce(sum(u.reads), 0) AS reads, coalesce(sum(u.writes), 0) AS writes, coalesce(sum(u.reads + u.writes), 0) AS calls
        FROM integrations.api_keys a
        LEFT JOIN integrations.api_usage u ON u.key_id = a.id AND u.day >= month_start
        WHERE a.tenant_id = p_tenant GROUP BY a.id) k),
    'invoices', (SELECT coalesce(json_agg(i ORDER BY i.month DESC), '[]'::json) FROM (
        SELECT date_trunc('month', u.day)::date AS month, sum(u.reads) AS reads, sum(u.writes) AS writes,
          integrations.api_cost(sum(u.reads), sum(u.writes)) AS cost_cents
        FROM integrations.api_usage u WHERE u.tenant_id = p_tenant AND u.day < month_start
        GROUP BY 1 ORDER BY 1 DESC LIMIT 12) i));
END;
$$;

CREATE OR REPLACE FUNCTION integrations.set_api_billing(p_tenant UUID, p_limit_cents INT, p_alert_percent INT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_limit_cents IS NOT NULL AND p_limit_cents NOT BETWEEN 0 AND 100000000 THEN
    RAISE EXCEPTION 'Set a spend limit between $0 and $1,000,000, or none';
  END IF;
  INSERT INTO integrations.api_billing (tenant_id, spend_limit_cents, alert_percent, updated_by, updated_at)
    VALUES (p_tenant, p_limit_cents, coalesce(p_alert_percent, 80), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET spend_limit_cents = excluded.spend_limit_cents,
    alert_percent = excluded.alert_percent, updated_by = excluded.updated_by, updated_at = now();
  RETURN json_build_object('success', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION integrations.api_allowed(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_allowed(text) TO service_role;
REVOKE EXECUTE ON FUNCTION integrations.api_month_cents(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_month_cents(uuid) TO service_role;
REVOKE EXECUTE ON FUNCTION integrations.api_log(text, text, text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION integrations.api_log(text, text, text, integer, integer) TO service_role;
REVOKE EXECUTE ON FUNCTION integrations.api_billing_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.api_billing_overview(uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION integrations.set_api_billing(uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.set_api_billing(uuid, integer, integer) TO authenticated;
