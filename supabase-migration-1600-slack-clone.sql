-- Migration 1600: Transform Team Chat into a comprehensive Slack clone
-- Features: threads, message history, pins, stars, apps, bots, integrations, webhooks,
-- presence, typing indicators, search with filters, mentions, file storage, analytics

-- =====================================================================
-- EXTENSIONS & HELPERS
-- =====================================================================
CREATE SCHEMA IF NOT EXISTS discuss;
GRANT USAGE ON SCHEMA discuss TO authenticated, service_role;

-- =====================================================================
-- THREADS & CONVERSATION BRANCHING
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.threads (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  created_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  reply_count INT NOT NULL DEFAULT 0,
  last_reply_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel_id, message_id)
);
CREATE INDEX IF NOT EXISTS threads_channel_updated ON discuss.threads (channel_id, last_reply_at DESC);
CREATE INDEX IF NOT EXISTS threads_tenant ON discuss.threads (tenant_id, created_at DESC);
ALTER TABLE discuss.threads ENABLE ROW LEVEL SECURITY;

-- Thread replies (messages that belong to a thread)
CREATE TABLE IF NOT EXISTS discuss.thread_replies (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  thread_id BIGINT NOT NULL REFERENCES discuss.threads(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  kind TEXT NOT NULL DEFAULT 'text' CHECK (kind IN ('text', 'image', 'file', 'code', 'reaction')),
  body TEXT CHECK (kind = 'text' AND char_length(body) BETWEEN 1 AND 8000 OR kind <> 'text'),
  mentions UUID[] DEFAULT '{}',
  attachments JSONB NOT NULL DEFAULT '[]',
  edited_at TIMESTAMPTZ,
  deleted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS thread_replies_thread ON discuss.thread_replies (thread_id, created_at DESC);
CREATE INDEX IF NOT EXISTS thread_replies_user ON discuss.thread_replies (user_id, created_at DESC);
ALTER TABLE discuss.thread_replies ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- PINNED MESSAGES & STARRED ITEMS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.pinned_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  pinned_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  note TEXT CHECK (char_length(note) <= 500),
  pinned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel_id, message_id)
);
CREATE INDEX IF NOT EXISTS pinned_messages_channel ON discuss.pinned_messages (channel_id, pinned_at DESC);
ALTER TABLE discuss.pinned_messages ENABLE ROW LEVEL SECURITY;

-- Users can star/favorite messages
CREATE TABLE IF NOT EXISTS discuss.starred_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  starred_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, message_id)
);
CREATE INDEX IF NOT EXISTS starred_messages_user ON discuss.starred_messages (user_id, starred_at DESC);
ALTER TABLE discuss.starred_messages ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- APPS & BOT INTEGRATIONS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.apps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100),
  description TEXT CHECK (char_length(description) <= 1000),
  icon_url TEXT,
  verified BOOLEAN NOT NULL DEFAULT false,
  api_url TEXT NOT NULL,
  api_key TEXT NOT NULL UNIQUE,
  webhook_url TEXT,
  slash_commands JSONB NOT NULL DEFAULT '[]',
  event_subscriptions TEXT[] DEFAULT '{}',
  rate_limit_per_minute INT NOT NULL DEFAULT 60,
  enabled BOOLEAN NOT NULL DEFAULT true,
  installed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  installed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS apps_tenant ON discuss.apps (tenant_id, enabled DESC);
ALTER TABLE discuss.apps ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- SLASH COMMANDS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.slash_commands (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  app_id UUID REFERENCES discuss.apps(id) ON DELETE CASCADE,
  command TEXT NOT NULL CHECK (command ~ '^/[a-z0-9_-]{1,50}$'),
  description TEXT CHECK (char_length(description) <= 500),
  parameters JSONB DEFAULT '[]',
  enabled BOOLEAN NOT NULL DEFAULT true,
  usage_count INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, command)
);
CREATE INDEX IF NOT EXISTS slash_commands_app ON discuss.slash_commands (app_id);
CREATE INDEX IF NOT EXISTS slash_commands_usage ON discuss.slash_commands (tenant_id, usage_count DESC);
ALTER TABLE discuss.slash_commands ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- WEBHOOKS & INTEGRATIONS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.webhooks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  url TEXT NOT NULL,
  event_types TEXT[] NOT NULL DEFAULT '{"message.created"}',
  secret TEXT NOT NULL UNIQUE,
  active BOOLEAN NOT NULL DEFAULT true,
  last_triggered_at TIMESTAMPTZ,
  failures INT NOT NULL DEFAULT 0,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS webhooks_channel ON discuss.webhooks (channel_id, active DESC);
CREATE INDEX IF NOT EXISTS webhooks_failures ON discuss.webhooks (tenant_id, failures DESC) WHERE failures > 5;
ALTER TABLE discuss.webhooks ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- PRESENCE & STATUS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.user_presence (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'away' CHECK (status IN ('active', 'idle', 'away', 'do_not_disturb')),
  status_message TEXT CHECK (char_length(status_message) <= 300),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  device TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS user_presence_tenant ON discuss.user_presence (tenant_id, status);
ALTER TABLE discuss.user_presence ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- TYPING INDICATORS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.typing_indicators (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX IF NOT EXISTS typing_indicators_channel ON discuss.typing_indicators (channel_id, expires_at DESC);
CREATE INDEX IF NOT EXISTS typing_indicators_cleanup ON discuss.typing_indicators (expires_at) WHERE expires_at < now();
ALTER TABLE discuss.typing_indicators ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- MESSAGE BOOKMARKS & HISTORY
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.message_bookmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  folder TEXT NOT NULL DEFAULT 'default',
  note TEXT CHECK (char_length(note) <= 500),
  bookmarked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, message_id)
);
CREATE INDEX IF NOT EXISTS message_bookmarks_user_folder ON discuss.message_bookmarks (user_id, folder, bookmarked_at DESC);
ALTER TABLE discuss.message_bookmarks ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- NOTIFICATION SETTINGS & DO NOT DISTURB
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.notification_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  channel_id UUID REFERENCES discuss.channels(id) ON DELETE CASCADE,
  mute_all_notifications BOOLEAN NOT NULL DEFAULT false,
  mute_mentions BOOLEAN NOT NULL DEFAULT false,
  mute_keywords TEXT[] DEFAULT '{}',
  notify_on_all_messages BOOLEAN NOT NULL DEFAULT false,
  notify_only_mentions BOOLEAN NOT NULL DEFAULT true,
  do_not_disturb_enabled BOOLEAN NOT NULL DEFAULT false,
  do_not_disturb_start_time TIME,
  do_not_disturb_end_time TIME,
  do_not_disturb_days INT[] DEFAULT '{}',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, channel_id)
);
ALTER TABLE discuss.notification_settings ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- MESSAGE SEARCH & INDEXING
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.message_search_index (
  message_id BIGINT PRIMARY KEY REFERENCES discuss.messages(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  channel_id UUID NOT NULL,
  user_id UUID,
  search_text TSVECTOR,
  keywords TEXT[],
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS message_search_text ON discuss.message_search_index USING gin (search_text);
CREATE INDEX IF NOT EXISTS message_search_keywords ON discuss.message_search_index USING gin (keywords);
CREATE INDEX IF NOT EXISTS message_search_channel ON discuss.message_search_index (channel_id, created_at DESC);

-- =====================================================================
-- CHAT ANALYTICS & STATS
-- =====================================================================
CREATE TABLE IF NOT EXISTS discuss.chat_analytics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  metric_date DATE NOT NULL,
  total_messages INT NOT NULL DEFAULT 0,
  total_users INT NOT NULL DEFAULT 0,
  active_channels INT NOT NULL DEFAULT 0,
  avg_response_time NUMERIC,
  reaction_count INT NOT NULL DEFAULT 0,
  thread_count INT NOT NULL DEFAULT 0,
  top_active_users JSONB,
  UNIQUE (tenant_id, metric_date)
);
CREATE INDEX IF NOT EXISTS chat_analytics_tenant_date ON discuss.chat_analytics (tenant_id, metric_date DESC);
ALTER TABLE discuss.chat_analytics ENABLE ROW LEVEL SECURITY;

-- =====================================================================
-- ROW LEVEL SECURITY POLICIES
-- =====================================================================
CREATE POLICY threads_read ON discuss.threads FOR SELECT TO authenticated
  USING (discuss.is_member_of(channel_id));

CREATE POLICY thread_replies_read ON discuss.thread_replies FOR SELECT TO authenticated
  USING (discuss.is_member_of(channel_id));

CREATE POLICY pinned_messages_read ON discuss.pinned_messages FOR SELECT TO authenticated
  USING (discuss.is_member_of(channel_id));

CREATE POLICY apps_read ON discuss.apps FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));

CREATE POLICY webhooks_read ON discuss.webhooks FOR SELECT TO authenticated
  USING (discuss.is_member_of(channel_id));

CREATE POLICY user_presence_read ON discuss.user_presence FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()));

-- =====================================================================
-- HELPER FUNCTIONS
-- =====================================================================

-- Get thread with metadata
CREATE OR REPLACE FUNCTION discuss.thread_json(t discuss.threads, m discuss.messages)
RETURNS JSONB LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', t.id, 'message_id', t.message_id, 'channel_id', t.channel_id,
    'created_by', t.created_by, 'created_at', t.created_at,
    'reply_count', t.reply_count, 'last_reply_at', t.last_reply_at,
    'preview', (SELECT body FROM discuss.messages WHERE id = t.message_id LIMIT 1)
  );
$$;

-- Start a thread from a message
CREATE OR REPLACE FUNCTION discuss.start_thread(p_tenant UUID, p_message_id BIGINT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
  v_message discuss.messages;
  v_thread discuss.threads;
BEGIN
  SELECT * INTO v_message FROM discuss.messages WHERE id = p_message_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Message not found'; END IF;
  PERFORM discuss.my_channel(p_tenant, v_message.channel_id);

  INSERT INTO discuss.threads (tenant_id, channel_id, message_id, created_by)
  VALUES (p_tenant, v_message.channel_id, p_message_id, v_user)
  ON CONFLICT (channel_id, message_id) DO UPDATE SET created_by = v_user
  RETURNING * INTO v_thread;

  RETURN discuss.thread_json(v_thread, v_message);
END;
$$;

-- Add reply to thread
CREATE OR REPLACE FUNCTION discuss.add_thread_reply(p_tenant UUID, p_thread_id BIGINT, p_body TEXT, p_attachments JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
  v_thread discuss.threads;
  v_reply discuss.thread_replies;
  v_mentions UUID[];
BEGIN
  SELECT * INTO v_thread FROM discuss.threads WHERE id = p_thread_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Thread not found'; END IF;
  PERFORM discuss.my_channel(p_tenant, v_thread.channel_id);

  v_mentions := discuss.extract_mentions(p_body);

  INSERT INTO discuss.thread_replies (tenant_id, thread_id, channel_id, user_id, body, mentions, attachments)
  VALUES (p_tenant, p_thread_id, v_thread.channel_id, v_user, p_body, v_mentions, coalesce(p_attachments, '[]'::jsonb))
  RETURNING * INTO v_reply;

  UPDATE discuss.threads SET reply_count = reply_count + 1, last_reply_at = now()
  WHERE id = p_thread_id;

  RETURN jsonb_build_object('id', v_reply.id, 'body', v_reply.body, 'created_at', v_reply.created_at);
END;
$$;

-- Pin a message
CREATE OR REPLACE FUNCTION discuss.pin_message(p_tenant UUID, p_message_id BIGINT, p_note TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
  v_message discuss.messages;
  v_pin discuss.pinned_messages;
BEGIN
  SELECT * INTO v_message FROM discuss.messages WHERE id = p_message_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Message not found'; END IF;
  PERFORM discuss.my_channel(p_tenant, v_message.channel_id);

  INSERT INTO discuss.pinned_messages (tenant_id, channel_id, message_id, pinned_by, note)
  VALUES (p_tenant, v_message.channel_id, p_message_id, v_user, p_note)
  ON CONFLICT (channel_id, message_id) DO UPDATE SET note = p_note
  RETURNING * INTO v_pin;

  RETURN jsonb_build_object('success', true, 'pinned_at', v_pin.pinned_at);
END;
$$;

-- Get pinned messages in channel
CREATE OR REPLACE FUNCTION discuss.get_pinned_messages(p_tenant UUID, p_channel_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_channel discuss.channels;
BEGIN
  SELECT * INTO v_channel FROM discuss.channels WHERE id = p_channel_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Channel not found'; END IF;
  PERFORM discuss.my_channel(p_tenant, p_channel_id);

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', pm.id, 'message_id', pm.message_id, 'body', m.body,
      'author', discuss.display_name(p_tenant, m.user_id),
      'pinned_by', discuss.display_name(p_tenant, pm.pinned_by),
      'pinned_at', pm.pinned_at, 'note', pm.note
    ) ORDER BY pm.pinned_at DESC)
    FROM discuss.pinned_messages pm
    JOIN discuss.messages m ON m.id = pm.message_id
    WHERE pm.channel_id = p_channel_id
  ), '[]'::jsonb);
END;
$$;

-- Search messages with advanced filters
CREATE OR REPLACE FUNCTION discuss.advanced_search(
  p_tenant UUID, p_query TEXT, p_channel_id UUID,
  p_from_user UUID, p_since DATE, p_until DATE, p_has_attachments BOOLEAN
)
RETURNS JSONB LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
  v_results JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(discuss.message_json(m) || jsonb_build_object(
      'channel_name', c.name, 'channel_kind', c.kind,
      'author', discuss.display_name(p_tenant, m.user_id)
    ) ORDER BY m.id DESC)
    FROM discuss.messages m
    JOIN discuss.channels c ON c.id = m.channel_id
    WHERE m.tenant_id = p_tenant AND m.deleted_at IS NULL
      AND (p_query IS NULL OR m.search @@ plainto_tsquery('simple', p_query))
      AND (p_channel_id IS NULL OR m.channel_id = p_channel_id)
      AND (p_from_user IS NULL OR m.user_id = p_from_user)
      AND (p_since IS NULL OR m.created_at::date >= p_since)
      AND (p_until IS NULL OR m.created_at::date <= p_until)
      AND (NOT p_has_attachments OR jsonb_array_length(coalesce(m.attachments, '[]')) > 0)
      AND discuss.is_member_of(m.channel_id)
    LIMIT 100
  ), '[]'::jsonb);
END;
$$;

-- Update user presence
CREATE OR REPLACE FUNCTION discuss.update_presence(p_tenant UUID, p_status TEXT, p_message TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
BEGIN
  INSERT INTO discuss.user_presence (user_id, tenant_id, status, status_message, last_seen_at)
  VALUES (v_user, p_tenant, p_status, p_message, now())
  ON CONFLICT (user_id) DO UPDATE SET
    status = p_status, status_message = p_message, last_seen_at = now();
  RETURN jsonb_build_object('success', true);
END;
$$;

-- Send typing indicator
CREATE OR REPLACE FUNCTION discuss.send_typing_indicator(p_tenant UUID, p_channel_id UUID, p_seconds INT DEFAULT 3)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := discuss.require_user();
BEGIN
  PERFORM discuss.my_channel(p_tenant, p_channel_id);
  DELETE FROM discuss.typing_indicators WHERE user_id = v_user AND channel_id = p_channel_id;
  INSERT INTO discuss.typing_indicators (tenant_id, channel_id, user_id, expires_at)
  VALUES (p_tenant, p_channel_id, v_user, now() + (p_seconds || ' seconds')::interval);
END;
$$;

-- Get active typists
CREATE OR REPLACE FUNCTION discuss.get_typing_users(p_tenant UUID, p_channel_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('user_id', ti.user_id, 'name', discuss.display_name(p_tenant, ti.user_id)))
    FROM discuss.typing_indicators ti
    WHERE ti.channel_id = p_channel_id AND ti.expires_at > now()
  ), '[]'::jsonb);
END;
$$;

-- =====================================================================
-- GRANTS & PERMISSIONS
-- =====================================================================
DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'discuss.thread_json(discuss.threads,discuss.messages)',
    'discuss.start_thread(uuid,bigint)',
    'discuss.add_thread_reply(uuid,bigint,text,jsonb)',
    'discuss.pin_message(uuid,bigint,text)',
    'discuss.get_pinned_messages(uuid,uuid)',
    'discuss.advanced_search(uuid,text,uuid,uuid,date,date,boolean)',
    'discuss.update_presence(uuid,text,text)',
    'discuss.send_typing_indicator(uuid,uuid,integer)',
    'discuss.get_typing_users(uuid,uuid)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

GRANT SELECT ON discuss.threads, discuss.thread_replies, discuss.pinned_messages, discuss.starred_messages,
  discuss.apps, discuss.slash_commands, discuss.webhooks, discuss.user_presence,
  discuss.notification_settings, discuss.message_bookmarks, discuss.chat_analytics
TO authenticated;

GRANT INSERT, UPDATE ON discuss.threads, discuss.thread_replies, discuss.starred_messages,
  discuss.user_presence, discuss.notification_settings, discuss.message_bookmarks
TO authenticated;

-- Secure admin-only operations
REVOKE ALL ON discuss.apps, discuss.webhooks FROM authenticated;
GRANT SELECT ON discuss.apps, discuss.webhooks TO authenticated;
