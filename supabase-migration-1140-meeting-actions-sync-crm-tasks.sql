-- 1140: a meeting action item and the CRM task made from it stay in step.
-- Ticking an action done (Meetings -> Action items, or a meeting's Notes and actions) closes its CRM task;
-- unticking reopens it. Closing or reopening the task in CRM does the same to the action item.
-- Each side only writes when the other is actually different, so the two triggers never loop.

CREATE OR REPLACE FUNCTION scheduler.sync_action_to_crm_task()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.activity_id IS NOT NULL THEN
    UPDATE crm.activities
       SET done_at = CASE WHEN NEW.done_at IS NULL THEN NULL ELSE coalesce(done_at, (NEW.done_at AT TIME ZONE 'UTC')) END
     WHERE id = NEW.activity_id AND tenant_id = NEW.tenant_id
       AND (done_at IS NULL) IS DISTINCT FROM (NEW.done_at IS NULL);
  END IF;
  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION crm.sync_task_to_meeting_action()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  UPDATE scheduler.meeting_actions
     SET done_at = CASE WHEN NEW.done_at IS NULL THEN NULL ELSE coalesce(done_at, (NEW.done_at AT TIME ZONE 'UTC')) END
   WHERE activity_id = NEW.id AND tenant_id = NEW.tenant_id
     AND (done_at IS NULL) IS DISTINCT FROM (NEW.done_at IS NULL);
  RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION scheduler.sync_action_to_crm_task() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION crm.sync_task_to_meeting_action() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS sync_crm_task ON scheduler.meeting_actions;
CREATE TRIGGER sync_crm_task AFTER INSERT OR UPDATE OF done_at, activity_id ON scheduler.meeting_actions
  FOR EACH ROW EXECUTE FUNCTION scheduler.sync_action_to_crm_task();

DROP TRIGGER IF EXISTS sync_meeting_action ON crm.activities;
CREATE TRIGGER sync_meeting_action AFTER UPDATE OF done_at ON crm.activities
  FOR EACH ROW WHEN ((OLD.done_at IS NULL) IS DISTINCT FROM (NEW.done_at IS NULL))
  EXECUTE FUNCTION crm.sync_task_to_meeting_action();

-- Bring existing pairs into step: an action already ticked closes its still-open task
UPDATE crm.activities a SET done_at = (m.done_at AT TIME ZONE 'UTC')
  FROM scheduler.meeting_actions m
 WHERE m.activity_id = a.id AND m.tenant_id = a.tenant_id AND m.done_at IS NOT NULL AND a.done_at IS NULL;
