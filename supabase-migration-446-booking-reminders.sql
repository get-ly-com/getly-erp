-- 446: Automatic booking reminder emails, through the same Resend connection as invoice reminders (062) and
-- permit reminders (326).
-- 1. Appointment reminders: when switched on, every booked, upcoming booking with an email gets one email
--    hours_before its start (default 24). It marks the booking reminded, so Follow-up shows it as done.
--    A booking someone already ticked as reminded by hand is skipped.
-- 2. Recall reminders: a service can say "recall after N months" (dental check-ups, pet vaccinations). N months after
--    a booking marked attended, the customer gets one "time to book your next visit" email with the booking page link
--    when the booking page is on. Skipped when they already have a later booking. Only recalls that fell due in the
--    last 30 days are sent, so switching it on does not email years of past customers.
-- Queued every 15 minutes, sent every 5. Each booking gets each kind of email once. Demo companies are skipped.

ALTER TABLE scheduler.services ADD COLUMN IF NOT EXISTS recall_months int CHECK (recall_months BETWEEN 1 AND 60);

CREATE TABLE IF NOT EXISTS scheduler.reminder_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  appointment_enabled boolean NOT NULL DEFAULT false,
  hours_before int NOT NULL DEFAULT 24 CHECK (hours_before BETWEEN 1 AND 168),
  recall_enabled boolean NOT NULL DEFAULT false,
  reply_to text CHECK (reply_to IS NULL OR reply_to ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.reminder_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  booking_id uuid NOT NULL REFERENCES scheduler.bookings(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('appointment', 'recall')),
  to_address text NOT NULL,
  subject text NOT NULL,
  body text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed')),
  request_id bigint,
  error text,
  attempts int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz,
  UNIQUE (booking_id, kind)
);
CREATE INDEX IF NOT EXISTS idx_sched_reminder_emails_tenant ON scheduler.reminder_emails (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sched_reminder_emails_status ON scheduler.reminder_emails (status) WHERE status IN ('queued', 'sending');

ALTER TABLE scheduler.reminder_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.reminder_emails ENABLE ROW LEVEL SECURITY;

-- Queue --------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION scheduler.queue_booking_reminders()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
        CASE location_type WHEN 'phone' THEN E'\nIt is a phone call.' WHEN 'video' THEN E'\nIt is a video call; the link is in your booking confirmation.'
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
$$;

-- Send ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION scheduler.send_booking_reminders()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; api_key text; sender text; sent int := 0; request bigint;
BEGIN
  FOR r IN SELECT g.id, g.sent_at, h.status_code, h.content, h.error_msg, h.timed_out
    FROM scheduler.reminder_emails g LEFT JOIN net._http_response h ON h.id = g.request_id WHERE g.status = 'sending' LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN UPDATE scheduler.reminder_emails SET status = 'sent', error = NULL WHERE id = r.id;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE scheduler.reminder_emails SET status = 'failed', error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer'), 300) WHERE id = r.id;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN UPDATE scheduler.reminder_emails SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN RETURN jsonb_build_object('sent', 0, 'connected', false); END IF;
  FOR r IN SELECT g.*, t.name AS org, s.reply_to FROM scheduler.reminder_emails g JOIN public.tenants t ON t.id = g.tenant_id
      LEFT JOIN scheduler.reminder_settings s ON s.tenant_id = g.tenant_id WHERE g.status = 'queued' ORDER BY g.created_at LIMIT 50 LOOP
    request := net.http_post(url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object('from', '"' || replace(left(r.org, 80), '"', '') || '" <' || sender || '>', 'to', jsonb_build_array(r.to_address),
        'subject', r.subject, 'text', r.body, 'reply_to', r.reply_to)),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
    UPDATE scheduler.reminder_emails SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', sent, 'connected', true);
END;
$$;

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('scheduler-reminders-queue', 'scheduler-reminders-send');
  PERFORM cron.schedule('scheduler-reminders-queue', '*/15 * * * *', 'SELECT scheduler.queue_booking_reminders()');
  PERFORM cron.schedule('scheduler-reminders-send', '*/5 * * * *', 'SELECT scheduler.send_booking_reminders()');
END $$;

-- Page RPCs ----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION scheduler.reminder_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s scheduler.reminder_settings;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM scheduler.reminder_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'appointment_enabled', coalesce(s.appointment_enabled, false),
    'hours_before', coalesce(s.hours_before, 24),
    'recall_enabled', coalesce(s.recall_enabled, false),
    'reply_to', s.reply_to,
    'can_manage', scheduler.is_manager(p_tenant),
    'email_connected', accounting.email_connected(),
    'booking_page', EXISTS (SELECT 1 FROM scheduler.settings WHERE tenant_id = p_tenant AND booking_enabled AND booking_key IS NOT NULL),
    'recall', coalesce((SELECT jsonb_object_agg(id, recall_months) FROM scheduler.services WHERE tenant_id = p_tenant AND recall_months IS NOT NULL), '{}'::jsonb),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('id', g.id, 'kind', g.kind, 'to', g.to_address, 'subject', g.subject, 'status', g.status,
        'error', g.error, 'created_at', g.created_at, 'sent_at', g.sent_at, 'customer_name', b.customer_name, 'starts_at', b.starts_at) ORDER BY g.created_at DESC)
      FROM (SELECT * FROM scheduler.reminder_emails WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) g
      JOIN scheduler.bookings b ON b.id = g.booking_id), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.reminder_settings_save(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE hours int; reply text := nullif(btrim(coalesce(p_data->>'reply_to', '')), '');
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(p_data->>'hours_before', '') !~ '^\d{1,3}$' OR (p_data->>'hours_before')::int NOT BETWEEN 1 AND 168 THEN
    RAISE EXCEPTION 'Send the reminder between 1 and 168 hours before';
  END IF;
  hours := (p_data->>'hours_before')::int;
  IF reply IS NOT NULL AND reply !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid reply-to email'; END IF;
  INSERT INTO scheduler.reminder_settings (tenant_id, appointment_enabled, hours_before, recall_enabled, reply_to, updated_by, updated_at)
  VALUES (p_tenant, coalesce((p_data->>'appointment_enabled')::boolean, false), hours, coalesce((p_data->>'recall_enabled')::boolean, false), reply, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET appointment_enabled = EXCLUDED.appointment_enabled, hours_before = EXCLUDED.hours_before,
    recall_enabled = EXCLUDED.recall_enabled, reply_to = EXCLUDED.reply_to, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN scheduler.reminder_overview(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.service_recall_save(p_tenant uuid, p_service uuid, p_months int)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_months IS NOT NULL AND p_months NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Recall after 1 to 60 months, or leave it empty'; END IF;
  UPDATE scheduler.services SET recall_months = p_months, updated_at = now() WHERE id = p_service AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Service not found'; END IF;
  RETURN jsonb_build_object('id', p_service, 'recall_months', p_months);
END;
$$;

REVOKE ALL ON FUNCTION scheduler.queue_booking_reminders(), scheduler.send_booking_reminders() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.reminder_overview(uuid), scheduler.reminder_settings_save(uuid, jsonb), scheduler.service_recall_save(uuid, uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.reminder_overview(uuid), scheduler.reminder_settings_save(uuid, jsonb), scheduler.service_recall_save(uuid, uuid, int) TO authenticated;
