-- Team chat tier 1: missed-message email, scheduled send, custom status, Activity feed.

------------------------------------------------------------------------------
-- 1. Missed-message email
-- A chat alert (mention, thread reply, direct message) still unread 30 minutes later,
-- where the person hasn't been in ErpJoy since, goes out by email once. People who
-- chose an email setting for "Messages and social" keep their own choice (the
-- notification router already handles that), so this only covers the default.
------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION discuss.email_missed()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_count INTEGER;
BEGIN
  INSERT INTO core.notification_outbox (tenant_id, user_id, category, mode, title, body, link, dedupe_key)
    SELECT n.tenant_id, n.user_id, 'messages', 'instant', left(n.title, 200), left(n.body, 1000), left(n.link, 500),
      'discuss:missed:' || n.id
    FROM crm.notifications n
    LEFT JOIN discuss.people p ON p.tenant_id = n.tenant_id AND p.user_id = n.user_id
    WHERE n.category = 'messages'
      AND n.dedupe_key LIKE 'discuss:%'
      AND n.read_at IS NULL
      AND n.created_at < (now() AT TIME ZONE 'UTC') - interval '30 minutes'
      AND n.created_at > (now() AT TIME ZONE 'UTC') - interval '6 hours'
      AND (p.last_seen_at IS NULL OR p.last_seen_at < (n.created_at AT TIME ZONE 'UTC'))
      AND NOT discuss.in_dnd(n.tenant_id, n.user_id)
      AND NOT EXISTS (SELECT 1 FROM core.notification_prefs np
        WHERE np.tenant_id = n.tenant_id AND np.user_id = n.user_id AND np.category = 'messages')
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$;
REVOKE ALL ON FUNCTION discuss.email_missed() FROM PUBLIC, anon, authenticated;

------------------------------------------------------------------------------
-- 2. Scheduled send
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.scheduled (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  user_id UUID NOT NULL,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  parent_id BIGINT,
  body TEXT NOT NULL DEFAULT '',
  attachments JSONB NOT NULL DEFAULT '[]',
  send_at TIMESTAMPTZ NOT NULL,
  sent_at TIMESTAMPTZ,
  message_id BIGINT,
  error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS discuss_scheduled_due ON discuss.scheduled (send_at) WHERE sent_at IS NULL AND error IS NULL;
CREATE INDEX IF NOT EXISTS discuss_scheduled_mine ON discuss.scheduled (tenant_id, user_id) WHERE sent_at IS NULL;
ALTER TABLE discuss.scheduled ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.scheduled FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.schedule_message(p_tenant uuid, p_channel uuid, p_body text, p_parent bigint, p_attachments jsonb, p_send_at timestamptz)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_channel discuss.channels := discuss.my_channel(p_tenant, p_channel, true);
  v_body TEXT := btrim(coalesce(p_body, ''), E' \t\r\n');
  v_files JSONB := discuss.checked_files(v_channel, coalesce(p_attachments, '[]'));
  v_id BIGINT;
BEGIN
  IF p_send_at IS NULL OR p_send_at < now() + interval '1 minute' THEN
    RAISE EXCEPTION 'Pick a time at least a minute from now';
  END IF;
  IF p_send_at > now() + interval '120 days' THEN
    RAISE EXCEPTION 'Pick a time within the next 120 days';
  END IF;
  IF v_body = '' AND jsonb_array_length(v_files) = 0 THEN
    RAISE EXCEPTION 'Write a message first';
  END IF;
  IF length(v_body) > 8000 THEN
    RAISE EXCEPTION 'That message is too long. Split it into a few shorter ones.';
  END IF;
  IF (SELECT count(*) FROM discuss.scheduled WHERE tenant_id = p_tenant AND user_id = v_user AND sent_at IS NULL AND error IS NULL) >= 100 THEN
    RAISE EXCEPTION 'You can have up to 100 scheduled messages. Send or cancel some first.';
  END IF;
  INSERT INTO discuss.scheduled (tenant_id, user_id, channel_id, parent_id, body, attachments, send_at)
    VALUES (p_tenant, v_user, p_channel, p_parent, v_body, v_files, p_send_at)
    RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'send_at', p_send_at);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.my_scheduled(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', s.id, 'channel_id', s.channel_id, 'parent_id', s.parent_id, 'body', s.body,
      'attachments', s.attachments, 'send_at', s.send_at, 'error', s.error,
      'channel_kind', c.kind, 'channel_name', c.name) ORDER BY s.send_at)
    FROM discuss.scheduled s JOIN discuss.channels c ON c.id = s.channel_id
    WHERE s.tenant_id = p_tenant AND s.user_id = v_user AND s.sent_at IS NULL), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.cancel_scheduled(p_tenant uuid, p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_row discuss.scheduled;
BEGIN
  DELETE FROM discuss.scheduled WHERE id = p_id AND tenant_id = p_tenant AND user_id = v_user AND sent_at IS NULL
    RETURNING * INTO v_row;
  IF NOT FOUND THEN RAISE EXCEPTION 'That scheduled message was already sent or removed'; END IF;
  RETURN jsonb_build_object('id', v_row.id, 'body', v_row.body, 'channel_id', v_row.channel_id, 'attachments', v_row.attachments);
END;
$function$;

-- Runs every minute from cron. Posts each due message as the person who scheduled it,
-- so every check (still a member, channel not archived, file rules) applies at send time.
CREATE OR REPLACE FUNCTION discuss.send_scheduled()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r discuss.scheduled;
  v_sent INTEGER := 0;
  v_result JSONB;
BEGIN
  FOR r IN SELECT * FROM discuss.scheduled WHERE sent_at IS NULL AND error IS NULL AND send_at <= now()
      ORDER BY send_at LIMIT 200 FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', r.user_id, 'role', 'authenticated')::text, true);
      PERFORM set_config('request.jwt.claim.sub', r.user_id::text, true);
      v_result := discuss.post_message(r.tenant_id, r.channel_id, r.body, r.parent_id, r.attachments, 'scheduled-' || r.id);
      UPDATE discuss.scheduled SET sent_at = now(), message_id = (v_result->>'id')::bigint WHERE id = r.id;
      v_sent := v_sent + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE discuss.scheduled SET error = left(SQLERRM, 300) WHERE id = r.id;
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        VALUES (r.tenant_id, r.user_id, 'Your scheduled message wasn''t sent', left(SQLERRM, 300),
          '/saas/discuss?c=' || r.channel_id, 'discuss:sched-fail:' || r.id, 'messages')
        ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN v_sent;
END;
$function$;
REVOKE ALL ON FUNCTION discuss.send_scheduled() FROM PUBLIC, anon, authenticated;

------------------------------------------------------------------------------
-- 3. Custom status
------------------------------------------------------------------------------
ALTER TABLE discuss.people
  ADD COLUMN IF NOT EXISTS status_text TEXT,
  ADD COLUMN IF NOT EXISTS status_emoji TEXT,
  ADD COLUMN IF NOT EXISTS status_until TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION discuss.set_status(p_tenant uuid, p_text text, p_emoji text, p_until timestamptz)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_text TEXT := nullif(btrim(coalesce(p_text, '')), '');
  v_emoji TEXT := nullif(btrim(coalesce(p_emoji, '')), '');
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(v_text) > 100 THEN RAISE EXCEPTION 'Keep your status under 100 characters'; END IF;
  IF length(v_emoji) > 16 THEN RAISE EXCEPTION 'Pick one emoji'; END IF;
  IF p_until IS NOT NULL AND p_until <= now() THEN RAISE EXCEPTION 'Pick a time in the future'; END IF;
  IF v_text IS NULL AND v_emoji IS NULL THEN p_until := NULL; END IF;
  INSERT INTO discuss.people (tenant_id, user_id, status_text, status_emoji, status_until, updated_at)
    VALUES (p_tenant, v_user, v_text, v_emoji, p_until, now())
    ON CONFLICT (tenant_id, user_id) DO UPDATE SET status_text = EXCLUDED.status_text,
      status_emoji = EXCLUDED.status_emoji, status_until = EXCLUDED.status_until, updated_at = now();
  RETURN jsonb_build_object('status_text', v_text, 'status_emoji', v_emoji, 'status_until', p_until);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.directory(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'user_id', tm.user_id,
      'name', discuss.display_name(p_tenant, tm.user_id),
      'email', u.email,
      'role', tm.role,
      'presence', CASE WHEN p.last_seen_at > now() - interval '2 minutes' THEN p.state ELSE 'offline' END,
      'last_seen_at', p.last_seen_at,
      'dnd', discuss.in_dnd(p_tenant, tm.user_id),
      'status_text', CASE WHEN p.status_until IS NULL OR p.status_until > now() THEN p.status_text END,
      'status_emoji', CASE WHEN p.status_until IS NULL OR p.status_until > now() THEN p.status_emoji END,
      'status_until', CASE WHEN p.status_until > now() THEN p.status_until END
    ) ORDER BY lower(discuss.display_name(p_tenant, tm.user_id)))
    FROM public.tenant_members tm
    JOIN auth.users u ON u.id = tm.user_id
    LEFT JOIN discuss.people p ON p.tenant_id = tm.tenant_id AND p.user_id = tm.user_id
    WHERE tm.tenant_id = p_tenant), '[]'::jsonb);
END;
$function$;

------------------------------------------------------------------------------
-- 4. Activity: chat alerts for me plus reactions to my messages, newest first
------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION discuss.my_activity(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(a ORDER BY a->>'at' DESC) FROM (
    SELECT a FROM (
      SELECT jsonb_build_object(
        'key', 'n:' || n.id, 'notification_id', n.id,
        'kind', CASE split_part(n.dedupe_key, ':', 2) WHEN 'm' THEN 'mention' WHEN 't' THEN 'reply' WHEN 'dm' THEN 'message'
          WHEN 'r' THEN 'reminder' ELSE 'other' END,
        'title', n.title, 'body', n.body, 'link', n.link, 'read', n.read_at IS NOT NULL,
        'at', to_char(n.created_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) a
      FROM crm.notifications n
      WHERE n.tenant_id = p_tenant AND n.user_id = v_user AND n.dedupe_key LIKE 'discuss:%'
        AND n.dedupe_key NOT LIKE 'discuss:missed:%'
        AND n.created_at > (now() AT TIME ZONE 'UTC') - interval '30 days'
      ORDER BY n.created_at DESC LIMIT 150) x
    UNION ALL
    SELECT a FROM (
      SELECT jsonb_build_object(
        'key', 'r:' || m.id || ':' || r.emoji, 'kind', 'reaction',
        'title', string_agg(discuss.display_name(p_tenant, r.user_id), ', ' ORDER BY r.created_at) || ' reacted ' || r.emoji,
        'body', discuss.plain_text(p_tenant, m.body, 140),
        'link', '/saas/discuss?c=' || m.channel_id || '&m=' || coalesce(m.parent_id, m.id)
          || CASE WHEN m.parent_id IS NOT NULL THEN '&t=' || m.parent_id ELSE '' END,
        'read', true,
        'at', to_char(max(r.created_at) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) a
      FROM discuss.messages m
      JOIN discuss.reactions r ON r.message_id = m.id AND r.user_id <> v_user
      WHERE m.tenant_id = p_tenant AND m.user_id = v_user AND m.deleted_at IS NULL
        AND r.created_at > now() - interval '30 days'
        AND discuss.is_member_of(m.channel_id)
      GROUP BY m.id, r.emoji
      ORDER BY max(r.created_at) DESC LIMIT 100) y) z), '[]'::jsonb);
END;
$function$;

------------------------------------------------------------------------------
-- Jobs
------------------------------------------------------------------------------
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('discuss-scheduled', 'discuss-missed-email');
SELECT cron.schedule('discuss-scheduled', '* * * * *', 'SELECT discuss.send_scheduled()');
SELECT cron.schedule('discuss-missed-email', '*/5 * * * *', 'SELECT discuss.email_missed()');
