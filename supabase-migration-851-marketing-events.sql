-- 851: Events and webinars in Marketing (/saas/marketing/events). Round 6 item 2.
-- Builds on what migration 062 already made and never used: marketing.events, marketing.ticket_types and
-- marketing.registrations (tables only, no RPCs or pages), plus marketing.sends.event_id. This file extends them with
-- ALTER TABLE only and adds the RPCs, the public registration page functions and the reminder cron.
--
-- Events are in person, online or hybrid, with a title, summary, description, start and end in the event's own time
-- zone, a venue and/or an online link, an overall capacity and custom questions (up to 10). Tickets are free or paid;
-- each can have its own capacity.
--
-- Paid tickets: "pay later". accounting.payment_links only works for an existing sales invoice and in-app card
-- payments are switched off on accounting-service, so a paid registration is recorded with payment 'at_door'
-- (shown as "Pay later"), the ticket price and currency. Staff mark it paid on the event page. Revenue counts paid
-- registrations only; money still due is shown next to it.
--
-- Public page: /event/<key> and /event/ticket/<code>, anon RPCs in the marketing schema, the same pattern as the
-- landing pages (marketing.page_submit): SECURITY DEFINER, found by the event's random key, only that event's public
-- fields come back, per event and per email limits. The online link is only sent in the confirmation and shown on the
-- person's own ticket, never on the open page.
--
-- Waitlist: when the event (or the chosen ticket) is full, a new sign-up goes on the waitlist (if the event allows it).
-- When a place frees up (a cancellation or a bigger capacity), the earliest waitlisted person is moved in and emailed.
--
-- Email: marketing.sends kind 'transactional' with event_id, sent by the existing marketing-send cron
-- (marketing.send_queue). Confirmation, waitlist, moved off the waitlist, reminders and event cancelled.
-- Bell: crm.notifications to the event's creator when the first sign-up of the day arrives and when the event fills.
-- Reminders: marketing.event_reminders() every 5 minutes (cron 'marketing-event-reminders'), one email about a day
-- before and one about an hour before, to registered people only.
--
-- After the event: attended = checked in, no-show = registered and not checked in. marketing.event_followup adds
-- attendees, no-shows or everyone to a static marketing list (marketing.lists / list_members) or creates CRM leads
-- through crm.import_leads (which skips existing contacts and open leads).
--
-- RPCs (staff, p_tenant first, SECURITY DEFINER, search_path ''):
--   marketing.event_overview(p_tenant)                         events with counts, stats, static lists, people, link base
--   marketing.event_detail(p_tenant, p_id)                     one event, tickets, registrations, stats
--   marketing.event_save(p_tenant, p_id, p_data)               create or edit, with tickets and questions
--   marketing.event_set_status(p_tenant, p_id, p_status)       draft, published, closed, cancelled (cancel emails people)
--   marketing.event_delete(p_tenant, p_id)                     owners and admins
--   marketing.event_add_registration(p_tenant, p_event, p_data) staff adds someone (same capacity rules)
--   marketing.event_registration_action(p_tenant, p_id, p_action) cancel, mark_paid, mark_unpaid, promote
--   marketing.event_check_in(p_tenant, p_event, p_id, p_code, p_undo) one-tap check-in by row or by ticket code
--   marketing.event_followup(p_tenant, p_event, p_data)        add to a list or create leads
-- Public (anon):
--   marketing.event_page(p_key), marketing.event_register(p_key, p_data),
--   marketing.event_ticket(p_code), marketing.event_cancel(p_code)
-- Cron: marketing.event_reminders()

-- ============================================================ tables (extend 062)
ALTER TABLE marketing.events
  ADD COLUMN IF NOT EXISTS format text NOT NULL DEFAULT 'in_person',
  ADD COLUMN IF NOT EXISTS waitlist boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS reminders boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS followup_list_id uuid REFERENCES marketing.lists(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS followup_note text;
ALTER TABLE marketing.events DROP CONSTRAINT IF EXISTS events_format_check;
ALTER TABLE marketing.events ADD CONSTRAINT events_format_check CHECK (format IN ('in_person', 'online', 'hybrid'));
CREATE INDEX IF NOT EXISTS idx_marketing_events_followup_list ON marketing.events (followup_list_id);
CREATE INDEX IF NOT EXISTS idx_marketing_events_starts ON marketing.events (status, starts_at);

ALTER TABLE marketing.registrations
  ADD COLUMN IF NOT EXISTS reminded_day_at timestamptz,
  ADD COLUMN IF NOT EXISTS reminded_hour_at timestamptz,
  ADD COLUMN IF NOT EXISTS paid_at timestamptz,
  ADD COLUMN IF NOT EXISTS promoted_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS lead_id uuid REFERENCES crm.leads(id) ON DELETE SET NULL;
ALTER TABLE marketing.registrations DROP CONSTRAINT IF EXISTS registrations_status_check;
ALTER TABLE marketing.registrations ADD CONSTRAINT registrations_status_check CHECK (status IN ('registered', 'waitlisted', 'cancelled'));
DROP INDEX IF EXISTS marketing.uq_marketing_registration;
CREATE UNIQUE INDEX IF NOT EXISTS uq_marketing_registration ON marketing.registrations (event_id, email) WHERE status IN ('registered', 'waitlisted');
CREATE INDEX IF NOT EXISTS idx_marketing_regs_lead ON marketing.registrations (lead_id);
CREATE INDEX IF NOT EXISTS idx_marketing_regs_event_status ON marketing.registrations (event_id, status, created_at);
CREATE INDEX IF NOT EXISTS idx_marketing_sends_event ON marketing.sends (event_id) WHERE event_id IS NOT NULL;

ALTER TABLE marketing.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.ticket_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.registrations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.events, marketing.ticket_types, marketing.registrations FROM anon;
GRANT SELECT ON marketing.events, marketing.ticket_types, marketing.registrations TO authenticated;

-- ============================================================ helpers
CREATE OR REPLACE FUNCTION marketing.ev_when(e marketing.events)
RETURNS text LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT to_char(e.starts_at AT TIME ZONE e.timezone, 'FMDay FMDD FMMonth YYYY, HH24:MI')
    || CASE WHEN (e.ends_at AT TIME ZONE e.timezone)::date = (e.starts_at AT TIME ZONE e.timezone)::date
            THEN ' to ' || to_char(e.ends_at AT TIME ZONE e.timezone, 'HH24:MI')
            ELSE ' to ' || to_char(e.ends_at AT TIME ZONE e.timezone, 'FMDD FMMonth, HH24:MI') END
    || ' (' || e.timezone || ')';
$$;

CREATE OR REPLACE FUNCTION marketing.ev_where(e marketing.events)
RETURNS text LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT CASE e.format WHEN 'online' THEN 'Online'
    WHEN 'hybrid' THEN coalesce(e.venue, 'In person') || ', or online'
    ELSE coalesce(e.venue, 'In person') END;
$$;

-- Places taken: on the whole event, or on one ticket
CREATE OR REPLACE FUNCTION marketing.ev_taken(p_event uuid, p_ticket uuid DEFAULT NULL)
RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT count(*)::int FROM marketing.registrations
  WHERE event_id = p_event AND status = 'registered' AND (p_ticket IS NULL OR ticket_id = p_ticket);
$$;

-- Is there a place for one more on this ticket (and the event)?
CREATE OR REPLACE FUNCTION marketing.ev_has_room(e marketing.events, p_ticket uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT (e.capacity IS NULL OR marketing.ev_taken(e.id) < e.capacity)
     AND (p_ticket IS NULL OR coalesce((SELECT t.capacity IS NULL OR marketing.ev_taken(e.id, t.id) < t.capacity
                                        FROM marketing.ticket_types t WHERE t.id = p_ticket), true));
$$;

-- One transactional email about a registration
CREATE OR REPLACE FUNCTION marketing.ev_email(r marketing.registrations, p_kind text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  e marketing.events;
  company text;
  hello text := 'Hello ' || coalesce(marketing.first_name(r.name), 'there') || ',';
  v_subject text;
  v_line text;
  v_extra text := '';
  v_link text := accounting.app_url() || '/event/ticket/' || r.code;
  v_button text := 'View your ticket';
  v_text text;
BEGIN
  SELECT * INTO e FROM marketing.events WHERE id = r.event_id;
  IF NOT FOUND OR r.email IS NULL THEN RETURN; END IF;
  company := marketing.company_name(e.tenant_id);
  CASE p_kind
    WHEN 'confirmed' THEN
      v_subject := 'You''re registered: ' || e.title;
      v_line := 'Thanks for registering for ' || e.title || '. It is on ' || marketing.ev_when(e) || '.';
    WHEN 'promoted' THEN
      v_subject := 'A place opened up: ' || e.title;
      v_line := 'Good news. A place opened up and you are now registered for ' || e.title || ' on ' || marketing.ev_when(e) || '.';
    WHEN 'waitlisted' THEN
      v_subject := 'You''re on the waitlist: ' || e.title;
      v_line := e.title || ' is full right now, so we have put you on the waitlist. If a place opens up we will register you and email you straight away.';
    WHEN 'reminder_day' THEN
      v_subject := 'Tomorrow: ' || e.title;
      v_line := 'A reminder that ' || e.title || ' is coming up on ' || marketing.ev_when(e) || '.';
    WHEN 'reminder_hour' THEN
      v_subject := 'Starting soon: ' || e.title;
      v_line := e.title || ' starts in about an hour, at ' || to_char(e.starts_at AT TIME ZONE e.timezone, 'HH24:MI') || ' (' || e.timezone || ').';
    WHEN 'cancelled_event' THEN
      v_subject := 'Cancelled: ' || e.title;
      v_line := 'We are sorry, ' || e.title || ' on ' || marketing.ev_when(e) || ' has been cancelled. Your registration is cancelled too.';
      v_button := 'See the details';
    WHEN 'cancelled' THEN
      v_subject := 'Registration cancelled: ' || e.title;
      v_line := 'Your registration for ' || e.title || ' is cancelled. If this was a mistake, you can register again from the event page.';
      v_link := accounting.app_url() || '/event/' || e.key;
      v_button := 'Open the event page';
    ELSE RETURN;
  END CASE;
  IF p_kind IN ('confirmed', 'promoted', 'reminder_day', 'reminder_hour') THEN
    v_extra := 'Where: ' || marketing.ev_where(e)
      || CASE WHEN e.format <> 'in_person' AND e.online_url IS NOT NULL THEN E'\nJoin online: ' || e.online_url ELSE '' END
      || CASE WHEN r.payment = 'at_door' AND r.amount > 0 THEN E'\nTo pay: ' || r.currency || ' ' || to_char(r.amount, 'FM999999990.00') || ', pay later as ' || company || ' explains.' ELSE '' END
      || CASE WHEN e.format <> 'online' THEN E'\nShow your ticket code at the door: ' || r.code ELSE '' END;
  END IF;
  v_text := hello || E'\n\n' || v_line || CASE WHEN v_extra <> '' THEN E'\n\n' || v_extra ELSE '' END
    || E'\n\n' || v_button || ': ' || v_link || E'\n\n' || company;
  INSERT INTO marketing.sends (tenant_id, kind, channel, event_id, address, name, contact_id, subject, text_body, html, created_by)
  VALUES (e.tenant_id, 'transactional', 'email', e.id, r.email, r.name, r.contact_id, left(v_subject, 200), v_text,
    '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;">' || marketing.esc(hello) || '</p><p style="margin:0 0 16px;">' || marketing.esc(v_line) || '</p>'
    || CASE WHEN v_extra <> '' THEN '<p style="margin:0 0 20px;color:#3b3b46;">' || replace(marketing.esc(v_extra), E'\n', '<br>') || '</p>' ELSE '' END
    || '<p style="margin:0 0 24px;"><a href="' || marketing.esc(v_link) || '" style="display:inline-block;padding:12px 22px;background:#16140f;color:#ffffff;text-decoration:none;font-weight:600;border-radius:8px;">'
    || marketing.esc(v_button) || '</a></p><p style="margin:0;color:#6b6b7a;font-size:13px;">' || marketing.esc(company) || '</p></td></tr></table></body></html>',
    auth.uid());
END;
$$;

-- Bell for the event's creator
CREATE OR REPLACE FUNCTION marketing.ev_bell(e marketing.events, p_title text, p_body text, p_key text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT e.tenant_id, e.created_by, left(p_title, 200), left(p_body, 1000), '/saas/marketing/events?id=' || e.id, p_key
  WHERE e.created_by IS NOT NULL AND e.created_by IS DISTINCT FROM auth.uid()
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = e.tenant_id AND m.user_id = e.created_by)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- Move waitlisted people in while there is room (earliest first). Returns how many moved.
CREATE OR REPLACE FUNCTION marketing.ev_fill(p_event uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE e marketing.events; r marketing.registrations; n int := 0;
BEGIN
  SELECT * INTO e FROM marketing.events WHERE id = p_event FOR UPDATE;
  IF NOT FOUND OR e.status NOT IN ('published', 'closed') OR e.ends_at < now() THEN RETURN 0; END IF;
  FOR r IN SELECT * FROM marketing.registrations WHERE event_id = p_event AND status = 'waitlisted' ORDER BY created_at, id LOOP
    EXIT WHEN e.capacity IS NOT NULL AND marketing.ev_taken(e.id) >= e.capacity;
    CONTINUE WHEN NOT marketing.ev_has_room(e, r.ticket_id);
    UPDATE marketing.registrations SET status = 'registered', promoted_at = now() WHERE id = r.id RETURNING * INTO r;
    PERFORM marketing.ev_email(r, 'promoted');
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- Validate answers against the event's questions
CREATE OR REPLACE FUNCTION marketing.ev_answers(e marketing.events, p_answers jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path = ''
AS $$
DECLARE q jsonb; v text; out jsonb := '{}'::jsonb;
BEGIN
  FOR q IN SELECT value FROM jsonb_array_elements(e.questions) LOOP
    v := left(nullif(btrim(coalesce(p_answers->>(q->>'id'), '')), ''), 1000);
    IF v IS NULL AND coalesce((q->>'required')::boolean, false) THEN
      RAISE EXCEPTION 'Please answer: %', q->>'label';
    END IF;
    IF v IS NOT NULL AND q->>'type' = 'choice' AND NOT (coalesce(q->'options', '[]'::jsonb) ? v) THEN
      RAISE EXCEPTION 'Pick one of the options for: %', q->>'label';
    END IF;
    IF v IS NOT NULL AND q->>'type' = 'yes_no' AND v NOT IN ('Yes', 'No') THEN
      RAISE EXCEPTION 'Answer yes or no for: %', q->>'label';
    END IF;
    IF v IS NOT NULL THEN out := out || jsonb_build_object(q->>'id', v); END IF;
  END LOOP;
  RETURN out;
END;
$$;

-- The one place a registration is made, from the public page or by staff. The event row is locked so two people
-- can never take the last place.
CREATE OR REPLACE FUNCTION marketing.ev_register(p_event uuid, p_data jsonb, p_source text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  e marketing.events;
  t marketing.ticket_types;
  r marketing.registrations;
  v_email text := marketing.norm_email(p_data->>'email');
  v_name text := left(nullif(btrim(coalesce(p_data->>'name', '')), ''), 200);
  v_phone text := left(nullif(btrim(coalesce(p_data->>'phone', '')), ''), 40);
  v_ticket uuid;
  v_status text;
  v_contact uuid;
  v_taken int;
BEGIN
  SELECT * INTO e FROM marketing.events WHERE id = p_event FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  IF p_source = 'page' AND e.status <> 'published' THEN RAISE EXCEPTION 'This event is not taking registrations'; END IF;
  IF e.status = 'cancelled' THEN RAISE EXCEPTION 'This event is cancelled'; END IF;
  IF e.ends_at < now() THEN RAISE EXCEPTION 'This event has finished'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Enter a name'; END IF;
  IF v_email IS NULL THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;

  IF coalesce(p_data->>'ticket_id', '') <> '' THEN
    BEGIN v_ticket := (p_data->>'ticket_id')::uuid; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Choose a ticket'; END;
    SELECT * INTO t FROM marketing.ticket_types WHERE id = v_ticket AND event_id = e.id AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a ticket'; END IF;
  ELSE
    SELECT * INTO t FROM marketing.ticket_types WHERE event_id = e.id AND is_active ORDER BY position, price LIMIT 1;
    IF FOUND AND (SELECT count(*) FROM marketing.ticket_types WHERE event_id = e.id AND is_active) > 1 THEN
      RAISE EXCEPTION 'Choose a ticket';
    END IF;
    v_ticket := t.id;
  END IF;

  IF EXISTS (SELECT 1 FROM marketing.registrations WHERE event_id = e.id AND email = v_email AND status IN ('registered', 'waitlisted')) THEN
    RAISE EXCEPTION 'This email is already registered. Check your inbox for your ticket.';
  END IF;

  IF marketing.ev_has_room(e, v_ticket) THEN
    v_status := 'registered';
  ELSIF e.waitlist THEN
    v_status := 'waitlisted';
  ELSE
    RAISE EXCEPTION 'Sorry, this event is full';
  END IF;

  SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = e.tenant_id AND lower(email) = v_email ORDER BY created_at LIMIT 1;

  INSERT INTO marketing.registrations (tenant_id, event_id, ticket_id, name, email, phone, answers, status, payment, amount,
    currency, contact_id, marketing_ok, source)
  VALUES (e.tenant_id, e.id, v_ticket, v_name, v_email, v_phone, marketing.ev_answers(e, coalesce(p_data->'answers', '{}'::jsonb)),
    v_status, CASE WHEN coalesce(t.price, 0) > 0 THEN 'at_door' ELSE 'free' END, coalesce(t.price, 0),
    CASE WHEN coalesce(t.price, 0) > 0 THEN t.currency END, v_contact, coalesce((p_data->>'marketing_ok')::boolean, false), p_source)
  RETURNING * INTO r;

  -- Saying yes to news on the event page is email consent, same as a landing page
  IF r.marketing_ok THEN
    INSERT INTO marketing.consents (tenant_id, channel, address, status, source, name)
    VALUES (e.tenant_id, 'email', v_email, 'subscribed', left('Event: ' || e.title, 300), v_name)
    ON CONFLICT (tenant_id, channel, address) DO UPDATE SET status = 'subscribed', source = excluded.source, updated_at = now()
    WHERE marketing.consents.status IS DISTINCT FROM 'bounced';
  END IF;

  PERFORM marketing.ev_email(r, CASE WHEN v_status = 'registered' THEN 'confirmed' ELSE 'waitlisted' END);
  PERFORM marketing.ev_bell(e, 'New registrations for ' || e.title, v_name || ' registered. Open the event to see everyone.',
    'event-reg-' || e.id || '-' || to_char(now(), 'YYYY-MM-DD'));
  v_taken := marketing.ev_taken(e.id);
  IF e.capacity IS NOT NULL AND v_taken >= e.capacity THEN
    PERFORM marketing.ev_bell(e, e.title || ' is full', 'All ' || e.capacity || ' places are taken.'
      || CASE WHEN e.waitlist THEN ' New sign-ups go on the waitlist.' ELSE '' END, 'event-full-' || e.id);
  END IF;
  RETURN json_build_object('id', r.id, 'status', r.status, 'code', r.code);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.ev_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := marketing.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_role;
END;
$$;

-- Row for lists
CREATE OR REPLACE FUNCTION marketing.ev_row(e marketing.events)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', e.id, 'key', e.key, 'title', e.title, 'summary', e.summary, 'status', e.status, 'format', e.format,
    'starts_at', e.starts_at, 'ends_at', e.ends_at, 'timezone', e.timezone, 'when', marketing.ev_when(e), 'where', marketing.ev_where(e),
    'venue', e.venue, 'capacity', e.capacity, 'waitlist', e.waitlist, 'created_by', e.created_by,
    'registered', count(*) FILTER (WHERE r.status = 'registered'),
    'waitlisted', count(*) FILTER (WHERE r.status = 'waitlisted'),
    'cancelled', count(*) FILTER (WHERE r.status = 'cancelled'),
    'checked_in', count(*) FILTER (WHERE r.status = 'registered' AND r.checked_in_at IS NOT NULL),
    'revenue', coalesce(sum(r.amount) FILTER (WHERE r.status = 'registered' AND r.payment = 'paid'), 0),
    'due', coalesce(sum(r.amount) FILTER (WHERE r.status = 'registered' AND r.payment = 'at_door'), 0),
    'currency', (SELECT t.currency FROM marketing.ticket_types t WHERE t.event_id = e.id AND t.price > 0 ORDER BY t.position LIMIT 1),
    'ended', e.ends_at < now(), 'followup_sent_at', e.followup_sent_at)
  FROM marketing.registrations r WHERE r.event_id = e.id;
$$;

-- ============================================================ staff RPCs
CREATE OR REPLACE FUNCTION marketing.event_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := marketing.ev_role(p_tenant); v_events jsonb;
BEGIN
  SELECT coalesce(jsonb_agg(marketing.ev_row(e) ORDER BY (e.ends_at < now()), CASE WHEN e.ends_at < now() THEN -extract(epoch FROM e.starts_at) ELSE extract(epoch FROM e.starts_at) END), '[]'::jsonb)
  INTO v_events FROM marketing.events e WHERE e.tenant_id = p_tenant;
  RETURN json_build_object(
    'events', v_events,
    'stats', (SELECT json_build_object(
      'upcoming', count(*) FILTER (WHERE (x->>'ended')::boolean IS FALSE AND x->>'status' IN ('published', 'draft')),
      'registered_upcoming', coalesce(sum((x->>'registered')::int) FILTER (WHERE (x->>'ended')::boolean IS FALSE AND x->>'status' <> 'cancelled'), 0),
      'past_registered', coalesce(sum((x->>'registered')::int) FILTER (WHERE (x->>'ended')::boolean AND x->>'status' <> 'cancelled'), 0),
      'past_checked_in', coalesce(sum((x->>'checked_in')::int) FILTER (WHERE (x->>'ended')::boolean AND x->>'status' <> 'cancelled'), 0),
      'revenue', coalesce(sum((x->>'revenue')::numeric), 0),
      'due', coalesce(sum((x->>'due')::numeric), 0))
      FROM jsonb_array_elements(v_events) x),
    'lists', coalesce((SELECT json_agg(json_build_object('id', l.id, 'name', l.name,
      'members', (SELECT count(*) FROM marketing.list_members m WHERE m.list_id = l.id)) ORDER BY l.name)
      FROM marketing.lists l WHERE l.tenant_id = p_tenant AND l.kind = 'static'), '[]'::json),
    'people', grc.people(p_tenant),
    'can_edit', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin'),
    'url', accounting.app_url() || '/event/');
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_detail(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE e marketing.events; v_role text := marketing.ev_role(p_tenant);
BEGIN
  SELECT * INTO e FROM marketing.events WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  RETURN json_build_object(
    'event', marketing.ev_row(e) || jsonb_build_object('description', e.description, 'online_url', e.online_url, 'questions', e.questions,
      'reminders', e.reminders, 'followup_list_id', e.followup_list_id, 'followup_note', e.followup_note,
      'starts_local', to_char(e.starts_at AT TIME ZONE e.timezone, 'YYYY-MM-DD"T"HH24:MI'),
      'ends_local', to_char(e.ends_at AT TIME ZONE e.timezone, 'YYYY-MM-DD"T"HH24:MI'),
      'created_by_name', grc.person_name(e.created_by)),
    'tickets', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'price', t.price, 'currency', t.currency,
      'capacity', t.capacity, 'is_active', t.is_active, 'taken', marketing.ev_taken(e.id, t.id)) ORDER BY t.position, t.price)
      FROM marketing.ticket_types t WHERE t.event_id = e.id), '[]'::json),
    'registrations', coalesce((SELECT json_agg(json_build_object('id', r.id, 'name', r.name, 'email', r.email, 'phone', r.phone,
      'status', r.status, 'payment', r.payment, 'amount', r.amount, 'currency', r.currency, 'code', r.code, 'answers', r.answers,
      'ticket', t.name, 'ticket_id', r.ticket_id, 'checked_in_at', r.checked_in_at, 'checked_in_by', grc.person_name(r.checked_in_by),
      'source', r.source, 'created_at', r.created_at, 'paid_at', r.paid_at, 'contact_id', r.contact_id, 'lead_id', r.lead_id,
      'marketing_ok', r.marketing_ok) ORDER BY r.status = 'cancelled', r.status = 'waitlisted', r.name)
      FROM marketing.registrations r LEFT JOIN marketing.ticket_types t ON t.id = r.ticket_id WHERE r.event_id = e.id), '[]'::json),
    'emails', (SELECT json_build_object('sent', count(*) FILTER (WHERE s.status = 'sent'), 'waiting', count(*) FILTER (WHERE s.status IN ('queued', 'held', 'sending')),
      'not_sent', count(*) FILTER (WHERE s.status IN ('failed', 'skipped', 'bounced'))) FROM marketing.sends s WHERE s.event_id = e.id),
    'link', accounting.app_url() || '/event/' || e.key,
    'can_edit', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin'));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_summary text := nullif(btrim(coalesce(p_data->>'summary', '')), '');
  v_desc text := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_format text := coalesce(nullif(p_data->>'format', ''), 'in_person');
  v_tz text := coalesce(nullif(btrim(coalesce(p_data->>'timezone', '')), ''), 'UTC');
  v_venue text := nullif(btrim(coalesce(p_data->>'venue', '')), '');
  v_url text := nullif(btrim(coalesce(p_data->>'online_url', '')), '');
  v_cap int;
  v_start timestamptz;
  v_end timestamptz;
  v_questions jsonb := coalesce(p_data->'questions', '[]'::jsonb);
  v_tickets jsonb := coalesce(p_data->'tickets', '[]'::jsonb);
  q jsonb;
  t jsonb;
  v_ids text[] := '{}';
  v_keep uuid[] := '{}';
  v_tid uuid;
  v_pos int := 0;
  v_price numeric;
  v_tcap int;
  v_id uuid;
  v_old_start timestamptz;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT starts_at INTO v_old_start FROM marketing.events WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  END IF;
  IF length(v_title) NOT BETWEEN 1 AND 150 THEN RAISE EXCEPTION 'Give the event a title (up to 150 characters)'; END IF;
  IF length(v_summary) > 300 THEN RAISE EXCEPTION 'Keep the summary under 300 characters'; END IF;
  IF length(v_desc) > 5000 THEN RAISE EXCEPTION 'Keep the description under 5000 characters'; END IF;
  IF v_format NOT IN ('in_person', 'online', 'hybrid') THEN RAISE EXCEPTION 'Choose in person, online or hybrid'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN RAISE EXCEPTION 'Choose a time zone from the list'; END IF;
  IF length(v_venue) > 300 THEN RAISE EXCEPTION 'Keep the venue under 300 characters'; END IF;
  IF v_format IN ('in_person', 'hybrid') AND v_venue IS NULL THEN RAISE EXCEPTION 'Add the venue'; END IF;
  IF v_format IN ('online', 'hybrid') AND v_url IS NULL THEN RAISE EXCEPTION 'Add the online link'; END IF;
  IF v_url IS NOT NULL AND NOT marketing.is_web_link(v_url) THEN RAISE EXCEPTION 'The online link should start with https://'; END IF;
  IF v_format = 'in_person' THEN v_url := NULL; END IF;
  IF v_format = 'online' THEN v_venue := NULL; END IF;
  BEGIN
    v_start := (p_data->>'starts_local')::timestamp AT TIME ZONE v_tz;
    v_end := (p_data->>'ends_local')::timestamp AT TIME ZONE v_tz;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter a start and end date and time'; END;
  IF v_start IS NULL OR v_end IS NULL THEN RAISE EXCEPTION 'Enter a start and end date and time'; END IF;
  IF v_end <= v_start THEN RAISE EXCEPTION 'The event has to end after it starts'; END IF;
  IF v_end - v_start > interval '31 days' THEN RAISE EXCEPTION 'An event can last up to 31 days'; END IF;
  IF coalesce(p_data->>'capacity', '') <> '' THEN
    BEGIN v_cap := (p_data->>'capacity')::int; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Capacity is a whole number'; END;
    IF v_cap NOT BETWEEN 1 AND 100000 THEN RAISE EXCEPTION 'Capacity is between 1 and 100,000, or leave it empty for no limit'; END IF;
  END IF;

  IF jsonb_typeof(v_questions) <> 'array' OR jsonb_array_length(v_questions) > 10 THEN RAISE EXCEPTION 'Up to 10 questions'; END IF;
  FOR q IN SELECT value FROM jsonb_array_elements(v_questions) LOOP
    IF coalesce(q->>'id', '') !~ '^[a-z0-9_-]{1,40}$' OR q->>'id' = ANY (v_ids) THEN RAISE EXCEPTION 'Each question needs its own id'; END IF;
    v_ids := v_ids || (q->>'id');
    IF length(btrim(coalesce(q->>'label', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Write each question (up to 200 characters)'; END IF;
    IF coalesce(q->>'type', '') NOT IN ('text', 'long_text', 'choice', 'yes_no') THEN RAISE EXCEPTION 'Unknown question type'; END IF;
    IF q->>'type' = 'choice' AND (jsonb_typeof(q->'options') IS DISTINCT FROM 'array' OR jsonb_array_length(q->'options') NOT BETWEEN 2 AND 20
        OR EXISTS (SELECT 1 FROM jsonb_array_elements(q->'options') o WHERE jsonb_typeof(o) <> 'string' OR length(btrim(o #>> '{}')) NOT BETWEEN 1 AND 100)) THEN
      RAISE EXCEPTION 'Give "%" between 2 and 20 options', q->>'label';
    END IF;
  END LOOP;
  SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', x->>'id', 'label', btrim(x->>'label'), 'type', x->>'type',
    'required', coalesce((x->>'required')::boolean, false),
    'options', CASE WHEN x->>'type' = 'choice' THEN (SELECT jsonb_agg(btrim(o #>> '{}')) FROM jsonb_array_elements(x->'options') o) END))), '[]'::jsonb)
  INTO v_questions FROM jsonb_array_elements(v_questions) x;

  IF jsonb_typeof(v_tickets) <> 'array' OR jsonb_array_length(v_tickets) > 10 THEN RAISE EXCEPTION 'Up to 10 ticket types'; END IF;

  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM marketing.events WHERE tenant_id = p_tenant) >= 500 THEN RAISE EXCEPTION 'You have 500 events. Delete some old ones to make room.'; END IF;
    INSERT INTO marketing.events (tenant_id, title, summary, description, starts_at, ends_at, timezone, venue, online_url, capacity, status,
      questions, format, waitlist, reminders, followup_note)
    VALUES (p_tenant, v_title, v_summary, v_desc, v_start, v_end, v_tz, v_venue, v_url, v_cap, 'draft', v_questions, v_format,
      coalesce((p_data->>'waitlist')::boolean, true), coalesce((p_data->>'reminders')::boolean, true), left(nullif(btrim(coalesce(p_data->>'followup_note', '')), ''), 1000))
    RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.events SET title = v_title, summary = v_summary, description = v_desc, starts_at = v_start, ends_at = v_end,
      timezone = v_tz, venue = v_venue, online_url = v_url, capacity = v_cap, questions = v_questions, format = v_format,
      waitlist = coalesce((p_data->>'waitlist')::boolean, waitlist), reminders = coalesce((p_data->>'reminders')::boolean, reminders),
      followup_note = left(nullif(btrim(coalesce(p_data->>'followup_note', '')), ''), 1000), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Event not found'; END IF;
    -- A new start time means new reminders
    IF v_old_start IS DISTINCT FROM v_start THEN
      UPDATE marketing.registrations SET reminded_day_at = NULL, reminded_hour_at = NULL
      WHERE event_id = v_id AND status = 'registered';
    END IF;
  END IF;

  -- Tickets: rows with an id are updated, new rows added, missing rows switched off (kept for past registrations)
  FOR t IN SELECT value FROM jsonb_array_elements(v_tickets) LOOP
    v_pos := v_pos + 1;
    IF length(btrim(coalesce(t->>'name', ''))) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Name each ticket (up to 100 characters)'; END IF;
    BEGIN v_price := coalesce(nullif(t->>'price', '')::numeric, 0); EXCEPTION WHEN others THEN RAISE EXCEPTION 'Ticket price is a number'; END;
    IF v_price < 0 OR v_price > 1000000 THEN RAISE EXCEPTION 'Ticket price is between 0 and 1,000,000'; END IF;
    IF v_price > 0 AND coalesce(t->>'currency', '') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Choose a currency for "%"', t->>'name'; END IF;
    v_tcap := NULL;
    IF coalesce(t->>'capacity', '') <> '' THEN
      BEGIN v_tcap := (t->>'capacity')::int; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Ticket capacity is a whole number'; END;
      IF v_tcap NOT BETWEEN 1 AND 100000 THEN RAISE EXCEPTION 'Ticket capacity is between 1 and 100,000'; END IF;
    END IF;
    v_tid := NULL;
    IF coalesce(t->>'id', '') <> '' THEN
      UPDATE marketing.ticket_types SET name = btrim(t->>'name'), price = round(v_price, 2), currency = coalesce(nullif(t->>'currency', ''), currency),
        capacity = v_tcap, position = v_pos, is_active = true
      WHERE id = (t->>'id')::uuid AND event_id = v_id RETURNING id INTO v_tid;
    END IF;
    IF v_tid IS NULL THEN
      INSERT INTO marketing.ticket_types (tenant_id, event_id, name, price, currency, capacity, position)
      VALUES (p_tenant, v_id, btrim(t->>'name'), round(v_price, 2), coalesce(nullif(t->>'currency', ''), 'USD'), v_tcap, v_pos)
      RETURNING id INTO v_tid;
    END IF;
    v_keep := v_keep || v_tid;
  END LOOP;
  UPDATE marketing.ticket_types SET is_active = false WHERE event_id = v_id AND NOT (id = ANY (v_keep));

  PERFORM marketing.ev_fill(v_id);
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_set_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE e marketing.events; r marketing.registrations; n int := 0;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF p_status NOT IN ('draft', 'published', 'closed', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO e FROM marketing.events WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  IF e.status = 'cancelled' AND p_status <> 'cancelled' THEN RAISE EXCEPTION 'A cancelled event can''t be reopened. Copy it into a new event instead.'; END IF;
  IF p_status = 'published' AND e.ends_at < now() THEN RAISE EXCEPTION 'This event has finished'; END IF;
  IF p_status = 'draft' AND EXISTS (SELECT 1 FROM marketing.registrations WHERE event_id = e.id AND status <> 'cancelled') THEN
    RAISE EXCEPTION 'People have registered, so close registrations instead of moving it back to draft';
  END IF;
  UPDATE marketing.events SET status = p_status, updated_at = now() WHERE id = e.id;
  IF p_status = 'cancelled' AND e.status <> 'cancelled' THEN
    FOR r IN UPDATE marketing.registrations SET status = 'cancelled', cancelled_at = now()
             WHERE event_id = e.id AND status IN ('registered', 'waitlisted') RETURNING * LOOP
      IF e.ends_at > now() THEN PERFORM marketing.ev_email(r, 'cancelled_event'); END IF;
      n := n + 1;
    END LOOP;
    UPDATE marketing.sends SET status = 'cancelled' WHERE event_id = e.id AND status = 'queued' AND subject NOT LIKE 'Cancelled: %';
  END IF;
  RETURN json_build_object('status', p_status, 'told', n);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := marketing.ev_role(p_tenant); e marketing.events;
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can delete events');
  SELECT * INTO e FROM marketing.events WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  IF e.status = 'published' AND e.ends_at > now() AND EXISTS (SELECT 1 FROM marketing.registrations WHERE event_id = e.id AND status IN ('registered', 'waitlisted')) THEN
    RAISE EXCEPTION 'People are registered for this event. Cancel it first, so they are told.';
  END IF;
  UPDATE marketing.sends SET status = 'cancelled' WHERE event_id = e.id AND status = 'queued';
  UPDATE marketing.sends SET event_id = NULL WHERE event_id = e.id;
  DELETE FROM marketing.events WHERE id = e.id;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_add_registration(p_tenant uuid, p_event uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM marketing.events WHERE id = p_event AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Event not found'; END IF;
  RETURN marketing.ev_register(p_event, p_data, 'staff');
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_registration_action(p_tenant uuid, p_id uuid, p_action text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r marketing.registrations; e marketing.events; moved int := 0;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO r FROM marketing.registrations WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found'; END IF;
  SELECT * INTO e FROM marketing.events WHERE id = r.event_id FOR UPDATE;
  CASE p_action
    WHEN 'cancel' THEN
      IF r.status = 'cancelled' THEN RAISE EXCEPTION 'Already cancelled'; END IF;
      UPDATE marketing.registrations SET status = 'cancelled', cancelled_at = now() WHERE id = r.id RETURNING * INTO r;
      IF e.ends_at > now() THEN PERFORM marketing.ev_email(r, 'cancelled'); END IF;
      moved := marketing.ev_fill(e.id);
    WHEN 'promote' THEN
      IF r.status <> 'waitlisted' THEN RAISE EXCEPTION 'Only people on the waitlist can be moved in'; END IF;
      -- Staff can go over capacity on purpose, for example a speaker's guest
      UPDATE marketing.registrations SET status = 'registered', promoted_at = now() WHERE id = r.id RETURNING * INTO r;
      PERFORM marketing.ev_email(r, 'promoted');
    WHEN 'mark_paid' THEN
      IF r.amount <= 0 THEN RAISE EXCEPTION 'This ticket is free'; END IF;
      UPDATE marketing.registrations SET payment = 'paid', paid_at = now() WHERE id = r.id;
    WHEN 'mark_unpaid' THEN
      IF r.amount <= 0 THEN RAISE EXCEPTION 'This ticket is free'; END IF;
      UPDATE marketing.registrations SET payment = 'at_door', paid_at = NULL WHERE id = r.id;
    ELSE RAISE EXCEPTION 'Unknown action';
  END CASE;
  RETURN json_build_object('ok', true, 'moved_from_waitlist', moved);
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_check_in(p_tenant uuid, p_event uuid, p_id uuid, p_code text, p_undo boolean)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r marketing.registrations;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO r FROM marketing.registrations
  WHERE tenant_id = p_tenant AND event_id = p_event
    AND ((p_id IS NOT NULL AND id = p_id) OR (p_id IS NULL AND code = btrim(coalesce(p_code, ''))));
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code for this event'; END IF;
  IF r.status = 'cancelled' THEN RAISE EXCEPTION '% cancelled their registration', r.name; END IF;
  IF r.status = 'waitlisted' THEN RAISE EXCEPTION '% is on the waitlist. Move them in first.', r.name; END IF;
  IF coalesce(p_undo, false) THEN
    UPDATE marketing.registrations SET checked_in_at = NULL, checked_in_by = NULL WHERE id = r.id;
  ELSIF r.checked_in_at IS NOT NULL THEN
    RETURN json_build_object('id', r.id, 'name', r.name, 'already', true, 'checked_in_at', r.checked_in_at);
  ELSE
    UPDATE marketing.registrations SET checked_in_at = now(), checked_in_by = auth.uid() WHERE id = r.id RETURNING * INTO r;
  END IF;
  RETURN json_build_object('id', r.id, 'name', r.name, 'already', false, 'checked_in_at', CASE WHEN coalesce(p_undo, false) THEN NULL ELSE r.checked_in_at END,
    'payment', r.payment, 'amount', r.amount, 'currency', r.currency);
END;
$$;

-- After the event: who = attended | no_show | everyone; action = list | leads
CREATE OR REPLACE FUNCTION marketing.event_followup(p_tenant uuid, p_event uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  e marketing.events;
  v_who text := coalesce(p_data->>'who', 'attended');
  v_action text := coalesce(p_data->>'action', 'list');
  v_list uuid;
  v_name text := left(nullif(btrim(coalesce(p_data->>'list_name', '')), ''), 120);
  v_added int := 0;
  v_rows jsonb;
  v_res json;
  v_total int;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO e FROM marketing.events WHERE id = p_event AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found'; END IF;
  IF v_who NOT IN ('attended', 'no_show', 'everyone') THEN RAISE EXCEPTION 'Choose attended, no-shows or everyone'; END IF;
  IF v_action NOT IN ('list', 'leads') THEN RAISE EXCEPTION 'Choose a list or leads'; END IF;
  IF v_who = 'no_show' AND e.ends_at > now() THEN RAISE EXCEPTION 'No-shows are known once the event has ended'; END IF;

  CREATE TEMP TABLE IF NOT EXISTS ev_pick (id uuid, name text, email text, phone text, contact_id uuid, lead_id uuid) ON COMMIT DROP;
  DELETE FROM pg_temp.ev_pick WHERE true;
  INSERT INTO pg_temp.ev_pick
  SELECT r.id, r.name, r.email, r.phone, r.contact_id, r.lead_id FROM marketing.registrations r
  WHERE r.event_id = e.id AND r.status = 'registered'
    AND (v_who = 'everyone' OR (v_who = 'attended' AND r.checked_in_at IS NOT NULL) OR (v_who = 'no_show' AND r.checked_in_at IS NULL));
  SELECT count(*) INTO v_total FROM pg_temp.ev_pick;
  IF v_total = 0 THEN RAISE EXCEPTION 'Nobody matches'; END IF;

  IF v_action = 'list' THEN
    IF coalesce(p_data->>'list_id', '') <> '' THEN
      SELECT id INTO v_list FROM marketing.lists WHERE id = (p_data->>'list_id')::uuid AND tenant_id = p_tenant AND kind = 'static';
      IF v_list IS NULL THEN RAISE EXCEPTION 'List not found'; END IF;
    ELSE
      INSERT INTO marketing.lists (tenant_id, name, kind, description)
      VALUES (p_tenant, coalesce(v_name, left(e.title, 90) || ' - ' || CASE v_who WHEN 'attended' THEN 'attended' WHEN 'no_show' THEN 'no-shows' ELSE 'registered' END),
        'static', left('From the event ' || e.title, 500))
      RETURNING id INTO v_list;
    END IF;
    INSERT INTO marketing.list_members (tenant_id, list_id, member_key, email, phone, name, contact_id, lead_id, fields)
    SELECT p_tenant, v_list, p.email, p.email, p.phone, p.name, p.contact_id, p.lead_id,
      jsonb_build_object('event', e.title, 'attended', v_who <> 'no_show')
    FROM pg_temp.ev_pick p
    ON CONFLICT (list_id, member_key) DO NOTHING;
    GET DIAGNOSTICS v_added = ROW_COUNT;
    UPDATE marketing.events SET followup_list_id = v_list, followup_sent_at = now(), updated_at = now() WHERE id = e.id;
    RETURN json_build_object('action', 'list', 'list_id', v_list, 'added', v_added, 'matched', v_total);
  END IF;

  -- Leads through the CRM's own import (skips people already a contact or an open lead)
  SELECT jsonb_agg(jsonb_build_object('name', p.name, 'email', p.email, 'phone', p.phone, 'source', left('Event: ' || e.title, 100)))
  INTO v_rows FROM pg_temp.ev_pick p WHERE p.contact_id IS NULL;
  IF v_rows IS NULL THEN
    v_res := json_build_object('created', 0, 'skipped', v_total);
  ELSE
    v_res := crm.import_leads(p_tenant, v_rows);
  END IF;
  UPDATE marketing.registrations r SET lead_id = l.id
  FROM pg_temp.ev_pick p, LATERAL (SELECT id FROM crm.leads l WHERE l.tenant_id = p_tenant AND lower(l.email) = p.email ORDER BY l.created_at DESC LIMIT 1) l
  WHERE r.id = p.id AND r.lead_id IS NULL AND r.contact_id IS NULL;
  UPDATE marketing.events SET followup_sent_at = now(), updated_at = now() WHERE id = e.id;
  RETURN json_build_object('action', 'leads', 'created', (v_res->>'created')::int, 'skipped', v_total - (v_res->>'created')::int, 'matched', v_total);
END;
$$;

-- ============================================================ public (anon) RPCs
CREATE OR REPLACE FUNCTION marketing.event_page(p_key text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE e marketing.events; v_taken int;
BEGIN
  IF coalesce(p_key, '') !~ '^[A-Za-z0-9_-]{6,40}$' THEN RETURN NULL; END IF;
  SELECT * INTO e FROM marketing.events WHERE key = p_key AND status IN ('published', 'closed', 'cancelled');
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_taken := marketing.ev_taken(e.id);
  RETURN json_build_object(
    'company', marketing.company_name(e.tenant_id),
    'title', e.title, 'summary', e.summary, 'description', e.description, 'format', e.format,
    'starts_at', e.starts_at, 'ends_at', e.ends_at, 'timezone', e.timezone, 'when', marketing.ev_when(e), 'where', marketing.ev_where(e),
    'venue', e.venue,
    'open', e.status = 'published' AND e.ends_at > now(),
    'state', CASE WHEN e.status = 'cancelled' THEN 'cancelled' WHEN e.ends_at <= now() THEN 'finished' WHEN e.status = 'closed' THEN 'closed' ELSE 'open' END,
    'full', NOT marketing.ev_has_room(e, NULL),
    'waitlist', e.waitlist,
    'spots_left', CASE WHEN e.capacity IS NULL THEN NULL ELSE greatest(e.capacity - v_taken, 0) END,
    'questions', e.questions,
    'tickets', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'price', t.price, 'currency', t.currency,
      'sold_out', NOT marketing.ev_has_room(e, t.id)) ORDER BY t.position, t.price)
      FROM marketing.ticket_types t WHERE t.event_id = e.id AND t.is_active), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_register(p_key text, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE e marketing.events; v_email text := marketing.norm_email(p_data->>'email'); v_res json;
BEGIN
  IF coalesce(p_key, '') !~ '^[A-Za-z0-9_-]{6,40}$' THEN RAISE EXCEPTION 'This event is not taking registrations'; END IF;
  SELECT * INTO e FROM marketing.events WHERE key = p_key AND status = 'published';
  IF NOT FOUND THEN RAISE EXCEPTION 'This event is not taking registrations'; END IF;
  IF (SELECT count(*) FROM marketing.registrations WHERE event_id = e.id AND source = 'page' AND created_at > now() - interval '1 hour') >= 500 THEN
    RAISE EXCEPTION 'Lots of people are registering right now. Please try again in a few minutes.';
  END IF;
  IF v_email IS NOT NULL AND (SELECT count(*) FROM marketing.registrations WHERE event_id = e.id AND email = v_email AND created_at > now() - interval '1 day') >= 3 THEN
    RAISE EXCEPTION 'Too many tries with this email today. Please try again tomorrow.';
  END IF;
  v_res := marketing.ev_register(e.id, p_data, 'page');
  RETURN json_build_object('status', v_res->>'status', 'code', v_res->>'code');
END;
$$;

-- The person's own ticket, found by its private code
CREATE OR REPLACE FUNCTION marketing.event_ticket(p_code text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r marketing.registrations; e marketing.events;
BEGIN
  IF coalesce(p_code, '') !~ '^[A-Za-z0-9_-]{8,40}$' THEN RETURN NULL; END IF;
  SELECT * INTO r FROM marketing.registrations WHERE code = p_code;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO e FROM marketing.events WHERE id = r.event_id;
  RETURN json_build_object(
    'company', marketing.company_name(e.tenant_id), 'key', e.key,
    'title', e.title, 'when', marketing.ev_when(e), 'where', marketing.ev_where(e), 'format', e.format,
    'starts_at', e.starts_at, 'ends_at', e.ends_at, 'venue', e.venue,
    'online_url', CASE WHEN r.status = 'registered' AND e.status <> 'cancelled' THEN e.online_url END,
    'event_state', CASE WHEN e.status = 'cancelled' THEN 'cancelled' WHEN e.ends_at <= now() THEN 'finished' ELSE 'open' END,
    'name', r.name, 'status', r.status, 'code', r.code,
    'ticket', (SELECT t.name FROM marketing.ticket_types t WHERE t.id = r.ticket_id),
    'payment', r.payment, 'amount', r.amount, 'currency', r.currency,
    'checked_in', r.checked_in_at IS NOT NULL,
    'can_cancel', r.status IN ('registered', 'waitlisted') AND e.starts_at > now());
END;
$$;

CREATE OR REPLACE FUNCTION marketing.event_cancel(p_code text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r marketing.registrations; e marketing.events;
BEGIN
  IF coalesce(p_code, '') !~ '^[A-Za-z0-9_-]{8,40}$' THEN RAISE EXCEPTION 'Ticket not found'; END IF;
  SELECT * INTO r FROM marketing.registrations WHERE code = p_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
  SELECT * INTO e FROM marketing.events WHERE id = r.event_id FOR UPDATE;
  IF r.status = 'cancelled' THEN RETURN json_build_object('status', 'cancelled'); END IF;
  IF e.starts_at <= now() THEN RAISE EXCEPTION 'The event has started, so the registration can''t be cancelled online'; END IF;
  UPDATE marketing.registrations SET status = 'cancelled', cancelled_at = now() WHERE id = r.id RETURNING * INTO r;
  PERFORM marketing.ev_email(r, 'cancelled');
  PERFORM marketing.ev_fill(e.id);
  RETURN json_build_object('status', 'cancelled');
END;
$$;

-- ============================================================ cron: reminders a day and an hour before
CREATE OR REPLACE FUNCTION marketing.event_reminders()
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r marketing.registrations; d int := 0; h int := 0;
BEGIN
  -- About a day before (anyone who registered more than a day ahead)
  FOR r IN
    UPDATE marketing.registrations x SET reminded_day_at = now()
    FROM marketing.events e
    WHERE e.id = x.event_id AND e.status IN ('published', 'closed') AND e.reminders
      AND x.status = 'registered' AND x.reminded_day_at IS NULL
      AND e.starts_at > now() + interval '2 hours' AND e.starts_at <= now() + interval '24 hours'
      AND x.created_at < e.starts_at - interval '24 hours'
    RETURNING x.*
  LOOP
    PERFORM marketing.ev_email(r, 'reminder_day'); d := d + 1;
  END LOOP;
  -- About an hour before (anyone who registered more than an hour ahead)
  FOR r IN
    UPDATE marketing.registrations x SET reminded_hour_at = now(), reminded_day_at = coalesce(x.reminded_day_at, now())
    FROM marketing.events e
    WHERE e.id = x.event_id AND e.status IN ('published', 'closed') AND e.reminders
      AND x.status = 'registered' AND x.reminded_hour_at IS NULL
      AND e.starts_at > now() AND e.starts_at <= now() + interval '65 minutes'
      AND x.created_at < e.starts_at - interval '75 minutes'
    RETURNING x.*
  LOOP
    PERFORM marketing.ev_email(r, 'reminder_hour'); h := h + 1;
  END LOOP;
  RETURN json_build_object('day', d, 'hour', h);
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION marketing.ev_when(marketing.events), marketing.ev_where(marketing.events), marketing.ev_taken(uuid, uuid),
  marketing.ev_has_room(marketing.events, uuid), marketing.ev_email(marketing.registrations, text),
  marketing.ev_bell(marketing.events, text, text, text), marketing.ev_fill(uuid), marketing.ev_answers(marketing.events, jsonb),
  marketing.ev_register(uuid, jsonb, text), marketing.ev_role(uuid), marketing.ev_row(marketing.events),
  marketing.event_reminders() FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION marketing.event_overview(uuid), marketing.event_detail(uuid, uuid), marketing.event_save(uuid, uuid, jsonb),
  marketing.event_set_status(uuid, uuid, text), marketing.event_delete(uuid, uuid), marketing.event_add_registration(uuid, uuid, jsonb),
  marketing.event_registration_action(uuid, uuid, text), marketing.event_check_in(uuid, uuid, uuid, text, boolean),
  marketing.event_followup(uuid, uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.event_overview(uuid), marketing.event_detail(uuid, uuid), marketing.event_save(uuid, uuid, jsonb),
  marketing.event_set_status(uuid, uuid, text), marketing.event_delete(uuid, uuid), marketing.event_add_registration(uuid, uuid, jsonb),
  marketing.event_registration_action(uuid, uuid, text), marketing.event_check_in(uuid, uuid, uuid, text, boolean),
  marketing.event_followup(uuid, uuid, jsonb) TO authenticated;

REVOKE ALL ON FUNCTION marketing.event_page(text), marketing.event_register(text, jsonb), marketing.event_ticket(text), marketing.event_cancel(text) FROM public;
GRANT EXECUTE ON FUNCTION marketing.event_page(text), marketing.event_register(text, jsonb), marketing.event_ticket(text), marketing.event_cancel(text) TO anon, authenticated;

SELECT cron.unschedule('marketing-event-reminders') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-event-reminders');
SELECT cron.schedule('marketing-event-reminders', '*/5 * * * *', 'SELECT marketing.event_reminders()');
