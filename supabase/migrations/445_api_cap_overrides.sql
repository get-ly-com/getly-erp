-- Per-company monthly free-plan caps that replace the global ones (used for test companies).
-- Applied to production 2026-11-17. E2E Test Trading LLC gets 1,000,000 reads and writes a month.
CREATE TABLE IF NOT EXISTS integrations.api_cap_overrides (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  free_reads bigint NOT NULL CHECK (free_reads >= 0),
  free_writes bigint NOT NULL CHECK (free_writes >= 0),
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE integrations.api_cap_overrides ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON integrations.api_cap_overrides FROM anon, authenticated;
CREATE OR REPLACE FUNCTION integrations.api_allowed(p_key text, p_method text)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE company UUID; b integrations.api_billing; cfg integrations.api_billing_config; spent NUMERIC; r BIGINT; w BIGINT;
  is_write BOOLEAN := upper(coalesce(p_method, 'GET')) = 'POST';
  cap_reads BIGINT; cap_writes BIGINT;
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}


INSERT INTO integrations.api_cap_overrides (tenant_id, free_reads, free_writes, note)
VALUES ('5a9567a1-36c6-44f5-9e75-29e27dd67f14', 1000000, 1000000, 'Load testing (E2E Test Trading LLC)')
ON CONFLICT (tenant_id) DO UPDATE SET free_reads = excluded.free_reads, free_writes = excluded.free_writes, note = excluded.note;
 THEN RETURN json_build_object('allowed', true); END IF;
  SELECT x.tenant_id INTO company FROM integrations.api_keys x WHERE x.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex') AND x.revoked_at IS NULL;
  IF company IS NULL THEN RETURN json_build_object('allowed', true); END IF;
  SELECT * INTO cfg FROM integrations.api_billing_config;
  IF NOT coalesce(cfg.billing_live, false) THEN
    SELECT coalesce(o.free_reads, (integrations.api_prices()->>'free_reads')::bigint),
           coalesce(o.free_writes, (integrations.api_prices()->>'free_writes')::bigint)
      INTO cap_reads, cap_writes
      FROM (SELECT 1) one LEFT JOIN integrations.api_cap_overrides o ON o.tenant_id = company;
    SELECT coalesce(sum(u.reads), 0), coalesce(sum(u.writes), 0) INTO r, w FROM integrations.api_usage u WHERE u.tenant_id = company AND u.day >= date_trunc('month', now() AT TIME ZONE 'UTC')::date;
    IF is_write AND w >= cap_writes THEN RETURN json_build_object('allowed', false, 'status', 429, 'error', format('Free plan limit reached: %s writes this month. It resets on the 1st (UTC).', cap_writes)); END IF;
    IF NOT is_write AND r >= cap_reads THEN RETURN json_build_object('allowed', false, 'status', 429, 'error', format('Free plan limit reached: %s reads this month. It resets on the 1st (UTC).', cap_reads)); END IF;
    RETURN json_build_object('allowed', true);
  END IF;
  IF EXISTS (SELECT 1 FROM integrations.api_charges c WHERE c.tenant_id = company AND c.status = 'failed') THEN RETURN json_build_object('allowed', false, 'status', 402, 'error', 'Your last API bill could not be charged. Update the card at app.get-ly.com/saas/api to keep using the API.'); END IF;
  SELECT * INTO b FROM integrations.api_billing WHERE tenant_id = company;
  spent := integrations.api_month_cents(company);
  IF spent > 0 AND b.card_last4 IS NULL AND cfg.card_required THEN RETURN json_build_object('allowed', false, 'status', 402, 'error', 'You have used this month''s free API calls. Add a card at app.get-ly.com/saas/api to keep going.'); END IF;
  IF b.spend_limit_cents IS NOT NULL AND spent >= b.spend_limit_cents THEN RETURN json_build_object('allowed', false, 'status', 402, 'error', format('This company reached its monthly API spend limit of $%s. An owner or admin can raise it at app.get-ly.com/saas/api.', to_char(b.spend_limit_cents / 100.0, 'FM999999990.00'))); END IF;
  RETURN json_build_object('allowed', true);
END; $function$;
GRANT EXECUTE ON FUNCTION integrations.api_allowed(text, text) TO anon, authenticated, service_role;


INSERT INTO integrations.api_cap_overrides (tenant_id, free_reads, free_writes, note)
VALUES ('5a9567a1-36c6-44f5-9e75-29e27dd67f14', 1000000, 1000000, 'Load testing (E2E Test Trading LLC)')
ON CONFLICT (tenant_id) DO UPDATE SET free_reads = excluded.free_reads, free_writes = excluded.free_writes, note = excluded.note;
