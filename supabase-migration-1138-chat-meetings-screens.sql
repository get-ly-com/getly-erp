-- 1138: data for the new Team chat and Meetings screens.
--  * discuss.search now only returns messages from conversations you are in. It used to search every
--    channel in the company, private channels and direct messages included.
--  * discuss.my_mentions: messages that @mention you, newest first (Team chat -> Mentions).
--  * scheduler.all_meeting_actions + scheduler.set_meeting_action_done: action items from every meeting
--    in one list (Meetings -> Action items).

CREATE OR REPLACE FUNCTION discuss.search(p_tenant uuid, p_query text, p_channel uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  v_words TEXT[];
  v_query tsquery;
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT array_agg(w) INTO v_words FROM (
    SELECT lower(m[1]) AS w FROM regexp_matches(left(coalesce(p_query, ''), 200), '([[:alnum:]_]+)', 'g') AS m LIMIT 8) x;
  IF v_words IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;
  v_query := to_tsquery('simple', array_to_string(ARRAY(SELECT quote_literal(w) || ':*' FROM unnest(v_words) w), ' & '));
  RETURN coalesce((
    SELECT jsonb_agg(discuss.message_json(m) || jsonb_build_object('channel_name', c.name, 'channel_kind', c.kind,
             'author', discuss.display_name(p_tenant, m.user_id)) ORDER BY m.id DESC)
    FROM (
      SELECT * FROM discuss.messages
      WHERE tenant_id = p_tenant AND deleted_at IS NULL AND kind = 'text' AND search @@ v_query
        AND (p_channel IS NULL OR channel_id = p_channel)
        AND discuss.is_member_of(channel_id)
      ORDER BY id DESC LIMIT 50
    ) m JOIN discuss.channels c ON c.id = m.channel_id), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION discuss.my_mentions(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user uuid := discuss.require_user();
BEGIN
  IF NOT discuss.in_tenant(p_tenant) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(discuss.message_json(m) || jsonb_build_object('channel_name', c.name, 'channel_kind', c.kind,
             'author', discuss.display_name(p_tenant, m.user_id)) ORDER BY m.id DESC)
    FROM (
      SELECT * FROM discuss.messages
      WHERE tenant_id = p_tenant AND deleted_at IS NULL AND v_user = ANY (mentions) AND user_id IS DISTINCT FROM v_user
        AND discuss.is_member_of(channel_id)
      ORDER BY id DESC LIMIT 100
    ) m JOIN discuss.channels c ON c.id = m.channel_id), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.all_meeting_actions(p_tenant uuid, p_open boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'due_on', a.due_on, 'done_at', a.done_at,
        'contact_id', a.contact_id, 'contact', c.name, 'meeting_id', mt.id, 'meeting', mt.title,
        'meeting_at', mt.starts_at, 'mine', a.owner_id = auth.uid() OR a.created_by = auth.uid())
      ORDER BY a.done_at NULLS FIRST, a.due_on NULLS LAST, mt.starts_at DESC)
    FROM (SELECT * FROM scheduler.meeting_actions
          WHERE tenant_id = p_tenant AND (NOT coalesce(p_open, true) OR done_at IS NULL)
          ORDER BY created_at DESC LIMIT 500) a
    JOIN scheduler.meetings mt ON mt.id = a.meeting_id AND mt.tenant_id = p_tenant
    LEFT JOIN crm.contacts c ON c.id = a.contact_id), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.set_meeting_action_done(p_tenant uuid, p_action uuid, p_done boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_row scheduler.meeting_actions;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.meeting_actions
     SET done_at = CASE WHEN p_done THEN coalesce(done_at, now()) ELSE NULL END
   WHERE id = p_action AND tenant_id = p_tenant
  RETURNING * INTO v_row;
  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'That action wasn''t found';
  END IF;
  RETURN jsonb_build_object('id', v_row.id, 'done_at', v_row.done_at);
END;
$function$;

REVOKE ALL ON FUNCTION discuss.my_mentions(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.all_meeting_actions(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.set_meeting_action_done(uuid, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discuss.my_mentions(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.all_meeting_actions(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.set_meeting_action_done(uuid, uuid, boolean) TO authenticated;
