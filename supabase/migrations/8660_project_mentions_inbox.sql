-- 8660: @mentions on task comments, "assigned to you" alerts, and a Projects inbox.
-- Alerts go through the platform bell (crm.notifications), so notification settings, email
-- digests and desktop pop-ups already apply. Category is set to 'projects' so people can
-- mute them with the existing per-category settings.

-- Send one alert to each listed person on the team, never to the sender.
CREATE OR REPLACE FUNCTION projects.notify_people(
  p_tenant uuid, p_users uuid[], p_title text, p_body text, p_link text, p_key text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_count integer;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, category, title, body, link, dedupe_key)
  SELECT p_tenant, u, 'projects', left(p_title, 200), left(coalesce(p_body, ''), 300), p_link, p_key || ':' || u
  FROM unnest(coalesce(p_users, '{}'::uuid[])) AS u
  WHERE u IS DISTINCT FROM auth.uid() AND projects.is_person(p_tenant, u)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION projects.notify_people(uuid, uuid[], text, text, text, text) FROM PUBLIC, anon, authenticated;

-- Comments can now carry the people they @mention. Same name as before plus one optional
-- argument, so the old three-argument version is dropped first.
DROP FUNCTION IF EXISTS projects.add_comment(uuid, uuid, text);
CREATE OR REPLACE FUNCTION projects.add_comment(
  p_tenant uuid, p_task uuid, p_body text, p_mentions uuid[] DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  new_id UUID;
  k projects.tasks;
  v_who text;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('projects.add_comment', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF nullif(btrim(p_body), '') IS NULL THEN RAISE EXCEPTION 'Write a comment first'; END IF;
  IF length(p_body) > 5000 THEN RAISE EXCEPTION 'Keep comments to 5000 characters'; END IF;
  IF coalesce(array_length(p_mentions, 1), 0) > 20 THEN RAISE EXCEPTION 'Mention up to 20 people in one comment'; END IF;
  INSERT INTO projects.task_comments (tenant_id, task_id, author_id, body)
    VALUES (p_tenant, p_task, auth.uid(), btrim(p_body)) RETURNING id INTO new_id;
  IF coalesce(array_length(p_mentions, 1), 0) > 0 THEN
    v_who := coalesce(projects.person_name(p_tenant, auth.uid()), 'Someone');
    PERFORM projects.notify_people(p_tenant, p_mentions,
      v_who || ' mentioned you on "' || k.title || '"', regexp_replace(btrim(p_body), '\s+', ' ', 'g'),
      '/dashboard/projects/' || k.project_id || '?task=' || k.id, 'pm-mention:' || new_id);
  END IF;
  RETURN jsonb_build_object('id', new_id);
END;
$$;
REVOKE ALL ON FUNCTION projects.add_comment(uuid, uuid, text, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.add_comment(uuid, uuid, text, uuid[]) TO authenticated;

-- Tell people when a task is handed to them. Patches save_task just before the write, while the
-- stored row still holds the old assignees. Loud failure if the anchor is gone; safe to re-run.
DO $$
DECLARE
  def text := pg_get_functiondef('projects.save_task(uuid, uuid, jsonb)'::regprocedure);
  anchor text := E'  IF p_id IS NULL THEN\n    INSERT INTO projects.tasks SELECT k.*;';
BEGIN
  IF position('notify_people' IN def) > 0 THEN RETURN; END IF;
  IF position(anchor IN def) = 0 THEN RAISE EXCEPTION '8660: save_task anchor not found'; END IF;
  def := replace(def, anchor,
    E'  IF p_data ? ''assignees'' THEN\n'
    || E'    PERFORM projects.notify_people(p_tenant,\n'
    || E'      ARRAY(SELECT a FROM unnest(k.assignees) a\n'
    || E'        WHERE a <> ALL (coalesce((SELECT t.assignees FROM projects.tasks t WHERE t.id = k.id), ''{}''))),\n'
    || E'      ''Assigned to you: '' || k.title, coalesce(p.name, ''''),\n'
    || E'      ''/dashboard/projects/'' || k.project_id || ''?task='' || k.id,\n'
    || E'      ''pm-assign:'' || k.id || '':'' || to_char(now(), ''YYYYMMDD''));\n'
    || E'  END IF;\n' || anchor);
  EXECUTE def;
END $$;

-- The caller's project alerts, newest first.
CREATE OR REPLACE FUNCTION projects.my_inbox(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object(
    'unread', (SELECT count(*) FROM crm.notifications n
      WHERE n.tenant_id = p_tenant AND n.user_id = auth.uid() AND n.category = 'projects' AND n.read_at IS NULL),
    'items', coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC) FROM (
      SELECT n.id, n.title, n.body, n.link, n.read_at, n.created_at,
        CASE WHEN n.dedupe_key LIKE 'pm-mention:%' THEN 'mention' ELSE 'assigned' END AS kind
      FROM crm.notifications n
      WHERE n.tenant_id = p_tenant AND n.user_id = auth.uid() AND n.category = 'projects'
      ORDER BY n.created_at DESC LIMIT 100) r), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION projects.my_inbox(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.my_inbox(uuid) TO authenticated;
