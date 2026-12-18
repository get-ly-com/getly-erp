-- Team chat: thread reply alerts and reminder delivery.
--
-- 1. discuss.alert now also tells the people in a thread (who started it and who replied)
--    when someone replies. One alert per thread until they read it, so a busy thread
--    doesn't flood the bell. Mentions and direct messages work as before. Every chat
--    alert now carries category 'messages', and a reply's link opens its thread (&t=).
-- 2. discuss.send_due_reminders() turns saved-message reminders that have come due
--    into bell alerts. Runs every minute. Each reminder time alerts once.

CREATE OR REPLACE FUNCTION discuss.alert(p_channel discuss.channels, p_message discuss.messages, p_users uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_who TEXT := discuss.display_name(p_channel.tenant_id, auth.uid());
  v_text TEXT := discuss.plain_text(p_channel.tenant_id, p_message.body);
  v_link TEXT := '/saas/discuss?c=' || p_channel.id || '&m=' || coalesce(p_message.parent_id, p_message.id)
    || CASE WHEN p_message.parent_id IS NOT NULL THEN '&t=' || p_message.parent_id ELSE '' END;
  v_where TEXT := CASE WHEN p_channel.kind = 'channel' THEN ' in #' || p_channel.name ELSE '' END;
BEGIN
  IF v_text = '' AND jsonb_array_length(p_message.attachments) > 0 THEN
    v_text := 'Shared a file';
  END IF;

  -- Mentions
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    SELECT p_channel.tenant_id, u,
      v_who || ' mentioned you' || v_where,
      v_text, v_link, 'discuss:m:' || p_message.id || ':' || u, 'messages'
    FROM unnest(p_users) AS u
    WHERE NOT discuss.in_dnd(p_channel.tenant_id, u)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;

  -- Thread replies: whoever started the thread and whoever replied in it.
  -- Skipped while they still have an unread alert for this thread.
  IF p_message.parent_id IS NOT NULL THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      SELECT p_channel.tenant_id, f.user_id,
        v_who || ' replied to a thread' || v_where,
        v_text, v_link, 'discuss:t:' || p_message.parent_id || ':' || p_message.id || ':' || f.user_id, 'messages'
      FROM (
        SELECT user_id FROM discuss.messages WHERE id = p_message.parent_id
        UNION
        SELECT user_id FROM discuss.messages WHERE parent_id = p_message.parent_id AND deleted_at IS NULL
      ) f
      JOIN discuss.members m ON m.channel_id = p_channel.id AND m.user_id = f.user_id
      JOIN public.tenant_members tm ON tm.tenant_id = p_channel.tenant_id AND tm.user_id = f.user_id
      WHERE f.user_id IS DISTINCT FROM auth.uid()
        AND f.user_id IS DISTINCT FROM p_message.user_id
        AND NOT (f.user_id = ANY (p_users))
        AND NOT m.muted
        AND NOT discuss.in_dnd(p_channel.tenant_id, f.user_id)
        AND NOT EXISTS (
          SELECT 1 FROM crm.notifications n
          WHERE n.tenant_id = p_channel.tenant_id AND n.user_id = f.user_id AND n.read_at IS NULL
            AND n.dedupe_key LIKE 'discuss:t:' || p_message.parent_id || ':%')
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    RETURN;
  END IF;

  -- Direct and group messages: one alert per unread run, so a burst of messages doesn't flood the bell
  IF p_channel.kind <> 'channel' THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      SELECT p_channel.tenant_id, m.user_id,
        CASE WHEN p_channel.kind = 'dm' THEN 'New message from ' || v_who ELSE v_who || ' wrote in your group' END,
        v_text, v_link, 'discuss:dm:' || p_channel.id || ':' || m.last_read_id, 'messages'
      FROM discuss.members m
      JOIN public.tenant_members tm ON tm.tenant_id = m.tenant_id AND tm.user_id = m.user_id
      WHERE m.channel_id = p_channel.id AND m.user_id <> auth.uid() AND NOT m.muted
        AND NOT (m.user_id = ANY (p_users)) AND NOT discuss.in_dnd(p_channel.tenant_id, m.user_id)
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
END;
$function$;

-- Reminders the user set on saved messages. Runs from cron with no signed-in user.
-- Only reminders due in the last 2 days, so a long outage doesn't send a pile of stale ones.
CREATE OR REPLACE FUNCTION discuss.send_due_reminders()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_count INTEGER;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    SELECT s.tenant_id, s.user_id,
      'Reminder: ' || discuss.display_name(s.tenant_id, msg.user_id) || '''s message'
        || CASE WHEN c.kind = 'channel' THEN ' in #' || c.name ELSE '' END,
      left(coalesce(nullif(discuss.plain_text(s.tenant_id, msg.body), ''), 'Shared a file'), 300),
      '/saas/discuss?c=' || s.channel_id || '&m=' || coalesce(msg.parent_id, msg.id)
        || CASE WHEN msg.parent_id IS NOT NULL THEN '&t=' || msg.parent_id ELSE '' END,
      'discuss:r:' || s.message_id || ':' || floor(extract(epoch FROM s.remind_at))::bigint,
      'messages'
    FROM discuss.saved s
    JOIN discuss.messages msg ON msg.id = s.message_id AND msg.deleted_at IS NULL
    JOIN discuss.channels c ON c.id = s.channel_id
    JOIN discuss.members m ON m.channel_id = s.channel_id AND m.user_id = s.user_id
    JOIN public.tenant_members tm ON tm.tenant_id = s.tenant_id AND tm.user_id = s.user_id
    WHERE s.remind_at <= now() AND s.remind_at > now() - interval '2 days' AND s.done_at IS NULL
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$;

REVOKE ALL ON FUNCTION discuss.send_due_reminders() FROM PUBLIC, anon, authenticated;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'discuss-reminders';
SELECT cron.schedule('discuss-reminders', '* * * * *', 'SELECT discuss.send_due_reminders()');
