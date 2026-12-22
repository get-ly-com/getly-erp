-- 9100: Booking gaps. Everything here builds on the existing Scheduler (migration 4213 must already be applied).
--   * approval          a service can ask for approval; the time is held while the team decides
--   * customer emails   confirmation, request received, declined, moved, cancelled, review request (reminder_emails)
--   * guests            one booking can bring extra people; group places are counted per person
--   * buffer before     preparation time before a booking
--   * reviews           1 to 5 stars and a comment, left from the customer's own booking link
--   * photos and logo   on the booking page
--   * repeats           daily and monthly as well as weekly
--   * task or lead      from a booking; files on a booking
--   * video link        the Zoom / Meet / Teams link now wins over the built-in room
-- Existing functions are changed by replacing exact pieces of the version that is live, so nothing else in them moves.
-- If a piece isn't found exactly as often as expected the migration stops and nothing is changed.

CREATE OR REPLACE FUNCTION pg_temp.patch_fn(p_fn regprocedure, p_old text, p_new text, p_times int DEFAULT 1)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE def text := pg_get_functiondef(p_fn); found int;
BEGIN
  found := (length(def) - length(replace(def, p_old, ''))) / length(p_old);
  IF found <> p_times THEN RAISE EXCEPTION '9100: expected % of "%" in %, found %', p_times, left(p_old, 80), p_fn, found; END IF;
  EXECUTE replace(def, p_old, p_new);
END $$;

-- ------------------------------------------------------------------ columns
ALTER TABLE scheduler.services
  ADD COLUMN needs_approval boolean NOT NULL DEFAULT false,
  ADD COLUMN buffer_before_minutes integer NOT NULL DEFAULT 0 CHECK (buffer_before_minutes BETWEEN 0 AND 240),
  ADD COLUMN max_guests integer NOT NULL DEFAULT 0 CHECK (max_guests BETWEEN 0 AND 50),
  ADD COLUMN image_url text CHECK (length(image_url) <= 1000 AND image_url ~ '^https://[^\s"''<>]+$');
ALTER TABLE scheduler.staff
  ADD COLUMN photo_url text CHECK (length(photo_url) <= 1000 AND photo_url ~ '^https://[^\s"''<>]+$');
ALTER TABLE scheduler.bookings
  ADD COLUMN approval text CHECK (approval IN ('pending', 'approved', 'declined')),
  ADD COLUMN approval_at timestamptz,
  ADD COLUMN approval_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN guests integer NOT NULL DEFAULT 0 CHECK (guests BETWEEN 0 AND 50),
  ADD COLUMN blocked_from timestamptz,
  ADD COLUMN lead_id uuid REFERENCES crm.leads(id) ON DELETE SET NULL;
CREATE INDEX idx_scheduler_bookings_pending ON scheduler.bookings (tenant_id, starts_at) WHERE approval = 'pending' AND status = 'booked';
CREATE INDEX idx_scheduler_bookings_approval_by ON scheduler.bookings (approval_by) WHERE approval_by IS NOT NULL;
CREATE INDEX idx_scheduler_bookings_lead ON scheduler.bookings (lead_id) WHERE lead_id IS NOT NULL;
ALTER TABLE scheduler.reminder_settings
  ADD COLUMN confirm_enabled boolean NOT NULL DEFAULT true,
  ADD COLUMN review_enabled boolean NOT NULL DEFAULT false;
ALTER TABLE scheduler.reminder_emails DROP CONSTRAINT reminder_emails_kind_check,
  ADD CONSTRAINT reminder_emails_kind_check CHECK (kind IN ('appointment', 'recall', 'waiver', 'confirmation', 'requested', 'declined', 'moved', 'cancelled', 'review'));
CREATE INDEX idx_sched_reminder_emails_address ON scheduler.reminder_emails (tenant_id, lower(to_address), created_at);

-- ------------------------------------------------------------------ time held before a booking, and approval on arrival
UPDATE scheduler.bookings SET blocked_from = starts_at;
ALTER TABLE scheduler.bookings ALTER COLUMN blocked_from SET NOT NULL,
  ADD CONSTRAINT bookings_blocked_from_check CHECK (blocked_from <= starts_at);

-- Events left in the calendar of someone who handed a booking over. The sync removes them.
CREATE TABLE scheduler.calendar_leftovers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id uuid NOT NULL REFERENCES scheduler.calendar_connections(id) ON DELETE CASCADE,
  event_id text NOT NULL,
  attempts integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_scheduler_calendar_leftovers_connection ON scheduler.calendar_leftovers (connection_id);
CREATE INDEX idx_scheduler_calendar_leftovers_tenant ON scheduler.calendar_leftovers (tenant_id);
ALTER TABLE scheduler.calendar_leftovers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.calendar_leftovers FROM PUBLIC, anon, authenticated;

CREATE FUNCTION scheduler.cal_srv_leftovers(p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(q) FROM (
    SELECT l.id, l.event_id, c.id AS connection_id, c.provider, c.calendar_id FROM scheduler.calendar_leftovers l
    JOIN scheduler.calendar_connections c ON c.id = l.connection_id AND c.status = 'active'
    WHERE l.attempts < 5 ORDER BY l.created_at LIMIT 25) q), '[]'::jsonb);
END $$;
CREATE FUNCTION scheduler.cal_srv_leftover_done(p_key text, p_id uuid, p_ok boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  IF p_ok THEN
    DELETE FROM scheduler.calendar_leftovers WHERE id = p_id;
  ELSE
    UPDATE scheduler.calendar_leftovers SET attempts = attempts + 1 WHERE id = p_id;
  END IF;
END $$;
REVOKE ALL ON FUNCTION scheduler.cal_srv_leftovers(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION scheduler.cal_srv_leftover_done(text, uuid, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_leftovers(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION scheduler.cal_srv_leftover_done(text, uuid, boolean) TO anon, authenticated;

CREATE FUNCTION scheduler.booking_before()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE sv record;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT buffer_before_minutes, needs_approval INTO sv FROM scheduler.services WHERE id = NEW.service_id;
    NEW.blocked_from := NEW.starts_at - coalesce(sv.buffer_before_minutes, 0) * interval '1 minute';
    IF NEW.source = 'public' AND sv.needs_approval THEN NEW.approval := 'pending'; END IF;
    RETURN NEW;
  END IF;
  -- A move keeps the preparation time the booking was made with
  IF NEW.starts_at IS DISTINCT FROM OLD.starts_at THEN
    NEW.blocked_from := NEW.starts_at - (OLD.starts_at - OLD.blocked_from);
  END IF;
  -- Given to someone else: the event in the first person's own calendar has to go, and with it a Meet or Teams link made there
  IF NEW.staff_id IS DISTINCT FROM OLD.staff_id AND OLD.external_event_ids ?| ARRAY['google', 'microsoft'] THEN
    INSERT INTO scheduler.calendar_leftovers (tenant_id, connection_id, event_id)
      SELECT OLD.tenant_id, c.id, OLD.external_event_ids->>c.provider FROM scheduler.calendar_connections c
      WHERE c.tenant_id = OLD.tenant_id AND c.user_id = OLD.staff_id AND OLD.external_event_ids ? c.provider;
    NEW.external_event_ids := OLD.external_event_ids - 'google' - 'microsoft';
    IF OLD.video_provider IN ('google_meet', 'teams') THEN
      NEW.video_url := NULL;
      NEW.video_provider := NULL;
    END IF;
  END IF;
  -- Someone who was seen was accepted
  IF NEW.attendance = 'attended' AND NEW.approval = 'pending' THEN
    NEW.approval := 'approved';
    NEW.approval_at := now();
    NEW.approval_by := auth.uid();
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION scheduler.booking_before() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER booking_before BEFORE INSERT OR UPDATE OF starts_at, attendance, staff_id ON scheduler.bookings
  FOR EACH ROW EXECUTE FUNCTION scheduler.booking_before();

ALTER TABLE scheduler.bookings DROP CONSTRAINT no_double_booking,
  ADD CONSTRAINT no_double_booking EXCLUDE USING gist (staff_id WITH =, tstzrange(blocked_from, blocked_until) WITH &&,
    COALESCE(session_key, id) WITH <>) WHERE (status = 'booked');

SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'tstzrange(b.starts_at, b.blocked_until)', 'tstzrange(b.blocked_from, b.blocked_until)');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)',
  'tstzrange(c.slot, c.slot + (svc.duration_minutes + svc.buffer_minutes) * interval ''1 minute'')',
  'tstzrange(c.slot - svc.buffer_before_minutes * interval ''1 minute'', c.slot + (svc.duration_minutes + svc.buffer_minutes) * interval ''1 minute'')');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'AND bb.ends_at > c.slot)',
  'AND bb.ends_at > c.slot - svc.buffer_before_minutes * interval ''1 minute'')');

-- ------------------------------------------------------------------ guests: places are counted per person
SELECT pg_temp.patch_fn('scheduler.seats_taken(uuid,uuid)', 'count(*)::int', 'coalesce(sum(1 + guests), 0)::int');

SELECT pg_temp.patch_fn(f, '  taken INT;', E'  taken INT;\n  party INT;'),
  pg_temp.patch_fn(f, 'p_customer->''answers'', p_source = ''public'');', E'p_customer->''answers'', p_source = ''public'');\n'
    || '  party := 1 + scheduler.int_of(coalesce(nullif(btrim(p_customer->>''guests''), ''''), ''0''), 0, svc.max_guests,'
    || E'\n    CASE WHEN svc.max_guests = 0 THEN ''This service is for one person per booking'' ELSE ''You can bring up to '' || svc.max_guests || '' extra people'' END);'),
  pg_temp.patch_fn(f, 'IF taken >= svc.capacity THEN', E'IF taken < svc.capacity AND taken + party > svc.capacity THEN\n      RAISE EXCEPTION ''Not enough places left at that time (% left). Please pick another time or bring fewer people.'', svc.capacity - taken;\n    END IF;\n    IF taken >= svc.capacity THEN'),
  pg_temp.patch_fn(f, 'campaign, session_key, answers)', 'campaign, session_key, answers, guests)'),
  pg_temp.patch_fn(f, 'auth.uid(), camp, skey, given)', 'auth.uid(), camp, skey, given, party - 1)'),
  pg_temp.patch_fn(f, '(taken + 1)', '(taken + party)', 2),
  pg_temp.patch_fn(f, '''New booking: '' || who', 'CASE WHEN p_source = ''public'' AND svc.needs_approval THEN ''Please approve or decline: '' ELSE ''New booking: '' END || who'),
  pg_temp.patch_fn(f, 'IF coalesce(svc.price, 0) > 0', 'IF coalesce(svc.price, 0) > 0 AND NOT (p_source = ''public'' AND svc.needs_approval)')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;

SELECT pg_temp.patch_fn('scheduler.do_move(uuid,timestamptz,uuid,boolean)', 'IF scheduler.seats_taken(new_key, b.id) >= svc.capacity THEN',
  'IF scheduler.seats_taken(new_key, b.id) + 1 + b.guests > svc.capacity THEN'),
  pg_temp.patch_fn('scheduler.do_move(uuid,timestamptz,uuid,boolean)', 'CASE WHEN p_by_visitor THEN b.customer_name || '' moved their booking''',
    'CASE WHEN p_by_visitor AND b.approval = ''pending'' THEN ''Please approve or decline the new time: '' || b.customer_name WHEN p_by_visitor THEN b.customer_name || '' moved their booking''');
SELECT pg_temp.patch_fn('scheduler.save_service(uuid,uuid,jsonb)', 'SELECT count(*) AS n FROM scheduler.bookings',
  'SELECT sum(CASE WHEN session_key IS NULL THEN 1 ELSE 1 + guests END)::int AS n FROM scheduler.bookings');

-- Group places are paid for per person; a one-to-one visit has one price however many come along
SELECT pg_temp.patch_fn('scheduler.draft_invoice(uuid)', '''quantity'', 1, ''unit_price'', svc.price',
  '''quantity'', CASE WHEN svc.capacity > 1 THEN 1 + b.guests ELSE 1 END, ''unit_price'', svc.price');
SELECT pg_temp.patch_fn('scheduler.booking_deposit(uuid)', 'round(svc.price * svc.deposit_pct / 100, 2)',
  'round(svc.price * CASE WHEN svc.capacity > 1 THEN 1 + b.guests ELSE 1 END * svc.deposit_pct / 100, 2)');

-- ------------------------------------------------------------------ emails to the customer
-- A visitor types their own name, so it can't be used to send links or adverts to someone else's address
CREATE FUNCTION scheduler.mail_name(p_name text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE WHEN n = '' OR length(n) > 60 OR n ~* '(://|www\.|@|\.[a-z]{2,}([^a-z]|$)|\d{5,})' THEN 'there' ELSE n END
  FROM (SELECT btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')) AS n) x;
$$;
REVOKE ALL ON FUNCTION scheduler.mail_name(text) FROM PUBLIC, anon, authenticated;

-- Writes (or rewrites) one email about a booking. The existing sender (cron, every 5 minutes) posts it.
-- Never raises: an email problem must not stop a booking.
CREATE FUNCTION scheduler.booking_mail(p_booking uuid, p_kind text, p_note text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  b record; at_text text; day_text text; subj text; lead text; details text; pay text; series text; tail text;
  manage text; again text; ev text; address text;
BEGIN
  SELECT k.*, sv.name AS service, tn.name AS org, st.display_name AS staff, scheduler.tz(k.tenant_id) AS zone,
      coalesce(rs.confirm_enabled, true) AS confirm_on, coalesce(rs.review_enabled, false) AS review_on,
      t.token, CASE WHEN se.booking_enabled THEN se.booking_key END AS page_key
    INTO b
    FROM scheduler.bookings k
    JOIN scheduler.services sv ON sv.id = k.service_id
    JOIN public.tenants tn ON tn.id = k.tenant_id
    LEFT JOIN scheduler.staff st ON st.tenant_id = k.tenant_id AND st.user_id = k.staff_id
    LEFT JOIN scheduler.settings se ON se.tenant_id = k.tenant_id
    LEFT JOIN scheduler.reminder_settings rs ON rs.tenant_id = k.tenant_id
    LEFT JOIN scheduler.booking_tokens t ON t.booking_id = k.id
    WHERE k.id = p_booking;
  IF NOT FOUND THEN RETURN false; END IF;
  address := btrim(coalesce(b.customer_email, ''));
  IF address !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR NOT accounting.email_connected()
     OR coalesce(demo.is_demo_tenant(b.tenant_id), false) OR public.is_test_company(b.tenant_id) THEN RETURN false; END IF;
  IF p_kind = 'review' THEN
    IF NOT b.review_on THEN RETURN false; END IF;
  ELSIF NOT b.confirm_on OR b.starts_at <= now() THEN
    RETURN false;
  END IF;
  -- The company's own message rule already emails this, so don't send a second one
  ev := CASE p_kind WHEN 'confirmation' THEN 'scheduler.booking_confirmed' WHEN 'cancelled' THEN 'scheduler.booking_cancelled' END;
  IF ev IS NOT NULL AND EXISTS (SELECT 1 FROM core.msg_rules r WHERE r.tenant_id = b.tenant_id AND r.event_key = ev
      AND r.active AND 'email' = ANY (r.channels)) THEN RETURN false; END IF;
  -- Limits: 500 a day for the company, 300 of them for online bookings so strangers can't use up the reminders, 10 a day to one address
  IF b.source = 'public' AND (SELECT count(*) FROM scheduler.reminder_emails g JOIN scheduler.bookings k ON k.id = g.booking_id AND k.source = 'public'
      WHERE g.tenant_id = b.tenant_id AND g.kind NOT IN ('appointment', 'recall', 'waiver', 'review') AND g.created_at >= now() - interval '1 day') >= 300 THEN
    RETURN false;
  END IF;
  IF (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND g.created_at >= now() - interval '1 day') >= 500
     OR (SELECT count(*) FROM scheduler.reminder_emails g WHERE g.tenant_id = b.tenant_id AND lower(g.to_address) = lower(address)
           AND g.created_at >= now() - interval '1 day') >= 10 THEN RETURN false; END IF;

  day_text := to_char(b.starts_at AT TIME ZONE b.zone, 'Dy DD Mon "at" HH24:MI');
  at_text := to_char(b.starts_at AT TIME ZONE b.zone, 'FMDay FMDD FMMonth YYYY "at" HH24:MI') || ' (' || b.zone || ' time)';
  manage := accounting.app_url() || '/book/cancel/' || b.token;
  again := accounting.app_url() || '/book/' || b.page_key;
  details := concat_ws(E'\n', 'What: ' || b.service, 'When: ' || at_text, 'With: ' || b.staff,
    CASE WHEN b.guests > 0 THEN 'People: ' || (1 + b.guests) END,
    CASE b.location_type WHEN 'phone' THEN 'Where: phone call, we will call you'
      WHEN 'video' THEN 'Where: video call, the link to join is on your booking page below'
      ELSE 'Where: ' || nullif(btrim(b.location_detail), '') END);

  IF p_kind = 'confirmation' THEN
    subj := format('Booked: %s, %s', b.service, day_text);
    lead := 'Your booking is confirmed.';
    IF b.repeat_group IS NOT NULL THEN
      SELECT E'\n\nAll your visits:\n' || string_agg('- ' || to_char(x.starts_at AT TIME ZONE b.zone, 'FMDay FMDD FMMonth YYYY "at" HH24:MI'), E'\n' ORDER BY x.starts_at)
        INTO series FROM scheduler.bookings x WHERE x.repeat_group = b.repeat_group AND x.status = 'booked' HAVING count(*) > 1;
    END IF;
    SELECT E'\n\nPay the deposit here: ' || accounting.app_url() || '/pay/' || pl.token INTO pay
      FROM accounting.payment_links pl JOIN accounting.invoices i ON i.id = pl.invoice_id
      WHERE pl.invoice_id = b.deposit_invoice_id AND i.status = 'sent' ORDER BY pl.created_at DESC LIMIT 1;
  ELSIF p_kind = 'requested' THEN
    subj := format('Request received: %s, %s', b.service, day_text);
    lead := 'We have your booking request and are holding the time for you. We will email you as soon as it is confirmed.';
  ELSIF p_kind = 'moved' THEN
    subj := format('New time: %s, %s', b.service, day_text);
    lead := CASE WHEN b.approval = 'pending' THEN 'We have your request for a new time and are holding it for you. We will email you as soon as it is confirmed.'
      ELSE 'Your booking has a new time.' END;
  ELSIF p_kind = 'declined' THEN
    subj := format('Not confirmed: %s, %s', b.service, day_text);
    lead := 'Sorry, we can''t take this booking.' || coalesce(E'\n\n' || nullif(btrim(p_note), ''), '');
  ELSIF p_kind = 'cancelled' THEN
    subj := format('Cancelled: %s, %s', b.service, day_text);
    lead := CASE WHEN p_note = 'series' THEN 'This booking and the later ones in the same series are cancelled.' ELSE 'This booking is cancelled.' END;
  ELSIF p_kind = 'review' THEN
    subj := format('How was your %s?', b.service);
    lead := format('Thank you for coming. It takes a few seconds to tell us how your %s went:', b.service) || E'\n' || manage;
    details := NULL;
  ELSE
    RETURN false;
  END IF;
  tail := CASE WHEN p_kind IN ('confirmation', 'requested', 'moved') THEN 'See, move or cancel your booking: ' || manage
    WHEN p_kind IN ('declined', 'cancelled') THEN 'Book another time: ' || again END;

  INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body)
  VALUES (b.tenant_id, b.id, p_kind, address, left(subj, 200),
    'Hello ' || scheduler.mail_name(b.customer_name) || E',\n\n' || lead || coalesce(E'\n\n' || details, '')
      || coalesce(series, '') || coalesce(pay, '') || coalesce(E'\n\n' || tail, '') || E'\n\n' || b.org)
  ON CONFLICT (booking_id, kind) DO UPDATE SET to_address = EXCLUDED.to_address, subject = EXCLUDED.subject, body = EXCLUDED.body,
    status = 'queued', request_id = NULL, error = NULL, created_at = now(), sent_at = NULL;
  RETURN true;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'booking email (%): %', p_kind, SQLERRM;
  RETURN false;
END $$;
REVOKE ALL ON FUNCTION scheduler.booking_mail(uuid, text, text) FROM PUBLIC, anon, authenticated;

-- The manage link exists once its token does, so the first email starts there
CREATE FUNCTION scheduler.mail_on_token()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF coalesce(current_setting('scheduler.quiet', true), '') <> '1' THEN
    PERFORM scheduler.booking_mail(NEW.booking_id,
      CASE WHEN (SELECT approval FROM scheduler.bookings WHERE id = NEW.booking_id) = 'pending' THEN 'requested' ELSE 'confirmation' END);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION scheduler.mail_on_token() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER mail_on_token AFTER INSERT ON scheduler.booking_tokens FOR EACH ROW EXECUTE FUNCTION scheduler.mail_on_token();

CREATE FUNCTION scheduler.mail_on_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE quiet boolean := coalesce(current_setting('scheduler.quiet', true), '') = '1';
BEGIN
  IF NEW.status = 'cancelled' AND OLD.status <> 'cancelled' THEN
    -- Anything still waiting to go out about it is out of date
    DELETE FROM scheduler.reminder_emails WHERE booking_id = NEW.id AND status = 'queued' AND kind <> 'recall';
    IF NOT quiet THEN
      PERFORM scheduler.booking_mail(NEW.id, CASE WHEN NEW.approval = 'declined' THEN 'declined' ELSE 'cancelled' END,
        CASE WHEN NEW.approval = 'declined' THEN NEW.cancel_reason END);
    END IF;
    RETURN NULL;
  END IF;
  IF NEW.status <> 'booked' THEN RETURN NULL; END IF;
  IF NEW.starts_at IS DISTINCT FROM OLD.starts_at THEN
    -- The reminder for the old time makes room for one for the new time
    DELETE FROM scheduler.reminder_emails WHERE booking_id = NEW.id AND kind = 'appointment';
    PERFORM scheduler.booking_mail(NEW.id, 'moved');
  ELSIF OLD.approval = 'pending' AND NEW.approval = 'approved' THEN
    PERFORM scheduler.booking_mail(NEW.id, 'confirmation');
  END IF;
  IF NEW.attendance = 'attended' AND OLD.attendance IS DISTINCT FROM 'attended'
     AND NOT EXISTS (SELECT 1 FROM scheduler.reminder_emails WHERE booking_id = NEW.id AND kind = 'review') THEN
    PERFORM scheduler.booking_mail(NEW.id, 'review');
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION scheduler.mail_on_change() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER mail_on_change AFTER UPDATE OF status, starts_at, approval, attendance ON scheduler.bookings
  FOR EACH ROW EXECUTE FUNCTION scheduler.mail_on_change();

-- Reminders: not for a request that is still waiting, and with the customer's own link
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', 'WHERE b.status = ''booked'' AND b.reminded_at IS NULL',
  'WHERE b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.reminded_at IS NULL');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', 'If you need to change or cancel, please reply to this email.', 'If you need to change or cancel, please %s');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', E'nullif(btrim(location_detail), ''''), '''') END,\n        org)',
  E'nullif(btrim(location_detail), ''''), '''') END,\n        coalesce((SELECT ''use this link: '' || accounting.app_url() || ''/book/cancel/'' || k.token FROM scheduler.booking_tokens k WHERE k.booking_id = due.id), ''reply to this email.''),\n        org)');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', '        customer_name, service, coalesce(', '        scheduler.mail_name(customer_name), service, coalesce('),
  pg_temp.patch_fn('scheduler.queue_booking_reminders()', '        customer_name, CASE WHEN recall_months', '        scheduler.mail_name(customer_name), CASE WHEN recall_months'),
  pg_temp.patch_fn('scheduler.queue_waiver_links()', '        customer_name, service, to_char(', '        scheduler.mail_name(customer_name), service, to_char(');
SELECT pg_temp.patch_fn('scheduler.queue_waiver_links()', 'WHERE b.status = ''booked'' AND b.starts_at > now()',
  'WHERE b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.starts_at > now()');

SELECT pg_temp.patch_fn('scheduler.reminder_overview(uuid)', '''recall_enabled'', coalesce(s.recall_enabled, false),',
  E'''recall_enabled'', coalesce(s.recall_enabled, false),\n    ''confirm_enabled'', coalesce(s.confirm_enabled, true),\n    ''review_enabled'', coalesce(s.review_enabled, false),');
SELECT pg_temp.patch_fn('scheduler.reminder_settings_save(uuid,jsonb)', 'RETURN scheduler.reminder_overview(p_tenant);',
  E'UPDATE scheduler.reminder_settings SET confirm_enabled = coalesce((p_data->>''confirm_enabled'')::boolean, confirm_enabled),\n    review_enabled = coalesce((p_data->>''review_enabled'')::boolean, review_enabled) WHERE tenant_id = p_tenant;\n  RETURN scheduler.reminder_overview(p_tenant);');

-- ------------------------------------------------------------------ approval
CREATE OR REPLACE FUNCTION core.msg_on_booking()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  IF NEW.status = 'booked' AND NEW.starts_at > now() AND coalesce(NEW.approval, 'approved') = 'approved'
     AND (TG_OP = 'INSERT' OR OLD.approval = 'pending') THEN
    -- The start time is part of the key after an approval, so a yes to a second time isn't dropped as a repeat of the first
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_confirmed', core.msg_booking_data(NEW), 'scheduler.bookings',
      NEW.id::text || CASE WHEN TG_OP = 'UPDATE' THEN ':' || extract(epoch FROM NEW.starts_at)::bigint ELSE '' END);
  ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM 'cancelled' AND NEW.status = 'cancelled' AND NEW.approval IS DISTINCT FROM 'declined' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_cancelled', core.msg_booking_data(NEW), 'scheduler.bookings', NEW.id::text);
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER msg_booking_events ON scheduler.bookings;
CREATE TRIGGER msg_booking_events AFTER INSERT OR UPDATE OF status, approval ON scheduler.bookings
  FOR EACH ROW EXECUTE FUNCTION core.msg_on_booking();

CREATE FUNCTION scheduler.decide_booking(p_tenant uuid, p_booking uuid, p_approve boolean, p_note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b scheduler.bookings;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.status <> 'booked' THEN RAISE EXCEPTION 'This booking is already cancelled'; END IF;
  IF b.approval IS DISTINCT FROM 'pending' THEN RAISE EXCEPTION 'This booking isn''t waiting for approval'; END IF;
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Choose approve or decline'; END IF;
  IF length(coalesce(p_note, '')) > 500 THEN RAISE EXCEPTION 'That is too long'; END IF;
  IF p_approve THEN
    -- The draft invoice waits for the yes, so a stranger's request never reaches the books
    IF b.invoice_id IS NULL AND coalesce((SELECT price FROM scheduler.services WHERE id = b.service_id), 0) > 0
       AND coalesce((SELECT draft_invoices FROM scheduler.settings WHERE tenant_id = p_tenant), true) THEN
      IF b.contact_id IS NULL THEN
        UPDATE scheduler.bookings SET invoice_note = 'No draft invoice was made because the booking has no email or CRM contact' WHERE id = b.id;
      ELSE
        BEGIN
          PERFORM scheduler.draft_invoice(b.id);
        EXCEPTION WHEN OTHERS THEN
          UPDATE scheduler.bookings SET invoice_note = left('No draft invoice was made: ' || SQLERRM, 300) WHERE id = b.id;
        END;
      END IF;
    END IF;
    IF b.deposit_invoice_id IS NULL AND b.starts_at > now() THEN
      BEGIN
        PERFORM scheduler.booking_deposit(b.id);
      EXCEPTION WHEN OTHERS THEN
        UPDATE scheduler.bookings SET invoice_note = left('No deposit invoice was made: ' || SQLERRM, 300) WHERE id = b.id;
      END;
    END IF;
    UPDATE scheduler.bookings SET approval = 'approved', approval_at = now(), approval_by = auth.uid(), updated_at = now() WHERE id = b.id;
  ELSE
    UPDATE scheduler.bookings SET approval = 'declined', approval_at = now(), approval_by = auth.uid() WHERE id = b.id;
    PERFORM scheduler.do_cancel(b.id, p_note, false);
  END IF;
  RETURN scheduler.booking_json(b.id);
END $$;
REVOKE ALL ON FUNCTION scheduler.decide_booking(uuid, uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.decide_booking(uuid, uuid, boolean, text) TO authenticated;

-- A new time chosen by the customer needs a yes, also when the team made the booking. No deposit is asked for before the yes.
SELECT pg_temp.patch_fn('public.reschedule_booking_by_token(text,timestamptz)', '  PERFORM scheduler.do_move(b.id, p_start, b.staff_id, true);',
  E'  UPDATE scheduler.bookings SET approval = ''pending'' WHERE id = b.id\n    AND EXISTS (SELECT 1 FROM scheduler.services v WHERE v.id = b.service_id AND v.needs_approval);\n  PERFORM scheduler.do_move(b.id, p_start, b.staff_id, true);');
SELECT pg_temp.patch_fn(f, '''campaign'', camp,', '''campaign'', camp, ''guests'', p_visitor->>''guests'','),
  pg_temp.patch_fn(f, 'WHERE x.slot_start = p_start', E'WHERE x.slot_start = p_start\n      AND (places = 1 OR coalesce(p_visitor->>''guests'', '''') !~ ''^\\d{1,3}$''\n        OR scheduler.seats_taken(scheduler.session_key_of(p_service, x.slot_staff, x.slot_start), NULL) + 1 + (p_visitor->>''guests'')::int <= places)'),
  pg_temp.patch_fn(f, 'dep := scheduler.booking_deposit(booking);',
    E'IF NOT EXISTS (SELECT 1 FROM scheduler.bookings WHERE id = booking AND approval = ''pending'') THEN\n      dep := scheduler.booking_deposit(booking);\n      IF dep->>''pay_token'' IS NOT NULL THEN PERFORM scheduler.booking_mail(booking, ''confirmation''); END IF;\n    END IF;')
FROM (SELECT 'public.book_slot(text,uuid,uuid,timestamptz,jsonb)'::regprocedure AS f) x;

SELECT pg_temp.patch_fn('scheduler.follow_up(uuid,uuid)', 'b.status = ''booked'' AND b.starts_at > now()', 'b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.starts_at > now()');
SELECT pg_temp.patch_fn('scheduler.follow_up(uuid,uuid)', '''time_zone'', scheduler.tz(p_tenant),',
  E'''time_zone'', scheduler.tz(p_tenant),\n    ''to_approve'', coalesce((SELECT json_agg(scheduler.booking_json(x.id) ORDER BY x.starts_at) FROM (\n      SELECT b.id, b.starts_at FROM scheduler.bookings b\n      WHERE b.tenant_id = p_tenant AND b.status = ''booked'' AND b.approval = ''pending''\n        AND (p_staff IS NULL OR b.staff_id = p_staff)\n      ORDER BY b.starts_at LIMIT 200) x), ''[]''::json),');
SELECT pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', '(b.status = ''booked'' AND (cn.id', '(b.status = ''booked'' AND (b.approval IS DISTINCT FROM ''pending'' OR b.external_event_ids <> ''{}''::jsonb) AND (cn.id'),
  -- A Zoom meeting follows the booking to its new time even when nobody connected a calendar
  pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', '(vp.provider IS NOT NULL AND b.video_url IS NULL)', '(vp.provider IS NOT NULL AND b.video_url IS NULL) OR b.external_event_ids ? ''zoom'''),
  -- A group shares one room, so nobody gets a meeting of their own
  pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', 'CASE WHEN b.location_type = ''video'' THEN scheduler.video_provider_for(b.service_id) END AS provider',
    'CASE WHEN b.location_type = ''video'' AND (b.session_key IS NULL OR scheduler.video_provider_for(b.service_id) = ''custom_link'') THEN scheduler.video_provider_for(b.service_id) END AS provider');
-- Bookings that gave up waiting for a calendar are tried again once it is connected
SELECT pg_temp.patch_fn('scheduler.cal_srv_oauth_complete(text,uuid,text,text,text,jsonb)', '  RETURN scheduler.calendar_connection_json(c);',
  E'  UPDATE scheduler.bookings SET ext_sync_attempts = 0 WHERE tenant_id = p_tenant AND staff_id = c.user_id AND starts_at > now() AND ext_sync_attempts > 0;\n  RETURN scheduler.calendar_connection_json(c);');
SELECT pg_temp.patch_fn('integrations.on_booking()', '''source'', NEW.source,', '''source'', NEW.source, ''approval'', row_data->''approval'', ''guests'', row_data->''guests'',');

-- ------------------------------------------------------------------ reviews
CREATE TABLE scheduler.reviews (
  booking_id uuid PRIMARY KEY REFERENCES scheduler.bookings(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rating integer NOT NULL CHECK (rating BETWEEN 1 AND 5),
  comment text CHECK (length(comment) <= 1000),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_scheduler_reviews_tenant ON scheduler.reviews (tenant_id, created_at DESC);
ALTER TABLE scheduler.reviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.reviews FROM PUBLIC, anon, authenticated;
GRANT SELECT ON scheduler.reviews TO authenticated;
CREATE POLICY access_view ON scheduler.reviews AS RESTRICTIVE FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('scheduler.view')));
CREATE POLICY tenant_rows ON scheduler.reviews FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));

CREATE FUNCTION scheduler.can_review(b scheduler.bookings)
RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT b.status = 'booked' AND b.approval IS DISTINCT FROM 'pending' AND b.attendance IS DISTINCT FROM 'no_show'
    AND (b.ends_at <= now() OR b.attendance IS NOT DISTINCT FROM 'attended') AND b.ends_at > now() - interval '90 days';
$$;
REVOKE ALL ON FUNCTION scheduler.can_review(scheduler.bookings) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.review_booking_by_token(p_token text, p_rating integer, p_comment text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b scheduler.bookings; words text := nullif(btrim(coalesce(p_comment, '')), ''); first_time boolean;
BEGIN
  SELECT bk.* INTO b FROM scheduler.booking_tokens k JOIN scheduler.bookings bk ON bk.id = k.booking_id
    WHERE coalesce(p_token, '') ~ '^[0-9a-f]{64}$' AND k.token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF NOT scheduler.can_review(b) THEN RAISE EXCEPTION 'This booking can''t be reviewed'; END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Choose 1 to 5 stars'; END IF;
  IF length(coalesce(words, '')) > 1000 THEN RAISE EXCEPTION 'That is too long'; END IF;
  first_time := NOT EXISTS (SELECT 1 FROM scheduler.reviews WHERE booking_id = b.id);
  INSERT INTO scheduler.reviews (booking_id, tenant_id, rating, comment) VALUES (b.id, b.tenant_id, p_rating, words)
    ON CONFLICT (booking_id) DO UPDATE SET rating = EXCLUDED.rating, comment = EXCLUDED.comment, updated_at = now();
  IF first_time THEN
    PERFORM scheduler.notify(b.tenant_id, b.staff_id, b.customer_name || ' left ' || p_rating || ' of 5 stars', left(coalesce(words, ''), 200),
      '/saas/scheduler/reports', 'booking:' || b.id || ':review');
  END IF;
  RETURN scheduler.visitor_json(b.id);
END $$;
REVOKE ALL ON FUNCTION public.review_booking_by_token(text, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.review_booking_by_token(text, integer, text) TO anon, authenticated, service_role;

-- ------------------------------------------------------------------ which video room
-- True while the company's own Zoom, Meet or Teams link is still being made (the sync runs every 5 minutes)
CREATE FUNCTION scheduler.video_coming(b scheduler.bookings)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT b.location_type = 'video' AND b.status = 'booked' AND b.video_url IS NULL AND b.session_key IS NULL AND b.ext_sync_attempts < 5
    AND NOT coalesce(demo.is_demo_tenant(b.tenant_id), false)
    AND CASE scheduler.video_provider_for(b.service_id)
      WHEN 'zoom' THEN EXISTS (SELECT 1 FROM scheduler.calendar_apps a WHERE a.tenant_id = b.tenant_id AND a.provider = 'zoom' AND a.client_secret_id IS NOT NULL)
      WHEN 'google_meet' THEN EXISTS (SELECT 1 FROM scheduler.calendar_connections c WHERE c.tenant_id = b.tenant_id AND c.user_id = b.staff_id
        AND c.provider = 'google' AND c.write_events AND c.status = 'active')
      WHEN 'teams' THEN EXISTS (SELECT 1 FROM scheduler.calendar_connections c WHERE c.tenant_id = b.tenant_id AND c.user_id = b.staff_id
        AND c.provider = 'microsoft' AND c.write_events AND c.status = 'active')
      ELSE false END;
$$;
-- The one room everybody is sent to: customer, staff and calendar file all read this. Nothing while the link is still being made.
CREATE FUNCTION scheduler.room_for(b scheduler.bookings, p_builtin text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT CASE WHEN b.video_url IS NOT NULL THEN b.video_url
    WHEN b.location_type = 'video' AND scheduler.video_provider_for(b.service_id) = 'custom_link'
      THEN coalesce((SELECT v.custom_link FROM scheduler.video_settings v WHERE v.tenant_id = b.tenant_id), p_builtin)
    WHEN scheduler.video_coming(b) THEN NULL
    ELSE p_builtin END;
$$;
REVOKE ALL ON FUNCTION scheduler.video_coming(scheduler.bookings) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.room_for(scheduler.bookings, text) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------------ what the screens read
SELECT pg_temp.patch_fn(f, 'CASE WHEN b.status = ''booked'' THEN m.room_url END',
    'CASE WHEN b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' THEN scheduler.room_for(b, m.room_url) END'),
  pg_temp.patch_fn(f, '''moves_left'', greatest(0, 3 - b.visitor_moves))',
    E'''moves_left'', greatest(0, 3 - b.visitor_moves), ''approval'', b.approval, ''guests'', b.guests, ''video_coming'', scheduler.video_coming(b),\n    ''emailed'', EXISTS (SELECT 1 FROM scheduler.reminder_emails g WHERE g.booking_id = b.id AND g.kind IN (''confirmation'', ''requested'') AND g.status <> ''failed''),\n    ''can_review'', scheduler.can_review(b),\n    ''review'', (SELECT json_build_object(''rating'', r.rating, ''comment'', r.comment) FROM scheduler.reviews r WHERE r.booking_id = b.id),\n    ''book_again'', CASE WHEN v.is_active AND s.booking_enabled AND t.is_active IS NOT FALSE THEN json_build_object(''key'', s.booking_key, ''service'', v.id, ''staff'', st.id) END)')
FROM (SELECT 'scheduler.visitor_json(uuid)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('public.booking_ics(text)', 'b.status = ''booked'' AND m.room_url IS NOT NULL THEN ''Video link: '' || m.room_url || '' (Jitsi Meet)''',
    'b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND scheduler.room_for(b, m.room_url) IS NOT NULL THEN ''Video link: '' || scheduler.room_for(b, m.room_url)'),
  pg_temp.patch_fn('public.booking_ics(text)', 'CASE WHEN b.status = ''booked'' THEN m.room_url END', 'CASE WHEN b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' THEN scheduler.room_for(b, m.room_url) END', 2);
SELECT pg_temp.patch_fn('scheduler.booking_json(uuid)', 'coalesce(m.room_url, b.video_url)', 'scheduler.room_for(b, m.room_url)'),
  pg_temp.patch_fn('scheduler.booking_json(uuid)', '''has_started'', b.starts_at <= now(),',
    E'''has_started'', b.starts_at <= now(), ''approval'', b.approval, ''guests'', b.guests, ''video_coming'', scheduler.video_coming(b), ''lead_id'', b.lead_id,\n    ''rating'', (SELECT r.rating FROM scheduler.reviews r WHERE r.booking_id = b.id),\n    ''review_comment'', (SELECT r.comment FROM scheduler.reviews r WHERE r.booking_id = b.id),');
SELECT pg_temp.patch_fn(f, '''capacity'', v.capacity, ''questions'', v.questions,',
    '''capacity'', v.capacity, ''questions'', v.questions, ''needs_approval'', v.needs_approval, ''max_guests'', v.max_guests, ''image_url'', v.image_url,'),
  pg_temp.patch_fn(f, 'json_build_object(''id'', st.id, ''name'', st.display_name)', 'json_build_object(''id'', st.id, ''name'', st.display_name, ''photo_url'', st.photo_url)'),
  pg_temp.patch_fn(f, '''company'', t.name, ''time_zone''', '''company'', t.name, ''logo_path'', (SELECT d.logo_path FROM accounting.document_branding d WHERE d.tenant_id = s.tenant_id), ''time_zone''')
FROM (SELECT 'public.booking_page(text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('scheduler.overview(uuid)', '''is_bookable'', coalesce(st.is_bookable, false),', '''is_bookable'', coalesce(st.is_bookable, false), ''photo_url'', st.photo_url,');

-- Customer portal: people can open their own booking to change it. Colleagues' bookings stay view-only.
SELECT pg_temp.patch_fn(f, 'coalesce(b.location_detail, b.location_type) AS place, NULL::text AS who',
    E'coalesce(b.location_detail, b.location_type) AS place, NULL::text AS who,\n           (SELECT k.token FROM scheduler.booking_tokens k WHERE k.booking_id = b.id AND b.status = ''booked''\n             AND (b.starts_at > now() OR scheduler.can_review(b)) AND (b.contact_id = me.w_contact OR lower(b.customer_email) = me.w_email)) AS manage'),
  pg_temp.patch_fn(f, 'j.status, j.site_address, NULL', 'j.status, j.site_address, NULL, NULL')
FROM (SELECT p.oid::regprocedure AS f FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'marketing' AND p.proname = 'portal_bookings') x;

-- ------------------------------------------------------------------ saving the new settings
CREATE FUNCTION scheduler.service_extras_save(p_tenant uuid, p_service uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE sv scheduler.services; image text := nullif(btrim(coalesce(p_data->>'image_url', '')), '');
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF image IS NOT NULL AND (length(image) > 1000 OR image !~ '^https://[^\s"''<>]+$') THEN RAISE EXCEPTION 'The photo must be a link that starts with https://'; END IF;
  UPDATE scheduler.services SET
    needs_approval = coalesce((p_data->>'needs_approval')::boolean, false),
    buffer_before_minutes = scheduler.int_of(coalesce(nullif(p_data->>'buffer_before_minutes', ''), '0'), 0, 240, 'Time before is 0 to 240 minutes'),
    max_guests = scheduler.int_of(coalesce(nullif(p_data->>'max_guests', ''), '0'), 0, 50, 'Extra people is 0 to 50'),
    image_url = image, updated_at = now()
  WHERE id = p_service AND tenant_id = p_tenant RETURNING * INTO sv;
  IF NOT FOUND THEN RAISE EXCEPTION 'Service not found'; END IF;
  RETURN to_jsonb(sv);
END $$;
CREATE FUNCTION scheduler.staff_photo_save(p_tenant uuid, p_user uuid, p_url text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE photo text := nullif(btrim(coalesce(p_url, '')), '');
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_user IS DISTINCT FROM auth.uid() THEN PERFORM scheduler.require_manager(p_tenant); END IF;
  IF photo IS NOT NULL AND (length(photo) > 1000 OR photo !~ '^https://[^\s"''<>]+$') THEN RAISE EXCEPTION 'The photo must be a link that starts with https://'; END IF;
  UPDATE scheduler.staff SET photo_url = photo WHERE tenant_id = p_tenant AND user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save this person''s hours first'; END IF;
  RETURN jsonb_build_object('user_id', p_user, 'photo_url', photo);
END $$;

-- ------------------------------------------------------------------ a CRM task or lead from a booking
CREATE FUNCTION scheduler.booking_task(p_tenant uuid, p_booking uuid, p_subject text, p_due date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b scheduler.bookings; title text := btrim(coalesce(p_subject, '')); made uuid;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF access.gate(p_tenant, 'crm.edit') = 'deny' THEN RAISE EXCEPTION 'You can''t add CRM tasks' USING ERRCODE = '42501'; END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF length(title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Say what needs doing'; END IF;
  INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
    VALUES (p_tenant, 'task', title, left('From booking: ' || (SELECT name FROM scheduler.services WHERE id = b.service_id) || ' with ' || b.customer_name
      || ', ' || scheduler.when_text(b.starts_at, scheduler.tz(p_tenant)), 1000), p_due,
      (SELECT id FROM crm.contacts WHERE id = b.contact_id), auth.uid(), auth.uid()) RETURNING id INTO made;
  RETURN jsonb_build_object('id', made);
END $$;
CREATE FUNCTION scheduler.booking_lead(p_tenant uuid, p_booking uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE b scheduler.bookings; made uuid;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF access.gate(p_tenant, 'crm.edit') = 'deny' THEN RAISE EXCEPTION 'You can''t add leads' USING ERRCODE = '42501'; END IF;
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.lead_id IS NOT NULL THEN RETURN jsonb_build_object('id', b.lead_id, 'existing', true); END IF;
  SELECT l.id INTO made FROM crm.leads l WHERE l.tenant_id = p_tenant AND b.customer_email IS NOT NULL
    AND lower(l.email) = lower(b.customer_email) AND l.converted_contact_id IS NULL ORDER BY l.created_at DESC LIMIT 1;
  IF made IS NOT NULL THEN
    UPDATE scheduler.bookings SET lead_id = made WHERE id = b.id;
    RETURN jsonb_build_object('id', made, 'existing', true);
  END IF;
  INSERT INTO crm.leads (tenant_id, name, email, phone, source, notes, owner_id, campaign)
    VALUES (p_tenant, b.customer_name, b.customer_email, b.customer_phone, 'other',
      left('From booking: ' || (SELECT name FROM scheduler.services WHERE id = b.service_id) || ', ' || scheduler.when_text(b.starts_at, scheduler.tz(p_tenant))
        || coalesce(E'\n' || b.notes, ''), 2000), auth.uid(), b.campaign) RETURNING id INTO made;
  UPDATE scheduler.bookings SET lead_id = made WHERE id = b.id;
  RETURN jsonb_build_object('id', made, 'existing', false);
END $$;

-- ------------------------------------------------------------------ reports: trend, reviews, export
CREATE FUNCTION scheduler.stats_more(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE zone text := scheduler.tz(p_tenant); from_at timestamptz; to_at timestamptz;
BEGIN
  IF NOT scheduler.is_member(p_tenant) OR access.gate(p_tenant, 'scheduler.view') = 'deny' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN RAISE EXCEPTION 'Choose up to a year'; END IF;
  from_at := p_from::timestamp AT TIME ZONE zone;
  to_at := (p_to + 1)::timestamp AT TIME ZONE zone;
  RETURN (WITH b AS (
      SELECT x.*, date_trunc('month', x.starts_at AT TIME ZONE zone)::date AS month, v.name AS service_name,
        coalesce(st.display_name, 'Former team member') AS staff_name, r.rating, r.comment, r.created_at AS reviewed_at
      FROM scheduler.bookings x JOIN scheduler.services v ON v.id = x.service_id
      LEFT JOIN scheduler.staff st ON st.tenant_id = x.tenant_id AND st.user_id = x.staff_id
      LEFT JOIN scheduler.reviews r ON r.booking_id = x.id
      WHERE x.tenant_id = p_tenant AND x.starts_at >= from_at AND x.starts_at < to_at)
    SELECT jsonb_build_object(
      'months', coalesce((SELECT jsonb_agg(m ORDER BY m.month) FROM (
        SELECT g::date AS month, count(b.id) FILTER (WHERE b.status = 'booked') AS booked,
          count(b.id) FILTER (WHERE b.status = 'cancelled') AS cancelled,
          count(b.id) FILTER (WHERE b.status = 'booked' AND b.attendance = 'no_show') AS no_show
        FROM generate_series(date_trunc('month', p_from::timestamp), p_to::timestamp, interval '1 month') g
        LEFT JOIN b ON b.month = g::date GROUP BY g) m), '[]'::jsonb),
      'waiting', (SELECT count(*) FROM b WHERE status = 'booked' AND approval = 'pending'),
      'rating', (SELECT round(avg(rating), 1) FROM b), 'reviews', (SELECT count(rating) FROM b),
      'by_staff', coalesce((SELECT jsonb_agg(q ORDER BY q.rating DESC, q.name) FROM (
        SELECT staff_name AS name, round(avg(rating), 1) AS rating, count(rating) AS reviews FROM b WHERE rating IS NOT NULL GROUP BY staff_id, staff_name) q), '[]'::jsonb),
      'latest', coalesce((SELECT jsonb_agg(q ORDER BY q.at DESC) FROM (
        SELECT id AS booking_id, customer_name, service_name, staff_name, rating, comment, reviewed_at AS at FROM b WHERE rating IS NOT NULL ORDER BY reviewed_at DESC LIMIT 20) q), '[]'::jsonb)));
END $$;
CREATE FUNCTION scheduler.bookings_export(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE zone text := scheduler.tz(p_tenant);
BEGIN
  IF NOT scheduler.is_member(p_tenant) OR access.gate(p_tenant, 'scheduler.view') = 'deny' THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN RAISE EXCEPTION 'Choose up to a year'; END IF;
  IF (SELECT count(*) FROM scheduler.bookings x WHERE x.tenant_id = p_tenant AND x.starts_at >= p_from::timestamp AT TIME ZONE zone
      AND x.starts_at < (p_to + 1)::timestamp AT TIME ZONE zone) > 10000 THEN
    RAISE EXCEPTION 'There are more than 10,000 bookings in these dates. Choose a shorter time.';
  END IF;
  RETURN coalesce((SELECT jsonb_agg(q ORDER BY q.starts_at) FROM (
    SELECT x.starts_at, to_char(x.starts_at AT TIME ZONE zone, 'YYYY-MM-DD') AS date, to_char(x.starts_at AT TIME ZONE zone, 'HH24:MI') AS start,
      to_char(x.ends_at AT TIME ZONE zone, 'HH24:MI') AS "end", v.name AS service, coalesce(st.display_name, 'Former team member') AS staff,
      x.customer_name, x.customer_email, x.customer_phone, 1 + x.guests AS people, x.status, x.approval, x.attendance, x.source, x.campaign,
      x.cancel_reason, r.rating, r.comment
    FROM scheduler.bookings x JOIN scheduler.services v ON v.id = x.service_id
    LEFT JOIN scheduler.staff st ON st.tenant_id = x.tenant_id AND st.user_id = x.staff_id
    LEFT JOIN scheduler.reviews r ON r.booking_id = x.id
    WHERE x.tenant_id = p_tenant AND x.starts_at >= p_from::timestamp AT TIME ZONE zone AND x.starts_at < (p_to + 1)::timestamp AT TIME ZONE zone
    ORDER BY x.starts_at LIMIT 10000) q), '[]'::jsonb);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['service_extras_save(uuid,uuid,jsonb)', 'staff_photo_save(uuid,uuid,text)', 'booking_task(uuid,uuid,text,date)',
      'booking_lead(uuid,uuid)', 'stats_more(uuid,date,date)', 'bookings_export(uuid,date,date)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION scheduler.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION scheduler.%s TO authenticated', f);
  END LOOP;
END $$;

-- ------------------------------------------------------------------ repeats: every day, or the same date each month
SELECT pg_temp.patch_fn(f, 'NOT IN (''1'', ''2'', ''4'')', 'NOT IN (''1'', ''2'', ''4'', ''day'', ''month'')'),
  pg_temp.patch_fn(f, 'every := (p_data->>''every_weeks'')::int;', 'every := CASE WHEN p_data->>''every_weeks'' IN (''1'', ''2'', ''4'') THEN (p_data->>''every_weeks'')::int END;'),
  pg_temp.patch_fn(f, 'day := first_day + i * every * 7;',
    'day := CASE p_data->>''every_weeks'' WHEN ''day'' THEN first_day + i WHEN ''month'' THEN (first_day + make_interval(months => i))::date ELSE first_day + i * every * 7 END;'),
  -- One email for the whole series, written once every date is known
  pg_temp.patch_fn(f, '  FOR i IN 0 .. times - 1 LOOP', E'  PERFORM set_config(''scheduler.quiet'', ''1'', true);\n  FOR i IN 0 .. times - 1 LOOP'),
  pg_temp.patch_fn(f, '  RETURN json_build_object(''made'', made,', E'  PERFORM set_config(''scheduler.quiet'', '''', true);\n  PERFORM scheduler.booking_mail((SELECT (x->>''id'')::uuid FROM jsonb_array_elements(made) x\n    WHERE (x->>''starts_at'')::timestamptz > now() ORDER BY (x->>''starts_at'')::timestamptz LIMIT 1), ''confirmation'');\n  RETURN json_build_object(''made'', made,')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, '  FOR row_id IN SELECT id', E'  PERFORM set_config(''scheduler.quiet'', ''1'', true);\n  FOR row_id IN SELECT id'),
  pg_temp.patch_fn(f, '  RETURN json_build_object(''cancelled'', n);', E'  PERFORM set_config(''scheduler.quiet'', '''', true);\n  IF n > 0 THEN\n    PERFORM scheduler.booking_mail((SELECT x.id FROM scheduler.bookings x WHERE x.tenant_id = p_tenant AND x.repeat_group = b.repeat_group\n      AND x.status = ''cancelled'' AND x.cancelled_at = now() AND x.starts_at > now() ORDER BY x.starts_at LIMIT 1), ''cancelled'', CASE WHEN n > 1 THEN ''series'' END);\n  END IF;\n  RETURN json_build_object(''cancelled'', n);')
FROM (SELECT 'scheduler.cancel_repeats(uuid,uuid,text)'::regprocedure AS f) x;

-- ------------------------------------------------------------------ two faults that were already live
-- 1. Postgres allows at most 255 in a {n,m} pattern, so every check of a video link raised an error and no Zoom,
--    Meet or Teams link could ever be saved.
ALTER TABLE scheduler.bookings DROP CONSTRAINT bookings_video_url_check,
  ADD CONSTRAINT bookings_video_url_check CHECK (length(video_url) BETWEEN 12 AND 1003 AND video_url ~ '^https://[^\s]+$');
ALTER TABLE scheduler.video_settings DROP CONSTRAINT video_settings_custom_link_check,
  ADD CONSTRAINT video_settings_custom_link_check CHECK (length(custom_link) BETWEEN 12 AND 1003 AND custom_link ~ '^https://[^\s]+$');
SELECT pg_temp.patch_fn('scheduler.booking_srv_set_external(text,uuid,text,text,text)', 'p_video_url !~ ''^https://[^\s]{4,995}$''',
  '(p_video_url !~ ''^https://[^\s]+$'' OR length(p_video_url) NOT BETWEEN 12 AND 1003)')
  -- the undo keeps this fix, so it may already be there
  WHERE strpos(pg_get_functiondef('scheduler.booking_srv_set_external(text,uuid,text,text,text)'::regprocedure), '{4,995}') > 0;
SELECT pg_temp.patch_fn('scheduler.video_settings_save(uuid,jsonb)', 'v_link !~ ''^https://[^\s]{4,995}$''',
  '(v_link !~ ''^https://[^\s]+$'' OR length(v_link) NOT BETWEEN 12 AND 1003)')
  -- the undo keeps this fix, so it may already be there
  WHERE strpos(pg_get_functiondef('scheduler.video_settings_save(uuid,jsonb)'::regprocedure), '{4,995}') > 0;
-- 2. A company that never picked a time zone gets its country's (scheduler.tz), but free times still used the raw
--    setting, UTC. Opening hours of 9 to 5 were offered as 9 to 5 UTC and confirmed in local time.
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'zone := coalesce(s.time_zone, ''UTC'');', 'zone := scheduler.tz(p_tenant);');
SELECT pg_temp.patch_fn('public.book_slot(text,uuid,uuid,timestamptz,jsonb)', '(p_start AT TIME ZONE s.time_zone)::date', '(p_start AT TIME ZONE scheduler.tz(s.tenant_id))::date');
SELECT pg_temp.patch_fn('public.booking_page(text)', '''time_zone'', s.time_zone,', '''time_zone'', scheduler.tz(s.tenant_id),'),
  pg_temp.patch_fn('public.booking_page(text)', 'now() AT TIME ZONE s.time_zone', 'now() AT TIME ZONE scheduler.tz(s.tenant_id)');
SELECT pg_temp.patch_fn('scheduler.overview(uuid)', 'now() AT TIME ZONE s.time_zone', 'now() AT TIME ZONE scheduler.tz(p_tenant)');
SELECT pg_temp.patch_fn('core.msg_booking_data(scheduler.bookings)', 'coalesce(st.time_zone, ''UTC'')', 'scheduler.tz(b.tenant_id)', 2);

-- ------------------------------------------------------------------ files on a booking (private, team only)
SELECT pg_temp.patch_fn('core.attachment_module(text)', 'WHEN ''item'' THEN ''inventory''', 'WHEN ''item'' THEN ''inventory'' WHEN ''booking'' THEN ''scheduler''');
SELECT pg_temp.patch_fn('core.attachment_record_tenant(text,uuid)', '(SELECT tenant_id FROM accounting.invoices WHERE id = p_id)',
  E'(SELECT tenant_id FROM accounting.invoices WHERE id = p_id)\n    WHEN ''booking'' THEN (SELECT tenant_id FROM scheduler.bookings WHERE id = p_id)');
ALTER TABLE core.attachments DROP CONSTRAINT attachments_record_type_check,
  ADD CONSTRAINT attachments_record_type_check CHECK (record_type = ANY ('{customer,vendor,deal,quote,purchase_order,item,bill,invoice,booking}'::text[]));

-- ------------------------------------------------------------------ API keys can be limited to bookings (the gateway now lists them)
SELECT pg_temp.patch_fn('public.access_api_key_update(uuid,uuid,text[],timestamptz,boolean)', '''deals'', ''leads'')', '''deals'', ''leads'', ''bookings'')'),
  pg_temp.patch_fn('public.access_api_key_update(uuid,uuid,text[],timestamptz,boolean)', 'items, deals and leads', 'items, deals, leads and bookings');

-- ------------------------------------------------------------------ the free plan's module locks (9180) cover the new screens' calls too
DO $$ BEGIN
  IF to_regclass('sysadmin.module_calls') IS NULL THEN RETURN; END IF;
  INSERT INTO sysadmin.module_calls (schema_name, name, kind, modules)
    SELECT 'scheduler', n, 'f', '{scheduler}' FROM unnest('{decide_booking,booking_task,booking_lead,bookings_export,stats_more,service_extras_save,staff_photo_save,
      video_settings_save,video_settings_get,calendar_connections_list,calendar_connection_set,calendar_disconnect,calendar_app_save,calendar_app_remove}'::text[]) n
    ON CONFLICT (schema_name, name, kind) DO NOTHING;
END $$;

NOTIFY pgrst, 'reload schema';
