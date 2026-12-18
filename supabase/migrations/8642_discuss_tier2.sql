-- Team chat tier 2: edit history, polls, forwarding, search filters.

------------------------------------------------------------------------------
-- Edit history: every earlier version of a message, for anyone in the conversation
------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS discuss.message_edits (
  id BIGSERIAL PRIMARY KEY,
  message_id BIGINT NOT NULL REFERENCES discuss.messages(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  body TEXT NOT NULL,
  written_at TIMESTAMPTZ NOT NULL,
  replaced_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS discuss_message_edits_msg ON discuss.message_edits (message_id, id);
ALTER TABLE discuss.message_edits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.message_edits FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.keep_edit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.deleted_at IS NULL AND OLD.body IS DISTINCT FROM NEW.body THEN
    INSERT INTO discuss.message_edits (message_id, tenant_id, body, written_at)
      VALUES (OLD.id, OLD.tenant_id, OLD.body, coalesce(OLD.edited_at, OLD.created_at));
  END IF;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS keep_edit ON discuss.messages;
CREATE TRIGGER keep_edit AFTER UPDATE OF body ON discuss.messages FOR EACH ROW EXECUTE FUNCTION discuss.keep_edit();

CREATE OR REPLACE FUNCTION discuss.message_history(p_tenant uuid, p_message bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_message discuss.messages;
BEGIN
  SELECT * INTO v_message FROM discuss.messages WHERE id = p_message AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT discuss.is_member_of(v_message.channel_id) THEN
    RAISE EXCEPTION 'That message wasn''t found';
  END IF;
  IF v_message.deleted_at IS NOT NULL THEN
    RETURN '[]'::jsonb;
  END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('body', e.body, 'written_at', e.written_at, 'replaced_at', e.replaced_at) ORDER BY e.id DESC)
    FROM discuss.message_edits e WHERE e.message_id = p_message), '[]'::jsonb);
END;
$function$;

------------------------------------------------------------------------------
-- Polls and forwarding live on the message
------------------------------------------------------------------------------
ALTER TABLE discuss.messages ADD COLUMN IF NOT EXISTS forwarded JSONB;

CREATE TABLE IF NOT EXISTS discuss.polls (
  message_id BIGINT PRIMARY KEY REFERENCES discuss.messages(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,
  question TEXT NOT NULL,
  options JSONB NOT NULL,
  multi BOOLEAN NOT NULL DEFAULT false,
  closed_at TIMESTAMPTZ
);
CREATE TABLE IF NOT EXISTS discuss.poll_votes (
  message_id BIGINT NOT NULL REFERENCES discuss.polls(message_id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  option SMALLINT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (message_id, user_id, option)
);
ALTER TABLE discuss.polls ENABLE ROW LEVEL SECURITY;
ALTER TABLE discuss.poll_votes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.polls, discuss.poll_votes FROM anon, authenticated;

CREATE OR REPLACE FUNCTION discuss.poll_json(p_message bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT jsonb_build_object(
    'question', p.question,
    'multi', p.multi,
    'closed', p.closed_at IS NOT NULL,
    'voters', (SELECT count(DISTINCT v.user_id) FROM discuss.poll_votes v WHERE v.message_id = p.message_id),
    'options', (SELECT jsonb_agg(jsonb_build_object(
        'text', o.text,
        'votes', (SELECT count(*) FROM discuss.poll_votes v WHERE v.message_id = p.message_id AND v.option = o.n - 1),
        'users', coalesce((SELECT jsonb_agg(v.user_id ORDER BY v.created_at) FROM discuss.poll_votes v WHERE v.message_id = p.message_id AND v.option = o.n - 1), '[]'::jsonb),
        'mine', EXISTS (SELECT 1 FROM discuss.poll_votes v WHERE v.message_id = p.message_id AND v.option = o.n - 1 AND v.user_id = auth.uid())
      ) ORDER BY o.n)
      FROM jsonb_array_elements_text(p.options) WITH ORDINALITY AS o(text, n)))
  FROM discuss.polls p WHERE p.message_id = p_message;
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
    'reactions', coalesce((
      SELECT jsonb_agg(jsonb_build_object('emoji', r.emoji, 'count', r.n, 'users', r.users, 'mine', r.mine) ORDER BY r.first)
      FROM (
        SELECT emoji, count(*) AS n, jsonb_agg(user_id ORDER BY created_at) AS users,
          bool_or(user_id = auth.uid()) AS mine, min(created_at) AS first
        FROM discuss.reactions WHERE message_id = m.id GROUP BY emoji
      ) r), '[]'::jsonb)
  );
$function$;

CREATE OR REPLACE FUNCTION discuss.create_poll(p_tenant uuid, p_channel uuid, p_question text, p_options text[], p_multi boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_question TEXT := btrim(coalesce(p_question, ''));
  v_options TEXT[] := ARRAY(SELECT btrim(o) FROM unnest(coalesce(p_options, '{}')) o WHERE btrim(o) <> '');
  v_result JSONB;
  v_message discuss.messages;
BEGIN
  IF v_question = '' THEN RAISE EXCEPTION 'Ask a question'; END IF;
  IF length(v_question) > 300 THEN RAISE EXCEPTION 'Keep the question under 300 characters'; END IF;
  IF array_length(v_options, 1) IS NULL OR array_length(v_options, 1) < 2 THEN RAISE EXCEPTION 'Add at least two choices'; END IF;
  IF array_length(v_options, 1) > 10 THEN RAISE EXCEPTION 'A poll can have up to 10 choices'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_options) o WHERE length(o) > 100) THEN RAISE EXCEPTION 'Keep each choice under 100 characters'; END IF;
  IF (SELECT count(DISTINCT lower(o)) FROM unnest(v_options) o) <> array_length(v_options, 1) THEN RAISE EXCEPTION 'Each choice needs to be different'; END IF;
  v_result := discuss.post_message(p_tenant, p_channel, '📊 ' || v_question, NULL, '[]'::jsonb, NULL);
  INSERT INTO discuss.polls (message_id, tenant_id, question, options, multi)
    VALUES ((v_result->>'id')::bigint, p_tenant, v_question, to_jsonb(v_options), coalesce(p_multi, false));
  SELECT * INTO v_message FROM discuss.messages WHERE id = (v_result->>'id')::bigint;
  RETURN discuss.message_json(v_message);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.vote_poll(p_tenant uuid, p_message bigint, p_option integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_poll discuss.polls;
  v_message discuss.messages;
BEGIN
  SELECT * INTO v_message FROM discuss.messages WHERE id = p_message AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That poll wasn''t found'; END IF;
  PERFORM discuss.my_channel(p_tenant, v_message.channel_id);
  SELECT * INTO v_poll FROM discuss.polls WHERE message_id = p_message FOR UPDATE;
  IF NOT FOUND OR v_message.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'That poll wasn''t found'; END IF;
  IF v_poll.closed_at IS NOT NULL THEN RAISE EXCEPTION 'This poll is closed'; END IF;
  IF p_option < 0 OR p_option >= jsonb_array_length(v_poll.options) THEN RAISE EXCEPTION 'Pick one of the choices'; END IF;
  DELETE FROM discuss.poll_votes WHERE message_id = p_message AND user_id = v_user AND option = p_option;
  IF NOT FOUND THEN
    IF NOT v_poll.multi THEN
      DELETE FROM discuss.poll_votes WHERE message_id = p_message AND user_id = v_user;
    END IF;
    INSERT INTO discuss.poll_votes (message_id, user_id, option) VALUES (p_message, v_user, p_option);
  END IF;
  UPDATE discuss.messages SET seq = seq WHERE id = p_message RETURNING * INTO v_message;
  RETURN discuss.message_json(v_message);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.close_poll(p_tenant uuid, p_message bigint)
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
  IF NOT FOUND OR v_message.user_id IS DISTINCT FROM v_user THEN RAISE EXCEPTION 'Only the person who asked can close the poll'; END IF;
  UPDATE discuss.polls SET closed_at = coalesce(closed_at, now()) WHERE message_id = p_message;
  IF NOT FOUND THEN RAISE EXCEPTION 'That poll wasn''t found'; END IF;
  UPDATE discuss.messages SET seq = seq WHERE id = p_message RETURNING * INTO v_message;
  RETURN discuss.message_json(v_message);
END;
$function$;

-- Forward a message into another conversation you're in, with an optional note.
-- The copy shows who wrote it and where; files stay in the original conversation.
CREATE OR REPLACE FUNCTION discuss.forward_message(p_tenant uuid, p_message bigint, p_channel uuid, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_source discuss.messages;
  v_from discuss.channels;
  v_to discuss.channels := discuss.my_channel(p_tenant, p_channel, true);
  v_note TEXT := btrim(coalesce(p_note, ''), E' \t\r\n');
  v_message discuss.messages;
BEGIN
  SELECT * INTO v_source FROM discuss.messages WHERE id = p_message AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT discuss.is_member_of(v_source.channel_id) THEN RAISE EXCEPTION 'That message wasn''t found'; END IF;
  IF v_source.deleted_at IS NOT NULL OR v_source.kind <> 'text' THEN RAISE EXCEPTION 'That message was removed'; END IF;
  IF length(v_note) > 4000 THEN RAISE EXCEPTION 'Keep the note shorter'; END IF;
  SELECT * INTO v_from FROM discuss.channels WHERE id = v_source.channel_id;
  INSERT INTO discuss.messages (tenant_id, channel_id, user_id, body, attachments, mentions, forwarded)
    VALUES (p_tenant, p_channel, v_user, v_note, '[]'::jsonb, discuss.mentions_in(p_channel, v_note),
      jsonb_build_object(
        'message_id', v_source.id, 'channel_id', v_source.channel_id, 'parent_id', v_source.parent_id,
        'channel_kind', v_from.kind, 'channel_name', v_from.name,
        'user_id', v_source.user_id, 'author', discuss.display_name(p_tenant, v_source.user_id),
        'body', left(coalesce(v_source.forwarded->>'body', '') || CASE WHEN v_source.forwarded IS NOT NULL AND v_source.body <> '' THEN E'\n' ELSE '' END || v_source.body, 4000),
        'files', jsonb_array_length(v_source.attachments) + coalesce((v_source.forwarded->>'files')::int, 0),
        'created_at', v_source.created_at))
    RETURNING * INTO v_message;
  UPDATE discuss.channels SET last_message_id = v_message.id, last_message_at = v_message.created_at WHERE id = p_channel;
  UPDATE discuss.members SET last_read_id = v_message.id WHERE channel_id = p_channel AND user_id = v_user;
  PERFORM discuss.alert(v_to, v_message, v_message.mentions);
  RETURN discuss.message_json(v_message);
END;
$function$;

------------------------------------------------------------------------------
-- Search with filters: from a person, in a conversation, with files, between dates.
-- Words are optional when at least one filter is set.
------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION discuss.search_filtered(p_tenant uuid, p_query text, p_channel uuid, p_from uuid, p_has_file boolean, p_after date, p_before date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  v_words TEXT[];
  v_query tsquery;
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT array_agg(w) INTO v_words FROM (
    SELECT lower(m[1]) AS w FROM regexp_matches(left(coalesce(p_query, ''), 200), '([[:alnum:]_]+)', 'g') AS m LIMIT 8) x;
  IF v_words IS NULL AND p_channel IS NULL AND p_from IS NULL AND NOT coalesce(p_has_file, false) AND p_after IS NULL AND p_before IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;
  IF v_words IS NOT NULL THEN
    v_query := to_tsquery('simple', array_to_string(ARRAY(SELECT quote_literal(w) || ':*' FROM unnest(v_words) w), ' & '));
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(discuss.message_json(m) || jsonb_build_object('channel_name', c.name, 'channel_kind', c.kind,
             'author', discuss.display_name(p_tenant, m.user_id)) ORDER BY m.id DESC)
    FROM (
      SELECT * FROM discuss.messages
      WHERE tenant_id = p_tenant AND deleted_at IS NULL AND kind = 'text'
        AND (v_query IS NULL OR search @@ v_query)
        AND (p_channel IS NULL OR channel_id = p_channel)
        AND (p_from IS NULL OR user_id = p_from)
        AND (NOT coalesce(p_has_file, false) OR jsonb_array_length(attachments) > 0)
        AND (p_after IS NULL OR created_at >= p_after)
        AND (p_before IS NULL OR created_at < p_before + 1)
        AND discuss.is_member_of(channel_id)
      ORDER BY id DESC LIMIT 100
    ) m JOIN discuss.channels c ON c.id = m.channel_id), '[]'::jsonb);
END;
$function$;
