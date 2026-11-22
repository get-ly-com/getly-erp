-- 600: a video meeting can't be scheduled (or moved) to a time that has already passed.
-- Before this, POST /api/video/meetings with date 2020-01-01 saved a "scheduled" meeting that went straight to Past.
CREATE OR REPLACE FUNCTION scheduler.create_meeting(p_tenant uuid, p_data jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  zone TEXT := scheduler.tz(p_tenant);
  start_now BOOLEAN := coalesce((p_data->>'now')::boolean, false);
  label TEXT := btrim(coalesce(p_data->>'title', ''));
  starts TIMESTAMPTZ;
  people UUID[];
  meeting scheduler.meetings;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF start_now AND label = '' THEN
    label := 'Quick meeting';
  END IF;
  IF length(label) = 0 OR length(label) > 200 THEN
    RAISE EXCEPTION 'Enter a title';
  END IF;
  IF length(coalesce(p_data->>'notes', '')) > 2000 THEN
    RAISE EXCEPTION 'The notes are too long';
  END IF;
  starts := CASE WHEN start_now THEN now() ELSE scheduler.local_start(zone, p_data->>'date', p_data->>'time') END;
  IF NOT start_now AND starts < now() - interval '5 minutes' THEN
    RAISE EXCEPTION 'That time has already passed. Choose a later date or time, or use Start now.';
  END IF;
  people := scheduler.meeting_contacts_from(p_tenant, p_data);

  INSERT INTO scheduler.meetings (tenant_id, title, starts_at, duration_minutes, room_url, host_id, notes, created_by)
    VALUES (p_tenant, label, starts,
      scheduler.int_of(coalesce(nullif(p_data->>'duration_minutes', ''), '30'), 5, 720, 'Length must be between 5 and 720 minutes'),
      scheduler.room_url(p_tenant), auth.uid(), nullif(btrim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    RETURNING * INTO meeting;
  INSERT INTO scheduler.meeting_contacts (meeting_id, contact_id, tenant_id) SELECT meeting.id, cid, p_tenant FROM unnest(people) cid;
  INSERT INTO crm.activities (tenant_id, kind, subject, body, contact_id, owner_id)
    SELECT p_tenant, 'meeting', left('Video meeting: ' || label || ' on ' || scheduler.when_text(starts, zone), 300),
      'Join on Jitsi Meet: ' || meeting.room_url, cid, auth.uid()
    FROM unnest(people) cid;
  RETURN scheduler.meeting_json(meeting.id);
END;
$function$;

CREATE OR REPLACE FUNCTION scheduler.update_meeting(p_tenant uuid, p_meeting uuid, p_data jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  m scheduler.meetings;
  label TEXT := btrim(coalesce(p_data->>'title', ''));
  people UUID[];
  starts TIMESTAMPTZ;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO m FROM scheduler.meetings WHERE id = p_meeting AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Meeting not found';
  END IF;
  IF m.host_id IS DISTINCT FROM auth.uid() AND NOT scheduler.is_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only the host, owners and admins can change this meeting';
  END IF;
  IF EXISTS (SELECT 1 FROM scheduler.bookings WHERE meeting_id = m.id) THEN
    RAISE EXCEPTION 'This meeting comes from a booking. Change the booking in Scheduler instead.';
  END IF;
  IF m.status <> 'scheduled' THEN
    RAISE EXCEPTION 'This meeting is cancelled';
  END IF;
  IF length(label) = 0 OR length(label) > 200 THEN
    RAISE EXCEPTION 'Enter a title';
  END IF;
  IF length(coalesce(p_data->>'notes', '')) > 2000 THEN
    RAISE EXCEPTION 'The notes are too long';
  END IF;
  starts := scheduler.local_start(scheduler.tz(p_tenant), p_data->>'date', p_data->>'time');
  -- Keeping the time it already has is fine; moving it into the past is not
  IF starts IS DISTINCT FROM m.starts_at AND starts < now() - interval '5 minutes' THEN
    RAISE EXCEPTION 'That time has already passed. Choose a later date or time.';
  END IF;
  people := scheduler.meeting_contacts_from(p_tenant, p_data);
  UPDATE scheduler.meetings SET
    title = label,
    starts_at = starts,
    duration_minutes = scheduler.int_of(coalesce(nullif(p_data->>'duration_minutes', ''), '30'), 5, 720, 'Length must be between 5 and 720 minutes'),
    notes = nullif(btrim(coalesce(p_data->>'notes', '')), '')
  WHERE id = m.id;
  DELETE FROM scheduler.meeting_contacts WHERE meeting_id = m.id AND contact_id <> ALL (people);
  INSERT INTO scheduler.meeting_contacts (meeting_id, contact_id, tenant_id)
    SELECT m.id, cid, p_tenant FROM unnest(people) cid ON CONFLICT DO NOTHING;
  RETURN scheduler.meeting_json(m.id);
END;
$function$;
