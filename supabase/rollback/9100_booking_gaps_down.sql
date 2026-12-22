-- Undo 9100. Puts the changed functions back word for word, then drops what was added.
-- LOSES DATA: reviews, approval decisions, guest numbers, photos and the emails of the new kinds. Files attached to bookings
-- must be removed first; the check near the end stops the undo while any exist.

CREATE OR REPLACE FUNCTION pg_temp.patch_fn(p_fn regprocedure, p_old text, p_new text, p_times int DEFAULT 1)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE def text := pg_get_functiondef(p_fn); found int;
BEGIN
  found := (length(def) - length(replace(def, p_old, ''))) / length(p_old);
  IF found <> p_times THEN RAISE EXCEPTION '9100 down: expected % of "%" in %, found %', p_times, left(p_old, 80), p_fn, found; END IF;
  EXECUTE replace(def, p_old, p_new);
END $$;

SELECT pg_temp.patch_fn('public.access_api_key_update(uuid,uuid,text[],timestamptz,boolean)', 'items, deals, leads and bookings', 'items, deals and leads');
SELECT pg_temp.patch_fn('public.access_api_key_update(uuid,uuid,text[],timestamptz,boolean)', '''deals'', ''leads'', ''bookings'')', '''deals'', ''leads'')');
SELECT pg_temp.patch_fn('core.attachment_record_tenant(text,uuid)', E'(SELECT tenant_id FROM accounting.invoices WHERE id = p_id)\n    WHEN ''booking'' THEN (SELECT tenant_id FROM scheduler.bookings WHERE id = p_id)', '(SELECT tenant_id FROM accounting.invoices WHERE id = p_id)');
SELECT pg_temp.patch_fn('core.attachment_module(text)', 'WHEN ''item'' THEN ''inventory'' WHEN ''booking'' THEN ''scheduler''', 'WHEN ''item'' THEN ''inventory''');
SELECT pg_temp.patch_fn('core.msg_booking_data(scheduler.bookings)', 'scheduler.tz(b.tenant_id)', 'coalesce(st.time_zone, ''UTC'')', 2);
SELECT pg_temp.patch_fn('scheduler.overview(uuid)', 'now() AT TIME ZONE scheduler.tz(p_tenant)', 'now() AT TIME ZONE s.time_zone');
SELECT pg_temp.patch_fn('public.booking_page(text)', 'now() AT TIME ZONE scheduler.tz(s.tenant_id)', 'now() AT TIME ZONE s.time_zone');
SELECT pg_temp.patch_fn('public.booking_page(text)', '''time_zone'', scheduler.tz(s.tenant_id),', '''time_zone'', s.time_zone,');
SELECT pg_temp.patch_fn('public.book_slot(text,uuid,uuid,timestamptz,jsonb)', '(p_start AT TIME ZONE scheduler.tz(s.tenant_id))::date', '(p_start AT TIME ZONE s.time_zone)::date');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'zone := scheduler.tz(p_tenant);', 'zone := coalesce(s.time_zone, ''UTC'');');
SELECT pg_temp.patch_fn(f, E'  PERFORM set_config(''scheduler.quiet'', '''', true);\n  IF n > 0 THEN\n    PERFORM scheduler.booking_mail((SELECT x.id FROM scheduler.bookings x WHERE x.tenant_id = p_tenant AND x.repeat_group = b.repeat_group\n      AND x.status = ''cancelled'' AND x.cancelled_at = now() AND x.starts_at > now() ORDER BY x.starts_at LIMIT 1), ''cancelled'', CASE WHEN n > 1 THEN ''series'' END);\n  END IF;\n  RETURN json_build_object(''cancelled'', n);', '  RETURN json_build_object(''cancelled'', n);')
FROM (SELECT 'scheduler.cancel_repeats(uuid,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'  PERFORM set_config(''scheduler.quiet'', ''1'', true);\n  FOR row_id IN SELECT id', '  FOR row_id IN SELECT id')
FROM (SELECT 'scheduler.cancel_repeats(uuid,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'  PERFORM set_config(''scheduler.quiet'', '''', true);\n  PERFORM scheduler.booking_mail((SELECT (x->>''id'')::uuid FROM jsonb_array_elements(made) x\n    WHERE (x->>''starts_at'')::timestamptz > now() ORDER BY (x->>''starts_at'')::timestamptz LIMIT 1), ''confirmation'');\n  RETURN json_build_object(''made'', made,', '  RETURN json_build_object(''made'', made,')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'  PERFORM set_config(''scheduler.quiet'', ''1'', true);\n  FOR i IN 0 .. times - 1 LOOP', '  FOR i IN 0 .. times - 1 LOOP')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'day := CASE p_data->>''every_weeks'' WHEN ''day'' THEN first_day + i WHEN ''month'' THEN (first_day + make_interval(months => i))::date ELSE first_day + i * every * 7 END;', 'day := first_day + i * every * 7;')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'every := CASE WHEN p_data->>''every_weeks'' IN (''1'', ''2'', ''4'') THEN (p_data->>''every_weeks'')::int END;', 'every := (p_data->>''every_weeks'')::int;')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'NOT IN (''1'', ''2'', ''4'', ''day'', ''month'')', 'NOT IN (''1'', ''2'', ''4'')')
FROM (SELECT 'scheduler.create_repeat_bookings(uuid,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'j.status, j.site_address, NULL, NULL', 'j.status, j.site_address, NULL')
FROM (SELECT p.oid::regprocedure AS f FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'marketing' AND p.proname = 'portal_bookings') x;
SELECT pg_temp.patch_fn(f, E'coalesce(b.location_detail, b.location_type) AS place, NULL::text AS who,\n           (SELECT k.token FROM scheduler.booking_tokens k WHERE k.booking_id = b.id AND b.status = ''booked''\n             AND (b.starts_at > now() OR scheduler.can_review(b)) AND (b.contact_id = me.w_contact OR lower(b.customer_email) = me.w_email)) AS manage', 'coalesce(b.location_detail, b.location_type) AS place, NULL::text AS who')
FROM (SELECT p.oid::regprocedure AS f FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'marketing' AND p.proname = 'portal_bookings') x;
SELECT pg_temp.patch_fn('scheduler.overview(uuid)', '''is_bookable'', coalesce(st.is_bookable, false), ''photo_url'', st.photo_url,', '''is_bookable'', coalesce(st.is_bookable, false),');
SELECT pg_temp.patch_fn(f, '''company'', t.name, ''logo_path'', (SELECT d.logo_path FROM accounting.document_branding d WHERE d.tenant_id = s.tenant_id), ''time_zone''', '''company'', t.name, ''time_zone''')
FROM (SELECT 'public.booking_page(text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'json_build_object(''id'', st.id, ''name'', st.display_name, ''photo_url'', st.photo_url)', 'json_build_object(''id'', st.id, ''name'', st.display_name)')
FROM (SELECT 'public.booking_page(text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, '''capacity'', v.capacity, ''questions'', v.questions, ''needs_approval'', v.needs_approval, ''max_guests'', v.max_guests, ''image_url'', v.image_url,', '''capacity'', v.capacity, ''questions'', v.questions,')
FROM (SELECT 'public.booking_page(text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('scheduler.booking_json(uuid)', E'''has_started'', b.starts_at <= now(), ''approval'', b.approval, ''guests'', b.guests, ''video_coming'', scheduler.video_coming(b), ''lead_id'', b.lead_id,\n    ''rating'', (SELECT r.rating FROM scheduler.reviews r WHERE r.booking_id = b.id),\n    ''review_comment'', (SELECT r.comment FROM scheduler.reviews r WHERE r.booking_id = b.id),', '''has_started'', b.starts_at <= now(),');
SELECT pg_temp.patch_fn('scheduler.booking_json(uuid)', 'scheduler.room_for(b, m.room_url)', 'coalesce(m.room_url, b.video_url)');
SELECT pg_temp.patch_fn('public.booking_ics(text)', 'CASE WHEN b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' THEN scheduler.room_for(b, m.room_url) END', 'CASE WHEN b.status = ''booked'' THEN m.room_url END', 2);
SELECT pg_temp.patch_fn('public.booking_ics(text)', 'b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND scheduler.room_for(b, m.room_url) IS NOT NULL THEN ''Video link: '' || scheduler.room_for(b, m.room_url)', 'b.status = ''booked'' AND m.room_url IS NOT NULL THEN ''Video link: '' || m.room_url || '' (Jitsi Meet)''');
SELECT pg_temp.patch_fn(f, E'''moves_left'', greatest(0, 3 - b.visitor_moves), ''approval'', b.approval, ''guests'', b.guests, ''video_coming'', scheduler.video_coming(b),\n    ''emailed'', EXISTS (SELECT 1 FROM scheduler.reminder_emails g WHERE g.booking_id = b.id AND g.kind IN (''confirmation'', ''requested'') AND g.status <> ''failed''),\n    ''can_review'', scheduler.can_review(b),\n    ''review'', (SELECT json_build_object(''rating'', r.rating, ''comment'', r.comment) FROM scheduler.reviews r WHERE r.booking_id = b.id),\n    ''book_again'', CASE WHEN v.is_active AND s.booking_enabled AND t.is_active IS NOT FALSE THEN json_build_object(''key'', s.booking_key, ''service'', v.id, ''staff'', st.id) END)', '''moves_left'', greatest(0, 3 - b.visitor_moves))')
FROM (SELECT 'scheduler.visitor_json(uuid)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'CASE WHEN b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' THEN scheduler.room_for(b, m.room_url) END', 'CASE WHEN b.status = ''booked'' THEN m.room_url END')
FROM (SELECT 'scheduler.visitor_json(uuid)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('integrations.on_booking()', '''source'', NEW.source, ''approval'', row_data->''approval'', ''guests'', row_data->''guests'',', '''source'', NEW.source,');
SELECT pg_temp.patch_fn('scheduler.cal_srv_oauth_complete(text,uuid,text,text,text,jsonb)', E'  UPDATE scheduler.bookings SET ext_sync_attempts = 0 WHERE tenant_id = p_tenant AND staff_id = c.user_id AND starts_at > now() AND ext_sync_attempts > 0;\n  RETURN scheduler.calendar_connection_json(c);', '  RETURN scheduler.calendar_connection_json(c);');
SELECT pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', 'CASE WHEN b.location_type = ''video'' AND (b.session_key IS NULL OR scheduler.video_provider_for(b.service_id) = ''custom_link'') THEN scheduler.video_provider_for(b.service_id) END AS provider', 'CASE WHEN b.location_type = ''video'' THEN scheduler.video_provider_for(b.service_id) END AS provider');
SELECT pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', '(vp.provider IS NOT NULL AND b.video_url IS NULL) OR b.external_event_ids ? ''zoom''', '(vp.provider IS NOT NULL AND b.video_url IS NULL)');
SELECT pg_temp.patch_fn('scheduler.booking_srv_pending_sync(text,integer,uuid)', '(b.status = ''booked'' AND (b.approval IS DISTINCT FROM ''pending'' OR b.external_event_ids <> ''{}''::jsonb) AND (cn.id', '(b.status = ''booked'' AND (cn.id');
SELECT pg_temp.patch_fn('scheduler.follow_up(uuid,uuid)', E'''time_zone'', scheduler.tz(p_tenant),\n    ''to_approve'', coalesce((SELECT json_agg(scheduler.booking_json(x.id) ORDER BY x.starts_at) FROM (\n      SELECT b.id, b.starts_at FROM scheduler.bookings b\n      WHERE b.tenant_id = p_tenant AND b.status = ''booked'' AND b.approval = ''pending''\n        AND (p_staff IS NULL OR b.staff_id = p_staff)\n      ORDER BY b.starts_at LIMIT 200) x), ''[]''::json),', '''time_zone'', scheduler.tz(p_tenant),');
SELECT pg_temp.patch_fn('scheduler.follow_up(uuid,uuid)', 'b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.starts_at > now()', 'b.status = ''booked'' AND b.starts_at > now()');
SELECT pg_temp.patch_fn(f, E'IF NOT EXISTS (SELECT 1 FROM scheduler.bookings WHERE id = booking AND approval = ''pending'') THEN\n      dep := scheduler.booking_deposit(booking);\n      IF dep->>''pay_token'' IS NOT NULL THEN PERFORM scheduler.booking_mail(booking, ''confirmation''); END IF;\n    END IF;', 'dep := scheduler.booking_deposit(booking);')
FROM (SELECT 'public.book_slot(text,uuid,uuid,timestamptz,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'WHERE x.slot_start = p_start\n      AND (places = 1 OR coalesce(p_visitor->>''guests'', '''') !~ ''^\\d{1,3}$''\n        OR scheduler.seats_taken(scheduler.session_key_of(p_service, x.slot_staff, x.slot_start), NULL) + 1 + (p_visitor->>''guests'')::int <= places)', 'WHERE x.slot_start = p_start')
FROM (SELECT 'public.book_slot(text,uuid,uuid,timestamptz,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, '''campaign'', camp, ''guests'', p_visitor->>''guests'',', '''campaign'', camp,')
FROM (SELECT 'public.book_slot(text,uuid,uuid,timestamptz,jsonb)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('public.reschedule_booking_by_token(text,timestamptz)', E'  UPDATE scheduler.bookings SET approval = ''pending'' WHERE id = b.id\n    AND EXISTS (SELECT 1 FROM scheduler.services v WHERE v.id = b.service_id AND v.needs_approval);\n  PERFORM scheduler.do_move(b.id, p_start, b.staff_id, true);', '  PERFORM scheduler.do_move(b.id, p_start, b.staff_id, true);');
SELECT pg_temp.patch_fn('scheduler.reminder_settings_save(uuid,jsonb)', E'UPDATE scheduler.reminder_settings SET confirm_enabled = coalesce((p_data->>''confirm_enabled'')::boolean, confirm_enabled),\n    review_enabled = coalesce((p_data->>''review_enabled'')::boolean, review_enabled) WHERE tenant_id = p_tenant;\n  RETURN scheduler.reminder_overview(p_tenant);', 'RETURN scheduler.reminder_overview(p_tenant);');
SELECT pg_temp.patch_fn('scheduler.reminder_overview(uuid)', E'''recall_enabled'', coalesce(s.recall_enabled, false),\n    ''confirm_enabled'', coalesce(s.confirm_enabled, true),\n    ''review_enabled'', coalesce(s.review_enabled, false),', '''recall_enabled'', coalesce(s.recall_enabled, false),');
SELECT pg_temp.patch_fn('scheduler.queue_waiver_links()', 'WHERE b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.starts_at > now()', 'WHERE b.status = ''booked'' AND b.starts_at > now()');
SELECT pg_temp.patch_fn('scheduler.queue_waiver_links()', '        scheduler.mail_name(customer_name), service, to_char(', '        customer_name, service, to_char(');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', '        scheduler.mail_name(customer_name), CASE WHEN recall_months', '        customer_name, CASE WHEN recall_months');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', '        scheduler.mail_name(customer_name), service, coalesce(', '        customer_name, service, coalesce(');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', E'nullif(btrim(location_detail), ''''), '''') END,\n        coalesce((SELECT ''use this link: '' || accounting.app_url() || ''/book/cancel/'' || k.token FROM scheduler.booking_tokens k WHERE k.booking_id = due.id), ''reply to this email.''),\n        org)', E'nullif(btrim(location_detail), ''''), '''') END,\n        org)');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', 'If you need to change or cancel, please %s', 'If you need to change or cancel, please reply to this email.');
SELECT pg_temp.patch_fn('scheduler.queue_booking_reminders()', 'WHERE b.status = ''booked'' AND b.approval IS DISTINCT FROM ''pending'' AND b.reminded_at IS NULL', 'WHERE b.status = ''booked'' AND b.reminded_at IS NULL');
SELECT pg_temp.patch_fn('scheduler.booking_deposit(uuid)', 'round(svc.price * CASE WHEN svc.capacity > 1 THEN 1 + b.guests ELSE 1 END * svc.deposit_pct / 100, 2)', 'round(svc.price * svc.deposit_pct / 100, 2)');
SELECT pg_temp.patch_fn('scheduler.draft_invoice(uuid)', '''quantity'', CASE WHEN svc.capacity > 1 THEN 1 + b.guests ELSE 1 END, ''unit_price'', svc.price', '''quantity'', 1, ''unit_price'', svc.price');
SELECT pg_temp.patch_fn('scheduler.save_service(uuid,uuid,jsonb)', 'SELECT sum(CASE WHEN session_key IS NULL THEN 1 ELSE 1 + guests END)::int AS n FROM scheduler.bookings', 'SELECT count(*) AS n FROM scheduler.bookings');
SELECT pg_temp.patch_fn('scheduler.do_move(uuid,timestamptz,uuid,boolean)', 'CASE WHEN p_by_visitor AND b.approval = ''pending'' THEN ''Please approve or decline the new time: '' || b.customer_name WHEN p_by_visitor THEN b.customer_name || '' moved their booking''', 'CASE WHEN p_by_visitor THEN b.customer_name || '' moved their booking''');
SELECT pg_temp.patch_fn('scheduler.do_move(uuid,timestamptz,uuid,boolean)', 'IF scheduler.seats_taken(new_key, b.id) + 1 + b.guests > svc.capacity THEN', 'IF scheduler.seats_taken(new_key, b.id) >= svc.capacity THEN');
SELECT pg_temp.patch_fn(f, 'IF coalesce(svc.price, 0) > 0 AND NOT (p_source = ''public'' AND svc.needs_approval)', 'IF coalesce(svc.price, 0) > 0')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'CASE WHEN p_source = ''public'' AND svc.needs_approval THEN ''Please approve or decline: '' ELSE ''New booking: '' END || who', '''New booking: '' || who')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, '(taken + party)', '(taken + 1)', 2)
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'auth.uid(), camp, skey, given, party - 1)', 'auth.uid(), camp, skey, given)')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, 'campaign, session_key, answers, guests)', 'campaign, session_key, answers)')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'IF taken < svc.capacity AND taken + party > svc.capacity THEN\n      RAISE EXCEPTION ''Not enough places left at that time (% left). Please pick another time or bring fewer people.'', svc.capacity - taken;\n    END IF;\n    IF taken >= svc.capacity THEN', 'IF taken >= svc.capacity THEN')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'p_customer->''answers'', p_source = ''public'');\n'
    || '  party := 1 + scheduler.int_of(coalesce(nullif(btrim(p_customer->>''guests''), ''''), ''0''), 0, svc.max_guests,'
    || E'\n    CASE WHEN svc.max_guests = 0 THEN ''This service is for one person per booking'' ELSE ''You can bring up to '' || svc.max_guests || '' extra people'' END);', 'p_customer->''answers'', p_source = ''public'');')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn(f, E'  taken INT;\n  party INT;', '  taken INT;')
FROM (SELECT 'scheduler.place_booking(uuid,uuid,uuid,timestamptz,jsonb,uuid,text)'::regprocedure AS f) x;
SELECT pg_temp.patch_fn('scheduler.seats_taken(uuid,uuid)', 'coalesce(sum(1 + guests), 0)::int', 'count(*)::int');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'AND bb.ends_at > c.slot - svc.buffer_before_minutes * interval ''1 minute'')', 'AND bb.ends_at > c.slot)');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'tstzrange(c.slot - svc.buffer_before_minutes * interval ''1 minute'', c.slot + (svc.duration_minutes + svc.buffer_minutes) * interval ''1 minute'')', 'tstzrange(c.slot, c.slot + (svc.duration_minutes + svc.buffer_minutes) * interval ''1 minute'')');
SELECT pg_temp.patch_fn('scheduler.free_slots(uuid,uuid,uuid,date,date,boolean,uuid)', 'tstzrange(b.blocked_from, b.blocked_until)', 'tstzrange(b.starts_at, b.blocked_until)');

CREATE OR REPLACE FUNCTION core.msg_on_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'booked' AND NEW.starts_at > now() THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_confirmed', core.msg_booking_data(NEW), 'scheduler.bookings', NEW.id::text);
  ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM 'cancelled' AND NEW.status = 'cancelled' THEN
    PERFORM core.msg_event_safe(NEW.tenant_id, 'scheduler.booking_cancelled', core.msg_booking_data(NEW), 'scheduler.bookings', NEW.id::text);
  END IF;
  RETURN NEW;
END $function$;
DROP TRIGGER msg_booking_events ON scheduler.bookings;
CREATE TRIGGER msg_booking_events AFTER INSERT OR UPDATE OF status ON scheduler.bookings FOR EACH ROW EXECUTE FUNCTION core.msg_on_booking();
DROP TRIGGER mail_on_change ON scheduler.bookings;
DROP TRIGGER mail_on_token ON scheduler.booking_tokens;
DROP TRIGGER booking_before ON scheduler.bookings;
DROP FUNCTION public.review_booking_by_token(text, integer, text);
DROP FUNCTION scheduler.decide_booking(uuid, uuid, boolean, text);
DROP FUNCTION scheduler.service_extras_save(uuid, uuid, jsonb);
DROP FUNCTION scheduler.staff_photo_save(uuid, uuid, text);
DROP FUNCTION scheduler.booking_task(uuid, uuid, text, date);
DROP FUNCTION scheduler.booking_lead(uuid, uuid);
DROP FUNCTION scheduler.stats_more(uuid, date, date);
DROP FUNCTION scheduler.bookings_export(uuid, date, date);
DROP FUNCTION scheduler.mail_on_change();
DROP FUNCTION scheduler.mail_on_token();
DROP FUNCTION scheduler.booking_mail(uuid, text, text);
DROP FUNCTION scheduler.mail_name(text);
DROP FUNCTION scheduler.booking_before();
DROP FUNCTION scheduler.can_review(scheduler.bookings);
DROP FUNCTION scheduler.room_for(scheduler.bookings, text);
DROP FUNCTION scheduler.video_coming(scheduler.bookings);
DROP FUNCTION scheduler.cal_srv_leftovers(text);
DROP FUNCTION scheduler.cal_srv_leftover_done(text, uuid, boolean);
DROP TABLE scheduler.calendar_leftovers;
DROP TABLE scheduler.reviews;
ALTER TABLE scheduler.bookings DROP CONSTRAINT no_double_booking,
  ADD CONSTRAINT no_double_booking EXCLUDE USING gist (staff_id WITH =, tstzrange(starts_at, blocked_until) WITH &&,
    COALESCE(session_key, id) WITH <>) WHERE (status = 'booked');
ALTER TABLE scheduler.bookings DROP COLUMN approval, DROP COLUMN approval_at, DROP COLUMN approval_by, DROP COLUMN guests, DROP COLUMN blocked_from, DROP COLUMN lead_id;
ALTER TABLE scheduler.services DROP COLUMN needs_approval, DROP COLUMN buffer_before_minutes, DROP COLUMN max_guests, DROP COLUMN image_url;
ALTER TABLE scheduler.staff DROP COLUMN photo_url;
ALTER TABLE scheduler.reminder_settings DROP COLUMN confirm_enabled, DROP COLUMN review_enabled;
DROP INDEX scheduler.idx_sched_reminder_emails_address;
DELETE FROM scheduler.reminder_emails WHERE kind NOT IN ('appointment', 'recall', 'waiver');
ALTER TABLE scheduler.reminder_emails DROP CONSTRAINT reminder_emails_kind_check,
  ADD CONSTRAINT reminder_emails_kind_check CHECK (kind = ANY ('{appointment,recall,waiver}'::text[]));
-- The video link checks stay fixed: the old ones could not accept any link.
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM core.attachments WHERE record_type = 'booking') THEN RAISE EXCEPTION 'Files are attached to bookings. Remove them before undoing 9100.'; END IF;
END $$;
ALTER TABLE core.attachments DROP CONSTRAINT attachments_record_type_check,
  ADD CONSTRAINT attachments_record_type_check CHECK (record_type = ANY ('{customer,vendor,deal,quote,purchase_order,item,bill,invoice}'::text[]));

DO $$ BEGIN
  IF to_regclass('sysadmin.module_calls') IS NULL THEN RETURN; END IF;
  DELETE FROM sysadmin.module_calls WHERE schema_name = 'scheduler' AND kind = 'f' AND modules = '{scheduler}' AND name = ANY ('{decide_booking,booking_task,booking_lead,bookings_export,stats_more,service_extras_save,staff_photo_save,video_settings_save,video_settings_get,calendar_connections_list,calendar_connection_set,calendar_disconnect,calendar_app_save,calendar_app_remove}'::text[]);
END $$;

NOTIFY pgrst, 'reload schema';
