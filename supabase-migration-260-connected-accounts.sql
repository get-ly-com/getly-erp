-- 260: Connected accounts. Gmail and Outlook (each person sends email as themselves), Slack (the
-- company's agent notifications and one-tap approvals), and a small helper for GoCardless Bank
-- Account Data bank feeds. Additive only: new tables and functions, nothing shared is changed.
--
-- Tokens live in Supabase Vault; tables hold only the secret id. The OAuth apps are Get-ly's own
-- (env GOOGLE_*, MICROSOFT_*, SLACK_*), so the person only clicks "Connect" and signs in.

CREATE TABLE IF NOT EXISTS planning.account_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  user_id UUID,                                   -- gmail / outlook: the person; slack: NULL (whole company)
  provider TEXT NOT NULL CHECK (provider IN ('gmail', 'outlook', 'slack')),
  status TEXT NOT NULL DEFAULT 'connected' CHECK (status IN ('connected', 'error')),
  account_email TEXT,
  account_name TEXT,
  external_id TEXT,                               -- slack team id
  token_secret_id UUID,
  expires_at TIMESTAMPTZ,
  scopes TEXT,
  settings JSONB NOT NULL DEFAULT '{}'::jsonb,     -- slack: {channel_id, channel_name}
  connected_by UUID,
  connected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_used_at TIMESTAMPTZ,
  last_error TEXT,
  last_result JSONB,
  CHECK ((provider = 'slack') = (user_id IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_account_links ON planning.account_links (tenant_id, provider, coalesce(user_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX IF NOT EXISTS ix_account_links_team ON planning.account_links (external_id) WHERE provider = 'slack';
ALTER TABLE planning.account_links ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS planning.account_link_states (
  state_hash TEXT PRIMARY KEY,
  tenant_id UUID NOT NULL,
  user_id UUID NOT NULL,
  provider TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE planning.account_link_states ENABLE ROW LEVEL SECURITY;

-- Which Slack user is which Get-ly person, so a button press in Slack acts as that person
CREATE TABLE IF NOT EXISTS planning.slack_people (
  tenant_id UUID NOT NULL,
  slack_team TEXT NOT NULL,
  slack_user TEXT NOT NULL,
  user_id UUID NOT NULL,
  linked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (slack_team, slack_user)
);
CREATE INDEX IF NOT EXISTS ix_slack_people_user ON planning.slack_people (tenant_id, user_id);
ALTER TABLE planning.slack_people ENABLE ROW LEVEL SECURITY;

-- One-time tokens carried in Slack buttons; each points at one Brain idea
CREATE TABLE IF NOT EXISTS planning.slack_actions (
  token_hash TEXT PRIMARY KEY,
  tenant_id UUID NOT NULL,
  proposal_id UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL DEFAULT now() + interval '7 days',
  used_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS ix_slack_actions_proposal ON planning.slack_actions (proposal_id);
ALTER TABLE planning.slack_actions ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------- helpers

CREATE OR REPLACE FUNCTION planning.link_require(p_tenant UUID, p_provider TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  IF p_provider NOT IN ('gmail', 'outlook', 'slack') THEN RAISE EXCEPTION 'Choose Gmail, Outlook or Slack'; END IF;
  IF p_provider = 'slack' THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
END;
$$;

CREATE OR REPLACE FUNCTION planning.link_row(p_tenant UUID, p_provider TEXT)
RETURNS planning.account_links LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT * FROM planning.account_links
   WHERE tenant_id = p_tenant AND provider = p_provider
     AND (CASE WHEN p_provider = 'slack' THEN user_id IS NULL ELSE user_id = auth.uid() END)
$$;

-- ---------------------------------------------------------------- connect

CREATE OR REPLACE FUNCTION planning.link_begin(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE state TEXT := encode(extensions.gen_random_bytes(24), 'hex');
BEGIN
  PERFORM planning.link_require(p_tenant, p_provider);
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'Connecting outside apps is turned off in the demo account. Sign up for your own free account to use it.';
  END IF;
  DELETE FROM planning.account_link_states WHERE created_at < now() - interval '1 hour';
  INSERT INTO planning.account_link_states (state_hash, tenant_id, user_id, provider)
  VALUES (encode(extensions.digest(state, 'sha256'), 'hex'), p_tenant, auth.uid(), p_provider);
  RETURN json_build_object('state', state);
END;
$$;

-- p_link: {email, name, external_id, slack_user, scopes, expires_at, settings}
CREATE OR REPLACE FUNCTION planning.link_complete(p_tenant UUID, p_provider TEXT, p_state TEXT, p_tokens JSONB, p_link JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s planning.account_link_states; r planning.account_links; v_user UUID; v_secret UUID;
BEGIN
  PERFORM planning.link_require(p_tenant, p_provider);
  DELETE FROM planning.account_link_states
   WHERE state_hash = encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex')
   RETURNING * INTO s;
  IF s.state_hash IS NULL OR s.tenant_id <> p_tenant OR s.user_id <> auth.uid() OR s.provider <> p_provider
     OR s.created_at < now() - interval '15 minutes' THEN
    RAISE EXCEPTION 'That sign-in link has expired. Start connecting again.';
  END IF;
  IF jsonb_typeof(p_tokens) <> 'object' OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'No access token came back'; END IF;
  v_user := CASE WHEN p_provider = 'slack' THEN NULL ELSE auth.uid() END;

  r := planning.link_row(p_tenant, p_provider);
  IF r.id IS NOT NULL AND r.token_secret_id IS NOT NULL AND EXISTS (SELECT 1 FROM vault.secrets WHERE id = r.token_secret_id) THEN
    PERFORM vault.update_secret(r.token_secret_id, p_tokens::text);
    v_secret := r.token_secret_id;
  ELSE
    v_secret := vault.create_secret(p_tokens::text, 'account_link:' || p_provider || ':' || gen_random_uuid(), 'Get-ly connected account');
  END IF;

  INSERT INTO planning.account_links (tenant_id, user_id, provider, status, account_email, account_name, external_id, token_secret_id,
    expires_at, scopes, settings, connected_by, connected_at, last_error)
  VALUES (p_tenant, v_user, p_provider, 'connected', left(p_link->>'email', 320), left(p_link->>'name', 200), left(p_link->>'external_id', 200),
    v_secret, nullif(p_link->>'expires_at', '')::timestamptz, left(p_link->>'scopes', 2000), coalesce(p_link->'settings', '{}'::jsonb), auth.uid(), now(), NULL)
  ON CONFLICT (tenant_id, provider, coalesce(user_id, '00000000-0000-0000-0000-000000000000'::uuid)) DO UPDATE SET
    status = 'connected', account_email = excluded.account_email, account_name = excluded.account_name, external_id = excluded.external_id,
    token_secret_id = excluded.token_secret_id, expires_at = excluded.expires_at, scopes = excluded.scopes,
    settings = planning.account_links.settings || excluded.settings, connected_by = excluded.connected_by, connected_at = now(), last_error = NULL;

  IF p_provider = 'slack' AND coalesce(p_link->>'slack_user', '') <> '' AND coalesce(p_link->>'external_id', '') <> '' THEN
    INSERT INTO planning.slack_people (tenant_id, slack_team, slack_user, user_id)
    VALUES (p_tenant, p_link->>'external_id', p_link->>'slack_user', auth.uid())
    ON CONFLICT (slack_team, slack_user) DO UPDATE SET tenant_id = excluded.tenant_id, user_id = excluded.user_id, linked_at = now();
  END IF;
  RETURN json_build_object('ok', true);
END;
$$;

-- An owner or admin who is in the same Slack workspace links their own Slack user (for approvals)
CREATE OR REPLACE FUNCTION planning.slack_link_person(p_tenant UUID, p_state TEXT, p_team TEXT, p_slack_user TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s planning.account_link_states; r planning.account_links;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM planning.account_link_states
   WHERE state_hash = encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex') RETURNING * INTO s;
  IF s.state_hash IS NULL OR s.tenant_id <> p_tenant OR s.user_id <> auth.uid() OR s.created_at < now() - interval '15 minutes' THEN
    RAISE EXCEPTION 'That sign-in link has expired. Start again.';
  END IF;
  r := planning.link_row(p_tenant, 'slack');
  IF r.id IS NULL THEN RAISE EXCEPTION 'Connect Slack for the company first'; END IF;
  IF r.external_id IS DISTINCT FROM p_team THEN RAISE EXCEPTION 'That is a different Slack workspace from the one connected'; END IF;
  INSERT INTO planning.slack_people (tenant_id, slack_team, slack_user, user_id) VALUES (p_tenant, p_team, p_slack_user, auth.uid())
  ON CONFLICT (slack_team, slack_user) DO UPDATE SET tenant_id = excluded.tenant_id, user_id = excluded.user_id, linked_at = now();
  RETURN json_build_object('ok', true);
END;
$$;

-- ---------------------------------------------------------------- use

-- For server routes only: the tokens of the caller's Gmail/Outlook, or the company's Slack
CREATE OR REPLACE FUNCTION planning.link_tokens(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r planning.account_links; tok TEXT;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  r := planning.link_row(p_tenant, p_provider);
  IF r.id IS NULL THEN RAISE EXCEPTION '% is not connected', initcap(p_provider); END IF;
  SELECT decrypted_secret INTO tok FROM vault.decrypted_secrets WHERE id = r.token_secret_id;
  RETURN json_build_object('tokens', tok::jsonb, 'email', r.account_email, 'name', r.account_name, 'external_id', r.external_id,
    'expires_at', r.expires_at, 'settings', r.settings);
END;
$$;

CREATE OR REPLACE FUNCTION planning.link_save_tokens(p_tenant UUID, p_provider TEXT, p_tokens JSONB, p_expires_at TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r planning.account_links;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  r := planning.link_row(p_tenant, p_provider);
  IF r.id IS NULL OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'Not connected'; END IF;
  PERFORM vault.update_secret(r.token_secret_id, p_tokens::text);
  UPDATE planning.account_links SET expires_at = p_expires_at WHERE id = r.id;
END;
$$;

CREATE OR REPLACE FUNCTION planning.link_result(p_tenant UUID, p_provider TEXT, p_ok BOOLEAN, p_error TEXT, p_result JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r planning.account_links;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  r := planning.link_row(p_tenant, p_provider);
  IF r.id IS NULL THEN RETURN; END IF;
  UPDATE planning.account_links SET status = CASE WHEN p_ok THEN 'connected' ELSE 'error' END, last_used_at = now(),
    last_error = CASE WHEN p_ok THEN NULL ELSE left(p_error, 500) END, last_result = coalesce(p_result, last_result)
  WHERE id = r.id;
END;
$$;

CREATE OR REPLACE FUNCTION planning.slack_set_channel(p_tenant UUID, p_channel_id TEXT, p_channel_name TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_channel_id, '') !~ '^[A-Z0-9]{6,20}$' THEN RAISE EXCEPTION 'Choose a channel'; END IF;
  UPDATE planning.account_links SET settings = settings || jsonb_build_object('channel_id', p_channel_id, 'channel_name', left(p_channel_name, 80))
   WHERE tenant_id = p_tenant AND provider = 'slack' AND user_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connect Slack first'; END IF;
END;
$$;

-- Returns the old tokens so the route can revoke them at the provider, then forgets everything
CREATE OR REPLACE FUNCTION planning.link_disconnect(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r planning.account_links; tok TEXT;
BEGIN
  PERFORM planning.link_require(p_tenant, p_provider);
  r := planning.link_row(p_tenant, p_provider);
  IF r.id IS NULL THEN RETURN json_build_object('tokens', NULL); END IF;
  SELECT decrypted_secret INTO tok FROM vault.decrypted_secrets WHERE id = r.token_secret_id;
  DELETE FROM vault.secrets WHERE id = r.token_secret_id;
  DELETE FROM planning.account_links WHERE id = r.id;
  IF p_provider = 'slack' THEN
    DELETE FROM planning.slack_people WHERE tenant_id = p_tenant;
    DELETE FROM planning.slack_actions WHERE tenant_id = p_tenant;
  END IF;
  RETURN json_build_object('tokens', tok::jsonb);
END;
$$;

-- What the Connectors page shows
CREATE OR REPLACE FUNCTION planning.links_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE out JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT json_build_object(
    'links', coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'status', l.status, 'email', l.account_email, 'name', l.account_name,
        'connected_at', l.connected_at, 'last_used_at', l.last_used_at, 'last_error', l.last_error, 'last_result', l.last_result,
        'channel_name', l.settings->>'channel_name', 'channel_id', l.settings->>'channel_id'))
      FROM planning.account_links l WHERE l.tenant_id = p_tenant AND (l.user_id IS NULL OR l.user_id = auth.uid())), '[]'::json),
    'slack_linked_me', EXISTS (SELECT 1 FROM planning.slack_people sp WHERE sp.tenant_id = p_tenant AND sp.user_id = auth.uid()),
    'bank_feeds', coalesce((SELECT json_agg(json_build_object('provider', c.provider, 'status', c.status, 'institution', c.institution_name,
        'last_sync_at', c.last_sync_at, 'last_error', c.last_error))
      FROM accounting.feed_connections c WHERE c.tenant_id = p_tenant AND c.provider <> 'file' AND c.status <> 'disconnected'), '[]'::json)
  ) INTO out;
  RETURN out;
END;
$$;

-- ---------------------------------------------------------------- Slack approvals

-- Ideas waiting for a decision, each with a fresh one-time button token (owners and admins only)
CREATE OR REPLACE FUNCTION planning.slack_pending(p_tenant UUID, p_limit INT DEFAULT 10)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p RECORD; tok TEXT; items JSONB := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR p IN SELECT id, title, summary, category, created_at FROM brain.proposals
            WHERE tenant_id = p_tenant AND status = 'pending' AND expires_at > now()
            ORDER BY created_at DESC LIMIT least(greatest(coalesce(p_limit, 10), 1), 25)
  LOOP
    tok := encode(extensions.gen_random_bytes(24), 'hex');
    INSERT INTO planning.slack_actions (token_hash, tenant_id, proposal_id) VALUES (encode(extensions.digest(tok, 'sha256'), 'hex'), p_tenant, p.id);
    items := items || jsonb_build_object('id', p.id, 'title', p.title, 'summary', p.summary, 'category', p.category, 'token', tok);
  END LOOP;
  DELETE FROM planning.slack_actions WHERE expires_at < now() - interval '1 day';
  RETURN items::json;
END;
$$;

-- Called by the Slack interactivity route after it checks Slack's signature. The token is
-- unguessable and single-use; the Slack user must be linked to an owner or admin of that company,
-- and the decision then runs through brain.decide as that person, with all of its checks.
CREATE OR REPLACE FUNCTION planning.slack_act(p_token TEXT, p_team TEXT, p_slack_user TEXT, p_decision TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a planning.slack_actions; who UUID; result JSON;
BEGIN
  IF p_decision NOT IN ('approve', 'reject') THEN RAISE EXCEPTION 'Choose approve or reject'; END IF;
  SELECT * INTO a FROM planning.slack_actions WHERE token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') FOR UPDATE;
  IF a.token_hash IS NULL OR a.used_at IS NOT NULL OR a.expires_at < now() THEN RAISE EXCEPTION 'This button has expired. Open Get-ly to decide.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM planning.account_links l WHERE l.tenant_id = a.tenant_id AND l.provider = 'slack' AND l.external_id = p_team) THEN
    RAISE EXCEPTION 'This Slack workspace is not connected to that company';
  END IF;
  SELECT user_id INTO who FROM planning.slack_people WHERE slack_team = p_team AND slack_user = p_slack_user AND tenant_id = a.tenant_id;
  IF who IS NULL THEN RAISE EXCEPTION 'Link your Slack user in Get-ly (Integrations, Connectors) before deciding from Slack'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', who::text, true);
  result := brain.decide(a.proposal_id, p_decision, 'Decided in Slack');
  UPDATE planning.slack_actions SET used_at = now() WHERE proposal_id = a.proposal_id;
  RETURN result;
END;
$$;

-- ---------------------------------------------------------------- GoCardless Bank Account Data

-- The requisition id saved on a pending feed (the route needs it after the bank sends the person back)
CREATE OR REPLACE FUNCTION accounting.feed_pending_item(p_tenant UUID, p_connection UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c accounting.feed_connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.feed_connections WHERE id = p_connection AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
  RETURN json_build_object('provider', c.provider, 'account_id', c.account_id, 'item', c.external_item_id, 'status', c.status);
END;
$$;

REVOKE ALL ON FUNCTION planning.link_require(UUID, TEXT), planning.link_row(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  planning.link_begin(UUID, TEXT), planning.link_complete(UUID, TEXT, TEXT, JSONB, JSONB), planning.slack_link_person(UUID, TEXT, TEXT, TEXT),
  planning.link_tokens(UUID, TEXT), planning.link_save_tokens(UUID, TEXT, JSONB, TIMESTAMPTZ), planning.link_result(UUID, TEXT, BOOLEAN, TEXT, JSONB),
  planning.slack_set_channel(UUID, TEXT, TEXT), planning.link_disconnect(UUID, TEXT), planning.links_overview(UUID), planning.slack_pending(UUID, INT),
  accounting.feed_pending_item(UUID, UUID)
TO authenticated;
REVOKE ALL ON FUNCTION planning.slack_act(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION planning.slack_act(TEXT, TEXT, TEXT, TEXT) TO anon, authenticated;
