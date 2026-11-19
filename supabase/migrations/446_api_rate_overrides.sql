-- Per-company per-minute API limit that replaces the global 120 (used for load-test companies).
-- The gateway reads it through integrations.api_key_rate so its own limiters match.
-- Applied to production 2026-11-17. E2E Test Trading LLC: 6,000 requests a minute.
ALTER TABLE integrations.api_cap_overrides ADD COLUMN IF NOT EXISTS per_minute int CHECK (per_minute > 0);

CREATE OR REPLACE FUNCTION integrations.key_rate_limit(p_tenant uuid)
 RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(
    (SELECT o.per_minute FROM integrations.api_cap_overrides o WHERE o.tenant_id = p_tenant),
    (integrations.limits()->>'api_requests_per_minute')::int);
$function$;
REVOKE ALL ON FUNCTION integrations.key_rate_limit(uuid) FROM public, anon, authenticated;

-- For the gateway: the per-minute limit of the key's company (the global one for unknown keys).
CREATE OR REPLACE FUNCTION integrations.api_key_rate(p_key text)
 RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT integrations.key_rate_limit(
    (SELECT k.tenant_id FROM integrations.api_keys k
      WHERE p_key ~ '^gk_[0-9a-f]{48}$'
        AND k.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex')
        AND k.revoked_at IS NULL));
$function$;
REVOKE ALL ON FUNCTION integrations.api_key_rate(text) FROM public;
GRANT EXECUTE ON FUNCTION integrations.api_key_rate(text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION integrations.key_tenant(p_key text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE found_key RECORD;
BEGIN
  IF p_key IS NULL OR p_key !~ '^gk_[0-9a-f]{48}$' THEN
    RAISE EXCEPTION 'Invalid API key' USING ERRCODE = 'PT401';
  END IF;
  UPDATE integrations.api_keys k SET
    last_used_at = now(),
    window_start = CASE WHEN k.window_start IS NULL OR k.window_start < now() - interval '1 minute' THEN now() ELSE k.window_start END,
    window_count = CASE WHEN k.window_start IS NULL OR k.window_start < now() - interval '1 minute' THEN 1 ELSE k.window_count + 1 END
  WHERE k.key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex')
    AND k.revoked_at IS NULL
    AND (k.expires_at IS NULL OR k.expires_at > now())
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = k.tenant_id AND m.user_id = k.created_by AND m.role IN ('owner', 'admin'))
    AND EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = k.tenant_id AND t.is_active IS NOT FALSE)
    AND NOT EXISTS (SELECT 1 FROM access.policy p WHERE p.tenant_id = k.tenant_id AND p.frozen)
  RETURNING k.tenant_id, k.window_count INTO found_key;
  IF found_key.tenant_id IS NULL THEN
    RAISE EXCEPTION 'Invalid API key' USING ERRCODE = 'PT401';
  END IF;
  IF found_key.window_count > integrations.key_rate_limit(found_key.tenant_id) THEN
    RAISE EXCEPTION 'Too many requests. Wait a minute and try again.' USING ERRCODE = 'PT429';
  END IF;
  RETURN found_key.tenant_id;
END;
$function$;

UPDATE integrations.api_cap_overrides SET per_minute = 6000
 WHERE tenant_id = '5a9567a1-36c6-44f5-9e75-29e27dd67f14';
