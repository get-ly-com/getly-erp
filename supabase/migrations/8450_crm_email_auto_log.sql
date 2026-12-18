-- 8450: CRM email auto-log. Every email between staff and known CRM contacts goes on the contact's timeline
-- by itself, like HubSpot's inbox sync.
--
-- Before this, only replies to emails sent from the CRM were logged (migration 872). Now, for each connected
-- Gmail or Outlook mailbox with a read scope (planning.account_links, migration 260), recent sent and received
-- messages are fetched by the Next route POST /api/crm/email-sync (frontend/lib/crmEmailSync.ts). The other
-- party's address (lower case, exact) is matched against crm.contacts.email of that company. Each matched
-- message is recorded once per contact (dedupe on the provider message id, e.g. "gmail:<id>", the same id
-- format the reply check uses) as an 'email' entry in crm.activities, the same timeline replies go on.
-- Only the subject, a short snippet (never the full body), direction, date and whose mailbox it was are kept.
--
-- Switches
--   crm.email_sync_settings.enabled    One per company, OFF until an owner or admin turns it on.
--   crm.email_sync_settings.never_log  Addresses or domains never logged (e.g. gmail.com, a lawyer's address).
--   crm.email_sync_opt_outs            Anyone can keep their own mailbox out, whatever the company setting.
--
-- Not logged: messages already on the timeline as a CRM email or a found reply, messages to or from
-- addresses on the never-log list, messages that match no contact, drafts, chats, spam and trash.
--
-- Runs like the reply check: signed in ("Sync now", my own mailboxes) or a pg_cron kick every 15 minutes. Either
-- way the messages are recorded only through the key-gated crm.email_sync_srv_record (the route fetched them). Tokens refreshed by the background run are saved with
-- crm.email_reply_srv_save_tokens (872). Nothing happens until a company turns it on and a mailbox is
-- connected with read access.
--
-- Delete path: crm.forget_synced_emails removes one person's synced entries (log rows and timeline entries).
-- Additive only. Every UPDATE and DELETE has a WHERE (pg_safeupdate).

-- ---------------------------------------------------------------- Tables

CREATE TABLE IF NOT EXISTS crm.email_sync_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  never_log TEXT[] NOT NULL DEFAULT '{}',
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS crm.email_sync_opt_outs (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

-- One row per message per contact. The unique index is the dedupe.
CREATE TABLE IF NOT EXISTS crm.email_sync_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  provider TEXT NOT NULL CHECK (provider IN ('gmail', 'outlook')),
  mailbox TEXT,
  external_id TEXT NOT NULL,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE CASCADE,
  activity_id UUID REFERENCES crm.activities(id) ON DELETE SET NULL,
  direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),
  address TEXT NOT NULL,
  subject TEXT,
  snippet TEXT,
  message_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS email_sync_log_once ON crm.email_sync_log (tenant_id, provider, external_id, contact_id);
CREATE INDEX IF NOT EXISTS email_sync_log_contact ON crm.email_sync_log (contact_id, message_at DESC);
CREATE INDEX IF NOT EXISTS email_sync_log_user ON crm.email_sync_log (tenant_id, user_id);

-- When each mailbox was last synced, how far it got, and any error
CREATE TABLE IF NOT EXISTS crm.email_sync_polls (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('gmail', 'outlook')),
  last_synced_at TIMESTAMPTZ,
  synced_until TIMESTAMPTZ,
  last_logged INT NOT NULL DEFAULT 0,
  last_error TEXT,
  PRIMARY KEY (tenant_id, user_id, provider)
);

-- Matching contacts by address
CREATE INDEX IF NOT EXISTS idx_crm_contacts_email_lower ON crm.contacts (tenant_id, lower(btrim(email))) WHERE email IS NOT NULL;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['email_sync_settings', 'email_sync_opt_outs', 'email_sync_log', 'email_sync_polls'] LOOP
    EXECUTE format('ALTER TABLE crm.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON crm.%I', t);
    EXECUTE format($p$CREATE POLICY tenant_rows ON crm.%I FOR SELECT TO authenticated USING (tenant_id IN (
      SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())))$p$, t);
    EXECUTE format('REVOKE ALL ON crm.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON crm.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- Helpers (internal)

CREATE OR REPLACE FUNCTION crm.email_sync_row(p_tenant UUID)
RETURNS crm.email_sync_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r crm.email_sync_settings;
BEGIN
  SELECT * INTO r FROM crm.email_sync_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN r.tenant_id := p_tenant; r.enabled := false; r.never_log := '{}'; END IF;
  RETURN r;
END $$;

-- True when the address is on the never-log list, as a whole address or as its domain
CREATE OR REPLACE FUNCTION crm.email_sync_blocked(p_list TEXT[], p_address TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM unnest(coalesce(p_list, '{}')) e
    WHERE e = p_address OR ltrim(e, '@') = split_part(p_address, '@', 2))
$$;

-- Is this person's mailbox synced? Company on, person a member and not opted out.
CREATE OR REPLACE FUNCTION crm.email_sync_allowed(p_tenant UUID, p_user UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (crm.email_sync_row(p_tenant)).enabled
    AND EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = p_user)
    AND NOT EXISTS (SELECT 1 FROM crm.email_sync_opt_outs o WHERE o.tenant_id = p_tenant AND o.user_id = p_user)
$$;

-- Records a batch of messages from one mailbox. Each message:
--   { id, direction: 'in'|'out', from, to: [addresses], at, subject, snippet }
-- The other party is "from" for received mail and every "to" (and cc) for sent mail. Returns how many
-- timeline entries were added.
CREATE OR REPLACE FUNCTION crm.email_sync_apply(p_tenant UUID, p_user UUID, p_provider TEXT, p_messages JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  cfg crm.email_sync_settings := crm.email_sync_row(p_tenant);
  v_mailbox TEXT;
  msg JSONB;
  v_ext TEXT; v_dir TEXT; v_at TIMESTAMPTZ; v_subject TEXT; v_snippet TEXT;
  v_addresses TEXT[];
  c RECORD;
  v_activity UUID;
  v_log UUID;
  added INT := 0;
BEGIN
  IF p_provider NOT IN ('gmail', 'outlook') THEN RAISE EXCEPTION 'Unknown mailbox'; END IF;
  IF jsonb_typeof(p_messages) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Messages must be a list'; END IF;
  IF jsonb_array_length(p_messages) > 200 THEN RAISE EXCEPTION 'Too many messages at once'; END IF;
  IF NOT crm.email_sync_allowed(p_tenant, p_user) THEN RETURN 0; END IF;
  SELECT lower(btrim(account_email)) INTO v_mailbox FROM planning.account_links
    WHERE tenant_id = p_tenant AND user_id = p_user AND provider = p_provider;

  FOR msg IN SELECT * FROM jsonb_array_elements(p_messages) LOOP
    v_ext := left(btrim(coalesce(msg->>'id', '')), 300);
    v_dir := msg->>'direction';
    IF v_ext = '' OR v_ext NOT LIKE p_provider || ':%' OR v_dir NOT IN ('in', 'out') THEN CONTINUE; END IF;
    BEGIN v_at := least((msg->>'at')::timestamptz, now()); EXCEPTION WHEN OTHERS THEN CONTINUE; END;
    IF v_at IS NULL THEN CONTINUE; END IF;
    v_subject := left(coalesce(nullif(btrim(msg->>'subject'), ''), '(no subject)'), 200);
    v_snippet := nullif(left(btrim(coalesce(msg->>'snippet', '')), 300), '');

    IF v_dir = 'in' THEN
      v_addresses := ARRAY[lower(btrim(coalesce(msg->>'from', '')))];
    ELSE
      SELECT coalesce(array_agg(DISTINCT lower(btrim(a))), '{}') INTO v_addresses
        FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(msg->'to') = 'array' THEN msg->'to' ELSE '[]'::jsonb END) a;
    END IF;
    v_addresses := ARRAY(SELECT a FROM unnest(v_addresses) a
      WHERE a ~ '^[^\s@<>()'',;"]+@[^\s@<>()'',;"]+$' AND a IS DISTINCT FROM v_mailbox
        AND NOT crm.email_sync_blocked(cfg.never_log, a) LIMIT 20);
    IF cardinality(v_addresses) = 0 THEN CONTINUE; END IF;

    -- Already on the timeline as a reply the reply check found
    IF EXISTS (SELECT 1 FROM crm.email_events e WHERE e.tenant_id = p_tenant AND e.kind = 'replied' AND e.external_id = v_ext) THEN CONTINUE; END IF;

    FOR c IN
      SELECT DISTINCT ON (ct.id) ct.id, ct.company_id, lower(btrim(ct.email)) AS address FROM crm.contacts ct
      WHERE ct.tenant_id = p_tenant AND ct.email IS NOT NULL AND lower(btrim(ct.email)) = ANY (v_addresses)
      ORDER BY ct.id LIMIT 10
    LOOP
      -- Sent from the CRM itself (it is already on the timeline as a CRM email)
      IF v_dir = 'out' AND EXISTS (SELECT 1 FROM crm.emails m WHERE m.tenant_id = p_tenant AND m.sent_by = p_user
          AND m.to_address = c.address AND m.status = 'sent' AND m.subject = v_subject
          AND m.sent_at AT TIME ZONE 'UTC' BETWEEN v_at - interval '15 minutes' AND v_at + interval '15 minutes') THEN
        CONTINUE;
      END IF;

      INSERT INTO crm.email_sync_log (tenant_id, user_id, provider, mailbox, external_id, contact_id, direction, address, subject, snippet, message_at)
        VALUES (p_tenant, p_user, p_provider, v_mailbox, v_ext, c.id, v_dir, c.address, v_subject, v_snippet, v_at)
        ON CONFLICT (tenant_id, provider, external_id, contact_id) DO NOTHING
        RETURNING id INTO v_log;
      IF v_log IS NULL THEN CONTINUE; END IF;

      INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, contact_id, company_id, owner_id, created_by)
        VALUES (p_tenant, 'email', left(CASE v_dir WHEN 'in' THEN 'Email from ' ELSE 'Email to ' END || c.address || ': ' || v_subject, 200),
          left(CASE v_dir WHEN 'in' THEN 'Received in ' ELSE 'Sent from ' END || initcap(p_provider)
            || coalesce(' (' || v_mailbox || ')', '') || '. Logged automatically.'
            || coalesce(E'\n\n' || v_snippet, ''), 1000),
          v_at AT TIME ZONE 'UTC', c.id, c.company_id, p_user, p_user)
        RETURNING id INTO v_activity;
      UPDATE crm.email_sync_log SET activity_id = v_activity WHERE id = v_log;
      added := added + 1;
      v_log := NULL;
    END LOOP;
  END LOOP;
  RETURN added;
END $$;

CREATE OR REPLACE FUNCTION crm.email_sync_mark(p_tenant UUID, p_user UUID, p_provider TEXT, p_logged INT, p_error TEXT, p_until TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_provider NOT IN ('gmail', 'outlook') THEN RAISE EXCEPTION 'Unknown mailbox'; END IF;
  INSERT INTO crm.email_sync_polls (tenant_id, user_id, provider, last_synced_at, synced_until, last_logged, last_error)
    VALUES (p_tenant, p_user, p_provider, now(), CASE WHEN p_error IS NULL THEN least(p_until, now()) END,
      greatest(coalesce(p_logged, 0), 0), left(p_error, 300))
    ON CONFLICT (tenant_id, user_id, provider) DO UPDATE SET last_synced_at = now(),
      -- Only move forward after a clean run, so a failed run is tried again from the same point
      synced_until = CASE WHEN p_error IS NULL AND p_until IS NOT NULL
        THEN greatest(coalesce(crm.email_sync_polls.synced_until, '-infinity'), least(p_until, now())) ELSE crm.email_sync_polls.synced_until END,
      last_logged = EXCLUDED.last_logged, last_error = EXCLUDED.last_error;
END $$;

-- Where a mailbox's next fetch starts: where the last clean run got to, with an hour of overlap
-- (the dedupe takes care of repeats), or 7 days back the first time.
CREATE OR REPLACE FUNCTION crm.email_sync_since(p_tenant UUID, p_user UUID, p_provider TEXT)
RETURNS TIMESTAMPTZ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT greatest(coalesce((SELECT p.synced_until FROM crm.email_sync_polls p
    WHERE p.tenant_id = p_tenant AND p.user_id = p_user AND p.provider = p_provider), now() - interval '7 days') - interval '1 hour',
    now() - interval '30 days')
$$;

-- ---------------------------------------------------------------- Signed in: my own mailboxes

CREATE OR REPLACE FUNCTION crm.email_sync_targets(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    -- The caller's own id as the database sees it; the route records "Sync now" messages under this id
    'user', auth.uid(),
    'enabled', (crm.email_sync_row(p_tenant)).enabled,
    'opted_out', EXISTS (SELECT 1 FROM crm.email_sync_opt_outs WHERE tenant_id = p_tenant AND user_id = auth.uid()),
    'mailboxes', coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'email', l.account_email, 'scopes', l.scopes,
        'can_read', crm.email_scope_can_read(l.provider, l.scopes), 'since', crm.email_sync_since(p_tenant, auth.uid(), l.provider)))
      FROM planning.account_links l WHERE l.tenant_id = p_tenant AND l.user_id = auth.uid() AND l.provider IN ('gmail', 'outlook')), '[]'::json));
END $$;

-- Recording is server-key only (crm.email_sync_srv_record): the Next route fetches the messages from the provider
-- itself and records them, so a signed-in member can never hand in made-up messages to forge timeline entries.

CREATE OR REPLACE FUNCTION crm.email_sync_polled(p_tenant UUID, p_provider TEXT, p_logged INT, p_error TEXT, p_until TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  PERFORM crm.email_sync_mark(p_tenant, auth.uid(), p_provider, p_logged, p_error, p_until);
END $$;

-- ---------------------------------------------------------------- Background sync (key-gated, for the cron)

-- Mailboxes due a sync: read scope, company on, owner a member and not opted out, not synced in 14 minutes.
-- Each is claimed (last_synced_at) so two runs don't sync it twice. Includes the tokens.
CREATE OR REPLACE FUNCTION crm.email_sync_srv_due(p_key TEXT, p_limit INT DEFAULT 10)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE out JSONB := '[]'::jsonb; r RECORD; tok TEXT;
BEGIN
  PERFORM analytics.check_key(p_key);
  FOR r IN
    SELECT l.* FROM planning.account_links l
    LEFT JOIN crm.email_sync_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
    WHERE l.provider IN ('gmail', 'outlook') AND l.user_id IS NOT NULL AND crm.email_scope_can_read(l.provider, l.scopes)
      AND crm.email_sync_allowed(l.tenant_id, l.user_id)
      AND (p.last_synced_at IS NULL OR p.last_synced_at < now() - interval '14 minutes')
    ORDER BY p.last_synced_at NULLS FIRST
    LIMIT greatest(1, least(coalesce(p_limit, 10), 25))
  LOOP
    INSERT INTO crm.email_sync_polls (tenant_id, user_id, provider, last_synced_at)
      VALUES (r.tenant_id, r.user_id, r.provider, now())
      ON CONFLICT (tenant_id, user_id, provider) DO UPDATE SET last_synced_at = now();
    SELECT decrypted_secret INTO tok FROM vault.decrypted_secrets WHERE id = r.token_secret_id;
    out := out || jsonb_build_object('tenant', r.tenant_id, 'user', r.user_id, 'provider', r.provider, 'mailbox', r.account_email,
      'scopes', r.scopes, 'expires_at', r.expires_at, 'tokens', tok::jsonb, 'since', crm.email_sync_since(r.tenant_id, r.user_id, r.provider));
  END LOOP;
  RETURN out;
END $$;

CREATE OR REPLACE FUNCTION crm.email_sync_srv_record(p_key TEXT, p_tenant UUID, p_user UUID, p_provider TEXT, p_messages JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  RETURN crm.email_sync_apply(p_tenant, p_user, p_provider, p_messages);
END $$;

CREATE OR REPLACE FUNCTION crm.email_sync_srv_polled(p_key TEXT, p_tenant UUID, p_user UUID, p_provider TEXT, p_logged INT, p_error TEXT, p_until TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  PERFORM crm.email_sync_mark(p_tenant, p_user, p_provider, p_logged, p_error, p_until);
END $$;

-- pg_cron: when any mailbox is due, wake the Next route (same server key as the reply check)
CREATE OR REPLACE FUNCTION crm.email_sync_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM planning.account_links l
    LEFT JOIN crm.email_sync_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
    WHERE l.provider IN ('gmail', 'outlook') AND l.user_id IS NOT NULL AND crm.email_scope_can_read(l.provider, l.scopes)
      AND crm.email_sync_allowed(l.tenant_id, l.user_id)
      AND (p.last_synced_at IS NULL OR p.last_synced_at < now() - interval '14 minutes')) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/crm/email-sync',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $$;

-- ---------------------------------------------------------------- Settings

CREATE OR REPLACE FUNCTION crm.email_sync_settings(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cfg crm.email_sync_settings; v_manager BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  cfg := crm.email_sync_row(p_tenant);
  v_manager := EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
  RETURN json_build_object('enabled', cfg.enabled, 'never_log', to_json(cfg.never_log), 'updated_at', cfg.updated_at,
    'can_manage', v_manager,
    'opted_out', EXISTS (SELECT 1 FROM crm.email_sync_opt_outs WHERE tenant_id = p_tenant AND user_id = auth.uid()),
    'logged_7d', (SELECT count(*) FROM crm.email_sync_log WHERE tenant_id = p_tenant AND created_at > now() - interval '7 days'),
    'mailboxes', coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'email', l.account_email,
        'can_read', crm.email_scope_can_read(l.provider, l.scopes), 'last_synced_at', p.last_synced_at,
        'synced_until', p.synced_until, 'last_logged', coalesce(p.last_logged, 0), 'last_error', p.last_error))
      FROM planning.account_links l
      LEFT JOIN crm.email_sync_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
      WHERE l.tenant_id = p_tenant AND l.user_id = auth.uid() AND l.provider IN ('gmail', 'outlook')), '[]'::json),
    -- Owners and admins see every mailbox in the company, to spot errors. No message content here.
    'team', CASE WHEN v_manager THEN coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'email', l.account_email,
        'can_read', crm.email_scope_can_read(l.provider, l.scopes),
        'opted_out', EXISTS (SELECT 1 FROM crm.email_sync_opt_outs o WHERE o.tenant_id = l.tenant_id AND o.user_id = l.user_id),
        'last_synced_at', p.last_synced_at, 'last_logged', coalesce(p.last_logged, 0), 'last_error', p.last_error) ORDER BY l.account_email)
      FROM planning.account_links l
      LEFT JOIN crm.email_sync_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
      WHERE l.tenant_id = p_tenant AND l.user_id IS NOT NULL AND l.provider IN ('gmail', 'outlook')), '[]'::json) ELSE '[]'::json END);
END $$;

-- Owners and admins: on or off, and the never-log list (addresses or domains, up to 200)
CREATE OR REPLACE FUNCTION crm.save_email_sync(p_tenant UUID, p_enabled BOOLEAN, p_never_log TEXT[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_list TEXT[]; bad TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v_list := ARRAY(SELECT DISTINCT lower(ltrim(btrim(e), '@')) FROM unnest(coalesce(p_never_log, '{}')) e WHERE btrim(e) <> '');
  IF cardinality(v_list) > 200 THEN RAISE EXCEPTION 'The never-log list can have up to 200 entries'; END IF;
  SELECT e INTO bad FROM unnest(v_list) e
    WHERE length(e) > 254 OR NOT (e ~ '^[^\s@<>()'',;"]+@[^\s@<>()'',;"]+\.[^\s@<>()'',;"]+$' OR e ~ '^[a-z0-9-]+(\.[a-z0-9-]+)+$') LIMIT 1;
  IF bad IS NOT NULL THEN RAISE EXCEPTION '"%" is not an email address or a domain', bad; END IF;
  INSERT INTO crm.email_sync_settings (tenant_id, enabled, never_log, updated_by, updated_at)
    VALUES (p_tenant, coalesce(p_enabled, false), v_list, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, never_log = EXCLUDED.never_log, updated_by = auth.uid(), updated_at = now();
  RETURN crm.email_sync_settings(p_tenant);
END $$;

-- Anyone: keep my own mailbox out of the sync (or back in)
CREATE OR REPLACE FUNCTION crm.set_email_sync_opt_out(p_tenant UUID, p_out BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_out, false) THEN
    INSERT INTO crm.email_sync_opt_outs (tenant_id, user_id) VALUES (p_tenant, auth.uid()) ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM crm.email_sync_opt_outs WHERE tenant_id = p_tenant AND user_id = auth.uid();
  END IF;
  RETURN crm.email_sync_settings(p_tenant);
END $$;

-- Delete path: remove everything synced from my mailboxes (or, for owners and admins, from one person's)
CREATE OR REPLACE FUNCTION crm.forget_synced_emails(p_tenant UUID, p_user UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user UUID := coalesce(p_user, auth.uid()); n INT;
BEGIN
  IF v_user = auth.uid() THEN PERFORM accounting.require_member(p_tenant); ELSE PERFORM accounting.require_manager(p_tenant); END IF;
  DELETE FROM crm.activities a WHERE a.tenant_id = p_tenant
    AND a.id IN (SELECT l.activity_id FROM crm.email_sync_log l WHERE l.tenant_id = p_tenant AND l.user_id = v_user AND l.activity_id IS NOT NULL);
  DELETE FROM crm.email_sync_log WHERE tenant_id = p_tenant AND user_id = v_user;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN json_build_object('removed', n);
END $$;

-- ---------------------------------------------------------------- Grants

REVOKE ALL ON FUNCTION crm.email_sync_row(UUID), crm.email_sync_blocked(TEXT[], TEXT), crm.email_sync_allowed(UUID, UUID),
  crm.email_sync_apply(UUID, UUID, TEXT, JSONB), crm.email_sync_mark(UUID, UUID, TEXT, INT, TEXT, TIMESTAMPTZ),
  crm.email_sync_since(UUID, UUID, TEXT), crm.email_sync_kick()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.email_sync_targets(UUID),
  crm.email_sync_polled(UUID, TEXT, INT, TEXT, TIMESTAMPTZ), crm.email_sync_settings(UUID),
  crm.save_email_sync(UUID, BOOLEAN, TEXT[]), crm.set_email_sync_opt_out(UUID, BOOLEAN), crm.forget_synced_emails(UUID, UUID),
  crm.email_sync_srv_due(TEXT, INT), crm.email_sync_srv_record(TEXT, UUID, UUID, TEXT, JSONB),
  crm.email_sync_srv_polled(TEXT, UUID, UUID, TEXT, INT, TEXT, TIMESTAMPTZ)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.email_sync_targets(UUID),
  crm.email_sync_polled(UUID, TEXT, INT, TEXT, TIMESTAMPTZ), crm.email_sync_settings(UUID),
  crm.save_email_sync(UUID, BOOLEAN, TEXT[]), crm.set_email_sync_opt_out(UUID, BOOLEAN), crm.forget_synced_emails(UUID, UUID)
  TO authenticated;
-- By server key (the background sync)
GRANT EXECUTE ON FUNCTION crm.email_sync_srv_due(TEXT, INT), crm.email_sync_srv_record(TEXT, UUID, UUID, TEXT, JSONB),
  crm.email_sync_srv_polled(TEXT, UUID, UUID, TEXT, INT, TEXT, TIMESTAMPTZ)
  TO anon, authenticated;

-- Every 15 minutes, offset from the reply check; does nothing until a company turns sync on
SELECT cron.unschedule('crm-email-sync') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'crm-email-sync');
SELECT cron.schedule('crm-email-sync', '7-59/15 * * * *', 'SELECT crm.email_sync_kick()');

NOTIFY pgrst, 'reload schema';
