-- 440: Ad platform connectors. Each company connects its own ad accounts (Meta, Google Ads, TikTok,
-- Snapchat, X, LinkedIn, Amazon Ads) with its own live keys and pushes behavioural segments to them.
-- Keys live in Vault; only the server (EINVOICE_SERVER_KEY) gets them back, never the browser.

CREATE TABLE IF NOT EXISTS marketing.ad_connections (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  platform TEXT NOT NULL CHECK (platform IN ('meta', 'google', 'tiktok', 'snapchat', 'x', 'linkedin', 'amazon')),
  account_id TEXT NOT NULL,
  config JSONB NOT NULL DEFAULT '{}'::jsonb,
  secret_id UUID,
  status TEXT NOT NULL DEFAULT 'unchecked' CHECK (status IN ('unchecked', 'ok', 'error')),
  account_name TEXT,
  last_error TEXT,
  checked_at TIMESTAMPTZ,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, platform)
);

CREATE TABLE IF NOT EXISTS marketing.ad_syncs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
  audience JSONB NOT NULL DEFAULT '{}'::jsonb,
  remote_id TEXT,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'done', 'failed')),
  matched INT NOT NULL DEFAULT 0,
  uploaded INT NOT NULL DEFAULT 0,
  error TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS ad_syncs_tenant ON marketing.ad_syncs (tenant_id, created_at DESC);

ALTER TABLE marketing.ad_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.ad_syncs ENABLE ROW LEVEL SECURITY;
-- No direct table access: everything goes through the functions below
REVOKE ALL ON marketing.ad_connections, marketing.ad_syncs FROM anon, authenticated;

-- Who is in a segment: hashed email, plain normalised phone digits (the server hashes phones the way
-- each platform wants: some with the country code's +, some without).
CREATE OR REPLACE FUNCTION marketing.ad_audience_rows(p_tenant UUID, p_audience JSONB)
RETURNS TABLE (email_sha256 TEXT, phone TEXT) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN (t->>'email') IS NOT NULL AND (t->>'email_ok')::boolean THEN encode(extensions.digest(lower(btrim(t->>'email')), 'sha256'), 'hex') END,
         nullif(regexp_replace(coalesce(t->>'phone', ''), '[^0-9]', '', 'g'), '')
    FROM (SELECT marketing.profile_traits(p_tenant, k) t FROM marketing.profile_keys(p_tenant, '', 20000)) x
   WHERE marketing.experience_fits(coalesce(p_audience, '{}'), t)
     AND (((t->>'email') IS NOT NULL AND (t->>'email_ok')::boolean) OR (t->>'phone') IS NOT NULL);
$$;
REVOKE ALL ON FUNCTION marketing.ad_audience_rows(UUID, JSONB) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.ad_connections_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'connections', coalesce((SELECT json_agg(json_build_object('platform', platform, 'account_id', account_id, 'config', config,
        'has_keys', secret_id IS NOT NULL, 'status', status, 'account_name', account_name, 'last_error', last_error,
        'checked_at', checked_at, 'updated_at', updated_at)) FROM marketing.ad_connections WHERE tenant_id = p_tenant), '[]'::json),
    'syncs', coalesce((SELECT json_agg(s ORDER BY s.created_at DESC) FROM (
        SELECT id, platform, name, audience, remote_id, status, matched, uploaded, error, created_at, finished_at
          FROM marketing.ad_syncs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) s), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION marketing.ad_save_connection(p_tenant UUID, p_platform TEXT, p_account TEXT, p_config JSONB, p_secrets JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c marketing.ad_connections; v_account TEXT := btrim(coalesce(p_account, ''));
BEGIN
  IF marketing.wa_member(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can connect ad accounts'; END IF;
  IF p_platform NOT IN ('meta', 'google', 'tiktok', 'snapchat', 'x', 'linkedin', 'amazon') THEN RAISE EXCEPTION 'Unknown platform'; END IF;
  IF v_account !~ '^[A-Za-z0-9_:.-]{2,80}$' THEN RAISE EXCEPTION 'Check the ad account ID: letters, digits and - _ : . only'; END IF;
  IF length(coalesce(p_secrets::text, '')) > 8000 THEN RAISE EXCEPTION 'Those keys are too long'; END IF;
  INSERT INTO marketing.ad_connections (tenant_id, platform, account_id, config, updated_by)
  VALUES (p_tenant, p_platform, v_account, coalesce(p_config, '{}'), auth.uid())
  ON CONFLICT (tenant_id, platform) DO UPDATE SET account_id = EXCLUDED.account_id, config = EXCLUDED.config,
    status = 'unchecked', last_error = NULL, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;
  -- Only replace the keys when new ones were typed (blank fields keep the saved ones)
  IF p_secrets IS NOT NULL AND p_secrets <> '{}'::jsonb THEN
    IF c.secret_id IS NOT NULL THEN
      PERFORM vault.update_secret(c.secret_id,
        ((SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id)::jsonb || p_secrets)::text);
    ELSE
      UPDATE marketing.ad_connections SET secret_id = vault.create_secret(p_secrets::text, 'ads_' || p_platform || '_' || p_tenant, 'Ad platform keys')
       WHERE tenant_id = p_tenant AND platform = p_platform;
    END IF;
  ELSIF c.secret_id IS NULL THEN
    RAISE EXCEPTION 'Paste the API keys for this account';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION marketing.ad_disconnect(p_tenant UUID, p_platform TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c marketing.ad_connections;
BEGIN
  IF marketing.wa_member(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can disconnect ad accounts'; END IF;
  DELETE FROM marketing.ad_connections WHERE tenant_id = p_tenant AND platform = p_platform RETURNING * INTO c;
  IF c.secret_id IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = c.secret_id; END IF;
END $$;

-- Signed-in editor asks for a sync; the server route then does it
CREATE OR REPLACE FUNCTION marketing.ad_sync_start(p_tenant UUID, p_platform TEXT, p_name TEXT, p_audience JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id UUID; v_remote TEXT;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM marketing.ad_connections WHERE tenant_id = p_tenant AND platform = p_platform AND secret_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Connect this ad account first';
  END IF;
  IF length(btrim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Name the audience'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.ad_syncs WHERE tenant_id = p_tenant AND status IN ('queued', 'running') AND created_at > now() - interval '10 minutes') THEN
    RAISE EXCEPTION 'Another audience is still being sent. Try again in a minute.';
  END IF;
  -- Same name on the same platform: add to the audience made last time instead of a new one
  SELECT remote_id INTO v_remote FROM marketing.ad_syncs
   WHERE tenant_id = p_tenant AND platform = p_platform AND lower(name) = lower(btrim(p_name)) AND remote_id IS NOT NULL
   ORDER BY created_at DESC LIMIT 1;
  INSERT INTO marketing.ad_syncs (tenant_id, platform, name, audience, remote_id, created_by)
  VALUES (p_tenant, p_platform, btrim(p_name), coalesce(p_audience, '{}'), v_remote, auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Signed-in admin asks to check the keys
CREATE OR REPLACE FUNCTION marketing.ad_can_check(p_tenant UUID, p_platform TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF marketing.wa_member(p_tenant) NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can check ad accounts'; END IF;
  RETURN EXISTS (SELECT 1 FROM marketing.ad_connections WHERE tenant_id = p_tenant AND platform = p_platform AND secret_id IS NOT NULL);
END $$;

-- Server only: the keys for one connection
CREATE OR REPLACE FUNCTION marketing.ad_srv_connection(p_key TEXT, p_tenant UUID, p_platform TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c marketing.ad_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM marketing.ad_connections WHERE tenant_id = p_tenant AND platform = p_platform;
  IF NOT FOUND OR c.secret_id IS NULL THEN RAISE EXCEPTION 'Connect this ad account first'; END IF;
  RETURN jsonb_build_object('platform', c.platform, 'account_id', c.account_id, 'config', c.config,
    'secrets', (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id)::jsonb);
END $$;

-- Server only: claim a queued sync with its people and keys
CREATE OR REPLACE FUNCTION marketing.ad_srv_job(p_key TEXT, p_sync UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s marketing.ad_syncs; v_rows JSONB; v_matched INT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE marketing.ad_syncs SET status = 'running' WHERE id = p_sync AND status = 'queued' RETURNING * INTO s;
  IF NOT FOUND THEN RAISE EXCEPTION 'This sync was already started'; END IF;
  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('e', email_sha256, 'p', phone)), '[]') INTO v_matched, v_rows
    FROM marketing.ad_audience_rows(s.tenant_id, s.audience);
  UPDATE marketing.ad_syncs SET matched = v_matched WHERE id = s.id;
  RETURN jsonb_build_object('id', s.id, 'tenant_id', s.tenant_id, 'name', s.name, 'remote_id', s.remote_id, 'rows', v_rows,
    'connection', marketing.ad_srv_connection(p_key, s.tenant_id, s.platform));
END $$;

CREATE OR REPLACE FUNCTION marketing.ad_srv_result(p_key TEXT, p_sync UUID, p_ok BOOLEAN, p_remote TEXT, p_uploaded INT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s marketing.ad_syncs;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE marketing.ad_syncs SET status = CASE WHEN p_ok THEN 'done' ELSE 'failed' END, remote_id = coalesce(nullif(p_remote, ''), remote_id),
    uploaded = coalesce(p_uploaded, 0), error = left(p_error, 500), finished_at = now()
   WHERE id = p_sync RETURNING * INTO s;
  UPDATE marketing.ad_connections SET status = CASE WHEN p_ok THEN 'ok' ELSE 'error' END, last_error = CASE WHEN p_ok THEN NULL ELSE left(p_error, 500) END, checked_at = now()
   WHERE tenant_id = s.tenant_id AND platform = s.platform;
END $$;

CREATE OR REPLACE FUNCTION marketing.ad_srv_checked(p_key TEXT, p_tenant UUID, p_platform TEXT, p_ok BOOLEAN, p_name TEXT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE marketing.ad_connections SET status = CASE WHEN p_ok THEN 'ok' ELSE 'error' END, account_name = CASE WHEN p_ok THEN left(p_name, 200) ELSE account_name END,
    last_error = CASE WHEN p_ok THEN NULL ELSE left(p_error, 500) END, checked_at = now()
   WHERE tenant_id = p_tenant AND platform = p_platform;
END $$;

-- A sync stuck "running" (server timed out) is marked failed after 10 minutes
CREATE OR REPLACE FUNCTION marketing.ad_syncs_tidy()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  UPDATE marketing.ad_syncs SET status = 'failed', error = 'Stopped part way. Send it again.', finished_at = now()
   WHERE status IN ('queued', 'running') AND created_at < now() - interval '10 minutes';
$$;

REVOKE ALL ON FUNCTION marketing.ad_connections_list(UUID), marketing.ad_save_connection(UUID, TEXT, TEXT, JSONB, JSONB),
  marketing.ad_disconnect(UUID, TEXT), marketing.ad_sync_start(UUID, TEXT, TEXT, JSONB), marketing.ad_can_check(UUID, TEXT),
  marketing.ad_syncs_tidy() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.ad_connections_list(UUID), marketing.ad_save_connection(UUID, TEXT, TEXT, JSONB, JSONB),
  marketing.ad_disconnect(UUID, TEXT), marketing.ad_sync_start(UUID, TEXT, TEXT, JSONB), marketing.ad_can_check(UUID, TEXT) TO authenticated;
-- Server functions check the server key themselves, and are reached with the anon key from the server
REVOKE ALL ON FUNCTION marketing.ad_srv_connection(TEXT, UUID, TEXT), marketing.ad_srv_job(TEXT, UUID),
  marketing.ad_srv_result(TEXT, UUID, BOOLEAN, TEXT, INT, TEXT), marketing.ad_srv_checked(TEXT, UUID, TEXT, BOOLEAN, TEXT, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION marketing.ad_srv_connection(TEXT, UUID, TEXT), marketing.ad_srv_job(TEXT, UUID),
  marketing.ad_srv_result(TEXT, UUID, BOOLEAN, TEXT, INT, TEXT), marketing.ad_srv_checked(TEXT, UUID, TEXT, BOOLEAN, TEXT, TEXT) TO anon;

DO $$ BEGIN
  PERFORM cron.schedule('marketing-ad-syncs-tidy', '*/10 * * * *', 'select marketing.ad_syncs_tidy()');
EXCEPTION WHEN others THEN NULL; END $$;
