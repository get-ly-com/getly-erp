-- WhatsApp campaigns: a company can send through Waboom (dashboard.waboom.net) instead of Meta directly.
-- Waboom's API: POST https://dashboard.waboom.net/api/{vendor_uid}/contact/send-template-message
-- with "Authorization: Bearer <token>". The token stays in the Vault, same as the Meta token.

ALTER TABLE marketing.wa_connections
  ADD COLUMN IF NOT EXISTS provider TEXT NOT NULL DEFAULT 'meta',
  ADD COLUMN IF NOT EXISTS vendor_uid TEXT;

DO $$ BEGIN
  ALTER TABLE marketing.wa_connections ADD CONSTRAINT wa_connections_provider_chk CHECK (provider IN ('meta', 'waboom'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE OR REPLACE FUNCTION marketing.wa_save_connection(p_tenant uuid, p_data jsonb, p_token text DEFAULT NULL::text, p_app_secret text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_mode TEXT := coalesce(d->>'mode', 'test');
  v_provider TEXT := coalesce(nullif(d->>'provider', ''), 'meta');
  v_vendor TEXT := nullif(btrim(coalesce(d->>'vendor_uid', '')), '');
  c marketing.wa_connections;
  v_mr NUMERIC := nullif(btrim(coalesce(d->>'marketing_rate', '')), '')::numeric;
  v_ur NUMERIC := nullif(btrim(coalesce(d->>'utility_rate', '')), '')::numeric;
BEGIN
  PERFORM marketing.wa_admin(p_tenant);
  IF v_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF v_provider NOT IN ('meta', 'waboom') THEN RAISE EXCEPTION 'Choose Meta or Waboom'; END IF;
  IF v_vendor !~ '^[A-Za-z0-9_-]{4,80}$' THEN RAISE EXCEPTION 'The Waboom vendor ID is letters, digits and dashes, copied from Waboom''s API settings'; END IF;
  IF nullif(d->>'phone_number_id', '') !~ '^[0-9]{5,30}$' THEN RAISE EXCEPTION 'The Phone Number ID is the long number from Meta, digits only'; END IF;
  IF nullif(d->>'waba_id', '') !~ '^[0-9]{5,30}$' THEN RAISE EXCEPTION 'The WhatsApp Business Account ID is digits only'; END IF;
  IF nullif(d->>'country_code', '') !~ '^[1-9][0-9]{0,3}$' THEN RAISE EXCEPTION 'The country calling code is 1 to 4 digits, like 44 or 92'; END IF;
  IF coalesce(upper(d->>'currency'), 'USD') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three letter currency code, like USD'; END IF;
  IF v_mr < 0 OR v_ur < 0 THEN RAISE EXCEPTION 'Rates can’t be negative'; END IF;
  IF length(p_token) > 1000 OR length(p_app_secret) > 200 THEN RAISE EXCEPTION 'That key is too long'; END IF;

  INSERT INTO marketing.wa_connections (tenant_id, mode, provider, vendor_uid, phone_number_id, waba_id, display_phone, country_code, currency, marketing_rate, utility_rate, updated_by, updated_at)
  VALUES (p_tenant, v_mode, v_provider, v_vendor, nullif(d->>'phone_number_id', ''), nullif(d->>'waba_id', ''), left(nullif(btrim(d->>'display_phone'), ''), 40),
    nullif(d->>'country_code', ''), coalesce(upper(d->>'currency'), 'USD'), v_mr, v_ur, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET mode = EXCLUDED.mode, provider = EXCLUDED.provider, vendor_uid = EXCLUDED.vendor_uid,
    phone_number_id = EXCLUDED.phone_number_id, waba_id = EXCLUDED.waba_id,
    display_phone = EXCLUDED.display_phone, country_code = EXCLUDED.country_code, currency = EXCLUDED.currency,
    marketing_rate = EXCLUDED.marketing_rate, utility_rate = EXCLUDED.utility_rate, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;

  IF p_token = '' AND c.token_secret_id IS NOT NULL THEN
    UPDATE marketing.wa_connections SET token_secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = c.token_secret_id;
  ELSIF coalesce(p_token, '') <> '' THEN
    IF c.token_secret_id IS NOT NULL THEN PERFORM vault.update_secret(c.token_secret_id, p_token);
    ELSE UPDATE marketing.wa_connections SET token_secret_id = vault.create_secret(p_token, 'wa_token_' || p_tenant, 'WhatsApp campaigns access token') WHERE tenant_id = p_tenant;
    END IF;
  END IF;
  IF p_app_secret = '' AND c.app_secret_id IS NOT NULL THEN
    UPDATE marketing.wa_connections SET app_secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = c.app_secret_id;
  ELSIF coalesce(p_app_secret, '') <> '' THEN
    IF c.app_secret_id IS NOT NULL THEN PERFORM vault.update_secret(c.app_secret_id, p_app_secret);
    ELSE UPDATE marketing.wa_connections SET app_secret_id = vault.create_secret(p_app_secret, 'wa_app_secret_' || p_tenant, 'WhatsApp campaigns app secret') WHERE tenant_id = p_tenant;
    END IF;
  END IF;

  SELECT * INTO c FROM marketing.wa_connections WHERE tenant_id = p_tenant;
  IF c.mode = 'live' AND c.provider = 'waboom' AND (c.vendor_uid IS NULL OR c.token_secret_id IS NULL) THEN
    RAISE EXCEPTION 'To send real messages through Waboom, fill in the vendor ID and the API token';
  END IF;
  IF c.mode = 'live' AND c.provider = 'meta' AND (c.phone_number_id IS NULL OR c.waba_id IS NULL OR c.token_secret_id IS NULL OR c.app_secret_id IS NULL) THEN
    RAISE EXCEPTION 'To send real messages, fill in the Phone Number ID, Business Account ID, access token and app secret';
  END IF;
  RETURN jsonb_build_object('mode', c.mode, 'provider', c.provider);
END;
$function$;

CREATE OR REPLACE FUNCTION marketing.wa_srv_claim(p_key text, p_tenant uuid DEFAULT NULL::uuid, p_limit integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE ids UUID[];
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE marketing.wa_messages SET status = 'failed', locked_at = NULL, error = 'Sending stopped part way; not retried to avoid a duplicate'
  WHERE status = 'sending' AND locked_at < now() - interval '5 minutes' AND (p_tenant IS NULL OR tenant_id = p_tenant);

  WITH due AS (
    SELECT id FROM marketing.wa_messages
    WHERE status = 'queued' AND next_attempt_at <= now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
    ORDER BY created_at LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
    FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE marketing.wa_messages m SET status = 'sending', locked_at = now(), attempts = m.attempts + 1
    FROM due WHERE m.id = due.id RETURNING m.id
  )
  SELECT array_agg(id) INTO ids FROM claimed;
  IF ids IS NULL THEN RETURN '[]'::jsonb; END IF;

  UPDATE marketing.wa_messages m SET status = 'skipped', locked_at = NULL, error = 'No longer opted in'
  WHERE m.id = ANY (ids) AND NOT EXISTS (SELECT 1 FROM marketing.wa_consents k WHERE k.tenant_id = m.tenant_id AND k.phone = m.phone AND k.status = 'opted_in');

  PERFORM marketing.wa_finish_campaigns();

  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', m.id, 'tenant_id', m.tenant_id, 'to', m.phone, 'template', t.name, 'language', t.language,
      'parameters', (SELECT coalesce(jsonb_agg(replace(v, '{name}', coalesce(nullif(split_part(btrim(coalesce(m.name, '')), ' ', 1), ''), 'there')) ORDER BY o), '[]'::jsonb)
                     FROM unnest(k.variable_values) WITH ORDINALITY AS u(v, o)),
      'mode', coalesce(k.mode, 'test'), 'provider', coalesce(c.provider, 'meta'), 'vendor_uid', c.vendor_uid, 'phone_number_id', c.phone_number_id,
      'token', CASE WHEN k.mode = 'live' THEN (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.token_secret_id) END))
    FROM marketing.wa_messages m
    JOIN marketing.wa_campaigns k ON k.id = m.campaign_id
    JOIN marketing.wa_templates t ON t.id = k.template_id
    LEFT JOIN marketing.wa_connections c ON c.tenant_id = m.tenant_id
    WHERE m.id = ANY (ids) AND m.status = 'sending'), '[]'::jsonb);
END;
$function$;

-- Show provider and vendor ID on the settings page
DO $$
DECLARE src TEXT;
BEGIN
  SELECT pg_get_functiondef('marketing.wa_overview(uuid)'::regprocedure) INTO src;
  IF position('''provider''' IN src) = 0 THEN
    src := replace(src, '''utility_rate'', c.utility_rate)',
      '''utility_rate'', c.utility_rate, ''provider'', coalesce(c.provider, ''meta''), ''vendor_uid'', c.vendor_uid)');
    IF position('''provider''' IN src) = 0 THEN RAISE EXCEPTION 'wa_overview patch did not apply'; END IF;
    EXECUTE src;
  END IF;
END $$;
