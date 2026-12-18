-- Team chat tier 3: messages linked to records (tasks made from a message), and a
-- conversation per record (an invoice, an order, a ticket...).

------------------------------------------------------------------------------
-- Links on a message: "Task: Send Maya the revised quote" and the like
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.message_links (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('task', 'record')),
  ref TEXT NOT NULL,
  title TEXT NOT NULL,
  link TEXT NOT NULL CHECK (link LIKE '/%' AND link NOT LIKE '//%'),
  created_by UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (message_id, kind, ref)
);
ALTER TABLE discuss.message_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.message_links FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.links_json(p_message bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT jsonb_agg(jsonb_build_object('kind', l.kind, 'ref', l.ref, 'title', l.title, 'link', l.link) ORDER BY l.id)
  FROM discuss.message_links l WHERE l.message_id = p_message;
$function$;

CREATE OR REPLACE FUNCTION discuss.link_message(p_tenant uuid, p_message bigint, p_kind text, p_ref text, p_title text, p_link text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_message discuss.messages;
BEGIN
  SELECT * INTO v_message FROM discuss.messages WHERE id = p_message AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT discuss.is_member_of(v_message.channel_id) OR v_message.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'That message wasn''t found';
  END IF;
  IF p_kind NOT IN ('task', 'record') THEN RAISE EXCEPTION 'Unknown link'; END IF;
  IF coalesce(p_link, '') !~ '^/[A-Za-z0-9/_?=&%.-]*$' THEN RAISE EXCEPTION 'That link isn''t a page in ErpJoy'; END IF;
  IF (SELECT count(*) FROM discuss.message_links WHERE message_id = p_message) >= 20 THEN RAISE EXCEPTION 'That message has as many links as it can take'; END IF;
  INSERT INTO discuss.message_links (tenant_id, message_id, kind, ref, title, link, created_by)
    VALUES (p_tenant, p_message, p_kind, left(p_ref, 100), left(coalesce(nullif(btrim(p_title), ''), 'Linked record'), 200), left(p_link, 500), v_user)
    ON CONFLICT (message_id, kind, ref) DO UPDATE SET title = EXCLUDED.title, link = EXCLUDED.link;
  UPDATE discuss.messages SET seq = seq WHERE id = p_message RETURNING * INTO v_message;
  RETURN discuss.message_json(v_message);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.message_json(m discuss.messages)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT jsonb_build_object(
    'id', m.id,
    'channel_id', m.channel_id,
    'parent_id', m.parent_id,
    'user_id', m.user_id,
    'kind', m.kind,
    'body', CASE WHEN m.deleted_at IS NULL THEN m.body ELSE '' END,
    'attachments', CASE WHEN m.deleted_at IS NULL THEN m.attachments ELSE '[]'::jsonb END,
    'mentions', to_jsonb(m.mentions),
    'client_id', m.client_id,
    'created_at', m.created_at,
    'edited_at', m.edited_at,
    'deleted', m.deleted_at IS NOT NULL,
    'pinned', m.pinned_at IS NOT NULL,
    'pinned_by', m.pinned_by,
    'reply_count', m.reply_count,
    'last_reply_at', m.last_reply_at,
    'seq', m.seq,
    'forwarded', CASE WHEN m.deleted_at IS NULL THEN m.forwarded END,
    'poll', CASE WHEN m.deleted_at IS NULL THEN discuss.poll_json(m.id) END,
    'links', CASE WHEN m.deleted_at IS NULL THEN discuss.links_json(m.id) END,
    'reactions', coalesce((
      SELECT jsonb_agg(jsonb_build_object('emoji', r.emoji, 'count', r.n, 'users', r.users, 'mine', r.mine) ORDER BY r.first)
      FROM (
        SELECT emoji, count(*) AS n, jsonb_agg(user_id ORDER BY created_at) AS users,
          bool_or(user_id = auth.uid()) AS mine, min(created_at) AS first
        FROM discuss.reactions WHERE message_id = m.id GROUP BY emoji
      ) r), '[]'::jsonb)
  );
$function$;

------------------------------------------------------------------------------
-- A conversation per record. The first person to open it makes a public channel
-- named after the record (its topic links back); everyone after joins it.
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.record_chats (
  tenant_id UUID NOT NULL,
  record_key TEXT NOT NULL,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  link TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, record_key)
);
ALTER TABLE discuss.record_chats ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.record_chats FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.open_record_chat(p_tenant uuid, p_key text, p_title text, p_link text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_key TEXT := left(btrim(coalesce(p_key, '')), 120);
  v_title TEXT := left(btrim(coalesce(p_title, '')), 120);
  v_row discuss.record_chats;
  v_channel discuss.channels;
  v_base TEXT;
  v_name TEXT;
  v_n INT := 1;
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_key !~ '^[a-z_]+:[A-Za-z0-9-]+$' THEN RAISE EXCEPTION 'That record can''t have a conversation'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Name the record'; END IF;
  IF coalesce(p_link, '') !~ '^/[A-Za-z0-9/_?=&%.-]*$' THEN RAISE EXCEPTION 'That link isn''t a page in ErpJoy'; END IF;

  SELECT * INTO v_row FROM discuss.record_chats WHERE tenant_id = p_tenant AND record_key = v_key;
  IF FOUND THEN
    SELECT * INTO v_channel FROM discuss.channels WHERE id = v_row.channel_id;
    IF v_channel.archived_at IS NULL AND NOT discuss.is_member_of(v_channel.id) THEN
      INSERT INTO discuss.members (channel_id, tenant_id, user_id) VALUES (v_channel.id, p_tenant, v_user) ON CONFLICT DO NOTHING;
    END IF;
    RETURN jsonb_build_object('channel_id', v_channel.id, 'created', false);
  END IF;

  v_base := left(coalesce(nullif(discuss.clean_name(v_title), ''), 'record'), 34);
  v_name := v_base;
  WHILE EXISTS (SELECT 1 FROM discuss.channels WHERE tenant_id = p_tenant AND kind = 'channel' AND name = v_name) LOOP
    v_n := v_n + 1;
    v_name := v_base || '-' || v_n;
    IF v_n > 50 THEN RAISE EXCEPTION 'Couldn''t find a free channel name for this record'; END IF;
  END LOOP;
  PERFORM discuss.create_channel(p_tenant, v_name, '🔗 ' || v_title || ' · ' || p_link, false, '{}'::uuid[]);
  SELECT * INTO v_channel FROM discuss.channels WHERE tenant_id = p_tenant AND kind = 'channel' AND name = v_name;
  INSERT INTO discuss.record_chats (tenant_id, record_key, channel_id, title, link) VALUES (p_tenant, v_key, v_channel.id, v_title, left(p_link, 500));
  RETURN jsonb_build_object('channel_id', v_channel.id, 'created', true);
END;
$function$;
