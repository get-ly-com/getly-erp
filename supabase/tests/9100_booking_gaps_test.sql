-- Behaviour tests for migration 9100. Run inside a transaction on a local copy and roll back; never on the live database.
-- Each check raises on failure, so psql -v ON_ERROR_STOP=1 stops at the first problem.
CREATE FUNCTION pg_temp.ok(p boolean, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', what; END IF; RAISE INFO 'ok  %', what; END $$;
CREATE FUNCTION pg_temp.fails(q text, pattern text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE q; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ~* pattern THEN RAISE INFO 'ok  %', what; RETURN; END IF;
    RAISE EXCEPTION 'FAILED: % (got: %)', what, SQLERRM;
  END;
  RAISE EXCEPTION 'FAILED: % (nothing was refused)', what;
END $$;
CREATE FUNCTION pg_temp.mail(b uuid, k text) RETURNS text LANGUAGE sql AS $$ SELECT subject || E'\n' || body FROM scheduler.reminder_emails WHERE booking_id = b AND kind = k $$;

DO $$
DECLARE
  ten uuid; own uuid; other_ten uuid; svc uuid; grp uuid; pend uuid; staff_pub uuid; r jsonb; r2 jsonb; tok text; b1 uuid; b2 uuid; b3 uuid;
  bkey text := 'testkey' || substr(md5(random()::text), 1, 17); d date := current_date + 7; d2 date; z text := 'UTC'; n int; t timestamptz; mt uuid; key0 text;
BEGIN
  PERFORM vault.create_secret('re_' || md5(random()::text), 'resend_api_key') WHERE NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key');
  PERFORM vault.create_secret('support@example.com', 'reminder_email_from') WHERE NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from');
  PERFORM pg_temp.ok(accounting.email_connected(), 'email looks connected in the test');

  SELECT m.tenant_id, m.user_id INTO ten, own FROM public.tenant_members m JOIN public.tenants tt ON tt.id = m.tenant_id
    WHERE m.role = 'owner' AND tt.is_active IS NOT FALSE AND NOT coalesce(demo.is_demo_tenant(m.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM scheduler.bookings x WHERE x.staff_id = m.user_id)
    ORDER BY m.tenant_id LIMIT 1;
  SELECT tenant_id INTO other_ten FROM public.tenant_members WHERE user_id <> own AND tenant_id <> ten LIMIT 1;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', own, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  PERFORM scheduler.ensure_settings(ten);
  UPDATE scheduler.settings SET booking_enabled = true, booking_key = bkey, time_zone = z, min_notice_minutes = 0, max_days_ahead = 90, slot_step_minutes = 30, draft_invoices = true WHERE tenant_id = ten;
  z := scheduler.tz(ten); UPDATE scheduler.settings SET time_zone = z WHERE tenant_id = ten;
  DELETE FROM hr.holidays WHERE tenant_id = ten; DELETE FROM core.msg_rules WHERE tenant_id = ten; DELETE FROM scheduler.reminder_settings WHERE tenant_id = ten;
  INSERT INTO scheduler.staff (tenant_id, user_id, display_name) VALUES (ten, own, 'Sam Test') ON CONFLICT (tenant_id, user_id) DO UPDATE SET is_bookable = true;
  DELETE FROM scheduler.hours WHERE tenant_id = ten AND user_id = own;
  INSERT INTO scheduler.hours (tenant_id, user_id, weekday, start_time, end_time) SELECT ten, own, g, '08:00', '18:00' FROM generate_series(0, 6) g;
  SELECT id INTO staff_pub FROM scheduler.staff WHERE tenant_id = ten AND user_id = own;
  INSERT INTO scheduler.services (tenant_id, name, duration_minutes, price) VALUES (ten, 'T one', 30, 50) RETURNING id INTO svc;
  INSERT INTO scheduler.services (tenant_id, name, duration_minutes, price, capacity) VALUES (ten, 'T group', 60, 20, 6) RETURNING id INTO grp;
  INSERT INTO scheduler.services (tenant_id, name, duration_minutes, price, deposit_pct) VALUES (ten, 'T ask', 30, 100, 50) RETURNING id INTO pend;

  -- settings
  r := scheduler.service_extras_save(ten, pend, '{"needs_approval":true}');
  PERFORM pg_temp.ok((r->>'needs_approval')::boolean, 'approval can be switched on for a service');
  PERFORM scheduler.service_extras_save(ten, grp, '{"max_guests":3,"image_url":"https://example.com/a.png"}');
  PERFORM scheduler.service_extras_save(ten, svc, '{"buffer_before_minutes":15}');
  PERFORM pg_temp.fails(format('select scheduler.service_extras_save(%L,%L,%L)', ten, svc, '{"image_url":"javascript:alert(1)"}'), 'https', 'a photo must be an https link');
  PERFORM pg_temp.fails(format('select scheduler.service_extras_save(%L,%L,%L)', ten, svc, '{"max_guests":999}'), '0 to 50', 'too many guests refused');
  PERFORM scheduler.staff_photo_save(ten, own, 'https://example.com/s.png');
  r := public.booking_page(bkey)::jsonb;
  PERFORM pg_temp.ok(EXISTS (SELECT 1 FROM jsonb_array_elements(r->'services') s WHERE s->>'id' = grp::text AND s->>'image_url' = 'https://example.com/a.png' AND (s->>'max_guests')::int = 3
    AND s->'staff'->0->>'photo_url' = 'https://example.com/s.png'), 'the booking page gets photos and guest limits');

  -- plain booking + buffer before + confirmation email
  t := (d + time '10:00') AT TIME ZONE z;
  r := public.book_slot(bkey, svc, staff_pub, t, '{"name":"Ann Lee","email":"ann@example.com"}')::jsonb;
  tok := r->>'token'; SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = tok;
  PERFORM pg_temp.ok(r->'approval' = 'null'::jsonb AND r->>'status' = 'booked', 'a plain booking is booked at once');
  PERFORM pg_temp.ok((SELECT blocked_from = starts_at - interval '15 minutes' FROM scheduler.bookings WHERE id = b1), 'time before is held');
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM scheduler.free_slots(ten, svc, own, d, d, true, NULL) WHERE slot_start IN (t, t + interval '30 minutes', t - interval '30 minutes')), 'neighbouring slots respect time before');
  PERFORM pg_temp.ok(EXISTS (SELECT 1 FROM scheduler.free_slots(ten, svc, own, d, d, true, NULL) WHERE slot_start = t + interval '60 minutes'), 'the slot after that is free');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'confirmation') LIKE '%Hello Ann Lee%confirmed%/book/cancel/' || tok || '%', 'confirmation email carries the manage link');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'review') IS NULL, 'no review email yet');

  -- a name with a link in it never reaches the email
  r := public.book_slot(bkey, svc, staff_pub, (d + time '14:00') AT TIME ZONE z, '{"name":"Win now http://bad.example","email":"victim@example.com"}')::jsonb;
  SELECT booking_id INTO b2 FROM scheduler.booking_tokens WHERE token = r->>'token';
  PERFORM pg_temp.ok(pg_temp.mail(b2, 'confirmation') NOT LIKE '%bad.example%' AND pg_temp.mail(b2, 'confirmation') LIKE '%Hello there%', 'a link typed as a name is left out of the email');

  -- move
  INSERT INTO scheduler.reminder_emails (tenant_id, booking_id, kind, to_address, subject, body, status) VALUES (ten, b1, 'appointment', 'ann@example.com', 'x', 'x', 'sent');
  r := public.reschedule_booking_by_token(tok, (d + time '12:00') AT TIME ZONE z)::jsonb;
  PERFORM pg_temp.ok((SELECT blocked_from = starts_at - interval '15 minutes' FROM scheduler.bookings WHERE id = b1), 'a move keeps the time before');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'moved') LIKE '%12:00%' AND pg_temp.mail(b1, 'appointment') IS NULL, 'a move is emailed and the old reminder cleared');
  UPDATE scheduler.reminder_emails SET status = 'sent' WHERE booking_id = b1 AND kind = 'moved';
  PERFORM public.reschedule_booking_by_token(tok, (d + time '16:00') AT TIME ZONE z);
  PERFORM pg_temp.ok((SELECT status = 'queued' AND body LIKE '%16:00%' FROM scheduler.reminder_emails WHERE booking_id = b1 AND kind = 'moved'), 'a second move is emailed again');
  -- reminders
  PERFORM scheduler.reminder_settings_save(ten, '{"appointment_enabled":true,"hours_before":"168","review_enabled":true}');
  PERFORM scheduler.queue_booking_reminders();
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'appointment') IS NULL OR pg_temp.mail(b1, 'appointment') LIKE '%use this link: %' || tok || '%', 'the reminder carries the manage link');
  PERFORM pg_temp.ok((scheduler.reminder_overview(ten)->>'confirm_enabled')::boolean, 'saving without the new field leaves confirmations on');
  -- cancel
  PERFORM public.cancel_booking_by_token(tok, 'cheap pills http://spam.example');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'cancelled') LIKE '%cancelled%' AND pg_temp.mail(b1, 'cancelled') NOT LIKE '%spam%', 'a cancellation is emailed without the typed reason');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'confirmation') IS NULL, 'the unsent confirmation is dropped');

  -- guests in a group: 6 places
  t := (d + 1 + time '10:00') AT TIME ZONE z;
  r := public.book_slot(bkey, grp, staff_pub, t, '{"name":"G One","email":"g1@example.com","guests":"3"}')::jsonb;
  SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = r->>'token';
  PERFORM pg_temp.ok((SELECT scheduler.seats_taken(session_key, NULL) = 4 FROM scheduler.bookings WHERE id = b1), 'guests take places');
  PERFORM pg_temp.ok((SELECT (i.line_items->0->>'quantity')::numeric = 4 FROM scheduler.bookings k JOIN accounting.invoices i ON i.id = k.invoice_id WHERE k.id = b1), 'a group booking is invoiced per person');
  PERFORM pg_temp.fails(format('select public.book_slot(%L,%L,%L,%L,%L)', bkey, grp, staff_pub, t, '{"name":"G Two","email":"g2@example.com","guests":"2"}'), 'no longer free|not enough places', 'a party that does not fit is refused');
  r := public.book_slot(bkey, grp, staff_pub, t, '{"name":"G Two","email":"g2@example.com","guests":"1"}')::jsonb;
  PERFORM pg_temp.ok((SELECT scheduler.seats_taken(session_key, NULL) = 6 FROM scheduler.bookings WHERE id = b1), 'the last two places can be taken');
  PERFORM pg_temp.fails(format('select public.book_slot(%L,%L,%L,%L,%L)', bkey, grp, staff_pub, t, '{"name":"G Three","email":"g3@example.com"}'), 'no longer free|full', 'a full session is refused');
  PERFORM pg_temp.fails(format('select public.book_slot(%L,%L,%L,%L,%L)', bkey, grp, staff_pub, t + interval '2 hours', '{"name":"G Four","email":"g4@example.com","guests":"9"}'), 'no longer free|extra people', 'more guests than allowed is refused');
  PERFORM pg_temp.fails(format('select public.book_slot(%L,%L,%L,%L,%L)', bkey, grp, staff_pub, t + interval '2 hours', '{"name":"G Four","email":"g4@example.com","guests":"-1"}'), 'extra people', 'a negative number of guests is refused');
  PERFORM pg_temp.fails(format('select public.book_slot(%L,%L,%L,%L,%L)', bkey, svc, staff_pub, t + interval '5 hours', '{"name":"X","email":"x1@example.com","guests":"1"}'), 'one person', 'guests need the service to allow them');

  -- approval
  t := (d + 2 + time '10:00') AT TIME ZONE z;
  r := public.book_slot(bkey, pend, staff_pub, t, '{"name":"Pat","email":"pat@example.com"}')::jsonb; tok := r->>'token';
  SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = tok;
  PERFORM pg_temp.ok(r->>'approval' = 'pending' AND r->'deposit' IS NULL, 'a request waits and asks for no deposit yet');
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'requested') IS NOT NULL AND pg_temp.mail(b1, 'confirmation') IS NULL, 'the customer is told it is a request');
  PERFORM pg_temp.ok((SELECT invoice_id IS NULL FROM scheduler.bookings WHERE id = b1), 'no draft invoice before the yes');
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM scheduler.free_slots(ten, pend, own, d + 2, d + 2, true, NULL) WHERE slot_start = t), 'the time is held while waiting');
  PERFORM scheduler.queue_booking_reminders();
  PERFORM pg_temp.ok(pg_temp.mail(b1, 'appointment') IS NULL, 'a request gets no reminder');
  PERFORM pg_temp.ok(jsonb_array_length(scheduler.follow_up(ten, NULL)::jsonb->'to_approve') = 1, 'it shows in the approval list');
  r := scheduler.decide_booking(ten, b1, true)::jsonb;
  PERFORM pg_temp.ok(r->>'approval' = 'approved' AND pg_temp.mail(b1, 'confirmation') IS NOT NULL, 'approving confirms by email');
  PERFORM pg_temp.ok((SELECT deposit_invoice_id IS NOT NULL FROM scheduler.bookings WHERE id = b1), 'approving asks for the deposit');
  PERFORM pg_temp.ok((SELECT invoice_id IS NOT NULL FROM scheduler.bookings WHERE id = b1), 'approving drafts the invoice');
  PERFORM pg_temp.fails(format('select scheduler.decide_booking(%L,%L,true)', ten, b1), 'isn''t waiting', 'it can only be decided once');
  PERFORM public.reschedule_booking_by_token(tok, t + interval '2 hours');
  PERFORM pg_temp.ok((SELECT approval = 'pending' FROM scheduler.bookings WHERE id = b1) AND pg_temp.mail(b1, 'moved') LIKE '%request for a new time%', 'a new time asks again');
  r := scheduler.decide_booking(ten, b1, false, 'We are full that week.')::jsonb;
  PERFORM pg_temp.ok(r->>'status' = 'cancelled' AND r->>'approval' = 'declined' AND pg_temp.mail(b1, 'declined') LIKE '%full that week%' AND pg_temp.mail(b1, 'cancelled') IS NULL, 'declining frees the time and says why');
  r := scheduler.create_booking(ten, jsonb_build_object('service_id', pend, 'staff_id', own, 'date', d + 2, 'time', '15:00', 'name', 'By phone', 'email', 'ph@example.com'))::jsonb;
  PERFORM pg_temp.ok(r->'approval' = 'null'::jsonb, 'a booking made by the team needs no approval');
  b3 := (r->>'id')::uuid;

  -- other companies and viewers
  PERFORM pg_temp.fails(format('select scheduler.decide_booking(%L,%L,true)', other_ten, b3), 'not found|not allowed|can''t', 'another company can''t decide it');
  PERFORM pg_temp.fails(format('select scheduler.bookings_export(%L,%L,%L)', other_ten, d, d), 'not found', 'another company''s bookings can''t be exported');

  -- company's own message rule replaces ours
  INSERT INTO core.msg_rules (tenant_id, event_key, name, channels, email_subject, email_body) VALUES (ten, 'scheduler.booking_confirmed', 'mine', '{email}', 's', 'b');
  r := public.book_slot(bkey, svc, staff_pub, (d + 3 + time '10:00') AT TIME ZONE z, '{"name":"Rule","email":"rule@example.com"}')::jsonb;
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM scheduler.reminder_emails WHERE to_address = 'rule@example.com'), 'no second email when the company has its own rule');
  PERFORM pg_temp.fails(format('select public.review_booking_by_token(%L,5,null)', r->>'token'), 'can''t be reviewed', 'no review before the visit, also without approval');
  -- its rule never says "confirmed" to someone who was declined, and says it again after a second yes
  r := public.book_slot(bkey, pend, staff_pub, (d + 4 + time '10:00') AT TIME ZONE z, '{"name":"No","email":"no@example.com"}')::jsonb;
  SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = r->>'token';
  PERFORM scheduler.decide_booking(ten, b1, false);
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM core.msg_outbox WHERE tenant_id = ten AND source_id LIKE b1::text || '%'), 'a declined customer is never told it is confirmed');
  r := public.book_slot(bkey, pend, staff_pub, (d + 4 + time '10:00') AT TIME ZONE z, '{"name":"Twice","email":"twice@example.com"}')::jsonb; tok := r->>'token';
  SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = tok;
  PERFORM scheduler.decide_booking(ten, b1, true);
  PERFORM public.reschedule_booking_by_token(tok, (d + 4 + time '13:00') AT TIME ZONE z);
  PERFORM scheduler.decide_booking(ten, b1, true);
  SELECT count(*) INTO n FROM core.msg_outbox WHERE tenant_id = ten AND source_id LIKE b1::text || '%';
  PERFORM pg_temp.ok(n = 2, 'each yes is told to the customer');
  DELETE FROM core.msg_rules WHERE tenant_id = ten;

  -- repeats
  r := scheduler.create_repeat_bookings(ten, jsonb_build_object('service_id', svc, 'staff_id', own, 'date', d + 10, 'time', '09:00', 'name', 'Rep', 'email', 'rep@example.com', 'every_weeks', 'day', 'times', '3'))::jsonb;
  PERFORM pg_temp.ok(jsonb_array_length(r->'made') = 3 AND r->'made'->2->>'local_date' = (d + 12)::text, 'repeats every day');
  SELECT count(*) INTO n FROM scheduler.reminder_emails WHERE to_address = 'rep@example.com';
  PERFORM pg_temp.ok(n = 1 AND (SELECT body LIKE '%All your visits%' FROM scheduler.reminder_emails WHERE to_address = 'rep@example.com'), 'a series sends one email with every date');
  PERFORM scheduler.cancel_repeats(ten, (r->'made'->0->>'id')::uuid, NULL);
  SELECT count(*) INTO n FROM scheduler.reminder_emails WHERE to_address = 'rep@example.com' AND kind = 'cancelled';
  PERFORM pg_temp.ok(n = 1, 'cancelling a series sends one email');
  d2 := (date_trunc('month', now()) + interval '2 months')::date + 30;
  r := scheduler.create_repeat_bookings(ten, jsonb_build_object('service_id', svc, 'staff_id', own, 'date', d2, 'time', '09:00', 'name', 'Mon', 'every_weeks', 'month', 'times', '2'))::jsonb;
  PERFORM pg_temp.ok(r->'made'->1->>'local_date' = (d2 + interval '1 month')::date::text, 'repeats on the same date each month');

  -- after the visit: review
  UPDATE scheduler.bookings SET starts_at = now() - interval '2 hours', ends_at = now() - interval '90 minutes', blocked_until = now() - interval '90 minutes' WHERE id = b3;
  SELECT token INTO tok FROM scheduler.booking_tokens WHERE booking_id = b3;
  PERFORM scheduler.mark_attendance(ten, b3, 'attended');
  PERFORM pg_temp.ok(pg_temp.mail(b3, 'review') LIKE '%' || tok || '%', 'a visit asks for a review');
  PERFORM pg_temp.fails(format('select public.review_booking_by_token(%L,6,null)', tok), '1 to 5', 'six stars refused');
  r := public.review_booking_by_token(tok, 4, 'Good')::jsonb;
  PERFORM pg_temp.ok((r->'review'->>'rating')::int = 4 AND r->'book_again'->>'key' = bkey, 'the review is saved and book again offered');
  PERFORM public.review_booking_by_token(tok, 5, 'Great');
  r := scheduler.stats_more(ten, current_date - 1, current_date + 1);
  PERFORM pg_temp.ok((r->>'rating')::numeric = 5.0 AND (r->>'reviews')::int = 1, 'reports show the rating');
  PERFORM pg_temp.ok(jsonb_array_length(scheduler.bookings_export(ten, current_date - 1, current_date + 60)) >= 8, 'the export lists bookings');

  -- task and lead
  r := scheduler.booking_task(ten, b3, 'Call back', current_date);
  PERFORM pg_temp.ok(EXISTS (SELECT 1 FROM crm.activities WHERE id = (r->>'id')::uuid AND kind = 'task' AND owner_id = own), 'a task is made');
  r := scheduler.booking_lead(ten, b3); r2 := scheduler.booking_lead(ten, b3);
  PERFORM pg_temp.ok(r->>'id' = r2->>'id' AND (r2->>'existing')::boolean, 'a lead is made once');

  -- video link: the outside one wins
  INSERT INTO scheduler.services (tenant_id, name, duration_minutes, location_type) VALUES (ten, 'T video', 30, 'video') RETURNING id INTO svc;
  r := public.book_slot(bkey, svc, staff_pub, (d + 4 + time '10:00') AT TIME ZONE z, '{"name":"Vic","email":"vic@example.com"}')::jsonb; tok := r->>'token';
  PERFORM pg_temp.ok(r->>'room_url' LIKE 'https://meet.jit.si/%', 'the built-in room is used by default');
  UPDATE scheduler.bookings SET video_url = 'https://zoom.us/j/1' WHERE id = (SELECT booking_id FROM scheduler.booking_tokens WHERE token = tok);
  PERFORM pg_temp.ok(public.booking_by_token(tok)::jsonb->>'room_url' = 'https://zoom.us/j/1' AND public.booking_ics(tok) LIKE '%zoom.us/j/1%', 'a Zoom, Meet or Teams link wins');
  SELECT booking_id INTO b1 FROM scheduler.booking_tokens WHERE token = tok;
  UPDATE scheduler.bookings SET approval = 'pending' WHERE id = b1;
  PERFORM pg_temp.ok(public.booking_ics(tok) NOT LIKE '%zoom.us%' AND public.booking_ics(tok) NOT LIKE '%jit.si%', 'the calendar file hides the video link until approved');
  UPDATE scheduler.bookings SET approval = NULL WHERE id = b1;

  -- one room for everybody: while the company's own link is being made nobody is sent to another one
  INSERT INTO scheduler.calendar_connections (tenant_id, user_id, provider, email, token_secret_id) VALUES (ten, own, 'google', 'own@example.com', gen_random_uuid());
  UPDATE scheduler.bookings SET video_url = NULL WHERE id = b1;
  r := public.booking_by_token(tok)::jsonb;
  PERFORM pg_temp.ok(r->'room_url' = 'null'::jsonb AND (r->>'video_coming')::boolean AND scheduler.booking_json(b1)::jsonb->'room_url' = 'null'::jsonb, 'no room is given out while the Meet link is coming');
  UPDATE scheduler.bookings SET ext_sync_attempts = 5 WHERE id = b1;
  PERFORM pg_temp.ok(public.booking_by_token(tok)::jsonb->>'room_url' LIKE 'https://meet.jit.si/%', 'when no link can be made the built-in room is used');
  -- handed over: the event in the first calendar is queued for removal and its Meet link dropped
  UPDATE scheduler.bookings SET external_event_ids = '{"google":"ev1"}', video_url = 'https://meet.google.com/a', video_provider = 'google_meet' WHERE id = b1;
  UPDATE scheduler.bookings SET staff_id = NULL WHERE id = b1;
  PERFORM pg_temp.ok((SELECT external_event_ids = '{}'::jsonb AND video_url IS NULL FROM scheduler.bookings WHERE id = b1)
    AND EXISTS (SELECT 1 FROM scheduler.calendar_leftovers WHERE tenant_id = ten AND event_id = 'ev1'), 'a handed over booking leaves no event behind');
  UPDATE scheduler.bookings SET staff_id = own WHERE id = b1;
  PERFORM pg_temp.fails(format('update scheduler.bookings set video_url = %L where id = %L', 'http://zoom.us/j/1', b1), 'check constraint', 'a video link must be https');
  r := scheduler.video_settings_save(ten, '{"provider":"custom_link","custom_link":"https://whereby.com/room"}');
  PERFORM pg_temp.ok(r->>'custom_link' = 'https://whereby.com/room', 'the company''s own meeting link can be saved');
  -- the free times follow the company's country when no time zone was picked
  UPDATE scheduler.settings SET time_zone = 'UTC' WHERE tenant_id = ten;
  z := scheduler.tz(ten);
  PERFORM pg_temp.ok(z <> 'UTC' AND (SELECT min(slot_start) = (d + 6 + time '08:00') AT TIME ZONE z FROM scheduler.free_slots(ten, grp, own, d + 6, d + 6, true, NULL)), 'opening hours are local hours');
  PERFORM pg_temp.ok(public.booking_page(bkey)::jsonb->>'time_zone' = z, 'the page shows that same time zone');

  PERFORM pg_temp.ok(core.attachment_can_read(ten, 'booking', b3) AND NOT core.attachment_can_read(other_ten, 'booking', b3), 'files on a booking stay in the company');
  -- email problems never stop a booking
  UPDATE scheduler.settings SET booking_enabled = true WHERE tenant_id = ten;
  PERFORM scheduler.reminder_settings_save(ten, '{"hours_before":"24","confirm_enabled":false}');
  r := public.book_slot(bkey, grp, staff_pub, (d + 5 + time '10:00') AT TIME ZONE z, '{"name":"Off","email":"off@example.com"}')::jsonb;
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM scheduler.reminder_emails WHERE to_address = 'off@example.com'), 'confirmations can be switched off');
END $$;

-- Who may call what
SELECT pg_temp.ok(NOT has_function_privilege('anon', f, 'execute'), 'anon can''t call ' || f) FROM unnest(ARRAY['scheduler.decide_booking(uuid,uuid,boolean,text)',
  'scheduler.booking_mail(uuid,text,text)', 'scheduler.bookings_export(uuid,date,date)', 'scheduler.stats_more(uuid,date,date)', 'scheduler.service_extras_save(uuid,uuid,jsonb)',
  'scheduler.staff_photo_save(uuid,uuid,text)', 'scheduler.booking_task(uuid,uuid,text,date)', 'scheduler.booking_lead(uuid,uuid)']) f;
SELECT pg_temp.ok(NOT has_function_privilege('authenticated', 'scheduler.booking_mail(uuid,text,text)', 'execute'), 'signed-in people can''t send emails directly');
SELECT pg_temp.ok(NOT has_table_privilege('authenticated', 'scheduler.reviews', 'insert') AND NOT has_table_privilege('anon', 'scheduler.reviews', 'select'), 'reviews are only written by the booking link');
SELECT pg_temp.ok(scheduler.mail_name(n) = 'there', 'left out of emails: ' || n) FROM unnest(ARRAY['Claim it at evil.com, today', 'evil.com?x=1', 'http://a.b', 'evil.com', 'call 0501234567']) n;
SELECT pg_temp.ok(scheduler.mail_name(n) = n, 'kept in emails: ' || n) FROM unnest(ARRAY['Ann Lee', 'Dr. O''Neil', 'J. R. Smith', 'Zoë']) n;
