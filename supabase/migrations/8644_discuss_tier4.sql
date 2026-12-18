-- Team chat tier 4: channel bots (keyword auto-replies, welcome message), a canvas per
-- conversation, and company retention + export for owners and admins.

-- Who can manage a channel: its admins, or the company's owner/admins.
CREATE OR REPLACE FUNCTION discuss.can_manage(p_channel uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM discuss.members m WHERE m.channel_id = p_channel AND m.user_id = auth.uid() AND m.role = 'admin')
      OR EXISTS (SELECT 1 FROM discuss.channels c JOIN public.tenant_members tm ON tm.tenant_id = c.tenant_id
                 WHERE c.id = p_channel AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION discuss.is_company_admin(p_tenant uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
$function$;

------------------------------------------------------------------------------
-- Bots: "when someone writes <words>, reply <text>" and "when someone joins, say <text>"
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.bots (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  trigger TEXT NOT NULL CHECK (trigger IN ('keyword', 'join')),
  match TEXT,
  reply TEXT NOT NULL CHECK (length(reply) BETWEEN 1 AND 1000),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS bots_channel ON discuss.bots (channel_id) WHERE active;
ALTER TABLE discuss.bots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.bots FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.list_bots(p_tenant uuid, p_channel uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.is_member_of(p_channel) AND NOT discuss.can_manage(p_channel) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'can_manage', discuss.can_manage(p_channel),
    'bots', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'trigger', b.trigger, 'match', b.match, 'reply', b.reply, 'active', b.active) ORDER BY b.id)
      FROM discuss.bots b WHERE b.channel_id = p_channel AND b.tenant_id = p_tenant), '[]'::jsonb));
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.save_bot(p_tenant uuid, p_channel uuid, p_id bigint, p_trigger text, p_match text, p_reply text, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_match TEXT := nullif(left(btrim(coalesce(p_match, '')), 100), '');
  v_reply TEXT := left(btrim(coalesce(p_reply, '')), 1000);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant) OR NOT discuss.can_manage(p_channel) THEN
    RAISE EXCEPTION 'Only the channel''s admins can set up bots';
  END IF;
  IF p_trigger NOT IN ('keyword', 'join') THEN RAISE EXCEPTION 'Choose when the bot answers'; END IF;
  IF p_trigger = 'keyword' AND (v_match IS NULL OR length(v_match) < 2) THEN RAISE EXCEPTION 'Give the bot a word or phrase to listen for'; END IF;
  IF v_reply = '' THEN RAISE EXCEPTION 'Write what the bot says'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM discuss.bots WHERE channel_id = p_channel) >= 20 THEN RAISE EXCEPTION 'A channel can have up to 20 bots'; END IF;
    INSERT INTO discuss.bots (tenant_id, channel_id, trigger, match, reply, active, created_by)
      VALUES (p_tenant, p_channel, p_trigger, CASE WHEN p_trigger = 'keyword' THEN v_match END, v_reply, coalesce(p_active, true), v_user);
  ELSE
    UPDATE discuss.bots SET trigger = p_trigger, match = CASE WHEN p_trigger = 'keyword' THEN v_match END, reply = v_reply, active = coalesce(p_active, active)
      WHERE id = p_id AND channel_id = p_channel;
    IF NOT FOUND THEN RAISE EXCEPTION 'That bot wasn''t found'; END IF;
  END IF;
  RETURN discuss.list_bots(p_tenant, p_channel);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.delete_bot(p_tenant uuid, p_channel uuid, p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.can_manage(p_channel) THEN RAISE EXCEPTION 'Only the channel''s admins can remove bots'; END IF;
  DELETE FROM discuss.bots WHERE id = p_id AND channel_id = p_channel AND tenant_id = p_tenant;
  RETURN discuss.list_bots(p_tenant, p_channel);
END;
$function$;

-- Bot replies are system messages, so they never trigger bots themselves.
CREATE OR REPLACE FUNCTION discuss.run_keyword_bots()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  b discuss.bots;
  v_id BIGINT;
  n INT := 0;
BEGIN
  IF NEW.kind = 'system' OR NEW.parent_id IS NOT NULL OR coalesce(NEW.body, '') = '' THEN RETURN NULL; END IF;
  FOR b IN SELECT * FROM discuss.bots WHERE channel_id = NEW.channel_id AND active AND trigger = 'keyword' ORDER BY id LOOP
    IF position(lower(b.match) IN lower(NEW.body)) > 0 THEN
      INSERT INTO discuss.messages (tenant_id, channel_id, user_id, kind, body)
        VALUES (NEW.tenant_id, NEW.channel_id, NEW.user_id, 'system', '🤖 ' || b.reply) RETURNING id INTO v_id;
      UPDATE discuss.channels SET last_message_id = v_id, last_message_at = now() WHERE id = NEW.channel_id;
      n := n + 1;
      EXIT WHEN n >= 3;
    END IF;
  END LOOP;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'discuss bot failed: %', SQLERRM;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS keyword_bots ON discuss.messages;
CREATE TRIGGER keyword_bots AFTER INSERT ON discuss.messages FOR EACH ROW EXECUTE FUNCTION discuss.run_keyword_bots();

CREATE OR REPLACE FUNCTION discuss.run_join_bots()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  b discuss.bots;
  v_id BIGINT;
BEGIN
  SELECT * INTO b FROM discuss.bots WHERE channel_id = NEW.channel_id AND active AND trigger = 'join' ORDER BY id LIMIT 1;
  IF FOUND THEN
    INSERT INTO discuss.messages (tenant_id, channel_id, user_id, kind, body)
      VALUES (NEW.tenant_id, NEW.channel_id, NEW.user_id, 'system', '🤖 Welcome, ' || discuss.display_name(NEW.tenant_id, NEW.user_id) || '! ' || b.reply) RETURNING id INTO v_id;
    UPDATE discuss.channels SET last_message_id = v_id, last_message_at = now() WHERE id = NEW.channel_id;
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'discuss welcome bot failed: %', SQLERRM;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS join_bots ON discuss.members;
CREATE TRIGGER join_bots AFTER INSERT ON discuss.members FOR EACH ROW EXECUTE FUNCTION discuss.run_join_bots();

------------------------------------------------------------------------------
-- Canvas: one shared page of notes per conversation
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.canvases (
  channel_id UUID PRIMARY KEY REFERENCES discuss.channels(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  body TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 50000),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE discuss.canvases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.canvases FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.get_canvas(p_tenant uuid, p_channel uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE c discuss.canvases;
BEGIN
  IF NOT discuss.is_member_of(p_channel) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO c FROM discuss.canvases WHERE channel_id = p_channel AND tenant_id = p_tenant;
  RETURN jsonb_build_object('body', coalesce(c.body, ''), 'updated_at', c.updated_at, 'updated_by', c.updated_by);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.save_canvas(p_tenant uuid, p_channel uuid, p_body text, p_base timestamptz)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  c discuss.canvases;
BEGIN
  IF NOT discuss.is_member_of(p_channel) OR NOT EXISTS (SELECT 1 FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant AND archived_at IS NULL) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF length(coalesce(p_body, '')) > 50000 THEN RAISE EXCEPTION 'The canvas is too long. Keep it under 50,000 characters.'; END IF;
  SELECT * INTO c FROM discuss.canvases WHERE channel_id = p_channel FOR UPDATE;
  IF FOUND AND p_base IS NOT NULL AND c.updated_at > p_base + interval '1 millisecond' AND c.updated_by IS DISTINCT FROM v_user THEN
    RAISE EXCEPTION 'Someone else changed the canvas while you were editing. Copy your text, reopen the canvas, and add it again.';
  END IF;
  INSERT INTO discuss.canvases (channel_id, tenant_id, body, updated_by, updated_at) VALUES (p_channel, p_tenant, coalesce(p_body, ''), v_user, now())
    ON CONFLICT (channel_id) DO UPDATE SET body = EXCLUDED.body, updated_by = EXCLUDED.updated_by, updated_at = EXCLUDED.updated_at;
  RETURN discuss.get_canvas(p_tenant, p_channel);
END;
$function$;

------------------------------------------------------------------------------
-- Retention and export (company owners and admins)
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.settings (
  tenant_id UUID PRIMARY KEY,
  retention_days INT CHECK (retention_days IS NULL OR retention_days BETWEEN 30 AND 3650),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE discuss.settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.settings FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.admin_settings(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.is_company_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can see chat settings'; END IF;
  RETURN jsonb_build_object(
    'retention_days', (SELECT retention_days FROM discuss.settings WHERE tenant_id = p_tenant),
    'channels', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'name', c.name, 'private', c.is_private, 'archived', c.archived_at IS NOT NULL,
        'messages', (SELECT count(*) FROM discuss.messages m WHERE m.channel_id = c.id AND m.deleted_at IS NULL)) ORDER BY c.kind, c.name)
      FROM discuss.channels c WHERE c.tenant_id = p_tenant AND c.kind = 'channel'), '[]'::jsonb),
    'total_messages', (SELECT count(*) FROM discuss.messages WHERE tenant_id = p_tenant AND deleted_at IS NULL));
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.set_retention(p_tenant uuid, p_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.is_company_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change how long messages are kept'; END IF;
  IF p_days IS NOT NULL AND (p_days < 30 OR p_days > 3650) THEN RAISE EXCEPTION 'Keep messages for between 30 days and 10 years, or forever'; END IF;
  INSERT INTO discuss.settings (tenant_id, retention_days, updated_by, updated_at) VALUES (p_tenant, p_days, auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET retention_days = EXCLUDED.retention_days, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN discuss.admin_settings(p_tenant);
END;
$function$;

-- Daily: clear messages older than the company's retention (pinned and saved-for-later are cleared too;
-- the row stays as "deleted" so threads keep their shape). At most 20,000 per company per run.
CREATE OR REPLACE FUNCTION discuss.apply_retention()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  s discuss.settings;
  n INT := 0;
  k INT;
BEGIN
  FOR s IN SELECT * FROM discuss.settings WHERE retention_days IS NOT NULL LOOP
    UPDATE discuss.messages m SET deleted_at = now(), body = '', attachments = '[]'::jsonb
      WHERE m.id IN (SELECT id FROM discuss.messages WHERE tenant_id = s.tenant_id AND deleted_at IS NULL
                     AND created_at < now() - make_interval(days => s.retention_days) LIMIT 20000);
    GET DIAGNOSTICS k = ROW_COUNT;
    n := n + k;
  END LOOP;
  RETURN n;
END;
$function$;

DO $$ BEGIN
  PERFORM cron.unschedule('discuss-retention') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'discuss-retention');
  PERFORM cron.schedule('discuss-retention', '17 3 * * *', 'SELECT discuss.apply_retention()');
END $$;

-- Export one channel (or a DM you are in): owners/admins for any public or private channel,
-- members for their own conversations. Up to 50,000 messages, oldest first.
CREATE OR REPLACE FUNCTION discuss.export_channel(p_tenant uuid, p_channel uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE c discuss.channels;
BEGIN
  SELECT * INTO c FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT (discuss.is_member_of(p_channel) OR (c.kind = 'channel' AND discuss.is_company_admin(p_tenant))) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN jsonb_build_object('channel', coalesce(c.name, 'direct message'), 'exported_at', now(),
    'messages', coalesce((SELECT jsonb_agg(jsonb_build_object('at', m.created_at, 'from', discuss.display_name(p_tenant, m.user_id),
        'kind', m.kind, 'text', m.body, 'thread_of', m.parent_id, 'id', m.id, 'files', (SELECT jsonb_agg(a->>'name') FROM jsonb_array_elements(m.attachments) a))
      ORDER BY m.id)
      FROM (SELECT * FROM discuss.messages WHERE channel_id = p_channel AND deleted_at IS NULL ORDER BY id LIMIT 50000) m), '[]'::jsonb));
END;
$function$;
