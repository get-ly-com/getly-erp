-- 872: CRM email tracking. Opens, clicks and replies for email sent from the CRM (crm.emails), and
-- sequences that stop by themselves when someone replies.
--
-- Opens and clicks
--   crm.start_email now also returns an HTML copy of the message when the company has tracking on
--   (crm.email_tracking, off until a manager turns it on). Links in it go through
--   <app>/api/crm/t/<token>?l=N and an open pixel loads <app>/api/crm/t/<token>?o=1 (a Next API route).
--   The token is the email id plus an HMAC-SHA256 of it under a secret that never leaves the database
--   (crm.email_tracking_key), so tokens can't be guessed or made up. The route only ever answers with a
--   1x1 GIF or a redirect to the link that was in the email; it never shows anything about the email.
--   The crm-service sends the HTML copy next to the plain text (backend/services/crm-service/server.js).
--   Opens are a hint only: Apple Mail Privacy Protection and some company filters load every pixel.
--
-- Replies
--   Gmail and Outlook are connected with send-only scopes today (gmail.send, Mail.Send), so the
--   mailbox can't be read. Everything else is here: crm.email_reply_targets / crm.email_reply_found for
--   a signed-in check (POST /api/crm/email-replies), key-gated crm.email_reply_srv_* functions and a
--   pg_cron kick every 15 minutes for the background check. Both only touch accounts whose granted
--   scopes include a read scope (gmail.readonly / gmail.modify, Mail.Read / Mail.ReadBasic), so they do
--   nothing until a read scope is added to the connector and people reconnect.
--   Works today: "Mark replied" (crm.mark_email_replied), and replies that reach the Chat shared inbox
--   (chat.email_messages, migration 802) from the address an email went to.
--   A reply puts a "Reply" email entry on the timeline and stops every live sequence for that contact.
--
-- Additive only. Every UPDATE and DELETE has a WHERE (pg_safeupdate).

-- ---------------------------------------------------------------- Tables

ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS tracked BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS links JSONB;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS opened_at TIMESTAMPTZ;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS open_count INT NOT NULL DEFAULT 0;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS clicked_at TIMESTAMPTZ;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS click_count INT NOT NULL DEFAULT 0;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS replied_at TIMESTAMPTZ;
ALTER TABLE crm.emails ADD COLUMN IF NOT EXISTS reply_source TEXT;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'emails_reply_source_check' AND conrelid = 'crm.emails'::regclass) THEN
    ALTER TABLE crm.emails ADD CONSTRAINT emails_reply_source_check
      CHECK (reply_source IS NULL OR reply_source IN ('gmail', 'outlook', 'inbox', 'manual'));
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_crm_emails_awaiting ON crm.emails (sent_by, sent_at) WHERE status = 'sent' AND replied_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_crm_emails_to ON crm.emails (tenant_id, to_address);

-- One per company. Tracking starts off; a manager turns it on in CRM settings.
CREATE TABLE IF NOT EXISTS crm.email_tracking (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  track_opens BOOLEAN NOT NULL DEFAULT false,
  track_clicks BOOLEAN NOT NULL DEFAULT false,
  detect_replies BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- What happened to each email: opened, clicked (which link), replied (where we saw it)
CREATE TABLE IF NOT EXISTS crm.email_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  email_id UUID NOT NULL REFERENCES crm.emails(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('opened', 'clicked', 'replied')),
  link_index INT,
  url TEXT,
  source TEXT,
  external_id TEXT,
  subject TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS email_events_email ON crm.email_events (email_id, created_at DESC);
CREATE INDEX IF NOT EXISTS email_events_tenant ON crm.email_events (tenant_id, created_at DESC);
-- The same mailbox message is only counted once
CREATE UNIQUE INDEX IF NOT EXISTS email_events_reply_once ON crm.email_events (email_id, external_id) WHERE kind = 'replied' AND external_id IS NOT NULL;

-- When each connected mailbox was last checked for replies
CREATE TABLE IF NOT EXISTS crm.email_reply_polls (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('gmail', 'outlook')),
  last_polled_at TIMESTAMPTZ,
  last_found INT NOT NULL DEFAULT 0,
  last_error TEXT,
  PRIMARY KEY (tenant_id, user_id, provider)
);

-- The signing secret. No grants and no policies: only the functions below read it.
CREATE TABLE IF NOT EXISTS crm.email_tracking_key (
  id BOOLEAN PRIMARY KEY DEFAULT true CHECK (id),
  secret BYTEA NOT NULL DEFAULT extensions.gen_random_bytes(32)
);
INSERT INTO crm.email_tracking_key (id) VALUES (true) ON CONFLICT (id) DO NOTHING;
ALTER TABLE crm.email_tracking_key ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.email_tracking_key FROM PUBLIC, anon, authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['email_tracking', 'email_events', 'email_reply_polls'] LOOP
    EXECUTE format('ALTER TABLE crm.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON crm.%I', t);
    EXECUTE format($p$CREATE POLICY tenant_rows ON crm.%I FOR SELECT TO authenticated USING (tenant_id IN (
      SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())))$p$, t);
    EXECUTE format('REVOKE ALL ON crm.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON crm.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- Tokens and HTML

-- 64 hex characters: the email id, then the first 128 bits of its HMAC
CREATE OR REPLACE FUNCTION crm.email_token(p_email UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT replace(p_email::text, '-', '') || left(encode(extensions.hmac(convert_to(p_email::text, 'UTF8'), k.secret, 'sha256'), 'hex'), 32)
  FROM crm.email_tracking_key k WHERE k.id
$$;

-- The email a token belongs to, or null if it is not one of ours
CREATE OR REPLACE FUNCTION crm.email_from_token(p_token TEXT)
RETURNS UUID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  v_id := left(p_token, 32)::uuid;
  IF crm.email_token(v_id) IS DISTINCT FROM p_token THEN RETURN NULL; END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION crm.email_tracking_row(p_tenant UUID)
RETURNS crm.email_tracking LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r crm.email_tracking;
BEGIN
  SELECT * INTO r FROM crm.email_tracking WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    r.tenant_id := p_tenant; r.track_opens := false; r.track_clicks := false; r.detect_replies := true;
  END IF;
  RETURN r;
END $$;

CREATE OR REPLACE FUNCTION crm.email_esc(p_text TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT replace(replace(replace(replace(replace(coalesce(p_text, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;')
$$;

-- The plain-text message as simple HTML: web addresses become links (through the click tracker when
-- clicks are tracked, up to 50), line breaks are kept, and the open pixel goes at the end.
CREATE OR REPLACE FUNCTION crm.email_html(p_body TEXT, p_token TEXT, p_opens BOOLEAN, p_clicks BOOLEAN, OUT html TEXT, OUT links JSONB)
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
  pattern TEXT := '(https?://[^\s<>"'']*[^\s<>"''.,;:!?)\]])';
  parts TEXT[];
  urls TEXT[];
  base TEXT := accounting.app_url() || '/api/crm/t/' || p_token;
  out TEXT := '';
  i INT;
  n INT := 0;
BEGIN
  links := '[]'::jsonb;
  parts := regexp_split_to_array(coalesce(p_body, ''), pattern);
  urls := ARRAY(SELECT m[1] FROM regexp_matches(coalesce(p_body, ''), pattern, 'g') m);
  FOR i IN 1 .. cardinality(parts) LOOP
    out := out || replace(crm.email_esc(parts[i]), E'\n', '<br>');
    IF i <= cardinality(urls) THEN
      IF p_clicks AND n < 50 THEN
        out := out || '<a href="' || base || '?l=' || n || '">' || crm.email_esc(urls[i]) || '</a>';
        links := links || jsonb_build_array(left(urls[i], 2000));
        n := n + 1;
      ELSE
        out := out || '<a href="' || crm.email_esc(urls[i]) || '">' || crm.email_esc(urls[i]) || '</a>';
      END IF;
    END IF;
  END LOOP;
  html := '<!doctype html><html><head><meta charset="utf-8"></head><body>'
    || '<div style="font-family:Arial,Helvetica,sans-serif;font-size:14px;line-height:1.5;color:#17171c">' || out || '</div>'
    || CASE WHEN p_opens THEN '<img src="' || base || '?o=1" width="1" height="1" alt="" style="display:block;border:0;width:1px;height:1px">' ELSE '' END
    || '</body></html>';
END $$;

-- ---------------------------------------------------------------- Sending (start_email, unchanged checks)

CREATE OR REPLACE FUNCTION crm.start_email(
  p_tenant UUID, p_contact UUID, p_lead UUID, p_deal UUID, p_to TEXT, p_subject TEXT, p_body TEXT
)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  address TEXT := lower(btrim(coalesce(p_to, '')));
  allowed TEXT[] := '{}';
  deal crm.deals;
  usage JSON;
  company UUID;
  new_id UUID;
  tenant_name TEXT;
  sender_email TEXT;
  cfg crm.email_tracking;
  v_html TEXT;
  v_links JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF num_nonnulls(p_contact, p_lead, p_deal) = 0 THEN
    RAISE EXCEPTION 'Send from a contact, lead or deal';
  END IF;
  IF p_contact IS NOT NULL AND p_lead IS NOT NULL THEN
    RAISE EXCEPTION 'Send to a contact or a lead, not both';
  END IF;
  IF length(btrim(coalesce(p_subject, ''))) = 0 OR length(p_subject) > 200 THEN
    RAISE EXCEPTION 'Enter a subject of up to 200 characters';
  END IF;
  IF length(btrim(coalesce(p_body, ''))) = 0 OR length(p_body) > 20000 THEN
    RAISE EXCEPTION 'Write a message of up to 20,000 characters';
  END IF;

  IF p_deal IS NOT NULL THEN
    SELECT * INTO deal FROM crm.deals WHERE id = p_deal AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Deal not found';
    END IF;
    company := deal.company_id;
    IF p_contact IS NULL AND p_lead IS NULL THEN
      p_contact := deal.contact_id;
    END IF;
  END IF;

  IF p_contact IS NOT NULL THEN
    SELECT array_remove(ARRAY[lower(btrim(email))], NULL), coalesce(company, company_id) INTO allowed, company
      FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Contact not found';
    END IF;
  ELSIF p_lead IS NOT NULL THEN
    SELECT array_remove(ARRAY[lower(btrim(email))], NULL) INTO allowed
      FROM crm.leads WHERE id = p_lead AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Lead not found';
    END IF;
  END IF;

  IF cardinality(allowed) = 0 THEN
    RAISE EXCEPTION 'Add an email address to this record first';
  END IF;
  IF address = '' THEN
    address := allowed[1];
  END IF;
  IF NOT address = ANY (allowed) THEN
    RAISE EXCEPTION 'You can only email the address saved on this record';
  END IF;
  IF address !~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$' THEN
    RAISE EXCEPTION 'That email address doesn''t look right';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7));
  PERFORM pg_advisory_xact_lock(hashtextextended('crm-email-platform', 7));
  usage := crm.email_usage(p_tenant);
  IF (usage->>'left_today')::int <= 0 THEN
    RAISE EXCEPTION 'Your company has reached today''s email limit. Try again tomorrow.';
  END IF;

  INSERT INTO crm.emails (tenant_id, contact_id, lead_id, deal_id, company_id, to_address, subject, body, sent_by)
    VALUES (p_tenant, p_contact, p_lead, p_deal, company, address, btrim(p_subject), p_body, auth.uid())
    RETURNING id INTO new_id;

  -- Tracking copy, only when the company has it on
  cfg := crm.email_tracking_row(p_tenant);
  IF cfg.track_opens OR cfg.track_clicks THEN
    SELECT h.html, h.links INTO v_html, v_links FROM crm.email_html(p_body, crm.email_token(new_id), cfg.track_opens, cfg.track_clicks) h;
    UPDATE crm.emails SET tracked = true, links = v_links WHERE id = new_id;
  END IF;

  SELECT name INTO tenant_name FROM public.tenants WHERE id = p_tenant;
  SELECT email INTO sender_email FROM auth.users WHERE id = auth.uid();
  RETURN json_build_object('id', new_id, 'to', address, 'subject', btrim(p_subject), 'body', p_body,
    'from_name', tenant_name, 'reply_to', sender_email, 'html', v_html);
END;
$$;

-- ---------------------------------------------------------------- Public tracking (by the email's own signed token)

CREATE OR REPLACE FUNCTION crm.email_track_open(p_token TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := crm.email_from_token(p_token); m crm.emails;
BEGIN
  IF v_id IS NULL THEN RETURN; END IF;
  SELECT * INTO m FROM crm.emails WHERE id = v_id AND tracked AND status IN ('sending', 'sent');
  IF NOT FOUND OR NOT (crm.email_tracking_row(m.tenant_id)).track_opens THEN RETURN; END IF;
  UPDATE crm.emails SET open_count = least(open_count + 1, 10000), opened_at = coalesce(opened_at, now()) WHERE id = m.id;
  -- One open event a minute is plenty; images reload
  IF m.open_count < 200 AND NOT EXISTS (SELECT 1 FROM crm.email_events WHERE email_id = m.id AND kind = 'opened' AND created_at > now() - interval '1 minute') THEN
    INSERT INTO crm.email_events (tenant_id, email_id, kind) VALUES (m.tenant_id, m.id, 'opened');
  END IF;
END $$;

-- The web address behind link N, after counting the click. The link keeps working if tracking is
-- switched off later; it just isn't counted.
CREATE OR REPLACE FUNCTION crm.email_track_click(p_token TEXT, p_link INT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := crm.email_from_token(p_token); m crm.emails; v_url TEXT;
BEGIN
  IF v_id IS NULL OR p_link IS NULL OR p_link < 0 OR p_link > 49 THEN RETURN NULL; END IF;
  SELECT * INTO m FROM crm.emails WHERE id = v_id;
  IF NOT FOUND OR m.links IS NULL THEN RETURN NULL; END IF;
  v_url := m.links->>p_link;
  IF v_url IS NULL OR v_url !~* '^https?://[^\s<>"]+$' THEN RETURN NULL; END IF;
  IF (crm.email_tracking_row(m.tenant_id)).track_clicks THEN
    UPDATE crm.emails SET click_count = least(click_count + 1, 10000), clicked_at = coalesce(clicked_at, now()),
      opened_at = coalesce(opened_at, now()) WHERE id = m.id;
    IF m.click_count < 200 THEN
      INSERT INTO crm.email_events (tenant_id, email_id, kind, link_index, url) VALUES (m.tenant_id, m.id, 'clicked', p_link, left(v_url, 1000));
    END IF;
  END IF;
  RETURN v_url;
END $$;

-- ---------------------------------------------------------------- Replies

-- Internal: record a reply once, put it on the timeline and stop the contact's live sequences
CREATE OR REPLACE FUNCTION crm.apply_email_reply(p_email UUID, p_source TEXT, p_external TEXT, p_at TIMESTAMPTZ, p_subject TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m crm.emails; v_at TIMESTAMPTZ := least(coalesce(p_at, now()), now()); stopped INT := 0;
BEGIN
  IF p_source NOT IN ('gmail', 'outlook', 'inbox', 'manual') THEN RAISE EXCEPTION 'Unknown reply source'; END IF;
  SELECT * INTO m FROM crm.emails WHERE id = p_email FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Email not found'; END IF;
  IF m.status <> 'sent' THEN RAISE EXCEPTION 'Only a sent email can have a reply'; END IF;
  IF m.replied_at IS NOT NULL THEN RETURN false; END IF;
  IF p_external IS NOT NULL AND EXISTS (SELECT 1 FROM crm.email_events WHERE email_id = m.id AND kind = 'replied' AND external_id = left(p_external, 300)) THEN
    RETURN false;
  END IF;

  INSERT INTO crm.email_events (tenant_id, email_id, kind, source, external_id, subject)
    VALUES (m.tenant_id, m.id, 'replied', p_source, left(p_external, 300), left(p_subject, 200));
  UPDATE crm.emails SET replied_at = v_at, reply_source = p_source WHERE id = m.id;

  INSERT INTO crm.activities (tenant_id, kind, subject, body, done_at, contact_id, company_id, deal_id, lead_id, owner_id, created_by)
    VALUES (m.tenant_id, 'email', left('Reply: ' || coalesce(nullif(btrim(p_subject), ''), m.subject), 200),
      CASE p_source WHEN 'manual' THEN 'Marked as replied by hand.' WHEN 'inbox' THEN 'Reply from ' || m.to_address || ' arrived in the shared inbox.'
        ELSE 'Reply from ' || m.to_address || ' found in ' || initcap(p_source) || '.' END,
      v_at AT TIME ZONE 'UTC', m.contact_id, m.company_id, m.deal_id, m.lead_id, m.sent_by, coalesce(auth.uid(), m.sent_by));

  IF m.contact_id IS NOT NULL THEN
    UPDATE crm.sequence_enrollments SET status = 'replied', stop_reason = 'Replied by email', next_run_at = NULL, updated_at = now()
      WHERE tenant_id = m.tenant_id AND contact_id = m.contact_id AND status IN ('active', 'paused') AND enrolled_at <= v_at;
    GET DIAGNOSTICS stopped = ROW_COUNT;
  END IF;
  RETURN true;
END $$;

-- Can this granted scope list read mail?
CREATE OR REPLACE FUNCTION crm.email_scope_can_read(p_provider TEXT, p_scopes TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_provider
    WHEN 'gmail' THEN coalesce(p_scopes, '') ~ '(gmail\.readonly|gmail\.modify|https://mail\.google\.com/)'
    WHEN 'outlook' THEN coalesce(p_scopes, '') ~* '(^|[ /])Mail\.(Read|ReadBasic|ReadWrite)([ ]|$)'
    ELSE false END
$$;

-- For the signed-in check: my sent emails still waiting for a reply, and my mailboxes
CREATE OR REPLACE FUNCTION crm.email_reply_targets(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cfg crm.email_tracking;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  cfg := crm.email_tracking_row(p_tenant);
  RETURN json_build_object(
    'detect', cfg.detect_replies,
    'mailboxes', coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'email', l.account_email,
        'can_read', crm.email_scope_can_read(l.provider, l.scopes)))
      FROM planning.account_links l WHERE l.tenant_id = p_tenant AND l.user_id = auth.uid() AND l.provider IN ('gmail', 'outlook')), '[]'::json),
    'emails', CASE WHEN cfg.detect_replies THEN coalesce((SELECT json_agg(json_build_object('id', m.id, 'to', m.to_address, 'subject', m.subject,
        'sent_at', m.sent_at AT TIME ZONE 'UTC') ORDER BY m.sent_at)
      FROM crm.emails m WHERE m.tenant_id = p_tenant AND m.sent_by = auth.uid() AND m.status = 'sent' AND m.replied_at IS NULL
        AND m.sent_at > (now() AT TIME ZONE 'UTC') - interval '30 days'), '[]'::json) ELSE '[]'::json END);
END $$;

-- The signed-in check found a reply in my own Gmail or Outlook
CREATE OR REPLACE FUNCTION crm.email_reply_found(p_tenant UUID, p_email UUID, p_source TEXT, p_external TEXT, p_at TIMESTAMPTZ, p_subject TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE added BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_source NOT IN ('gmail', 'outlook') THEN RAISE EXCEPTION 'Unknown mailbox'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.emails WHERE id = p_email AND tenant_id = p_tenant AND sent_by = auth.uid()) THEN
    RAISE EXCEPTION 'Email not found';
  END IF;
  IF NOT (crm.email_tracking_row(p_tenant)).detect_replies THEN RETURN json_build_object('added', false); END IF;
  added := crm.apply_email_reply(p_email, p_source, p_external, p_at, p_subject);
  RETURN json_build_object('added', added);
END $$;

-- After a signed-in check: when, how many, and any error
CREATE OR REPLACE FUNCTION crm.email_reply_polled(p_tenant UUID, p_provider TEXT, p_found INT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_provider NOT IN ('gmail', 'outlook') THEN RAISE EXCEPTION 'Unknown mailbox'; END IF;
  INSERT INTO crm.email_reply_polls (tenant_id, user_id, provider, last_polled_at, last_found, last_error)
    VALUES (p_tenant, auth.uid(), p_provider, now(), greatest(coalesce(p_found, 0), 0), left(p_error, 300))
    ON CONFLICT (tenant_id, user_id, provider) DO UPDATE SET last_polled_at = now(), last_found = EXCLUDED.last_found, last_error = EXCLUDED.last_error;
END $$;

-- "Mark replied" by hand. Any writer (not viewers) can do it for any email of the company.
CREATE OR REPLACE FUNCTION crm.mark_email_replied(p_tenant UUID, p_email UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE added BOOLEAN;
BEGIN
  PERFORM crm.sequence_require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.emails WHERE id = p_email AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Email not found'; END IF;
  added := crm.apply_email_reply(p_email, 'manual', NULL, now(), NULL);
  RETURN json_build_object('added', added);
END $$;

-- ---------------------------------------------------------------- Background check (key-gated, for the cron)

-- Mailboxes due a check: connected with a read scope, replies on for the company, emails waiting.
-- Each one is claimed (last_polled_at) so two runs don't check it twice. Includes the tokens.
CREATE OR REPLACE FUNCTION crm.email_reply_srv_due(p_key TEXT, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE out JSONB := '[]'::jsonb; r RECORD; tok TEXT;
BEGIN
  PERFORM analytics.check_key(p_key);
  FOR r IN
    SELECT l.* FROM planning.account_links l
    LEFT JOIN crm.email_reply_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
    WHERE l.provider IN ('gmail', 'outlook') AND l.user_id IS NOT NULL AND crm.email_scope_can_read(l.provider, l.scopes)
      AND (crm.email_tracking_row(l.tenant_id)).detect_replies
      AND EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = l.tenant_id AND tm.user_id = l.user_id)
      AND (p.last_polled_at IS NULL OR p.last_polled_at < now() - interval '14 minutes')
      AND EXISTS (SELECT 1 FROM crm.emails m WHERE m.tenant_id = l.tenant_id AND m.sent_by = l.user_id AND m.status = 'sent'
        AND m.replied_at IS NULL AND m.sent_at > (now() AT TIME ZONE 'UTC') - interval '30 days')
    ORDER BY p.last_polled_at NULLS FIRST
    LIMIT greatest(1, least(coalesce(p_limit, 20), 50))
  LOOP
    INSERT INTO crm.email_reply_polls (tenant_id, user_id, provider, last_polled_at)
      VALUES (r.tenant_id, r.user_id, r.provider, now())
      ON CONFLICT (tenant_id, user_id, provider) DO UPDATE SET last_polled_at = now();
    SELECT decrypted_secret INTO tok FROM vault.decrypted_secrets WHERE id = r.token_secret_id;
    out := out || jsonb_build_object('tenant', r.tenant_id, 'user', r.user_id, 'provider', r.provider, 'mailbox', r.account_email,
      'scopes', r.scopes, 'expires_at', r.expires_at, 'tokens', tok::jsonb,
      'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'to', m.to_address, 'subject', m.subject,
          'sent_at', m.sent_at AT TIME ZONE 'UTC') ORDER BY m.sent_at)
        FROM crm.emails m WHERE m.tenant_id = r.tenant_id AND m.sent_by = r.user_id AND m.status = 'sent' AND m.replied_at IS NULL
          AND m.sent_at > (now() AT TIME ZONE 'UTC') - interval '30 days'), '[]'::jsonb));
  END LOOP;
  RETURN out;
END $$;

CREATE OR REPLACE FUNCTION crm.email_reply_srv_save_tokens(p_key TEXT, p_tenant UUID, p_user UUID, p_provider TEXT, p_tokens JSONB, p_expires_at TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r planning.account_links;
BEGIN
  PERFORM analytics.check_key(p_key);
  SELECT * INTO r FROM planning.account_links WHERE tenant_id = p_tenant AND user_id = p_user AND provider = p_provider;
  IF NOT FOUND OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'Not connected'; END IF;
  PERFORM vault.update_secret(r.token_secret_id, p_tokens::text);
  UPDATE planning.account_links SET expires_at = p_expires_at WHERE id = r.id;
END $$;

CREATE OR REPLACE FUNCTION crm.email_reply_srv_found(p_key TEXT, p_tenant UUID, p_user UUID, p_email UUID, p_source TEXT, p_external TEXT, p_at TIMESTAMPTZ, p_subject TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  IF p_source NOT IN ('gmail', 'outlook') THEN RAISE EXCEPTION 'Unknown mailbox'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.emails WHERE id = p_email AND tenant_id = p_tenant AND sent_by = p_user) THEN RAISE EXCEPTION 'Email not found'; END IF;
  RETURN crm.apply_email_reply(p_email, p_source, p_external, p_at, p_subject);
END $$;

CREATE OR REPLACE FUNCTION crm.email_reply_srv_polled(p_key TEXT, p_tenant UUID, p_user UUID, p_provider TEXT, p_found INT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  UPDATE crm.email_reply_polls SET last_found = greatest(coalesce(p_found, 0), 0), last_error = left(p_error, 300)
    WHERE tenant_id = p_tenant AND user_id = p_user AND provider = p_provider;
END $$;

-- pg_cron: when any mailbox is due, wake the Next route (same server key as the morning summary)
CREATE OR REPLACE FUNCTION crm.email_reply_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM planning.account_links l
    LEFT JOIN crm.email_reply_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
    WHERE l.provider IN ('gmail', 'outlook') AND l.user_id IS NOT NULL AND crm.email_scope_can_read(l.provider, l.scopes)
      AND (p.last_polled_at IS NULL OR p.last_polled_at < now() - interval '14 minutes')
      AND EXISTS (SELECT 1 FROM crm.emails m WHERE m.tenant_id = l.tenant_id AND m.sent_by = l.user_id AND m.status = 'sent'
        AND m.replied_at IS NULL AND m.sent_at > (now() AT TIME ZONE 'UTC') - interval '30 days')) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/crm/email-replies',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $$;

-- ---------------------------------------------------------------- Replies that reach the shared inbox (802)

CREATE OR REPLACE FUNCTION crm.email_inbox_reply()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_email UUID;
BEGIN
  IF NEW.kind <> 'inbound' OR coalesce(NEW.from_address, '') = '' THEN RETURN NEW; END IF;
  BEGIN
    IF NOT (crm.email_tracking_row(NEW.tenant_id)).detect_replies THEN RETURN NEW; END IF;
    SELECT m.id INTO v_email FROM crm.emails m
      WHERE m.tenant_id = NEW.tenant_id AND m.to_address = lower(btrim(NEW.from_address)) AND m.status = 'sent' AND m.replied_at IS NULL
        AND m.sent_at > (now() AT TIME ZONE 'UTC') - interval '30 days' AND m.sent_at AT TIME ZONE 'UTC' <= coalesce(NEW.created_at, now())
      ORDER BY m.sent_at DESC LIMIT 1;
    IF v_email IS NOT NULL THEN
      PERFORM crm.apply_email_reply(v_email, 'inbox', NEW.id::text, NEW.created_at, NEW.subject);
    END IF;
  EXCEPTION WHEN OTHERS THEN
    -- Never lose an inbound email because of CRM tracking
    RETURN NEW;
  END;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS crm_email_reply ON chat.email_messages;
CREATE TRIGGER crm_email_reply AFTER INSERT ON chat.email_messages FOR EACH ROW EXECUTE FUNCTION crm.email_inbox_reply();

-- ---------------------------------------------------------------- Settings

CREATE OR REPLACE FUNCTION crm.email_tracking_settings(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cfg crm.email_tracking;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  cfg := crm.email_tracking_row(p_tenant);
  RETURN json_build_object('track_opens', cfg.track_opens, 'track_clicks', cfg.track_clicks, 'detect_replies', cfg.detect_replies,
    'updated_at', cfg.updated_at,
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'mailboxes', coalesce((SELECT json_agg(json_build_object('provider', l.provider, 'email', l.account_email,
        'can_read', crm.email_scope_can_read(l.provider, l.scopes), 'last_polled_at', p.last_polled_at, 'last_error', p.last_error))
      FROM planning.account_links l
      LEFT JOIN crm.email_reply_polls p ON p.tenant_id = l.tenant_id AND p.user_id = l.user_id AND p.provider = l.provider
      WHERE l.tenant_id = p_tenant AND l.user_id = auth.uid() AND l.provider IN ('gmail', 'outlook')), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION crm.save_email_tracking(p_tenant UUID, p_opens BOOLEAN, p_clicks BOOLEAN, p_replies BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO crm.email_tracking (tenant_id, track_opens, track_clicks, detect_replies, updated_by, updated_at)
    VALUES (p_tenant, coalesce(p_opens, false), coalesce(p_clicks, false), coalesce(p_replies, true), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET track_opens = EXCLUDED.track_opens, track_clicks = EXCLUDED.track_clicks,
      detect_replies = EXCLUDED.detect_replies, updated_by = auth.uid(), updated_at = now();
  RETURN crm.email_tracking_settings(p_tenant);
END $$;

-- Delete path: forget the opens and clicks of one email (for example on a privacy request).
-- The email, its reply and its timeline entries stay.
CREATE OR REPLACE FUNCTION crm.clear_email_tracking(p_tenant UUID, p_email UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.emails WHERE id = p_email AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Email not found'; END IF;
  DELETE FROM crm.email_events WHERE email_id = p_email AND tenant_id = p_tenant AND kind IN ('opened', 'clicked');
  GET DIAGNOSTICS n = ROW_COUNT;
  UPDATE crm.emails SET opened_at = NULL, open_count = 0, clicked_at = NULL, click_count = 0 WHERE id = p_email AND tenant_id = p_tenant;
  RETURN json_build_object('id', p_email, 'removed', n);
END $$;

-- ---------------------------------------------------------------- Display

-- Emails to one contact or lead, with what happened to each
CREATE OR REPLACE FUNCTION crm.record_emails(p_tenant UUID, p_contact UUID DEFAULT NULL, p_lead UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cfg crm.email_tracking;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF num_nonnulls(p_contact, p_lead) <> 1 THEN RAISE EXCEPTION 'Choose a contact or a lead'; END IF;
  cfg := crm.email_tracking_row(p_tenant);
  RETURN json_build_object(
    'tracking', json_build_object('track_opens', cfg.track_opens, 'track_clicks', cfg.track_clicks, 'detect_replies', cfg.detect_replies),
    'emails', coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.created_at DESC) FROM (
      SELECT m.id, m.subject, m.to_address, m.status, m.created_at AT TIME ZONE 'UTC' AS created_at, m.sent_at AT TIME ZONE 'UTC' AS sent_at,
        m.tracked, m.opened_at, m.open_count, m.clicked_at, m.click_count, m.replied_at, m.reply_source,
        (SELECT coalesce(json_agg(json_build_object('kind', ev.kind, 'at', ev.created_at, 'url', ev.url, 'source', ev.source) ORDER BY ev.created_at DESC), '[]'::json)
          FROM (SELECT * FROM crm.email_events e2 WHERE e2.email_id = m.id ORDER BY e2.created_at DESC LIMIT 20) ev) AS events
      FROM crm.emails m
      WHERE m.tenant_id = p_tenant AND (m.contact_id = p_contact OR m.lead_id = p_lead)
      ORDER BY m.created_at DESC LIMIT 50) x), '[]'::json));
END $$;

-- Sequence list, now with email results (sent, opened, clicked, replied)
CREATE OR REPLACE FUNCTION crm.list_sequences(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.name) FROM (
    SELECT s.id, s.name, s.description, s.active, s.created_at,
      (SELECT count(*) FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS step_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status <> 'removed') AS enrolled,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'active') AS active_count,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'finished') AS finished,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status IN ('replied', 'won', 'unsubscribed')) AS stopped,
      (SELECT count(*) FROM crm.sequence_enrollments e WHERE e.sequence_id = s.id AND e.status = 'replied') AS replied_people,
      em.sent AS emails_sent, em.opened AS emails_opened, em.clicked AS emails_clicked, em.replied AS emails_replied,
      (SELECT coalesce(json_agg(json_build_object('kind', st.kind, 'task_kind', st.task_kind, 'template_id', st.template_id,
          'subject', st.subject, 'body', st.body, 'wait_days', st.wait_days) ORDER BY st.position), '[]'::json)
        FROM crm.sequence_steps st WHERE st.sequence_id = s.id) AS steps
    FROM crm.sequences s
    LEFT JOIN LATERAL (
      SELECT count(*) FILTER (WHERE m.status = 'sent') AS sent,
        count(*) FILTER (WHERE m.opened_at IS NOT NULL) AS opened,
        count(*) FILTER (WHERE m.clicked_at IS NOT NULL) AS clicked,
        count(*) FILTER (WHERE m.replied_at IS NOT NULL) AS replied
      FROM crm.sequence_events ev JOIN crm.sequence_enrollments en ON en.id = ev.enrollment_id JOIN crm.emails m ON m.id = ev.email_id
      WHERE en.sequence_id = s.id) em ON true
    WHERE s.tenant_id = p_tenant) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION crm.list_sequence_enrollments(p_tenant UUID, p_sequence UUID DEFAULT NULL, p_contact UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT json_agg(row_to_json(x) ORDER BY x.enrolled_at DESC) FROM (
    SELECT e.id, e.sequence_id, s.name AS sequence_name, e.contact_id, c.name AS contact_name, c.email AS contact_email,
      e.current_step, (SELECT count(*) FROM crm.sequence_steps st WHERE st.sequence_id = e.sequence_id) AS step_count,
      (SELECT st.kind FROM crm.sequence_steps st WHERE st.sequence_id = e.sequence_id AND st.position = e.current_step) AS next_kind,
      e.next_run_at, e.status, e.stop_reason, e.enrolled_at,
      em.sent AS emails_sent, em.opened, em.clicked, em.replied
    FROM crm.sequence_enrollments e JOIN crm.sequences s ON s.id = e.sequence_id JOIN crm.contacts c ON c.id = e.contact_id
    LEFT JOIN LATERAL (
      SELECT count(*) FILTER (WHERE m.status = 'sent') AS sent, bool_or(m.opened_at IS NOT NULL) AS opened,
        bool_or(m.clicked_at IS NOT NULL) AS clicked, bool_or(m.replied_at IS NOT NULL) AS replied
      FROM crm.sequence_events ev JOIN crm.emails m ON m.id = ev.email_id WHERE ev.enrollment_id = e.id) em ON true
    WHERE e.tenant_id = p_tenant AND e.status <> 'removed'
      AND (p_sequence IS NULL OR e.sequence_id = p_sequence) AND (p_contact IS NULL OR e.contact_id = p_contact)
    LIMIT 500) x), '[]'::json);
END $$;

-- ---------------------------------------------------------------- Sequences stop on reply

CREATE OR REPLACE FUNCTION crm.run_sequence_steps(p_tenant UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e RECORD; st crm.sequence_steps; tpl crm.email_templates; seq crm.sequences;
  guard INT; act_id UUID; subj TEXT; msg TEXT;
  tasks INT := 0; emails INT := 0; done INT := 0; stopped INT := 0;
BEGIN
  FOR e IN
    SELECT en.* FROM crm.sequence_enrollments en JOIN crm.sequences s ON s.id = en.sequence_id
    WHERE en.status = 'active' AND en.next_run_at <= now() AND s.active
      AND (p_tenant IS NULL OR en.tenant_id = p_tenant)
    ORDER BY en.next_run_at LIMIT 1000
    FOR UPDATE OF en SKIP LOCKED
  LOOP
    SELECT * INTO seq FROM crm.sequences WHERE id = e.sequence_id;

    IF crm.sequence_suppressed(e.tenant_id, e.contact_id) THEN
      UPDATE crm.sequence_enrollments SET status = 'unsubscribed', stop_reason = 'Unsubscribed from email', updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;
    -- They replied to any email since they were enrolled
    IF EXISTS (SELECT 1 FROM crm.emails m WHERE m.tenant_id = e.tenant_id AND m.contact_id = e.contact_id AND m.replied_at >= e.enrolled_at) THEN
      UPDATE crm.sequence_enrollments SET status = 'replied', stop_reason = 'Replied by email', next_run_at = NULL, updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
               WHERE d.contact_id = e.contact_id AND d.tenant_id = e.tenant_id AND s.kind = 'won'
                 AND coalesce(d.closed_at, d.stage_changed_at, d.updated_at) >= e.enrolled_at AT TIME ZONE 'UTC') THEN
      UPDATE crm.sequence_enrollments SET status = 'won', stop_reason = 'A deal was won', updated_at = now() WHERE id = e.id;
      stopped := stopped + 1; CONTINUE;
    END IF;

    guard := 0;
    LOOP
      guard := guard + 1;
      EXIT WHEN guard > 40;
      SELECT * INTO st FROM crm.sequence_steps WHERE sequence_id = e.sequence_id AND position = e.current_step;
      IF NOT FOUND THEN
        UPDATE crm.sequence_enrollments SET status = 'finished', stop_reason = 'All steps done', next_run_at = NULL, updated_at = now() WHERE id = e.id;
        done := done + 1; EXIT;
      END IF;

      IF st.kind = 'wait' THEN
        e.current_step := e.current_step + 1;
        UPDATE crm.sequence_enrollments SET current_step = e.current_step, next_run_at = now() + make_interval(days => st.wait_days), updated_at = now() WHERE id = e.id;
        EXIT;
      END IF;

      IF st.kind = 'email' THEN
        tpl := NULL;
        IF st.template_id IS NOT NULL THEN SELECT * INTO tpl FROM crm.email_templates WHERE id = st.template_id; END IF;
        subj := left(crm.sequence_fill(coalesce(st.subject, tpl.subject, seq.name), e.contact_id), 200);
        msg := left(crm.sequence_fill(coalesce(st.body, tpl.body, ''), e.contact_id), 20000);
        IF length(btrim(msg)) = 0 THEN msg := subj; END IF;
        INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
          VALUES (e.tenant_id, 'email', subj, msg, current_date, e.contact_id, coalesce(e.enrolled_by, seq.created_by), coalesce(e.enrolled_by, seq.created_by))
          RETURNING id INTO act_id;
        emails := emails + 1;
      ELSE
        subj := left(crm.sequence_fill(st.subject, e.contact_id), 200);
        msg := crm.sequence_fill(st.body, e.contact_id);
        INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
          VALUES (e.tenant_id, CASE WHEN st.task_kind = 'call' THEN 'call' ELSE 'task' END,
            left(CASE WHEN st.task_kind = 'linkedin' THEN 'LinkedIn: ' ELSE '' END || subj, 200),
            nullif(left(coalesce(msg, ''), 20000), ''), current_date, e.contact_id,
            coalesce(e.enrolled_by, seq.created_by), coalesce(e.enrolled_by, seq.created_by))
          RETURNING id INTO act_id;
        tasks := tasks + 1;
      END IF;

      INSERT INTO crm.sequence_events (tenant_id, enrollment_id, step_id, kind, activity_id)
        VALUES (e.tenant_id, e.id, st.id, st.kind, act_id);
      e.current_step := e.current_step + 1;
      UPDATE crm.sequence_enrollments SET current_step = e.current_step, next_run_at = now(), updated_at = now() WHERE id = e.id;
    END LOOP;
  END LOOP;
  RETURN json_build_object('tasks', tasks, 'emails', emails, 'finished', done, 'stopped', stopped);
END $$;

-- ---------------------------------------------------------------- Grants

REVOKE ALL ON FUNCTION crm.email_token(UUID), crm.email_from_token(TEXT), crm.email_tracking_row(UUID), crm.email_esc(TEXT),
  crm.email_html(TEXT, TEXT, BOOLEAN, BOOLEAN), crm.apply_email_reply(UUID, TEXT, TEXT, TIMESTAMPTZ, TEXT),
  crm.email_scope_can_read(TEXT, TEXT), crm.email_reply_kick(), crm.email_inbox_reply(), crm.run_sequence_steps(UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.start_email(UUID, UUID, UUID, UUID, TEXT, TEXT, TEXT), crm.email_reply_targets(UUID),
  crm.email_reply_found(UUID, UUID, TEXT, TEXT, TIMESTAMPTZ, TEXT), crm.email_reply_polled(UUID, TEXT, INT, TEXT),
  crm.mark_email_replied(UUID, UUID), crm.email_tracking_settings(UUID), crm.save_email_tracking(UUID, BOOLEAN, BOOLEAN, BOOLEAN),
  crm.clear_email_tracking(UUID, UUID), crm.record_emails(UUID, UUID, UUID), crm.list_sequences(UUID),
  crm.list_sequence_enrollments(UUID, UUID, UUID),
  crm.email_track_open(TEXT), crm.email_track_click(TEXT, INT),
  crm.email_reply_srv_due(TEXT, INT), crm.email_reply_srv_save_tokens(TEXT, UUID, UUID, TEXT, JSONB, TIMESTAMPTZ),
  crm.email_reply_srv_found(TEXT, UUID, UUID, UUID, TEXT, TEXT, TIMESTAMPTZ, TEXT), crm.email_reply_srv_polled(TEXT, UUID, UUID, TEXT, INT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.start_email(UUID, UUID, UUID, UUID, TEXT, TEXT, TEXT), crm.email_reply_targets(UUID),
  crm.email_reply_found(UUID, UUID, TEXT, TEXT, TIMESTAMPTZ, TEXT), crm.email_reply_polled(UUID, TEXT, INT, TEXT),
  crm.mark_email_replied(UUID, UUID), crm.email_tracking_settings(UUID), crm.save_email_tracking(UUID, BOOLEAN, BOOLEAN, BOOLEAN),
  crm.clear_email_tracking(UUID, UUID), crm.record_emails(UUID, UUID, UUID), crm.list_sequences(UUID),
  crm.list_sequence_enrollments(UUID, UUID, UUID) TO authenticated;
-- Public by token (the pixel and link route) and by server key (the background check)
GRANT EXECUTE ON FUNCTION crm.email_track_open(TEXT), crm.email_track_click(TEXT, INT),
  crm.email_reply_srv_due(TEXT, INT), crm.email_reply_srv_save_tokens(TEXT, UUID, UUID, TEXT, JSONB, TIMESTAMPTZ),
  crm.email_reply_srv_found(TEXT, UUID, UUID, UUID, TEXT, TEXT, TIMESTAMPTZ, TEXT), crm.email_reply_srv_polled(TEXT, UUID, UUID, TEXT, INT, TEXT)
  TO anon, authenticated;

-- Every 15 minutes; does nothing until a mailbox with a read scope has emails waiting
SELECT cron.unschedule('crm-email-replies') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'crm-email-replies');
SELECT cron.schedule('crm-email-replies', '*/15 * * * *', 'SELECT crm.email_reply_kick()');

NOTIFY pgrst, 'reload schema';
