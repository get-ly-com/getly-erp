-- 802: Shared email inbox in Chat (/saas/chat/email).
-- Email sent to a company address (support@, sales@) is forwarded by the company's mail provider (Postmark,
-- Resend or anything that can post JSON) to /api/inbound/email?token=<token>. The token is per company and
-- is the only thing that authenticates the post. Mail is threaded by Message-ID / In-Reply-To / References,
-- then by subject and sender within 30 days. The team assigns a thread, sets it open / pending / closed,
-- adds internal notes and replies. Replies are queued and sent every minute through Resend with pg_net,
-- using the same Vault secrets as payment reminders (resend_api_key, reminder_email_from). Without them
-- replies stay queued and the screen says so. Additive only.
-- Note: the number 802 is shared with supabase-migration-802-business-continuity.sql (different objects).

CREATE TABLE IF NOT EXISTS chat.email_inboxes (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  token TEXT NOT NULL UNIQUE DEFAULT replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  address TEXT CHECK (address IS NULL OR address ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  display_name TEXT,
  enabled BOOLEAN NOT NULL DEFAULT true,
  signature TEXT,
  last_received_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS chat.email_threads (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subject TEXT NOT NULL DEFAULT '(no subject)',
  subject_key TEXT NOT NULL DEFAULT '',
  customer_email TEXT NOT NULL,
  customer_name TEXT,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'pending', 'closed')),
  assignee UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  message_count INT NOT NULL DEFAULT 0,
  unread BOOLEAN NOT NULL DEFAULT true,
  last_message_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS email_threads_tenant ON chat.email_threads (tenant_id, last_message_at DESC);
CREATE INDEX IF NOT EXISTS email_threads_subject ON chat.email_threads (tenant_id, customer_email, subject_key);

CREATE TABLE IF NOT EXISTS chat.email_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  thread_id UUID NOT NULL REFERENCES chat.email_threads(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('inbound', 'reply', 'note')),
  from_address TEXT, from_name TEXT, to_address TEXT,
  subject TEXT,
  body TEXT NOT NULL DEFAULT '',
  body_html TEXT,
  message_id TEXT,
  in_reply_to TEXT,
  refs TEXT,
  status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'note', 'queued', 'sending', 'sent', 'failed')),
  request_id BIGINT,
  provider_id TEXT,
  error TEXT,
  attempts INT NOT NULL DEFAULT 0,
  author UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS email_messages_thread ON chat.email_messages (thread_id, created_at);
CREATE INDEX IF NOT EXISTS email_messages_msgid ON chat.email_messages (tenant_id, message_id);
CREATE INDEX IF NOT EXISTS email_messages_queue ON chat.email_messages (status) WHERE status IN ('queued', 'sending');

ALTER TABLE chat.email_inboxes ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat.email_threads ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat.email_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON chat.email_inboxes, chat.email_threads, chat.email_messages FROM anon, authenticated;

-- 'read' for any member, 'write' for everyone but viewers, 'manage' for owners and admins
CREATE OR REPLACE FUNCTION chat.email_require(p_tenant UUID, p_level TEXT)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found' USING ERRCODE = '42501'; END IF;
  IF p_level = 'write' AND v_role = 'viewer' THEN RAISE EXCEPTION 'Your role can read the inbox but not reply' USING ERRCODE = '42501'; END IF;
  IF p_level = 'manage' AND v_role NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change inbox settings' USING ERRCODE = '42501'; END IF;
  RETURN CASE WHEN v_role IN ('owner', 'admin') THEN 'manage' WHEN v_role = 'viewer' THEN 'read' ELSE 'write' END;
END $$;

CREATE OR REPLACE FUNCTION chat.email_subject_key(p_subject TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT lower(btrim(regexp_replace(coalesce(p_subject, ''), '^(\s*(re|fw|fwd|aw|sv|antw)\s*(\[\d+\])?\s*:\s*)+', '', 'i')));
$$;

CREATE OR REPLACE FUNCTION chat.email_connected()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key')
     AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from');
$$;

-- Makes the inbox row on first use, so every company has a token
CREATE OR REPLACE FUNCTION chat.email_inbox_row(p_tenant UUID)
RETURNS chat.email_inboxes LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r chat.email_inboxes;
BEGIN
  INSERT INTO chat.email_inboxes (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  SELECT * INTO r FROM chat.email_inboxes WHERE tenant_id = p_tenant;
  RETURN r;
END $$;

-- The inbox screen: settings, team, threads
CREATE OR REPLACE FUNCTION chat.email_inbox(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT; b chat.email_inboxes;
BEGIN
  l := chat.email_require(p_tenant, 'read');
  b := chat.email_inbox_row(p_tenant);
  RETURN jsonb_build_object(
    'level', l, 'me', auth.uid(),
    'connected', chat.email_connected(),
    'inbox', jsonb_build_object('address', b.address, 'display_name', b.display_name, 'enabled', b.enabled, 'signature', b.signature,
      'last_received_at', b.last_received_at, 'token', CASE WHEN l = 'manage' THEN b.token END),
    'team', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', coalesce(u.raw_user_meta_data ->> 'full_name', u.raw_user_meta_data ->> 'name', u.email), 'email', u.email) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant AND m.role <> 'viewer'), '[]'::jsonb),
    'threads', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'subject', t.subject, 'customer_email', t.customer_email, 'customer_name', t.customer_name,
        'status', t.status, 'assignee', t.assignee, 'message_count', t.message_count, 'unread', t.unread, 'last_message_at', t.last_message_at,
        'preview', (SELECT left(regexp_replace(m.body, '\s+', ' ', 'g'), 140) FROM chat.email_messages m WHERE m.thread_id = t.id AND m.kind <> 'note' ORDER BY m.created_at DESC LIMIT 1),
        'queued', (SELECT count(*) FROM chat.email_messages m WHERE m.thread_id = t.id AND m.status IN ('queued', 'sending')),
        'failed', (SELECT count(*) FROM chat.email_messages m WHERE m.thread_id = t.id AND m.status = 'failed')
      ) ORDER BY t.last_message_at DESC)
      FROM (SELECT * FROM chat.email_threads WHERE tenant_id = p_tenant ORDER BY last_message_at DESC LIMIT 500) t), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION chat.email_thread(p_tenant UUID, p_thread UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t chat.email_threads;
BEGIN
  PERFORM chat.email_require(p_tenant, 'read');
  SELECT * INTO t FROM chat.email_threads WHERE id = p_thread AND tenant_id = p_tenant;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  UPDATE chat.email_threads SET unread = false WHERE id = t.id AND unread;
  RETURN to_jsonb(t) || jsonb_build_object('messages', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind,
      'from_address', m.from_address, 'from_name', m.from_name, 'to_address', m.to_address, 'subject', m.subject, 'body', m.body,
      'status', m.status, 'error', m.error, 'created_at', m.created_at, 'sent_at', m.sent_at,
      'author', m.author, 'author_name', (SELECT coalesce(u.raw_user_meta_data ->> 'full_name', u.email) FROM auth.users u WHERE u.id = m.author)
    ) ORDER BY m.created_at) FROM chat.email_messages m WHERE m.thread_id = t.id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION chat.email_thread_update(p_tenant UUID, p_thread UUID, p_status TEXT DEFAULT NULL, p_assignee UUID DEFAULT NULL, p_unassign BOOLEAN DEFAULT false)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM chat.email_require(p_tenant, 'write');
  IF NOT EXISTS (SELECT 1 FROM chat.email_threads WHERE id = p_thread AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('open', 'pending', 'closed') THEN RAISE EXCEPTION 'Choose open, pending or closed'; END IF;
  IF p_assignee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_assignee AND role <> 'viewer') THEN
    RAISE EXCEPTION 'That person is not on your team';
  END IF;
  UPDATE chat.email_threads SET status = coalesce(p_status, status),
    assignee = CASE WHEN p_unassign THEN NULL ELSE coalesce(p_assignee, assignee) END
  WHERE id = p_thread;
END $$;

CREATE OR REPLACE FUNCTION chat.email_note(p_tenant UUID, p_thread UUID, p_body TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID; v_body TEXT := left(btrim(coalesce(p_body, '')), 20000);
BEGIN
  PERFORM chat.email_require(p_tenant, 'write');
  IF NOT EXISTS (SELECT 1 FROM chat.email_threads WHERE id = p_thread AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write the note first'; END IF;
  INSERT INTO chat.email_messages (tenant_id, thread_id, kind, body, status, author)
  VALUES (p_tenant, p_thread, 'note', v_body, 'note', auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- A reply is queued; chat.email_send_queue sends it within a minute when email is connected
CREATE OR REPLACE FUNCTION chat.email_reply(p_tenant UUID, p_thread UUID, p_body TEXT, p_status TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t chat.email_threads; b chat.email_inboxes; v_id UUID; v_body TEXT := left(btrim(coalesce(p_body, '')), 20000);
  v_last chat.email_messages; v_refs TEXT; v_subject TEXT;
BEGIN
  PERFORM chat.email_require(p_tenant, 'write');
  SELECT * INTO t FROM chat.email_threads WHERE id = p_thread AND tenant_id = p_tenant;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write the reply first'; END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('open', 'pending', 'closed') THEN RAISE EXCEPTION 'Choose open, pending or closed'; END IF;
  IF (SELECT count(*) FROM chat.email_messages WHERE tenant_id = p_tenant AND kind = 'reply' AND created_at > now() - interval '1 day') >= 500 THEN
    RAISE EXCEPTION 'Your company has sent 500 replies today. Try again tomorrow.';
  END IF;
  b := chat.email_inbox_row(p_tenant);
  IF b.signature IS NOT NULL AND btrim(b.signature) <> '' THEN v_body := v_body || E'\n\n' || b.signature; END IF;
  SELECT * INTO v_last FROM chat.email_messages WHERE thread_id = t.id AND kind <> 'note' AND message_id IS NOT NULL ORDER BY created_at DESC LIMIT 1;
  v_refs := btrim(coalesce(v_last.refs, '') || ' ' || coalesce(v_last.message_id, ''));
  v_subject := CASE WHEN t.subject ~* '^\s*re\s*:' THEN t.subject ELSE 'Re: ' || t.subject END;
  INSERT INTO chat.email_messages (tenant_id, thread_id, kind, from_address, from_name, to_address, subject, body, message_id, in_reply_to, refs, status, author)
  VALUES (p_tenant, t.id, 'reply', b.address, b.display_name, t.customer_email, left(v_subject, 250), v_body,
    '<' || gen_random_uuid()::text || '@get-ly.com>', v_last.message_id, nullif(left(v_refs, 2000), ''), 'queued', auth.uid())
  RETURNING id INTO v_id;
  UPDATE chat.email_threads SET message_count = message_count + 1, last_message_at = now(),
    status = coalesce(p_status, CASE WHEN status = 'open' THEN 'pending' ELSE status END),
    assignee = coalesce(assignee, auth.uid())
  WHERE id = t.id;
  RETURN jsonb_build_object('id', v_id, 'status', 'queued', 'connected', chat.email_connected());
END $$;

CREATE OR REPLACE FUNCTION chat.email_settings_save(p_tenant UUID, p_settings JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_addr TEXT := nullif(lower(btrim(p_settings ->> 'address')), '');
BEGIN
  PERFORM chat.email_require(p_tenant, 'manage');
  PERFORM chat.email_inbox_row(p_tenant);
  IF v_addr IS NOT NULL AND v_addr !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter the inbox address like support@yourcompany.com'; END IF;
  UPDATE chat.email_inboxes SET address = v_addr,
    display_name = nullif(left(btrim(p_settings ->> 'display_name'), 100), ''),
    signature = nullif(left(btrim(p_settings ->> 'signature'), 2000), ''),
    enabled = coalesce(nullif(p_settings ->> 'enabled', '')::boolean, true), updated_at = now()
  WHERE tenant_id = p_tenant;
END $$;

-- A new token makes the old webhook address stop working
CREATE OR REPLACE FUNCTION chat.email_new_token(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v TEXT := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
BEGIN
  PERFORM chat.email_require(p_tenant, 'manage');
  PERFORM chat.email_inbox_row(p_tenant);
  UPDATE chat.email_inboxes SET token = v, updated_at = now() WHERE tenant_id = p_tenant;
  RETURN v;
END $$;

-- Called by /api/inbound/email with the token from the URL. p_mail: from, from_name, to, subject, text, html,
-- message_id, in_reply_to, references. Threads by Message-ID headers, then subject + sender within 30 days.
CREATE OR REPLACE FUNCTION chat.email_receive(p_token TEXT, p_mail JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b chat.email_inboxes; v_thread UUID; v_from TEXT; v_subject TEXT; v_key TEXT; v_msgid TEXT; v_reply TEXT; v_refs TEXT;
  v_body TEXT; v_id UUID; v_status TEXT;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN RETURN jsonb_build_object('ok', false, 'error', 'unknown inbox'); END IF;
  SELECT * INTO b FROM chat.email_inboxes WHERE token = p_token;
  IF b.tenant_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'unknown inbox'); END IF;
  IF NOT b.enabled THEN RETURN jsonb_build_object('ok', true, 'filed', false, 'note', 'inbox switched off'); END IF;
  v_from := lower(substring(coalesce(p_mail ->> 'from', '') FROM '([^<>\s"]+@[^<>\s"]+)'));
  IF v_from IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'no sender'); END IF;
  -- At most 2,000 emails a day per company
  IF (SELECT count(*) FROM chat.email_messages WHERE tenant_id = b.tenant_id AND kind = 'inbound' AND created_at > now() - interval '1 day') >= 2000 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'daily limit');
  END IF;
  v_subject := coalesce(nullif(left(btrim(p_mail ->> 'subject'), 250), ''), '(no subject)');
  v_key := chat.email_subject_key(v_subject);
  v_msgid := nullif(left(btrim(p_mail ->> 'message_id'), 500), '');
  v_reply := nullif(left(btrim(p_mail ->> 'in_reply_to'), 500), '');
  v_refs := nullif(left(btrim(p_mail ->> 'references'), 2000), '');
  v_body := left(coalesce(nullif(p_mail ->> 'text', ''), regexp_replace(coalesce(p_mail ->> 'html', ''), '<[^>]+>', ' ', 'g')), 100000);

  -- The same email posted twice is filed once
  IF v_msgid IS NOT NULL AND EXISTS (SELECT 1 FROM chat.email_messages WHERE tenant_id = b.tenant_id AND message_id = v_msgid) THEN
    RETURN jsonb_build_object('ok', true, 'filed', false, 'note', 'already filed');
  END IF;

  SELECT m.thread_id INTO v_thread FROM chat.email_messages m
  WHERE m.tenant_id = b.tenant_id AND m.message_id IS NOT NULL
    AND (m.message_id = v_reply OR (v_refs IS NOT NULL AND position(m.message_id IN v_refs) > 0))
  ORDER BY m.created_at DESC LIMIT 1;
  IF v_thread IS NULL AND v_key <> '' THEN
    SELECT t.id INTO v_thread FROM chat.email_threads t
    WHERE t.tenant_id = b.tenant_id AND t.customer_email = v_from AND t.subject_key = v_key AND t.last_message_at > now() - interval '30 days'
    ORDER BY t.last_message_at DESC LIMIT 1;
  END IF;
  IF v_thread IS NULL THEN
    INSERT INTO chat.email_threads (tenant_id, subject, subject_key, customer_email, customer_name)
    VALUES (b.tenant_id, v_subject, v_key, v_from, nullif(left(btrim(p_mail ->> 'from_name'), 200), '')) RETURNING id INTO v_thread;
  END IF;

  INSERT INTO chat.email_messages (tenant_id, thread_id, kind, from_address, from_name, to_address, subject, body, body_html, message_id, in_reply_to, refs, status)
  VALUES (b.tenant_id, v_thread, 'inbound', v_from, nullif(left(btrim(p_mail ->> 'from_name'), 200), ''), left(p_mail ->> 'to', 500), v_subject, v_body,
    left(p_mail ->> 'html', 200000), v_msgid, v_reply, v_refs, 'received')
  RETURNING id INTO v_id;
  UPDATE chat.email_threads SET message_count = message_count + 1, last_message_at = now(), unread = true,
    status = CASE WHEN status IN ('closed', 'pending') THEN 'open' ELSE status END
  WHERE id = v_thread;
  UPDATE chat.email_inboxes SET last_received_at = now() WHERE tenant_id = b.tenant_id;
  RETURN jsonb_build_object('ok', true, 'filed', true, 'thread', v_thread, 'message', v_id);
END $$;

-- Every minute: record Resend's answers, then send what is queued
CREATE OR REPLACE FUNCTION chat.email_send_queue()
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; api_key TEXT; sender TEXT; request BIGINT; sent INT := 0;
BEGIN
  FOR r IN
    SELECT m.id, m.sent_at, h.status_code, h.content, h.timed_out, h.error_msg
    FROM chat.email_messages m LEFT JOIN net._http_response h ON h.id = m.request_id
    WHERE m.status = 'sending'
  LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN
      UPDATE chat.email_messages SET status = 'sent', provider_id = left(substring(r.content FROM '"id"\s*:\s*"([^"]+)"'), 100), error = NULL WHERE id = r.id;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE chat.email_messages SET status = 'failed',
        error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer from the email service'), 300) WHERE id = r.id;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN
      UPDATE chat.email_messages SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;

  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN RETURN jsonb_build_object('sent', 0, 'connected', false); END IF;

  FOR r IN
    SELECT m.*, coalesce(b.display_name, tn.name) AS company, b.address AS reply_to
    FROM chat.email_messages m
    JOIN public.tenants tn ON tn.id = m.tenant_id
    LEFT JOIN chat.email_inboxes b ON b.tenant_id = m.tenant_id
    WHERE m.status = 'queued' AND m.kind = 'reply'
    ORDER BY m.created_at LIMIT 50
  LOOP
    request := net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object(
        'from', '"' || replace(left(coalesce(r.company, 'Support'), 80), '"', '') || '" <' || sender || '>',
        'to', jsonb_build_array(r.to_address),
        'subject', r.subject,
        'text', r.body,
        'reply_to', r.reply_to,
        'headers', jsonb_strip_nulls(jsonb_build_object('Message-ID', r.message_id, 'In-Reply-To', r.in_reply_to, 'References', r.refs))
      )),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
      timeout_milliseconds := 8000
    );
    UPDATE chat.email_messages SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', sent, 'connected', true);
END $$;

-- Try a failed reply again
CREATE OR REPLACE FUNCTION chat.email_retry(p_tenant UUID, p_message UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM chat.email_require(p_tenant, 'write');
  UPDATE chat.email_messages SET status = 'queued', error = NULL WHERE id = p_message AND tenant_id = p_tenant AND kind = 'reply' AND status = 'failed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

REVOKE ALL ON FUNCTION chat.email_require(UUID, TEXT), chat.email_connected(), chat.email_inbox_row(UUID), chat.email_send_queue(),
  chat.email_receive(TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION chat.email_inbox(UUID), chat.email_thread(UUID, UUID), chat.email_thread_update(UUID, UUID, TEXT, UUID, BOOLEAN),
  chat.email_note(UUID, UUID, TEXT), chat.email_reply(UUID, UUID, TEXT, TEXT), chat.email_settings_save(UUID, JSONB),
  chat.email_new_token(UUID), chat.email_retry(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION chat.email_inbox(UUID), chat.email_thread(UUID, UUID), chat.email_thread_update(UUID, UUID, TEXT, UUID, BOOLEAN),
  chat.email_note(UUID, UUID, TEXT), chat.email_reply(UUID, UUID, TEXT, TEXT), chat.email_settings_save(UUID, JSONB),
  chat.email_new_token(UUID), chat.email_retry(UUID, UUID) TO authenticated;
-- The webhook holds no user session; the per-company token in p_token is the authentication
GRANT EXECUTE ON FUNCTION chat.email_receive(TEXT, JSONB) TO anon, service_role;
GRANT USAGE ON SCHEMA chat TO anon;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'chat-email-send') THEN
    PERFORM cron.schedule('chat-email-send', '* * * * *', 'SELECT chat.email_send_queue()');
  END IF;
END $$;
