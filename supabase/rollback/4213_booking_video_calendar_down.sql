-- Undo 4213_booking_video_calendar.sql. Calendar connections, apps, video settings and booking video links are lost
-- (Vault secrets are removed by the delete triggers before the tables go). Events already written to people's
-- calendars stay there.

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'scheduler-calendar-sync';
  END IF;
END $$;

-- booking_json and queue_booking_reminders exactly as they were before 4213
CREATE OR REPLACE FUNCTION scheduler.booking_json(p_booking uuid)
 RETURNS json
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT (json_build_object(
    'id', b.id, 'service_id', b.service_id, 'service_name', v.name, 'staff_id', b.staff_id,
    'staff_name', coalesce(st.display_name, 'Former team member'),
    'starts_at', b.starts_at, 'ends_at', b.ends_at,
    'local_date', to_char(b.starts_at AT TIME ZONE z.zone, 'YYYY-MM-DD'),
    'start_time', to_char(b.starts_at AT TIME ZONE z.zone, 'HH24:MI'),
    'end_time', to_char(b.ends_at AT TIME ZONE z.zone, 'HH24:MI'),
    'status', b.status, 'customer_name', b.customer_name, 'customer_email', b.customer_email,
    'customer_phone', b.customer_phone, 'notes', b.notes, 'location_type', b.location_type,
    'location_detail', b.location_detail, 'contact_id', b.contact_id, 'meeting_id', b.meeting_id,
    'room_url', CASE WHEN b.status = 'booked' THEN m.room_url END, 'source', b.source,
    'cancelled_at', b.cancelled_at, 'cancelled_by_visitor', b.cancelled_by_visitor, 'cancel_reason', b.cancel_reason,
    'created_at', b.created_at,
    'invoice_id', b.invoice_id, 'invoice_number', i.invoice_number, 'invoice_status', i.status,
    'invoice_note', b.invoice_note, 'campaign', b.campaign)::jsonb
  || jsonb_build_object(
    'capacity', v.capacity, 'session_key', b.session_key,
    'seats_taken', CASE WHEN b.session_key IS NOT NULL THEN scheduler.seats_taken(b.session_key, NULL) END,
    'answers', b.answers, 'attendance', b.attendance, 'attendance_at', b.attendance_at,
    'reminded_at', b.reminded_at, 'visitor_moves', b.visitor_moves, 'repeat_group', b.repeat_group,
    'has_started', b.starts_at <= now()))::json
  FROM scheduler.bookings b
  JOIN scheduler.services v ON v.id = b.service_id
  CROSS JOIN LATERAL (SELECT scheduler.tz(b.tenant_id) AS zone) z
  LEFT JOIN scheduler.staff st ON st.tenant_id = b.tenant_id AND st.user_id = b.staff_id
  LEFT JOIN scheduler.meetings m ON m.id = b.meeting_id
  LEFT JOIN accounting.invoices i ON i.id = b.invoice_id
  WHERE b.id = p_booking;
$function$;


CREATE OR REPLACE FUNCTION scheduler.queue_booking_reminders()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE appointments int := 0; recalls int := 0;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN jsonb_build_object('appointments', 0, 'recalls', 0, 'connected', false); END IF;

  WITH due AS (
    SELECT b.id, b.tenant_id, b.customer_name, btrim(b.customer_email) AS email, b.starts_at, b.location_type, b.location_detail,
      sv.name AS service, st.display_name AS staff, tn.name AS org, scheduler.tz(b.tenant_id) AS zone
    FROM scheduler.bookings b
    JOIN scheduler.reminder_settings rs ON rs.tenant_id = b.tenant_id AND rs.appointment_enabled
    JOIN scheduler.services sv ON sv.id = b.service_id
    JOIN public.tenants tn ON tn.id = b.tenant_id
    LEFT JOIN scheduler.staff st ON st.tenant_id = b.tenant_id AND st.user_id = b.staff_id
    WHERE b.status = 'booked' AND b.reminded_at IS NULL
      AND b.starts_at > now() AND b.starts_at <= now() + make_interval(hours => rs.hours_before)
      AND b.customer_email ~* '^\s*[^@\s]+@[^@\s]+\.[^@\s]+\s*$'
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= date_trunc('day', now())) < 500),
  ins AS (
    INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
    SELECT tenant_id, id, 'appointment', email,
      left(format('Reminder: %s on %s', service, to_char(starts_at AT TIME ZONE zone, 'Dy DD Mon "at" HH24:MI')), 200),
      format(E'Dear %s,\n\nThis is a reminder of your %s%s on %s (%s time).%s\n\nIf you need to change or cancel, please reply to this email.\n\n%s',
        customer_name, service, coalesce(' with ' || staff, ''), to_char(starts_at AT TIME ZONE zone, 'FMDay FMDD FMMonth YYYY "at" HH24:MI'), zone,
        CASE location_type WHEN 'phone' THEN E'\nIt is a phone call.'
          WHEN 'video' THEN E'\nIt is a video call; the link is in your booking confirmation.'
          ELSE coalesce(E'\nWhere: ' || nullif(btrim(location_detail), ''), '') END,
        org)
    FROM due ON CONFLICT (booking_id, kind) DO NOTHING RETURNING booking_id)
  UPDATE scheduler.bookings SET reminded_at = now(), reminded_by = NULL WHERE id IN (SELECT booking_id FROM ins);
  GET DIAGNOSTICS appointments = ROW_COUNT;

  WITH due AS (
    SELECT b.id, b.tenant_id, b.customer_name, btrim(b.customer_email) AS email, sv.name AS service, sv.recall_months, tn.name AS org,
      CASE WHEN s.booking_enabled AND s.booking_key IS NOT NULL THEN accounting.app_url() || '/book/' || s.booking_key END AS link
    FROM scheduler.bookings b
    JOIN scheduler.reminder_settings rs ON rs.tenant_id = b.tenant_id AND rs.recall_enabled
    JOIN scheduler.services sv ON sv.id = b.service_id AND sv.recall_months IS NOT NULL
    JOIN public.tenants tn ON tn.id = b.tenant_id
    LEFT JOIN scheduler.settings s ON s.tenant_id = b.tenant_id
    WHERE b.status = 'booked' AND b.attendance = 'attended'
      AND b.starts_at + make_interval(months => sv.recall_months) <= now()
      AND b.starts_at + make_interval(months => sv.recall_months) > now() - interval '30 days'
      AND b.customer_email ~* '^\s*[^@\s]+@[^@\s]+\.[^@\s]+\s*$'
      AND NOT EXISTS (SELECT 1 FROM scheduler.bookings later WHERE later.tenant_id = b.tenant_id AND later.status = 'booked'
        AND later.starts_at > b.starts_at AND lower(btrim(later.customer_email)) = lower(btrim(b.customer_email)))
      AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
      AND (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= date_trunc('day', now())) < 500),
  ins AS (
    INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
    SELECT tenant_id, id, 'recall', email, left(format('Time to book your next %s', service), 200),
      format(E'Dear %s,\n\nIt has been %s since your last %s, so it is time to book the next one.\n\n%s\n\n%s',
        customer_name, CASE WHEN recall_months = 1 THEN 'a month' ELSE recall_months || ' months' END, service,
        coalesce('Book a time that suits you here: ' || link, 'Reply to this email and we will find a time that suits you.'), org)
    FROM due ON CONFLICT (booking_id, kind) DO NOTHING RETURNING 1)
  SELECT count(*) INTO recalls FROM ins;

  RETURN jsonb_build_object('appointments', appointments, 'recalls', recalls, 'connected', true);
END;
$function$;


-- server scopes as before 4213
CREATE OR REPLACE FUNCTION sysadmin.server_scopes(p_service text)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_service
    when 'einvoice'    then array['einvoice.']
    when 'messaging'   then array['marketing.', 'crm.email_reply_srv_']
    when 'automations' then array['planning.morning_srv_', 'planning.report_srv_', 'planning.social_srv_', 'planning.slack_act']
    when 'payments'    then array['public.paylink_', 'public.savecard_', 'public.statement_link_', 'public.feecharge_',
                                  'commerce.', 'accounting.mm_srv_', 'market.connect_', 'spend.issuing_', 'revenue.',
                                  'public.spend_issuing_']
    when 'logistics'   then array['procure.courier_']
    when 'discovery'   then array['discovery.']
    when 'docs'        then array['docs.']
    when 'guard'       then array['public.guard_']
    when 'billing'     then array['public.platform_billing_ingest', 'public.platform_billing_refusal']
  end || array['public.srv_rate_hit'];
$function$;
REVOKE ALL ON FUNCTION sysadmin.server_scopes(text) FROM PUBLIC, anon, authenticated;


UPDATE sysadmin.server_keys SET scopes = array_remove(array_remove(scopes, 'scheduler.cal_srv_'), 'scheduler.booking_srv_') WHERE name = 'automations';

DROP FUNCTION IF EXISTS scheduler.calendar_kick();
DROP FUNCTION IF EXISTS scheduler.video_settings_save(uuid, jsonb);
DROP FUNCTION IF EXISTS scheduler.video_settings_get(uuid);
DROP FUNCTION IF EXISTS scheduler.booking_video_request(uuid, uuid);
DROP FUNCTION IF EXISTS scheduler.booking_srv_sync_failed(text, uuid, text);
DROP FUNCTION IF EXISTS scheduler.booking_srv_set_external(text, uuid, text, text, text);
DROP FUNCTION IF EXISTS scheduler.booking_srv_pending_sync(text, integer, uuid);
DROP FUNCTION IF EXISTS scheduler.cal_srv_save_busy(text, uuid, jsonb, text, text);
DROP FUNCTION IF EXISTS scheduler.cal_srv_put_tokens(text, uuid, jsonb);
DROP FUNCTION IF EXISTS scheduler.cal_srv_zoom_app(text, uuid);
DROP FUNCTION IF EXISTS scheduler.cal_srv_tokens(text, uuid);
DROP FUNCTION IF EXISTS scheduler.cal_srv_due(text, integer, uuid);
DROP FUNCTION IF EXISTS scheduler.cal_srv_oauth_complete(text, uuid, text, text, text, jsonb);
DROP FUNCTION IF EXISTS scheduler.cal_srv_oauth_app(text, uuid, text, text);
DROP FUNCTION IF EXISTS scheduler.cal_oauth_begin(uuid, text);
DROP FUNCTION IF EXISTS scheduler.calendar_sync_now(uuid, uuid);
DROP FUNCTION IF EXISTS scheduler.calendar_disconnect(uuid, uuid);
DROP FUNCTION IF EXISTS scheduler.calendar_connection_set(uuid, uuid, boolean, boolean);
DROP FUNCTION IF EXISTS scheduler.calendar_connections_list(uuid);
DROP FUNCTION IF EXISTS scheduler.calendar_app_remove(uuid, text);
DROP FUNCTION IF EXISTS scheduler.calendar_app_save(uuid, text, text, text, text);
DROP FUNCTION IF EXISTS scheduler.calendar_apps_json(uuid);
DROP FUNCTION IF EXISTS scheduler.calendar_connection_mine(uuid, uuid);
DROP FUNCTION IF EXISTS scheduler.calendar_connection_json(scheduler.calendar_connections);
DROP FUNCTION IF EXISTS scheduler.booking_sync_hash(scheduler.bookings);
DROP FUNCTION IF EXISTS scheduler.video_provider_for(uuid);

DELETE FROM scheduler.calendar_connections;   -- fires drop_calendar_secret (also removes their busy blocks)
DELETE FROM scheduler.calendar_apps;
DELETE FROM scheduler.busy_blocks WHERE connection_id IS NOT NULL;
ALTER TABLE scheduler.busy_blocks DROP CONSTRAINT IF EXISTS busy_blocks_one_source;
DROP INDEX IF EXISTS scheduler.idx_scheduler_busy_blocks_connection;
ALTER TABLE scheduler.busy_blocks DROP COLUMN IF EXISTS connection_id;
ALTER TABLE scheduler.busy_blocks ALTER COLUMN feed_id SET NOT NULL;

ALTER TABLE scheduler.bookings DROP COLUMN IF EXISTS video_url, DROP COLUMN IF EXISTS video_provider, DROP COLUMN IF EXISTS external_event_ids,
  DROP COLUMN IF EXISTS ext_sync_hash, DROP COLUMN IF EXISTS ext_sync_error, DROP COLUMN IF EXISTS ext_sync_attempts;
ALTER TABLE scheduler.services DROP COLUMN IF EXISTS video_provider;

DROP TABLE IF EXISTS scheduler.video_settings;
DROP TABLE IF EXISTS scheduler.calendar_connections;
DROP TABLE IF EXISTS scheduler.calendar_oauth_states;
DROP TABLE IF EXISTS scheduler.calendar_apps;
DROP FUNCTION IF EXISTS scheduler.drop_calendar_secret();
