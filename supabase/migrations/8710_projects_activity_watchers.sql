-- 8710: ClickUp-parity wave 1 (C + D): task activity, watchers, reminders, comment extras,
-- task templates, "since you last looked". New objects and triggers only; no live function is rewritten.

-- ===== Activity ======================================================================
CREATE TABLE IF NOT EXISTS projects.task_activity (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  project_id uuid NOT NULL,
  task_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  actor_id uuid,
  kind text NOT NULL,          -- created, title, stage, due_date, priority, assignees, description, comment
  old_value text,
  new_value text,
  created_at timestamp without time zone NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS task_activity_task_idx ON projects.task_activity (task_id, created_at DESC);
CREATE INDEX IF NOT EXISTS task_activity_project_idx ON projects.task_activity (project_id, created_at DESC);

CREATE TABLE IF NOT EXISTS projects.task_watchers (
  task_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  tenant_id uuid NOT NULL,
  created_at timestamp without time zone NOT NULL DEFAULT now(),
  PRIMARY KEY (task_id, user_id)
);

CREATE TABLE IF NOT EXISTS projects.task_reminders (
  task_id uuid NOT NULL REFERENCES projects.tasks(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  tenant_id uuid NOT NULL,
  days_before integer CHECK (days_before BETWEEN 0 AND 30),   -- remind N days before the due date, or
  remind_at timestamp with time zone,                          -- at one fixed time
  sent_key text,
  created_at timestamp without time zone NOT NULL DEFAULT now(),
  PRIMARY KEY (task_id, user_id),
  CHECK ((days_before IS NULL) <> (remind_at IS NULL))
);

CREATE TABLE IF NOT EXISTS projects.comment_reactions (
  comment_id uuid NOT NULL REFERENCES projects.task_comments(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  tenant_id uuid NOT NULL,
  emoji text NOT NULL CHECK (emoji IN ('👍','❤️','🎉','😄','👀','🙏')),
  PRIMARY KEY (comment_id, user_id, emoji)
);

ALTER TABLE projects.task_comments
  ADD COLUMN IF NOT EXISTS parent_comment_id uuid REFERENCES projects.task_comments(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS edited_at timestamp without time zone,
  ADD COLUMN IF NOT EXISTS assigned_to uuid,
  ADD COLUMN IF NOT EXISTS resolved_at timestamp without time zone,
  ADD COLUMN IF NOT EXISTS resolved_by uuid;

CREATE TABLE IF NOT EXISTS projects.task_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  data jsonb NOT NULL,
  created_by uuid,
  created_at timestamp without time zone NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.project_seen (
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  seen_at timestamp without time zone NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, user_id)
);

ALTER TABLE projects.task_activity ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.task_watchers ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.task_reminders ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.comment_reactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.task_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.project_seen ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.task_activity, projects.task_watchers, projects.task_reminders,
  projects.comment_reactions, projects.task_templates, projects.project_seen FROM anon, authenticated;

-- ===== Watching: who is told about a task ==============================================
CREATE OR REPLACE FUNCTION projects.watch_add(p_tenant uuid, p_task uuid, p_users uuid[])
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $f$
  INSERT INTO projects.task_watchers (task_id, user_id, tenant_id)
  SELECT p_task, u, p_tenant FROM unnest(coalesce(p_users, '{}')) u WHERE u IS NOT NULL AND projects.is_person(p_tenant, u)
  ON CONFLICT DO NOTHING;
$f$;

CREATE OR REPLACE FUNCTION projects.watchers_of(p_task uuid)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
  SELECT coalesce(array_agg(user_id), '{}') FROM projects.task_watchers WHERE task_id = p_task;
$f$;

-- Records what changed on a task, and tells the people watching it
CREATE OR REPLACE FUNCTION projects.task_changed() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE
  v_actor uuid := auth.uid(); v_who text; v_link text;
  v_old text; v_new text; v_added uuid[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'created', NEW.title);
    PERFORM projects.watch_add(NEW.tenant_id, NEW.id, ARRAY[coalesce(v_actor, NEW.created_by)] || NEW.assignees);
    RETURN NEW;
  END IF;
  v_who := coalesce(projects.person_name(NEW.tenant_id, v_actor), 'Someone');
  v_link := '/dashboard/projects/' || NEW.project_id || '?task=' || NEW.id;

  IF NEW.title IS DISTINCT FROM OLD.title THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, old_value, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'title', OLD.title, NEW.title);
  END IF;
  IF NEW.stage_id IS DISTINCT FROM OLD.stage_id THEN
    SELECT name INTO v_old FROM projects.stages WHERE id = OLD.stage_id;
    SELECT name INTO v_new FROM projects.stages WHERE id = NEW.stage_id;
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, old_value, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'stage', v_old, v_new);
    PERFORM projects.notify_people(NEW.tenant_id, projects.watchers_of(NEW.id),
      v_who || ' moved "' || NEW.title || '" to ' || coalesce(v_new, 'another stage'), 'It was in ' || coalesce(v_old, 'another stage'),
      v_link, 'pm-w-stage:' || NEW.id || ':' || NEW.stage_id);
  END IF;
  IF NEW.due_date IS DISTINCT FROM OLD.due_date THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, old_value, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'due_date', OLD.due_date::text, NEW.due_date::text);
    PERFORM projects.notify_people(NEW.tenant_id, projects.watchers_of(NEW.id),
      v_who || ' changed the due date of "' || NEW.title || '"', 'Now: ' || coalesce(NEW.due_date::text, 'no date'),
      v_link, 'pm-w-due:' || NEW.id || ':' || coalesce(NEW.due_date::text, 'none'));
  END IF;
  IF NEW.priority IS DISTINCT FROM OLD.priority THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, old_value, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'priority', OLD.priority, NEW.priority);
  END IF;
  IF NEW.assignees IS DISTINCT FROM OLD.assignees THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, old_value, new_value)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'assignees',
        (SELECT string_agg(coalesce(projects.person_name(NEW.tenant_id, a), 'Someone'), ', ') FROM unnest(OLD.assignees) a),
        (SELECT string_agg(coalesce(projects.person_name(NEW.tenant_id, a), 'Someone'), ', ') FROM unnest(NEW.assignees) a));
    v_added := ARRAY(SELECT a FROM unnest(NEW.assignees) a WHERE a <> ALL (OLD.assignees));
    PERFORM projects.watch_add(NEW.tenant_id, NEW.id, v_added);
    PERFORM projects.notify_people(NEW.tenant_id, projects.watchers_of(NEW.id),
      v_who || ' changed who is on "' || NEW.title || '"', NULL, v_link,
      'pm-w-who:' || NEW.id || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
  END IF;
  IF NEW.description IS DISTINCT FROM OLD.description THEN
    INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind)
      VALUES (NEW.tenant_id, NEW.project_id, NEW.id, v_actor, 'description');
  END IF;
  RETURN NEW;
END $f$;

DROP TRIGGER IF EXISTS task_changed_ins ON projects.tasks;
CREATE TRIGGER task_changed_ins AFTER INSERT ON projects.tasks FOR EACH ROW EXECUTE FUNCTION projects.task_changed();
DROP TRIGGER IF EXISTS task_changed_upd ON projects.tasks;
CREATE TRIGGER task_changed_upd AFTER UPDATE ON projects.tasks FOR EACH ROW EXECUTE FUNCTION projects.task_changed();

-- Comments: record them, watch the thread, tell the other watchers
CREATE OR REPLACE FUNCTION projects.comment_added() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks;
BEGIN
  SELECT * INTO k FROM projects.tasks WHERE id = NEW.task_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  INSERT INTO projects.task_activity (tenant_id, project_id, task_id, actor_id, kind, new_value)
    VALUES (NEW.tenant_id, k.project_id, k.id, NEW.author_id, 'comment', left(NEW.body, 200));
  PERFORM projects.watch_add(NEW.tenant_id, k.id, ARRAY[NEW.author_id]);
  PERFORM projects.notify_people(NEW.tenant_id, projects.watchers_of(k.id),
    coalesce(projects.person_name(NEW.tenant_id, NEW.author_id), 'Someone') || ' commented on "' || k.title || '"',
    regexp_replace(btrim(NEW.body), '\s+', ' ', 'g'), '/dashboard/projects/' || k.project_id || '?task=' || k.id,
    'pm-w-comment:' || NEW.id);
  RETURN NEW;
END $f$;
DROP TRIGGER IF EXISTS comment_added_ins ON projects.task_comments;
CREATE TRIGGER comment_added_ins AFTER INSERT ON projects.task_comments FOR EACH ROW EXECUTE FUNCTION projects.comment_added();

-- Start watching everything that already has a creator or an assignee
INSERT INTO projects.task_watchers (task_id, user_id, tenant_id)
SELECT t.id, u, t.tenant_id FROM projects.tasks t, LATERAL unnest(ARRAY[t.created_by] || t.assignees) u
WHERE u IS NOT NULL ON CONFLICT DO NOTHING;

-- ===== Reading: everything the task drawer needs beyond task_detail =====================
CREATE OR REPLACE FUNCTION projects.activity_text(p_tenant uuid, a projects.task_activity)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
  SELECT coalesce(projects.person_name(p_tenant, a.actor_id), 'Someone') || ' ' || CASE a.kind
    WHEN 'created' THEN 'created this task'
    WHEN 'title' THEN 'renamed this to "' || coalesce(a.new_value, '') || '"'
    WHEN 'stage' THEN 'moved this to ' || coalesce(a.new_value, 'another stage')
    WHEN 'due_date' THEN CASE WHEN a.new_value IS NULL THEN 'cleared the due date' ELSE 'set the due date to ' || a.new_value END
    WHEN 'priority' THEN 'changed the priority to ' || coalesce(a.new_value, 'normal')
    WHEN 'assignees' THEN CASE WHEN coalesce(a.new_value, '') = '' THEN 'removed everyone from this task' ELSE 'set the people on this task to ' || a.new_value END
    WHEN 'description' THEN 'edited the description'
    WHEN 'comment' THEN 'commented: ' || coalesce(a.new_value, '')
    ELSE 'changed this task' END;
$f$;

CREATE OR REPLACE FUNCTION projects.task_extras(p_tenant uuid, p_task uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  RETURN jsonb_build_object(
    'activity', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'text', projects.activity_text(p_tenant, a), 'kind', a.kind, 'at', a.created_at) ORDER BY a.created_at DESC)
       FROM (SELECT * FROM projects.task_activity WHERE task_id = k.id ORDER BY created_at DESC LIMIT 60) a), '[]'::jsonb),
    'watchers', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', w.user_id, 'name', projects.person_name(p_tenant, w.user_id)))
       FROM projects.task_watchers w WHERE w.task_id = k.id), '[]'::jsonb),
    'i_watch', EXISTS (SELECT 1 FROM projects.task_watchers WHERE task_id = k.id AND user_id = auth.uid()),
    'reminder', (SELECT jsonb_build_object('days_before', r.days_before, 'remind_at', r.remind_at) FROM projects.task_reminders r WHERE r.task_id = k.id AND r.user_id = auth.uid()),
    'comments', coalesce((SELECT jsonb_object_agg(c.id, jsonb_build_object(
        'parent_id', c.parent_comment_id, 'edited', c.edited_at IS NOT NULL, 'assigned_to', c.assigned_to,
        'assigned_name', projects.person_name(p_tenant, c.assigned_to), 'resolved', c.resolved_at IS NOT NULL,
        'reactions', coalesce((SELECT jsonb_object_agg(e, n) FROM (SELECT emoji e, count(*) n FROM projects.comment_reactions r WHERE r.comment_id = c.id GROUP BY emoji) q), '{}'::jsonb),
        'my_reactions', coalesce((SELECT jsonb_agg(emoji) FROM projects.comment_reactions r WHERE r.comment_id = c.id AND r.user_id = auth.uid()), '[]'::jsonb)))
      FROM projects.task_comments c WHERE c.task_id = k.id), '{}'::jsonb));
END $f$;

CREATE OR REPLACE FUNCTION projects.project_activity(p_tenant uuid, p_project uuid, p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'task_id', a.task_id, 'task_title', t.title,
      'text', projects.activity_text(p_tenant, a), 'at', a.created_at) ORDER BY a.created_at DESC)
    FROM (SELECT * FROM projects.task_activity WHERE project_id = p_project AND tenant_id = p_tenant
          ORDER BY created_at DESC LIMIT least(greatest(coalesce(p_limit, 50), 1), 200)) a
    JOIN projects.tasks t ON t.id = a.task_id), '[]'::jsonb);
END $f$;

-- "Since you last looked": changes on tasks I watch since I last opened this project
CREATE OR REPLACE FUNCTION projects.project_since(p_tenant uuid, p_project uuid, p_mark boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE v_seen timestamp; v_items jsonb;
BEGIN
  PERFORM projects.require_member(p_tenant);
  PERFORM projects.get_project(p_tenant, p_project);
  SELECT seen_at INTO v_seen FROM projects.project_seen WHERE project_id = p_project AND user_id = auth.uid();
  SELECT coalesce(jsonb_agg(jsonb_build_object('task_id', x.task_id, 'task_title', t.title, 'text', projects.activity_text(p_tenant, x), 'at', x.created_at) ORDER BY x.created_at DESC), '[]'::jsonb)
    INTO v_items
    FROM (SELECT a.* FROM projects.task_activity a
          WHERE v_seen IS NOT NULL AND a.project_id = p_project AND a.created_at > v_seen AND a.actor_id IS DISTINCT FROM auth.uid()
            AND EXISTS (SELECT 1 FROM projects.task_watchers w WHERE w.task_id = a.task_id AND w.user_id = auth.uid())
          ORDER BY a.created_at DESC LIMIT 30) x JOIN projects.tasks t ON t.id = x.task_id;
  IF p_mark THEN
    INSERT INTO projects.project_seen (project_id, user_id, seen_at) VALUES (p_project, auth.uid(), now())
      ON CONFLICT (project_id, user_id) DO UPDATE SET seen_at = now();
  END IF;
  RETURN jsonb_build_object('since', v_seen, 'items', v_items);
END $f$;

-- ===== Watch, remind ====================================================================
CREATE OR REPLACE FUNCTION projects.task_watch(p_tenant uuid, p_task uuid, p_on boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF coalesce(p_on, true) THEN PERFORM projects.watch_add(p_tenant, p_task, ARRAY[auth.uid()]);
  ELSE DELETE FROM projects.task_watchers WHERE task_id = p_task AND user_id = auth.uid(); END IF;
  RETURN jsonb_build_object('watching', coalesce(p_on, true));
END $f$;

-- Either N days before the due date (p_days) or one fixed time (p_at); both empty clears it
CREATE OR REPLACE FUNCTION projects.task_reminder_set(p_tenant uuid, p_task uuid, p_days integer, p_at timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF p_days IS NULL AND p_at IS NULL THEN
    DELETE FROM projects.task_reminders WHERE task_id = p_task AND user_id = auth.uid();
    RETURN jsonb_build_object('success', true);
  END IF;
  IF p_days IS NOT NULL AND p_at IS NOT NULL THEN RAISE EXCEPTION 'Choose either days before or a time, not both'; END IF;
  IF p_days IS NOT NULL THEN
    IF p_days NOT BETWEEN 0 AND 30 THEN RAISE EXCEPTION 'Choose 0 to 30 days before'; END IF;
    IF k.due_date IS NULL THEN RAISE EXCEPTION 'Give the task a due date first'; END IF;
  ELSIF p_at <= now() OR p_at > now() + interval '2 years' THEN
    RAISE EXCEPTION 'Choose a time in the future';
  END IF;
  INSERT INTO projects.task_reminders (task_id, user_id, tenant_id, days_before, remind_at)
    VALUES (p_task, auth.uid(), p_tenant, p_days, p_at)
    ON CONFLICT (task_id, user_id) DO UPDATE SET days_before = EXCLUDED.days_before, remind_at = EXCLUDED.remind_at, sent_key = NULL;
  RETURN jsonb_build_object('success', true);
END $f$;

-- Sends the reminders that are due (run every 15 minutes by pg_cron). "Before due" ones go out at 08:00 UTC.
CREATE OR REPLACE FUNCTION projects.reminders_run() RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE rec record; v_n int := 0; v_key text;
BEGIN
  FOR rec IN
    SELECT q.*, t.title, t.project_id, t.due_date, s.is_done FROM projects.task_reminders q
      JOIN projects.tasks t ON t.id = q.task_id JOIN projects.stages s ON s.id = t.stage_id
     WHERE NOT s.is_done AND (
       (q.remind_at IS NOT NULL AND q.remind_at <= now() AND q.sent_key IS NULL)
       OR (q.days_before IS NOT NULL AND t.due_date IS NOT NULL
           AND (t.due_date - q.days_before)::timestamp + interval '8 hours' <= (now() AT TIME ZONE 'UTC')
           AND q.sent_key IS DISTINCT FROM t.due_date::text))
  LOOP
    v_key := CASE WHEN rec.remind_at IS NOT NULL THEN 'at' ELSE rec.due_date::text END;
    INSERT INTO crm.notifications (tenant_id, user_id, category, title, body, link, dedupe_key)
      VALUES (rec.tenant_id, rec.user_id, 'projects', left('Reminder: ' || rec.title, 200),
        CASE WHEN rec.due_date IS NULL THEN 'Your reminder' ELSE 'Due ' || rec.due_date::text END,
        '/dashboard/projects/' || rec.project_id || '?task=' || rec.task_id, 'pm-remind:' || rec.task_id || ':' || v_key || ':' || rec.user_id)
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    UPDATE projects.task_reminders SET sent_key = v_key WHERE task_id = rec.task_id AND user_id = rec.user_id;
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $f$;

-- ===== Comment extras ===================================================================
CREATE OR REPLACE FUNCTION projects.comment_reply(p_tenant uuid, p_parent uuid, p_body text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE c projects.task_comments; v_id uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO c FROM projects.task_comments WHERE id = p_parent AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Comment not found'; END IF;
  IF c.parent_comment_id IS NOT NULL THEN RAISE EXCEPTION 'Reply to the first comment in the thread'; END IF;
  IF nullif(btrim(p_body), '') IS NULL THEN RAISE EXCEPTION 'Write a reply first'; END IF;
  IF length(p_body) > 5000 THEN RAISE EXCEPTION 'Keep comments to 5000 characters'; END IF;
  INSERT INTO projects.task_comments (tenant_id, task_id, author_id, body, parent_comment_id)
    VALUES (p_tenant, c.task_id, auth.uid(), btrim(p_body), c.id) RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END $f$;

CREATE OR REPLACE FUNCTION projects.comment_edit(p_tenant uuid, p_comment uuid, p_body text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF nullif(btrim(p_body), '') IS NULL THEN RAISE EXCEPTION 'Write a comment first'; END IF;
  IF length(p_body) > 5000 THEN RAISE EXCEPTION 'Keep comments to 5000 characters'; END IF;
  UPDATE projects.task_comments SET body = btrim(p_body), edited_at = now()
    WHERE id = p_comment AND tenant_id = p_tenant AND author_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'You can only edit your own comments'; END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

CREATE OR REPLACE FUNCTION projects.comment_react(p_tenant uuid, p_comment uuid, p_emoji text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_emoji IS NULL OR p_emoji NOT IN ('👍','❤️','🎉','😄','👀','🙏') THEN RAISE EXCEPTION 'Choose one of the six reactions'; END IF;
  IF NOT EXISTS (SELECT 1 FROM projects.task_comments WHERE id = p_comment AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Comment not found'; END IF;
  DELETE FROM projects.comment_reactions WHERE comment_id = p_comment AND user_id = auth.uid() AND emoji = p_emoji;
  IF NOT FOUND THEN
    INSERT INTO projects.comment_reactions (comment_id, user_id, tenant_id, emoji) VALUES (p_comment, auth.uid(), p_tenant, p_emoji);
  END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

-- Give a comment to someone to act on (null clears it); resolve or reopen it
CREATE OR REPLACE FUNCTION projects.comment_assign(p_tenant uuid, p_comment uuid, p_user uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE c projects.task_comments; k projects.tasks;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO c FROM projects.task_comments WHERE id = p_comment AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Comment not found'; END IF;
  IF p_user IS NOT NULL AND NOT projects.is_person(p_tenant, p_user) THEN RAISE EXCEPTION 'Choose a person from your team'; END IF;
  UPDATE projects.task_comments SET assigned_to = p_user, resolved_at = NULL, resolved_by = NULL WHERE id = c.id;
  IF p_user IS NOT NULL THEN
    SELECT * INTO k FROM projects.tasks WHERE id = c.task_id;
    PERFORM projects.watch_add(p_tenant, k.id, ARRAY[p_user]);
    PERFORM projects.notify_people(p_tenant, ARRAY[p_user],
      coalesce(projects.person_name(p_tenant, auth.uid()), 'Someone') || ' gave you a comment to act on', left(c.body, 200),
      '/dashboard/projects/' || k.project_id || '?task=' || k.id, 'pm-c-assign:' || c.id || ':' || p_user);
  END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

CREATE OR REPLACE FUNCTION projects.comment_resolve(p_tenant uuid, p_comment uuid, p_resolved boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.task_comments SET resolved_at = CASE WHEN coalesce(p_resolved, true) THEN now() END,
    resolved_by = CASE WHEN coalesce(p_resolved, true) THEN auth.uid() END
    WHERE id = p_comment AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Comment not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

-- ===== Task templates ===================================================================
CREATE OR REPLACE FUNCTION projects.task_template_save(p_tenant uuid, p_task uuid, p_name text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE k projects.tasks; v_id uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF nullif(btrim(p_name), '') IS NULL OR length(btrim(p_name)) > 80 THEN RAISE EXCEPTION 'Name the template with up to 80 characters'; END IF;
  IF (SELECT count(*) FROM projects.task_templates WHERE tenant_id = p_tenant) >= 200 THEN RAISE EXCEPTION 'You can keep up to 200 task templates'; END IF;
  INSERT INTO projects.task_templates (tenant_id, name, data, created_by)
    VALUES (p_tenant, btrim(p_name), jsonb_build_object('title', k.title, 'description', k.description, 'priority', k.priority,
      'tags', to_jsonb(k.tags), 'estimated_hours', k.estimated_hours,
      'checklist', coalesce((SELECT jsonb_agg(jsonb_build_object('text', x->>'text', 'done', false)) FROM jsonb_array_elements(k.checklist) x), '[]'::jsonb),
      'subtasks', coalesce((SELECT jsonb_agg(jsonb_build_object('title', s.title, 'priority', s.priority,
         'checklist', coalesce((SELECT jsonb_agg(jsonb_build_object('text', x->>'text', 'done', false)) FROM jsonb_array_elements(s.checklist) x), '[]'::jsonb)) ORDER BY s.position)
         FROM projects.tasks s WHERE s.parent_id = k.id), '[]'::jsonb)), auth.uid())
    RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END $f$;

CREATE OR REPLACE FUNCTION projects.task_templates_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'subtasks', jsonb_array_length(t.data->'subtasks'),
    'checklist', jsonb_array_length(t.data->'checklist')) ORDER BY t.name) FROM projects.task_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb);
END $f$;

CREATE OR REPLACE FUNCTION projects.task_template_delete(p_tenant uuid, p_template uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.task_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $f$;

CREATE OR REPLACE FUNCTION projects.task_from_template(p_tenant uuid, p_template uuid, p_project uuid, p_stage uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE d jsonb; v_task jsonb; s jsonb; v_id uuid; v_base jsonb;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT data INTO d FROM projects.task_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF d IS NULL THEN RAISE EXCEPTION 'Template not found'; END IF;
  v_base := jsonb_build_object('project_id', p_project) || CASE WHEN p_stage IS NOT NULL THEN jsonb_build_object('stage_id', p_stage) ELSE '{}'::jsonb END;
  v_task := projects.save_task(p_tenant, NULL, v_base || jsonb_build_object('title', d->'title', 'description', d->'description',
    'priority', d->'priority', 'tags', d->'tags', 'estimated_hours', d->'estimated_hours', 'checklist', d->'checklist'));
  v_id := (v_task->>'id')::uuid;
  FOR s IN SELECT * FROM jsonb_array_elements(d->'subtasks') LOOP
    PERFORM projects.save_task(p_tenant, NULL, v_base || jsonb_build_object('parent_id', v_id, 'title', s->'title',
      'priority', s->'priority', 'checklist', s->'checklist'));
  END LOOP;
  RETURN jsonb_build_object('id', v_id);
END $f$;

DO $g$
DECLARE fn text;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'projects.task_extras(uuid,uuid)', 'projects.project_activity(uuid,uuid,integer)', 'projects.project_since(uuid,uuid,boolean)',
    'projects.task_watch(uuid,uuid,boolean)', 'projects.task_reminder_set(uuid,uuid,integer,timestamptz)',
    'projects.comment_reply(uuid,uuid,text)', 'projects.comment_edit(uuid,uuid,text)', 'projects.comment_react(uuid,uuid,text)',
    'projects.comment_assign(uuid,uuid,uuid)', 'projects.comment_resolve(uuid,uuid,boolean)',
    'projects.task_template_save(uuid,uuid,text)', 'projects.task_templates_list(uuid)', 'projects.task_template_delete(uuid,uuid)',
    'projects.task_from_template(uuid,uuid,uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', fn);
  END LOOP;
  -- Internal helpers and the scheduler are not callable from the app
  FOREACH fn IN ARRAY ARRAY['projects.task_changed()', 'projects.comment_added()', 'projects.watch_add(uuid,uuid,uuid[])',
    'projects.watchers_of(uuid)', 'projects.reminders_run()', 'projects.activity_text(uuid,projects.task_activity)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn);
  END LOOP;
END $g$;

-- Reminders are checked every 15 minutes
DO $c$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'projects-task-reminders') THEN
    PERFORM cron.schedule('projects-task-reminders', '*/15 * * * *', 'SELECT projects.reminders_run()');
  END IF;
END $c$;
