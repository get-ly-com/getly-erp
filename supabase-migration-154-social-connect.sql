-- ============================================================================================
-- 154 social-connect: connect real Facebook Pages, Instagram Business, LinkedIn Pages and X
-- accounts so scheduled posts publish themselves and comments arrive in the inbox.
--
-- Bring-your-own-app: each company (or Get-ly for everyone) registers a developer app with the
-- network. The client ID is kept here, the client secret in Supabase Vault. Get-ly's shared app,
-- if set up, lives in Vault as social_<network>_client_id / social_<network>_client_secret.
-- Access and refresh tokens for each connected account live in Vault too (social.connections).
--
-- Server routes (frontend/pages/api/social/*) reach the planning.social_srv_* functions only with
-- the server key (Vault einvoice_server_key = EINVOICE_SERVER_KEY), like the analytics schedules.
--   pg_cron social-publish  */5  -> social.publish_kick() -> POST /api/social/publish
--   pg_cron social-sync     */15 -> social.sync_kick()    -> POST /api/social/sync
-- The demo company never reaches a network: every claim function skips demo tenants and
-- connecting is refused there.
-- ============================================================================================

-- ------------------------------------------------------------------------------------ tables
CREATE TABLE IF NOT EXISTS social.network_apps (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  network TEXT NOT NULL CHECK (network IN ('meta', 'linkedin', 'x')),
  client_id TEXT NOT NULL CHECK (length(btrim(client_id)) BETWEEN 1 AND 200),
  client_secret_id UUID,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, network)
);
ALTER TABLE social.network_apps ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.network_apps FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS social.oauth_states (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  network TEXT NOT NULL CHECK (network IN ('meta', 'linkedin', 'x')),
  state_hash TEXT NOT NULL UNIQUE,
  verifier TEXT,               -- PKCE code verifier (X); never leaves the database except to our server route
  created_by UUID REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS oauth_states_tenant ON social.oauth_states (tenant_id, created_at);
ALTER TABLE social.oauth_states ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.oauth_states FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS social.connections (
  account_id UUID PRIMARY KEY REFERENCES social.accounts(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  network TEXT NOT NULL CHECK (network IN ('meta', 'linkedin', 'x')),
  platform TEXT NOT NULL CHECK (platform IN ('x', 'linkedin', 'facebook', 'instagram')),
  external_id TEXT NOT NULL CHECK (length(external_id) BETWEEN 1 AND 200),
  token_secret_id UUID,
  token_expires_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'connected' CHECK (status IN ('connected', 'reconnect', 'disconnected')),
  last_error TEXT CHECK (length(last_error) <= 500),
  connected_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  connected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_sync_at TIMESTAMPTZ,
  last_sync_ok_at TIMESTAMPTZ,
  UNIQUE (tenant_id, platform, external_id)
);
CREATE INDEX IF NOT EXISTS connections_sync ON social.connections (status, last_sync_at NULLS FIRST);
ALTER TABLE social.connections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.connections FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS social.reply_jobs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES social.inbox_items(id) ON DELETE CASCADE,
  body TEXT NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 4000),
  mark_done BOOLEAN NOT NULL DEFAULT true,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'failed')),
  error TEXT CHECK (length(error) <= 500),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE social.reply_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.reply_jobs FROM PUBLIC, anon, authenticated;

-- Publishing state per post target
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS publish_status TEXT CHECK (publish_status IN ('publishing', 'published', 'failed'));
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS publish_attempts INT NOT NULL DEFAULT 0;
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS publish_error TEXT CHECK (length(publish_error) <= 500);
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS publish_next_at TIMESTAMPTZ;
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS publish_started_at TIMESTAMPTZ;
ALTER TABLE social.post_targets ADD COLUMN IF NOT EXISTS external_post_id TEXT CHECK (length(external_post_id) <= 300);
CREATE INDEX IF NOT EXISTS post_targets_external ON social.post_targets (account_id, external_post_id) WHERE external_post_id IS NOT NULL;

-- Inbox items brought in by the sync
ALTER TABLE social.inbox_items ADD COLUMN IF NOT EXISTS external_id TEXT CHECK (length(external_id) <= 300);
ALTER TABLE social.inbox_items ADD COLUMN IF NOT EXISTS external_parent_id TEXT CHECK (length(external_parent_id) <= 300);
ALTER TABLE social.inbox_items ADD COLUMN IF NOT EXISTS external_reply_id TEXT CHECK (length(external_reply_id) <= 300);
ALTER TABLE social.inbox_items ADD COLUMN IF NOT EXISTS reply_error TEXT CHECK (length(reply_error) <= 500);
CREATE UNIQUE INDEX IF NOT EXISTS inbox_items_external ON social.inbox_items (account_id, external_id) WHERE external_id IS NOT NULL;

-- ----------------------------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION social.require_manager(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF social.role_in(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF social.role_in(p_tenant) NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can connect social accounts' USING ERRCODE = '42501';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION social.not_demo(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'Connecting social accounts is turned off in the demo account. Sign up for your own free account to use it.';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION social.check_key(p_key TEXT)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR p_key IS NULL OR p_key <> k THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION social.network_of(p_platform TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT CASE p_platform WHEN 'facebook' THEN 'meta' WHEN 'instagram' THEN 'meta' WHEN 'linkedin' THEN 'linkedin' WHEN 'x' THEN 'x' END $$;

-- The app to sign in with: the company's own if set, otherwise Get-ly's shared app (Vault)
CREATE OR REPLACE FUNCTION social.app_for(p_tenant UUID, p_network TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a social.network_apps; v_id TEXT; v_secret TEXT;
BEGIN
  SELECT * INTO a FROM social.network_apps WHERE tenant_id = p_tenant AND network = p_network;
  IF FOUND AND a.client_secret_id IS NOT NULL THEN
    RETURN jsonb_build_object('source', 'company', 'client_id', a.client_id, 'client_secret', planning.read_secret(a.client_secret_id));
  END IF;
  v_id := einvoice.get_secret('social_' || p_network || '_client_id');
  v_secret := einvoice.get_secret('social_' || p_network || '_client_secret');
  IF v_id IS NOT NULL AND v_secret IS NOT NULL THEN
    RETURN jsonb_build_object('source', 'getly', 'client_id', v_id, 'client_secret', v_secret);
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION social.public_image_url(p_path TEXT)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE WHEN p_path IS NULL THEN NULL
    ELSE coalesce(einvoice.get_secret('supabase_url'), 'https://tgnlwebvbuppafytztym.supabase.co') || '/storage/v1/object/public/social-media/' || p_path END
$$;

-- ----------------------------------------------------------------------- for the settings page
CREATE OR REPLACE FUNCTION social.connect_status(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT := social.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'can_manage', v_role IN ('owner', 'admin'),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'server_ready', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'einvoice_server_key'),
    'networks', (SELECT jsonb_agg(jsonb_build_object(
        'network', n,
        'company_app', (SELECT jsonb_build_object('client_id', a.client_id, 'has_secret', a.client_secret_id IS NOT NULL, 'updated_at', a.updated_at)
                          FROM social.network_apps a WHERE a.tenant_id = p_tenant AND a.network = n),
        'getly_app', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'social_' || n || '_client_id')
                 AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'social_' || n || '_client_secret')))
      FROM unnest(ARRAY['meta', 'linkedin', 'x']) n),
    'connections', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'account_id', c.account_id, 'platform', c.platform, 'network', c.network, 'handle', a.handle, 'status', c.status,
        'last_error', c.last_error, 'token_expires_at', c.token_expires_at, 'connected_at', c.connected_at,
        'last_sync_at', c.last_sync_ok_at) ORDER BY c.platform, a.handle)
      FROM social.connections c JOIN social.accounts a ON a.id = c.account_id WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'failed_posts', coalesce((SELECT jsonb_agg(jsonb_build_object('target', t.id, 'post_id', t.post_id, 'title', p.title, 'platform', t.platform,
        'error', t.publish_error, 'attempts', t.publish_attempts) ORDER BY p.scheduled_at DESC)
      FROM social.post_targets t JOIN social.posts p ON p.id = t.post_id
      WHERE t.tenant_id = p_tenant AND t.publish_status = 'failed' AND t.posted_at IS NULL), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION social.save_network_app(p_tenant UUID, p_network TEXT, p_client_id TEXT, p_client_secret TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a social.network_apps; v_id TEXT := btrim(coalesce(p_client_id, '')); v_secret TEXT := btrim(coalesce(p_client_secret, ''));
BEGIN
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF p_network NOT IN ('meta', 'linkedin', 'x') THEN RAISE EXCEPTION 'Choose Meta, LinkedIn or X'; END IF;
  IF length(v_id) NOT BETWEEN 1 AND 200 OR v_id !~ '^[A-Za-z0-9._~-]+$' THEN RAISE EXCEPTION 'Paste the app''s client ID (App ID on Meta)'; END IF;
  IF length(v_secret) > 500 THEN RAISE EXCEPTION 'That secret looks too long'; END IF;
  SELECT * INTO a FROM social.network_apps WHERE tenant_id = p_tenant AND network = p_network FOR UPDATE;
  IF NOT FOUND AND v_secret = '' THEN RAISE EXCEPTION 'Paste the app''s client secret too'; END IF;
  INSERT INTO social.network_apps (tenant_id, network, client_id, client_secret_id, updated_by)
  VALUES (p_tenant, p_network, v_id,
    CASE WHEN v_secret <> '' THEN planning.put_secret(NULL, v_secret, 'social:' || p_network || ':app') END, auth.uid())
  ON CONFLICT (tenant_id, network) DO UPDATE SET client_id = EXCLUDED.client_id,
    client_secret_id = CASE WHEN v_secret <> '' THEN planning.put_secret(social.network_apps.client_secret_id, v_secret, 'social:' || p_network || ':app')
                            ELSE social.network_apps.client_secret_id END,
    updated_by = auth.uid(), updated_at = now();
  RETURN social.connect_status(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION social.remove_network_app(p_tenant UUID, p_network TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_secret UUID;
BEGIN
  PERFORM social.require_manager(p_tenant);
  DELETE FROM social.network_apps WHERE tenant_id = p_tenant AND network = p_network RETURNING client_secret_id INTO v_secret;
  IF v_secret IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = v_secret; END IF;
  RETURN social.connect_status(p_tenant);
END;
$$;

-- -------------------------------------------------------------------------------- OAuth flow
-- Step 1 (API route /api/social/oauth/start): a one-time state, plus the PKCE challenge for X
CREATE OR REPLACE FUNCTION social.oauth_begin(p_tenant UUID, p_network TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  app JSONB;
  v_state TEXT := encode(extensions.gen_random_bytes(24), 'hex');
  v_verifier TEXT;
BEGIN
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF p_network NOT IN ('meta', 'linkedin', 'x') THEN RAISE EXCEPTION 'Choose Meta, LinkedIn or X'; END IF;
  app := social.app_for(p_tenant, p_network);
  IF app IS NULL THEN RAISE EXCEPTION 'Add your % app''s client ID and secret first', CASE p_network WHEN 'meta' THEN 'Meta' WHEN 'linkedin' THEN 'LinkedIn' ELSE 'X' END; END IF;
  IF p_network = 'x' THEN
    v_verifier := rtrim(translate(encode(extensions.gen_random_bytes(48), 'base64'), '+/', '-_'), '=');
  END IF;
  DELETE FROM social.oauth_states WHERE created_at < now() - interval '1 hour';
  INSERT INTO social.oauth_states (tenant_id, network, state_hash, verifier, created_by)
  VALUES (p_tenant, p_network, encode(extensions.digest(v_state, 'sha256'), 'hex'), v_verifier, auth.uid());
  RETURN jsonb_build_object('state', v_state, 'client_id', app->>'client_id',
    'code_challenge', CASE WHEN v_verifier IS NOT NULL
      THEN rtrim(translate(encode(extensions.digest(v_verifier, 'sha256'), 'base64'), '+/', '-_'), '=') END);
END;
$$;

-- Step 2 (API route /api/social/oauth/finish): the app secret and verifier, for a valid state only
CREATE OR REPLACE FUNCTION social.oauth_app(p_tenant UUID, p_network TEXT, p_state TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s social.oauth_states; app JSONB;
BEGIN
  PERFORM social.require_manager(p_tenant);
  PERFORM social.not_demo(p_tenant);
  SELECT * INTO s FROM social.oauth_states
   WHERE state_hash = encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex')
     AND tenant_id = p_tenant AND network = p_network AND created_by = auth.uid() AND created_at > now() - interval '15 minutes';
  IF NOT FOUND THEN RAISE EXCEPTION 'That sign-in link has expired. Start connecting again.'; END IF;
  app := social.app_for(p_tenant, p_network);
  IF app IS NULL THEN RAISE EXCEPTION 'The app for this network was removed. Add it again.'; END IF;
  RETURN jsonb_build_object('client_id', app->>'client_id', 'client_secret', app->>'client_secret', 'verifier', s.verifier);
END;
$$;

-- Step 3: store each account the person chose with its tokens. p_accounts:
-- [{platform, external_id, handle, profile_url, tokens: {...}, expires_at}]
CREATE OR REPLACE FUNCTION social.oauth_complete(p_tenant UUID, p_network TEXT, p_state TEXT, p_accounts JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  x JSONB;
  v_platform TEXT; v_ext TEXT; v_handle TEXT; v_url TEXT;
  v_account UUID; c social.connections;
  out JSONB := '[]'::jsonb;
BEGIN
  PERFORM social.oauth_app(p_tenant, p_network, p_state);
  IF jsonb_typeof(p_accounts) <> 'array' OR jsonb_array_length(p_accounts) = 0 THEN
    RAISE EXCEPTION 'No pages or profiles came back. Check you are an admin of the page and allowed access to it.';
  END IF;
  IF jsonb_array_length(p_accounts) > 50 THEN RAISE EXCEPTION 'That''s more than 50 accounts at once'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_accounts) LOOP
    v_platform := x->>'platform';
    v_ext := left(btrim(coalesce(x->>'external_id', '')), 200);
    v_handle := left(btrim(coalesce(nullif(x->>'handle', ''), v_ext)), 100);
    v_url := nullif(btrim(coalesce(x->>'profile_url', '')), '');
    IF v_url IS NOT NULL AND NOT social.is_web_link(v_url) THEN v_url := NULL; END IF;
    IF social.network_of(v_platform) IS DISTINCT FROM p_network OR v_ext = '' THEN RAISE EXCEPTION 'An account came back in a shape we didn''t expect'; END IF;
    IF jsonb_typeof(x->'tokens') <> 'object' OR coalesce(x->'tokens'->>'access_token', '') = '' THEN RAISE EXCEPTION 'No access token came back'; END IF;

    SELECT * INTO c FROM social.connections WHERE tenant_id = p_tenant AND platform = v_platform AND external_id = v_ext;
    v_account := c.account_id;
    IF v_account IS NULL THEN
      SELECT id INTO v_account FROM social.accounts a
       WHERE a.tenant_id = p_tenant AND a.platform = v_platform AND lower(a.handle) = lower(v_handle)
         AND NOT EXISTS (SELECT 1 FROM social.connections k WHERE k.account_id = a.id);
    END IF;
    IF v_account IS NULL THEN
      INSERT INTO social.accounts (tenant_id, platform, handle, profile_url, created_by)
      VALUES (p_tenant, v_platform, v_handle, v_url, auth.uid())
      ON CONFLICT DO NOTHING RETURNING id INTO v_account;
      IF v_account IS NULL THEN  -- the same name is already on another connection
        INSERT INTO social.accounts (tenant_id, platform, handle, profile_url, created_by)
        VALUES (p_tenant, v_platform, left(v_handle || ' (' || v_ext || ')', 100), v_url, auth.uid()) RETURNING id INTO v_account;
      END IF;
    ELSE
      UPDATE social.accounts SET is_active = true, profile_url = coalesce(profile_url, v_url) WHERE id = v_account;
    END IF;

    INSERT INTO social.connections (account_id, tenant_id, network, platform, external_id, token_secret_id, token_expires_at, status, last_error, connected_by, connected_at)
    VALUES (v_account, p_tenant, p_network, v_platform, v_ext,
      planning.put_secret(c.token_secret_id, (x->'tokens')::text, 'social:' || v_platform || ':tokens'),
      nullif(x->>'expires_at', '')::timestamptz, 'connected', NULL, auth.uid(), now())
    ON CONFLICT (account_id) DO UPDATE SET external_id = EXCLUDED.external_id, token_secret_id = EXCLUDED.token_secret_id,
      token_expires_at = EXCLUDED.token_expires_at, status = 'connected', last_error = NULL, connected_by = auth.uid(), connected_at = now();
    out := out || jsonb_build_object('account_id', v_account, 'platform', v_platform, 'handle', v_handle);
  END LOOP;
  DELETE FROM social.oauth_states WHERE state_hash = encode(extensions.digest(p_state, 'sha256'), 'hex');
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION social.disconnect_account(p_tenant UUID, p_account UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_secret UUID;
BEGIN
  PERFORM social.require_manager(p_tenant);
  SELECT token_secret_id INTO v_secret FROM social.connections WHERE account_id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That account isn''t connected'; END IF;
  UPDATE social.connections SET status = 'disconnected', token_secret_id = NULL, token_expires_at = NULL, last_error = NULL
   WHERE account_id = p_account;
  IF v_secret IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = v_secret; END IF;
  RETURN social.connect_status(p_tenant);
END;
$$;

-- Try a failed post again on the next pass
CREATE OR REPLACE FUNCTION social.retry_publish(p_tenant UUID, p_target UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM social.require_editor(p_tenant);
  UPDATE social.post_targets SET publish_status = NULL, publish_attempts = 0, publish_error = NULL, publish_next_at = NULL
   WHERE id = p_target AND tenant_id = p_tenant AND posted_at IS NULL AND publish_status = 'failed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- -------------------------------------------------------------------------------------- inbox
-- Which inbox items can be answered straight through the network
CREATE OR REPLACE FUNCTION social.inbox_sync_info(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'items', coalesce((SELECT jsonb_object_agg(i.id, jsonb_build_object('synced', i.external_id IS NOT NULL,
        'can_reply', i.external_id IS NOT NULL AND c.status = 'connected',
        'connection', c.status, 'reply_error', i.reply_error, 'replied_on_network', i.external_reply_id IS NOT NULL))
      FROM social.inbox_items i LEFT JOIN social.connections c ON c.account_id = i.account_id
      WHERE i.tenant_id = p_tenant AND (i.external_id IS NOT NULL OR i.reply_error IS NOT NULL)), '{}'::jsonb),
    'connected', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'platform', platform, 'status', status, 'last_sync_at', last_sync_ok_at))
      FROM social.connections WHERE tenant_id = p_tenant AND status <> 'disconnected'), '[]'::jsonb));
END;
$$;

-- The API route /api/social/reply calls this as the person; the token stays in the database and
-- only the server (with the server key) can read it for this job.
CREATE OR REPLACE FUNCTION social.reply_begin(p_tenant UUID, p_item UUID, p_text TEXT, p_done BOOLEAN DEFAULT true)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE i social.inbox_items; c social.connections; v_id UUID; v_text TEXT := btrim(coalesce(p_text, ''));
BEGIN
  PERFORM social.require_editor(p_tenant);
  PERFORM social.not_demo(p_tenant);
  IF length(v_text) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Write a reply first'; END IF;
  SELECT * INTO i FROM social.inbox_items WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF i.external_id IS NULL THEN RAISE EXCEPTION 'This message was added by hand, so it can''t be answered from here'; END IF;
  SELECT * INTO c FROM social.connections WHERE account_id = i.account_id;
  IF NOT FOUND OR c.status <> 'connected' THEN RAISE EXCEPTION 'Reconnect this account to reply from Get-ly'; END IF;
  IF EXISTS (SELECT 1 FROM social.reply_jobs WHERE item_id = p_item AND status = 'pending' AND created_at > now() - interval '2 minutes') THEN
    RAISE EXCEPTION 'A reply to this is already on its way';
  END IF;
  INSERT INTO social.reply_jobs (tenant_id, item_id, body, mark_done, created_by)
  VALUES (p_tenant, p_item, v_text, coalesce(p_done, true), auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- ------------------------------------------------------------------- server key: publishing
CREATE OR REPLACE FUNCTION social.tokens_of(p_account UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT planning.read_secret(token_secret_id)::jsonb FROM social.connections WHERE account_id = p_account $$;

CREATE OR REPLACE FUNCTION planning.social_srv_due(p_key TEXT, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r RECORD; out JSONB := '[]'::jsonb; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  -- Anything stuck "publishing" for 15 minutes may or may not have gone out: never retry blindly
  UPDATE social.post_targets SET publish_status = 'failed', publish_attempts = 3,
    publish_error = 'We lost track of this one while it was posting. Check the network before trying again.'
   WHERE publish_status = 'publishing' AND publish_started_at < now() - interval '15 minutes';
  FOR r IN
    SELECT t.id AS target, t.tenant_id, t.account_id, t.platform, coalesce(nullif(t.body, ''), p.title) AS body, p.link_url, p.image_path,
           p.title, c.network, c.external_id, c.token_expires_at
      FROM social.post_targets t
      JOIN social.posts p ON p.id = t.post_id
      JOIN social.accounts a ON a.id = t.account_id AND a.is_active
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected'
     WHERE p.status = 'scheduled' AND p.scheduled_at <= now() AND t.posted_at IS NULL
       AND t.publish_status IS DISTINCT FROM 'publishing' AND t.publish_status IS DISTINCT FROM 'published'
       AND t.publish_attempts < 3 AND (t.publish_next_at IS NULL OR t.publish_next_at <= now())
       AND NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
     ORDER BY p.scheduled_at
     LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
     FOR UPDATE OF t SKIP LOCKED
  LOOP
    UPDATE social.post_targets SET publish_status = 'publishing', publish_started_at = now() WHERE id = r.target;
    app := social.app_for(r.tenant_id, r.network);
    out := out || jsonb_build_object('target', r.target, 'tenant', r.tenant_id, 'account', r.account_id, 'network', r.network,
      'platform', r.platform, 'external_id', r.external_id, 'tokens', social.tokens_of(r.account_id), 'expires_at', r.token_expires_at,
      'client_id', app->>'client_id', 'client_secret', app->>'client_secret',
      'body', r.body, 'link_url', r.link_url, 'image_url', social.public_image_url(r.image_path), 'title', r.title);
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_published(p_key TEXT, p_target UUID, p_external_id TEXT, p_url TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_post UUID;
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.post_targets SET publish_status = 'published', publish_error = NULL, external_post_id = left(p_external_id, 300),
    posted_at = now()::timestamp, post_url = CASE WHEN social.is_web_link(p_url) THEN p_url END
   WHERE id = p_target AND publish_status = 'publishing' RETURNING post_id INTO v_post;
  IF v_post IS NOT NULL THEN PERFORM social.refresh_posted(v_post); END IF;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_failed(p_key TEXT, p_target UUID, p_error TEXT, p_retry BOOLEAN, p_reconnect BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t social.post_targets;
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.post_targets SET publish_status = 'failed', publish_error = left(coalesce(p_error, 'The network said no'), 500),
    publish_attempts = CASE WHEN p_retry THEN publish_attempts + 1 ELSE 3 END,
    publish_next_at = now() + make_interval(mins => 5 * (2 ^ least(publish_attempts, 4))::int)
   WHERE id = p_target AND publish_status = 'publishing' RETURNING * INTO t;
  IF FOUND AND p_reconnect THEN
    UPDATE social.connections SET status = 'reconnect', last_error = left(p_error, 500) WHERE account_id = t.account_id;
    -- a reconnect puts the post back in line
    UPDATE social.post_targets SET publish_attempts = 0, publish_next_at = NULL WHERE id = p_target;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_tokens(p_key TEXT, p_account UUID, p_tokens JSONB, p_expires_at TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c social.connections;
BEGIN
  PERFORM social.check_key(p_key);
  SELECT * INTO c FROM social.connections WHERE account_id = p_account FOR UPDATE;
  IF NOT FOUND OR c.status = 'disconnected' THEN RETURN; END IF;
  IF jsonb_typeof(p_tokens) <> 'object' OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'No access token'; END IF;
  UPDATE social.connections SET token_secret_id = planning.put_secret(c.token_secret_id, p_tokens::text, 'social:' || c.platform || ':tokens'),
    token_expires_at = p_expires_at WHERE account_id = p_account;
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_reconnect(p_key TEXT, p_account UUID, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.connections SET status = 'reconnect', last_error = left(coalesce(p_error, 'Sign in again'), 500)
   WHERE account_id = p_account AND status = 'connected';
END;
$$;

-- --------------------------------------------------------------------- server key: comments
CREATE OR REPLACE FUNCTION planning.social_srv_sync_list(p_key TEXT, p_limit INT DEFAULT 25)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r RECORD; out JSONB := '[]'::jsonb; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  FOR r IN
    SELECT c.* FROM social.connections c JOIN social.accounts a ON a.id = c.account_id AND a.is_active
     WHERE c.status = 'connected' AND (c.last_sync_at IS NULL OR c.last_sync_at < now() - interval '10 minutes')
       AND NOT coalesce(demo.is_demo_tenant(c.tenant_id), false)
     ORDER BY c.last_sync_at NULLS FIRST
     LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)
     FOR UPDATE OF c SKIP LOCKED
  LOOP
    UPDATE social.connections SET last_sync_at = now() WHERE account_id = r.account_id;
    app := social.app_for(r.tenant_id, r.network);
    out := out || jsonb_build_object('account', r.account_id, 'tenant', r.tenant_id, 'network', r.network, 'platform', r.platform,
      'external_id', r.external_id, 'tokens', social.tokens_of(r.account_id), 'expires_at', r.token_expires_at,
      'client_id', app->>'client_id', 'client_secret', app->>'client_secret', 'since', r.last_sync_ok_at,
      'posts', coalesce((SELECT jsonb_agg(jsonb_build_object('post_id', t.post_id, 'external_post_id', t.external_post_id, 'url', t.post_url))
        FROM (SELECT * FROM social.post_targets WHERE account_id = r.account_id AND external_post_id IS NOT NULL
               AND posted_at > now() - interval '30 days' ORDER BY posted_at DESC LIMIT 25) t), '[]'::jsonb));
  END LOOP;
  RETURN out;
END;
$$;

-- p_items: [{external_id, parent_external_id, kind, author, body, url, received_at}]. Duplicates are skipped.
CREATE OR REPLACE FUNCTION planning.social_srv_comments(p_key TEXT, p_account UUID, p_items JSONB, p_error TEXT DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c social.connections; x JSONB; v_new INT := 0; v_rows INT; v_post UUID;
BEGIN
  PERFORM social.check_key(p_key);
  SELECT * INTO c FROM social.connections WHERE account_id = p_account;
  IF NOT FOUND THEN RETURN 0; END IF;
  IF p_error IS NOT NULL THEN
    UPDATE social.connections SET last_error = left(p_error, 500) WHERE account_id = p_account;
  ELSE
    UPDATE social.connections SET last_sync_ok_at = now(), last_error = NULL WHERE account_id = p_account;
  END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END) LOOP
    CONTINUE WHEN coalesce(btrim(x->>'external_id'), '') = '' OR coalesce(btrim(x->>'body'), '') = '';
    SELECT post_id INTO v_post FROM social.post_targets
     WHERE account_id = p_account AND external_post_id = x->>'parent_external_id' LIMIT 1;
    INSERT INTO social.inbox_items (tenant_id, account_id, post_id, kind, author_name, body, link_url, received_at, external_id, external_parent_id)
    VALUES (c.tenant_id, p_account, v_post,
      CASE WHEN x->>'kind' IN ('comment', 'mention', 'message', 'review') THEN x->>'kind' ELSE 'comment' END,
      left(coalesce(nullif(btrim(x->>'author'), ''), 'Someone'), 120), left(btrim(x->>'body'), 4000),
      CASE WHEN social.is_web_link(x->>'url') AND length(x->>'url') <= 1000 THEN x->>'url' END,
      coalesce(nullif(x->>'received_at', '')::timestamptz, now()),
      left(x->>'external_id', 300), left(x->>'parent_external_id', 300))
    ON CONFLICT (account_id, external_id) WHERE external_id IS NOT NULL DO NOTHING;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    v_new := v_new + v_rows;
  END LOOP;
  RETURN v_new;
END;
$$;

-- ------------------------------------------------------------------------ server key: replies
CREATE OR REPLACE FUNCTION planning.social_srv_reply_job(p_key TEXT, p_job UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE j social.reply_jobs; i social.inbox_items; c social.connections; app JSONB;
BEGIN
  PERFORM social.check_key(p_key);
  SELECT * INTO j FROM social.reply_jobs WHERE id = p_job AND status = 'pending' AND created_at > now() - interval '5 minutes';
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO i FROM social.inbox_items WHERE id = j.item_id;
  SELECT * INTO c FROM social.connections WHERE account_id = i.account_id AND status = 'connected';
  IF NOT FOUND OR coalesce(demo.is_demo_tenant(j.tenant_id), false) THEN RAISE EXCEPTION 'Reconnect this account to reply from Get-ly'; END IF;
  app := social.app_for(j.tenant_id, c.network);
  RETURN jsonb_build_object('job', j.id, 'account', c.account_id, 'network', c.network, 'platform', c.platform, 'external_id', c.external_id,
    'tokens', social.tokens_of(c.account_id), 'expires_at', c.token_expires_at, 'client_id', app->>'client_id', 'client_secret', app->>'client_secret',
    'comment_id', i.external_id, 'parent_id', i.external_parent_id, 'body', j.body);
END;
$$;

CREATE OR REPLACE FUNCTION planning.social_srv_reply_done(p_key TEXT, p_job UUID, p_ok BOOLEAN, p_external_id TEXT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE j social.reply_jobs;
BEGIN
  PERFORM social.check_key(p_key);
  UPDATE social.reply_jobs SET status = CASE WHEN p_ok THEN 'sent' ELSE 'failed' END, error = left(p_error, 500)
   WHERE id = p_job AND status = 'pending' RETURNING * INTO j;
  IF NOT FOUND THEN RETURN; END IF;
  IF p_ok THEN
    UPDATE social.inbox_items SET reply_text = j.body, replied_at = now(), replied_by = j.created_by, external_reply_id = left(p_external_id, 300),
      reply_error = NULL, status = CASE WHEN j.mark_done THEN 'done' ELSE status END,
      done_at = CASE WHEN j.mark_done AND status <> 'done' THEN now() ELSE done_at END,
      done_by = CASE WHEN j.mark_done AND status <> 'done' THEN j.created_by ELSE done_by END
     WHERE id = j.item_id;
  ELSE
    UPDATE social.inbox_items SET reply_error = left(coalesce(p_error, 'The network said no'), 500) WHERE id = j.item_id;
  END IF;
END;
$$;

-- -------------------------------------------------------------------------------- pg_cron kicks
CREATE OR REPLACE FUNCTION social.wake(p_path TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || p_path,
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION social.publish_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM social.post_targets t JOIN social.posts p ON p.id = t.post_id
      JOIN social.connections c ON c.account_id = t.account_id AND c.status = 'connected'
     WHERE p.status = 'scheduled' AND p.scheduled_at <= now() AND t.posted_at IS NULL
       AND t.publish_status IS DISTINCT FROM 'publishing' AND t.publish_status IS DISTINCT FROM 'published'
       AND t.publish_attempts < 3 AND (t.publish_next_at IS NULL OR t.publish_next_at <= now())
       AND NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)) THEN
    RETURN false;
  END IF;
  RETURN social.wake('/api/social/publish');
END;
$$;

CREATE OR REPLACE FUNCTION social.sync_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM social.connections WHERE status = 'connected' AND NOT coalesce(demo.is_demo_tenant(tenant_id), false)) THEN
    RETURN false;
  END IF;
  RETURN social.wake('/api/social/sync');
END;
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'social-publish') THEN PERFORM cron.unschedule('social-publish'); END IF;
  PERFORM cron.schedule('social-publish', '*/5 * * * *', 'SELECT social.publish_kick()');
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'social-sync') THEN PERFORM cron.unschedule('social-sync'); END IF;
  PERFORM cron.schedule('social-sync', '*/15 * * * *', 'SELECT social.sync_kick()');
END $$;

-- ---------------------------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION social.require_manager(UUID), social.not_demo(UUID), social.check_key(TEXT), social.network_of(TEXT),
  social.app_for(UUID, TEXT), social.public_image_url(TEXT), social.connect_status(UUID), social.save_network_app(UUID, TEXT, TEXT, TEXT),
  social.remove_network_app(UUID, TEXT), social.oauth_begin(UUID, TEXT), social.oauth_app(UUID, TEXT, TEXT),
  social.oauth_complete(UUID, TEXT, TEXT, JSONB), social.disconnect_account(UUID, UUID), social.retry_publish(UUID, UUID),
  social.inbox_sync_info(UUID), social.reply_begin(UUID, UUID, TEXT, BOOLEAN), social.tokens_of(UUID),
  social.wake(TEXT), social.publish_kick(), social.sync_kick(),
  planning.social_srv_due(TEXT, INT), planning.social_srv_published(TEXT, UUID, TEXT, TEXT),
  planning.social_srv_failed(TEXT, UUID, TEXT, BOOLEAN, BOOLEAN), planning.social_srv_tokens(TEXT, UUID, JSONB, TIMESTAMPTZ),
  planning.social_srv_reconnect(TEXT, UUID, TEXT), planning.social_srv_sync_list(TEXT, INT),
  planning.social_srv_comments(TEXT, UUID, JSONB, TEXT), planning.social_srv_reply_job(TEXT, UUID),
  planning.social_srv_reply_done(TEXT, UUID, BOOLEAN, TEXT, TEXT)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION social.connect_status(UUID), social.save_network_app(UUID, TEXT, TEXT, TEXT),
  social.remove_network_app(UUID, TEXT), social.oauth_begin(UUID, TEXT), social.oauth_app(UUID, TEXT, TEXT),
  social.oauth_complete(UUID, TEXT, TEXT, JSONB), social.disconnect_account(UUID, UUID), social.retry_publish(UUID, UUID),
  social.inbox_sync_info(UUID), social.reply_begin(UUID, UUID, TEXT, BOOLEAN)
TO authenticated;

-- The server routes call these with the anon key; each one checks the server key first
GRANT EXECUTE ON FUNCTION planning.social_srv_due(TEXT, INT), planning.social_srv_published(TEXT, UUID, TEXT, TEXT),
  planning.social_srv_failed(TEXT, UUID, TEXT, BOOLEAN, BOOLEAN), planning.social_srv_tokens(TEXT, UUID, JSONB, TIMESTAMPTZ),
  planning.social_srv_reconnect(TEXT, UUID, TEXT), planning.social_srv_sync_list(TEXT, INT),
  planning.social_srv_comments(TEXT, UUID, JSONB, TEXT), planning.social_srv_reply_job(TEXT, UUID),
  planning.social_srv_reply_done(TEXT, UUID, BOOLEAN, TEXT, TEXT)
TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
