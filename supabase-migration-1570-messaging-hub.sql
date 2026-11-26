-- 1570 Messaging hub: one place where any module's event becomes an SMS (company's own Twilio),
-- a WhatsApp template message (Waboom or Meta), an email (marketing.sends, Resend) or an in-app alert.
--   core.msg_events   catalog of events modules raise, with the {placeholders} each one fills
--   core.msg_rules    per company: when <event> happens, send on <channels>, after <delay>, with this text
--   core.msg_outbox   every message the hub queued, sent, skipped or failed (one row per channel per person)
--   core.msg_event()  the single entry point modules and triggers call
-- SMS and WhatsApp leave through /api/messages/send (server key); email rows are handed to marketing.sends here.
-- Transactional messages go out unless the person opted out (sms_consents / wa_consents status 'opted_out').

CREATE TABLE IF NOT EXISTS core.msg_events (
  key TEXT PRIMARY KEY,
  module TEXT NOT NULL,
  label TEXT NOT NULL,
  audience TEXT NOT NULL CHECK (audience IN ('customer', 'staff')),
  placeholders TEXT[] NOT NULL DEFAULT '{}',
  hint TEXT,
  sort INT NOT NULL DEFAULT 100
);
ALTER TABLE core.msg_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS msg_events_read ON core.msg_events;
CREATE POLICY msg_events_read ON core.msg_events FOR SELECT TO authenticated USING (true);
GRANT SELECT ON core.msg_events TO authenticated;

INSERT INTO core.msg_events (key, module, label, audience, placeholders, hint, sort) VALUES
  ('pos.sale_completed', 'Point of sale', 'Till sale completed', 'customer', '{customer_name,first_name,number,total,currency,store,date,items}', 'Receipt, thank-you or a follow-up later (set a delay for refill, rebook or service reminders).', 10),
  ('pos.ticket_created', 'Point of sale', 'Item left with us (repair, alteration, order)', 'customer', '{customer_name,first_name,number,ticket,pickup_date,store,details}', 'Drop-off confirmation for repairs, alterations, dry cleaning, custom orders.', 11),
  ('pos.ticket_ready', 'Point of sale', 'Ready to collect', 'customer', '{customer_name,first_name,number,ticket,store,details}', 'Sent when staff mark a ticket ready in Shop → Tickets and rentals.', 12),
  ('pos.rental_due', 'Point of sale', 'Rental due back tomorrow', 'customer', '{customer_name,first_name,number,return_date,store,details}', 'Checked every morning for rentals due back the next day.', 13),
  ('pos.warranty_ending', 'Point of sale', 'Warranty ends in 30 days', 'customer', '{customer_name,first_name,number,warranty_end,store,details}', 'Checked every morning for warranties recorded at the till.', 14),
  ('shop.order_placed', 'Online shop', 'Online order placed', 'customer', '{customer_name,first_name,number,total,currency,store,date}', NULL, 20),
  ('shop.order_shipped', 'Online shop', 'Order shipped', 'customer', '{customer_name,first_name,number,tracking,store}', NULL, 21),
  ('shop.order_cancelled', 'Online shop', 'Order cancelled', 'customer', '{customer_name,first_name,number,reason,store}', NULL, 22),
  ('shop.refund_issued', 'Online shop', 'Refund issued', 'customer', '{customer_name,first_name,number,amount,currency,store}', NULL, 23),
  ('accounting.invoice_issued', 'Accounting', 'Invoice issued', 'customer', '{customer_name,first_name,number,total,currency,due_date,store}', 'Not sent for till and shop sales, which have their own events.', 30),
  ('accounting.invoice_paid', 'Accounting', 'Invoice paid', 'customer', '{customer_name,first_name,number,total,currency,store}', NULL, 31),
  ('accounting.invoice_overdue', 'Accounting', 'Invoice overdue (day after due date)', 'customer', '{customer_name,first_name,number,balance,currency,due_date,store}', NULL, 32),
  ('scheduler.booking_confirmed', 'Bookings', 'Booking confirmed', 'customer', '{customer_name,first_name,date,time,service,store}', NULL, 40),
  ('scheduler.booking_reminder', 'Bookings', 'Booking tomorrow (reminder)', 'customer', '{customer_name,first_name,date,time,service,store}', 'Sent about 24 hours before the start.', 41),
  ('scheduler.booking_cancelled', 'Bookings', 'Booking cancelled', 'customer', '{customer_name,first_name,date,time,service,store}', NULL, 42),
  ('support.ticket_solved', 'Support', 'Support ticket solved', 'customer', '{customer_name,first_name,number,subject,store}', NULL, 50),
  ('hr.leave_decided', 'People', 'Leave request approved or declined', 'staff', '{first_name,decision,start_date,end_date,days,note,store}', 'Goes to the employee who asked.', 60),
  ('staff.notification', 'Every module', 'Any in-app alert (approvals, incidents, stock, tasks...)', 'staff', '{first_name,title,body,link,category,store}', 'Every module''s alerts reach staff by SMS, WhatsApp or email as well as in the app.', 70),
  ('custom.manual', 'Any module', 'Sent by hand or by a custom integration', 'customer', '{customer_name,first_name,store,message}', 'Raised with core.msg_send_event from any screen or the API.', 90)
ON CONFLICT (key) DO UPDATE SET module = excluded.module, label = excluded.label, audience = excluded.audience,
  placeholders = excluded.placeholders, hint = excluded.hint, sort = excluded.sort;

CREATE TABLE IF NOT EXISTS core.msg_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  event_key TEXT NOT NULL REFERENCES core.msg_events(key),
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  channels TEXT[] NOT NULL CHECK (channels <@ ARRAY['sms', 'whatsapp', 'email', 'in_app'] AND cardinality(channels) >= 1),
  delay_minutes INT NOT NULL DEFAULT 0 CHECK (delay_minutes BETWEEN 0 AND 527040),
  sms_body TEXT CHECK (char_length(sms_body) <= 1600),
  email_subject TEXT CHECK (char_length(email_subject) <= 200),
  email_body TEXT CHECK (char_length(email_body) <= 20000),
  wa_template_id UUID REFERENCES marketing.wa_templates(id) ON DELETE SET NULL,
  wa_params TEXT[] NOT NULL DEFAULT '{}',
  in_app_title TEXT CHECK (char_length(in_app_title) <= 200),
  active BOOLEAN NOT NULL DEFAULT true,
  source TEXT NOT NULL DEFAULT 'custom',
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS msg_rules_event ON core.msg_rules (tenant_id, event_key) WHERE active;
ALTER TABLE core.msg_rules ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS core.msg_outbox (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id UUID REFERENCES core.msg_rules(id) ON DELETE SET NULL,
  event_key TEXT,
  channel TEXT NOT NULL CHECK (channel IN ('sms', 'whatsapp', 'email', 'in_app')),
  to_address TEXT NOT NULL,
  to_name TEXT,
  subject TEXT,
  body TEXT,
  wa_template TEXT,
  wa_language TEXT,
  wa_params TEXT[] NOT NULL DEFAULT '{}',
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'delivered', 'failed', 'skipped')),
  attempts INT NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  locked_at TIMESTAMPTZ,
  provider_id TEXT,
  simulated BOOLEAN NOT NULL DEFAULT false,
  error TEXT,
  source_table TEXT,
  source_id TEXT,
  dedupe_key TEXT,
  sent_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS msg_outbox_dedupe ON core.msg_outbox (tenant_id, dedupe_key) WHERE dedupe_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS msg_outbox_due ON core.msg_outbox (next_attempt_at) WHERE status = 'queued';
CREATE INDEX IF NOT EXISTS msg_outbox_tenant ON core.msg_outbox (tenant_id, created_at DESC);
ALTER TABLE core.msg_outbox ENABLE ROW LEVEL SECURITY;

-- {placeholder} filling: every key in p_data, then any placeholder left over is dropped
CREATE OR REPLACE FUNCTION core.msg_fill(p_text TEXT, p_data JSONB)
RETURNS TEXT LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE r RECORD; v TEXT := coalesce(p_text, '');
BEGIN
  IF v = '' THEN RETURN NULL; END IF;
  FOR r IN SELECT key, value FROM jsonb_each_text(coalesce(p_data, '{}'::jsonb)) LOOP
    v := replace(v, '{' || r.key || '}', coalesce(r.value, ''));
  END LOOP;
  RETURN btrim(regexp_replace(v, '\{[a-z_]+\}', '', 'g'));
END $$;

CREATE OR REPLACE FUNCTION core.msg_first_name(p_name TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(nullif(split_part(btrim(coalesce(p_name, '')), ' ', 1), ''), 'there')
$$;

-- Queues one message on one channel. Returns the outbox id, or NULL when it was a duplicate.
CREATE OR REPLACE FUNCTION core.msg_queue(
  p_tenant UUID, p_rule UUID, p_event TEXT, p_channel TEXT, p_to TEXT, p_name TEXT,
  p_subject TEXT, p_body TEXT, p_wa_template UUID, p_wa_params TEXT[], p_delay INT,
  p_source_table TEXT, p_source_id TEXT, p_dedupe TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_to TEXT := btrim(coalesce(p_to, ''));
  v_status TEXT := 'queued';
  v_error TEXT;
  v_cc TEXT;
  t marketing.wa_templates;
  v_id UUID;
BEGIN
  IF p_channel IN ('sms', 'whatsapp') THEN
    IF p_channel = 'sms' THEN SELECT country_code INTO v_cc FROM marketing.sms_connections WHERE tenant_id = p_tenant;
    ELSE SELECT country_code INTO v_cc FROM marketing.wa_connections WHERE tenant_id = p_tenant; END IF;
    v_to := coalesce(marketing.wa_phone(v_to, v_cc), v_to);
    IF v_to !~ '^\+[1-9][0-9]{6,14}$' THEN v_status := 'skipped'; v_error := 'No valid mobile number'; END IF;
    IF v_status = 'queued' AND p_channel = 'sms' AND EXISTS (
      SELECT 1 FROM marketing.sms_consents WHERE tenant_id = p_tenant AND phone = v_to AND status = 'opted_out') THEN
      v_status := 'skipped'; v_error := 'Opted out of SMS';
    END IF;
    IF v_status = 'queued' AND p_channel = 'whatsapp' AND EXISTS (
      SELECT 1 FROM marketing.wa_consents WHERE tenant_id = p_tenant AND phone = v_to AND status = 'opted_out') THEN
      v_status := 'skipped'; v_error := 'Opted out of WhatsApp';
    END IF;
    IF p_channel = 'whatsapp' THEN
      SELECT * INTO t FROM marketing.wa_templates WHERE id = p_wa_template AND tenant_id = p_tenant;
      IF NOT FOUND AND v_status = 'queued' THEN v_status := 'skipped'; v_error := 'Pick an approved WhatsApp template for this rule'; END IF;
    ELSIF coalesce(btrim(p_body), '') = '' AND v_status = 'queued' THEN
      v_status := 'skipped'; v_error := 'The text message is empty';
    END IF;
  ELSIF p_channel = 'email' THEN
    v_to := lower(v_to);
    IF v_to !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN v_status := 'skipped'; v_error := 'No valid email address'; END IF;
    IF v_status = 'queued' AND coalesce(btrim(p_subject), '') = '' AND coalesce(btrim(p_body), '') = '' THEN
      v_status := 'skipped'; v_error := 'The email is empty';
    END IF;
  END IF;
  IF v_to = '' THEN v_to := '(none)'; END IF;

  INSERT INTO core.msg_outbox (tenant_id, rule_id, event_key, channel, to_address, to_name, subject, body,
      wa_template, wa_language, wa_params, status, error, next_attempt_at, source_table, source_id, dedupe_key)
    VALUES (p_tenant, p_rule, p_event, p_channel, left(v_to, 254), left(p_name, 200), left(p_subject, 200),
      CASE WHEN p_channel = 'sms' THEN left(p_body, 1600) ELSE left(p_body, 20000) END,
      t.name, t.language, coalesce(p_wa_params, '{}'), v_status, v_error,
      now() + make_interval(mins => greatest(coalesce(p_delay, 0), 0)), p_source_table, p_source_id, left(p_dedupe, 400))
    ON CONFLICT (tenant_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING
    RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- The entry point: p_data carries the placeholders plus the recipient
--   customer events: customer_name, phone, email
--   staff events:    user_ids (array) or nobody = the owners and admins
CREATE OR REPLACE FUNCTION core.msg_event(p_tenant UUID, p_event TEXT, p_data JSONB,
  p_source_table TEXT DEFAULT NULL, p_source_id TEXT DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ev core.msg_events;
  r core.msg_rules;
  d JSONB := coalesce(p_data, '{}'::jsonb);
  ch TEXT;
  who RECORD;
  v_count INT := 0;
  v_store TEXT;
  v_src TEXT;
  v_params TEXT[];
  dd JSONB;
BEGIN
  IF p_tenant IS NULL OR p_event IS NULL THEN RETURN 0; END IF;
  SELECT * INTO ev FROM core.msg_events WHERE key = p_event;
  IF NOT FOUND THEN RETURN 0; END IF;

  -- Sequences started by this event (customer events with an email or phone)
  IF ev.audience = 'customer' THEN PERFORM core.msg_start_sequences(p_tenant, p_event, d); END IF;

  IF NOT EXISTS (SELECT 1 FROM core.msg_rules WHERE tenant_id = p_tenant AND event_key = p_event AND active) THEN RETURN 0; END IF;
  SELECT name INTO v_store FROM public.tenants WHERE id = p_tenant;
  d := jsonb_build_object('store', coalesce(v_store, '')) || d;
  v_src := coalesce(p_source_id, md5(d::text));

  FOR r IN SELECT * FROM core.msg_rules WHERE tenant_id = p_tenant AND event_key = p_event AND active ORDER BY created_at LOOP
    FOR who IN
      SELECT NULL::uuid AS user_id, d->>'customer_name' AS name, d->>'phone' AS phone, d->>'email' AS email
        WHERE ev.audience = 'customer'
      UNION ALL
      SELECT m.user_id, coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), u.email::text),
        coalesce(e.phone, u.phone::text), coalesce(e.email, u.email::text)
        FROM public.tenant_members m
        LEFT JOIN auth.users u ON u.id = m.user_id
        LEFT JOIN LATERAL (SELECT * FROM hr.employees x WHERE x.tenant_id = m.tenant_id AND x.user_id = m.user_id
                           AND (x.end_date IS NULL OR x.end_date >= current_date) LIMIT 1) e ON true
        WHERE ev.audience = 'staff' AND m.tenant_id = p_tenant
          AND CASE WHEN jsonb_typeof(d->'user_ids') = 'array' AND jsonb_array_length(d->'user_ids') > 0
                   THEN m.user_id::text IN (SELECT jsonb_array_elements_text(d->'user_ids'))
                   ELSE m.role IN ('owner', 'admin') END
    LOOP
      dd := d || jsonb_build_object('first_name', core.msg_first_name(coalesce(who.name, d->>'customer_name')));
      FOREACH ch IN ARRAY r.channels LOOP
        IF ch = 'in_app' THEN
          -- Staff only, and never for the catch-all event (it is raised by in-app alerts themselves)
          IF who.user_id IS NOT NULL AND p_event <> 'staff.notification' THEN
            INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
              VALUES (p_tenant, who.user_id, left(coalesce(core.msg_fill(r.in_app_title, dd), core.msg_fill(r.email_subject, dd), ev.label), 200),
                left(core.msg_fill(coalesce(r.sms_body, r.email_body), dd), 1000), dd->>'link',
                'msg:' || r.id || ':' || v_src, 'messages')
              ON CONFLICT DO NOTHING;
            v_count := v_count + 1;
          END IF;
          CONTINUE;
        END IF;
        SELECT coalesce(array_agg(core.msg_fill(x, dd) ORDER BY o), '{}') INTO v_params FROM unnest(r.wa_params) WITH ORDINALITY u(x, o);
        IF core.msg_queue(p_tenant, r.id, p_event, ch,
             CASE WHEN ch = 'email' THEN who.email ELSE who.phone END, who.name,
             core.msg_fill(r.email_subject, dd),
             CASE WHEN ch = 'email' THEN core.msg_fill(r.email_body, dd) ELSE core.msg_fill(r.sms_body, dd) END,
             r.wa_template_id, v_params, r.delay_minutes, p_source_table, p_source_id,
             r.id || ':' || v_src || ':' || ch || ':' || coalesce(who.user_id::text, '')) IS NOT NULL THEN
          v_count := v_count + 1;
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
  RETURN v_count;
END $$;

-- Placeholder until 1572 adds event-started sequences
CREATE OR REPLACE FUNCTION core.msg_start_sequences(p_tenant UUID, p_event TEXT, p_data JSONB)
RETURNS INT LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$ SELECT 0 $$;

-- Safe wrapper for triggers: a messaging problem must never stop a sale, invoice or booking
CREATE OR REPLACE FUNCTION core.msg_event_safe(p_tenant UUID, p_event TEXT, p_data JSONB, p_source_table TEXT DEFAULT NULL, p_source_id TEXT DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN core.msg_event(p_tenant, p_event, p_data, p_source_table, p_source_id);
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'messaging hub: % (%)', SQLERRM, p_event;
  RETURN 0;
END $$;

-- Any screen or integration can raise an event for its own company
CREATE OR REPLACE FUNCTION core.msg_send_event(p_tenant UUID, p_event TEXT, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM core.msg_events WHERE key = p_event) THEN RAISE EXCEPTION 'Unknown event %', p_event; END IF;
  IF p_event = 'staff.notification' THEN RAISE EXCEPTION 'Staff alerts are raised by the modules themselves'; END IF;
  n := core.msg_event(p_tenant, p_event, p_data, 'manual', NULL);
  PERFORM core.msg_kick();
  RETURN jsonb_build_object('queued', n);
END $$;

-- Email rows that are due become transactional sends (marketing.send_queue delivers them through Resend)
CREATE OR REPLACE FUNCTION core.msg_tick()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m core.msg_outbox; v_send BIGINT; n INT := 0;
BEGIN
  FOR m IN SELECT * FROM core.msg_outbox WHERE channel = 'email' AND status = 'queued' AND next_attempt_at <= now()
           ORDER BY next_attempt_at LIMIT 500 FOR UPDATE SKIP LOCKED LOOP
    IF coalesce(demo.is_demo_tenant(m.tenant_id), false) THEN
      UPDATE core.msg_outbox SET status = 'skipped', error = 'Not sent from the demo company' WHERE id = m.id;
      CONTINUE;
    END IF;
    INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
      VALUES (m.tenant_id, 'transactional', 'email', m.to_address, m.to_name, coalesce(m.subject, 'A message from us'),
        coalesce(m.body, ''), '<div style="font-family:system-ui,sans-serif;font-size:15px;line-height:1.5;white-space:pre-wrap">'
          || replace(replace(replace(coalesce(m.body, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;') || '</div>', NULL)
      RETURNING id INTO v_send;
    UPDATE core.msg_outbox SET status = 'sent', provider_id = 'send:' || v_send, sent_at = now(), attempts = attempts + 1 WHERE id = m.id;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

-- Server side: claim SMS and WhatsApp rows with the company's connection (token only in live mode)
CREATE OR REPLACE FUNCTION marketing.msg_srv_claim(p_key TEXT, p_tenant UUID DEFAULT NULL, p_limit INT DEFAULT 20)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE ids UUID[];
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE core.msg_outbox SET status = 'failed', locked_at = NULL, error = 'Sending stopped part way; not retried to avoid a duplicate'
  WHERE status = 'sending' AND locked_at < now() - interval '5 minutes' AND (p_tenant IS NULL OR tenant_id = p_tenant);

  WITH due AS (
    SELECT id FROM core.msg_outbox
    WHERE status = 'queued' AND channel IN ('sms', 'whatsapp') AND next_attempt_at <= now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
    ORDER BY next_attempt_at LIMIT least(greatest(coalesce(p_limit, 20), 1), 50)
    FOR UPDATE SKIP LOCKED
  ), claimed AS (
    UPDATE core.msg_outbox o SET status = 'sending', locked_at = now(), attempts = o.attempts + 1
    FROM due WHERE o.id = due.id RETURNING o.id
  )
  SELECT array_agg(id) INTO ids FROM claimed;
  IF ids IS NULL THEN RETURN '[]'::jsonb; END IF;

  RETURN coalesce((SELECT jsonb_agg(CASE WHEN o.channel = 'sms' THEN jsonb_build_object(
      'id', o.id, 'channel', 'sms', 'tenant_id', o.tenant_id, 'to', o.to_address,
      'body', o.body || CASE WHEN o.body ~* '\mstop\M' OR o.event_key NOT LIKE 'custom.%' THEN '' ELSE E'\nReply STOP to opt out' END,
      'mode', coalesce(sc.mode, 'test'), 'account_sid', sc.account_sid, 'from', sc.from_number, 'messaging_service_sid', sc.messaging_service_sid,
      'token', CASE WHEN sc.mode = 'live' THEN (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = sc.token_secret_id) END)
    ELSE jsonb_build_object(
      'id', o.id, 'channel', 'whatsapp', 'tenant_id', o.tenant_id, 'to', o.to_address, 'template', o.wa_template,
      'language', coalesce(o.wa_language, 'en'), 'parameters', to_jsonb(o.wa_params),
      'mode', coalesce(wc.mode, 'test'), 'provider', coalesce(wc.provider, 'meta'), 'vendor_uid', wc.vendor_uid, 'phone_number_id', wc.phone_number_id,
      'token', CASE WHEN wc.mode = 'live' THEN (SELECT s.decrypted_secret FROM vault.decrypted_secrets s WHERE s.id = wc.token_secret_id) END)
    END)
    FROM core.msg_outbox o
    LEFT JOIN marketing.sms_connections sc ON sc.tenant_id = o.tenant_id
    LEFT JOIN marketing.wa_connections wc ON wc.tenant_id = o.tenant_id
    WHERE o.id = ANY (ids)), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION marketing.msg_srv_result(p_key TEXT, p_id UUID, p_provider_id TEXT, p_simulated BOOLEAN, p_error TEXT DEFAULT NULL, p_retryable BOOLEAN DEFAULT false)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m core.msg_outbox; v_status TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO m FROM core.msg_outbox WHERE id = p_id AND status = 'sending' FOR UPDATE;
  IF NOT FOUND THEN RETURN 'ignored'; END IF;
  IF p_error IS NULL AND coalesce(p_provider_id, '') <> '' THEN
    v_status := CASE WHEN p_simulated THEN 'delivered' ELSE 'sent' END;
    UPDATE core.msg_outbox SET status = v_status, provider_id = left(p_provider_id, 200), simulated = coalesce(p_simulated, false),
      sent_at = now(), locked_at = NULL, error = NULL WHERE id = p_id;
  ELSE
    v_status := CASE WHEN p_retryable AND m.attempts < 3 THEN 'queued' ELSE 'failed' END;
    UPDATE core.msg_outbox SET status = v_status, locked_at = NULL, error = left(coalesce(p_error, 'No message id came back'), 500),
      next_attempt_at = now() + interval '30 seconds' * power(2, greatest(m.attempts - 1, 0)) WHERE id = p_id;
  END IF;
  RETURN v_status;
END $$;

-- Every minute: hand over due emails, then wake the SMS/WhatsApp sender if anything is due
CREATE OR REPLACE FUNCTION core.msg_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  PERFORM core.msg_tick();
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM core.msg_outbox WHERE channel IN ('sms', 'whatsapp') AND status = 'queued' AND next_attempt_at <= now()
  ) THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/messages/send',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $$;

-- ---------- Screens: Setup → Messages ----------
CREATE OR REPLACE FUNCTION core.msg_is_admin(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
$$;

CREATE OR REPLACE FUNCTION core.msg_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', core.msg_is_admin(p_tenant),
    'events', (SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY e.sort), '[]') FROM core.msg_events e),
    'rules', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'event_key', r.event_key, 'name', r.name, 'channels', r.channels,
        'delay_minutes', r.delay_minutes, 'sms_body', r.sms_body, 'email_subject', r.email_subject, 'email_body', r.email_body,
        'wa_template_id', r.wa_template_id, 'wa_params', r.wa_params, 'in_app_title', r.in_app_title, 'active', r.active, 'source', r.source,
        'sent_30d', (SELECT count(*) FROM core.msg_outbox o WHERE o.rule_id = r.id AND o.status IN ('sent', 'delivered') AND o.created_at > now() - interval '30 days'),
        'failed_30d', (SELECT count(*) FROM core.msg_outbox o WHERE o.rule_id = r.id AND o.status IN ('failed', 'skipped') AND o.created_at > now() - interval '30 days'))
        ORDER BY r.event_key, r.created_at), '[]') FROM core.msg_rules r WHERE r.tenant_id = p_tenant),
    'connections', jsonb_build_object(
      'sms', (SELECT jsonb_build_object('mode', c.mode, 'ready', c.account_sid IS NOT NULL AND c.token_secret_id IS NOT NULL AND (c.from_number IS NOT NULL OR c.messaging_service_sid IS NOT NULL))
              FROM marketing.sms_connections c WHERE c.tenant_id = p_tenant),
      'whatsapp', (SELECT jsonb_build_object('mode', c.mode, 'provider', c.provider, 'ready', c.token_secret_id IS NOT NULL AND (c.vendor_uid IS NOT NULL OR c.phone_number_id IS NOT NULL))
              FROM marketing.wa_connections c WHERE c.tenant_id = p_tenant)),
    'wa_templates', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'language', t.language, 'body', t.body,
        'variables', (SELECT count(*) FROM regexp_matches(coalesce(t.body, ''), '\{\{[0-9]+\}\}', 'g'))) ORDER BY t.name), '[]')
      FROM marketing.wa_templates t WHERE t.tenant_id = p_tenant),
    'totals', (SELECT jsonb_build_object(
        'sent', count(*) FILTER (WHERE status IN ('sent', 'delivered')),
        'queued', count(*) FILTER (WHERE status IN ('queued', 'sending')),
        'failed', count(*) FILTER (WHERE status = 'failed'),
        'skipped', count(*) FILTER (WHERE status = 'skipped'),
        'sms', count(*) FILTER (WHERE channel = 'sms' AND status IN ('sent', 'delivered')),
        'whatsapp', count(*) FILTER (WHERE channel = 'whatsapp' AND status IN ('sent', 'delivered')),
        'email', count(*) FILTER (WHERE channel = 'email' AND status IN ('sent', 'delivered')))
      FROM core.msg_outbox WHERE tenant_id = p_tenant AND created_at > now() - interval '30 days'),
    'recent', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC), '[]') FROM (
        SELECT o.id, o.event_key, o.channel, o.to_address, o.to_name, coalesce(o.subject, left(o.body, 120), o.wa_template) AS preview,
          o.status, o.error, o.simulated, o.next_attempt_at, o.sent_at, o.created_at
        FROM core.msg_outbox o WHERE o.tenant_id = p_tenant ORDER BY o.created_at DESC LIMIT 150) x)
  );
END $$;

CREATE OR REPLACE FUNCTION core.msg_rule_save(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_id UUID := nullif(d->>'id', '')::uuid;
  v_event TEXT := d->>'event_key';
  v_channels TEXT[];
  ev core.msg_events;
  v_params TEXT[];
BEGIN
  IF NOT core.msg_is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change message rules'; END IF;
  SELECT * INTO ev FROM core.msg_events WHERE key = v_event;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose when this message goes out'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_channels FROM jsonb_array_elements_text(coalesce(d->'channels', '[]')) x;
  IF cardinality(v_channels) = 0 THEN RAISE EXCEPTION 'Tick at least one way to send it'; END IF;
  IF NOT v_channels <@ ARRAY['sms', 'whatsapp', 'email', 'in_app'] THEN RAISE EXCEPTION 'Unknown channel'; END IF;
  IF 'in_app' = ANY (v_channels) AND ev.audience = 'customer' THEN RAISE EXCEPTION 'In-app alerts are for staff. Customers get SMS, WhatsApp or email.'; END IF;
  IF 'in_app' = ANY (v_channels) AND v_event = 'staff.notification' THEN RAISE EXCEPTION 'These alerts are already in the app. Pick SMS, WhatsApp or email.'; END IF;
  IF length(btrim(coalesce(d->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Name the message'; END IF;
  IF 'sms' = ANY (v_channels) AND length(btrim(coalesce(d->>'sms_body', ''))) = 0 THEN RAISE EXCEPTION 'Write the text message'; END IF;
  IF 'email' = ANY (v_channels) AND length(btrim(coalesce(d->>'email_subject', ''))) = 0 THEN RAISE EXCEPTION 'Write the email subject'; END IF;
  IF 'whatsapp' = ANY (v_channels) AND NOT EXISTS (SELECT 1 FROM marketing.wa_templates WHERE id = nullif(d->>'wa_template_id', '')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'WhatsApp needs one of your approved templates. Add it under Marketing → WhatsApp → Templates.';
  END IF;
  IF coalesce((d->>'delay_minutes')::int, 0) NOT BETWEEN 0 AND 527040 THEN RAISE EXCEPTION 'The delay can be up to a year'; END IF;
  SELECT coalesce(array_agg(left(x, 500) ORDER BY o), '{}') INTO v_params FROM jsonb_array_elements_text(coalesce(d->'wa_params', '[]')) WITH ORDINALITY u(x, o);

  IF v_id IS NULL THEN
    INSERT INTO core.msg_rules (tenant_id, event_key, name, channels, delay_minutes, sms_body, email_subject, email_body, wa_template_id, wa_params, in_app_title, active, created_by)
      VALUES (p_tenant, v_event, left(btrim(d->>'name'), 120), v_channels, coalesce((d->>'delay_minutes')::int, 0),
        nullif(left(d->>'sms_body', 1600), ''), nullif(left(d->>'email_subject', 200), ''), nullif(left(d->>'email_body', 20000), ''),
        nullif(d->>'wa_template_id', '')::uuid, v_params, nullif(left(d->>'in_app_title', 200), ''), coalesce((d->>'active')::boolean, true), auth.uid());
  ELSE
    UPDATE core.msg_rules SET event_key = v_event, name = left(btrim(d->>'name'), 120), channels = v_channels,
      delay_minutes = coalesce((d->>'delay_minutes')::int, 0), sms_body = nullif(left(d->>'sms_body', 1600), ''),
      email_subject = nullif(left(d->>'email_subject', 200), ''), email_body = nullif(left(d->>'email_body', 20000), ''),
      wa_template_id = nullif(d->>'wa_template_id', '')::uuid, wa_params = v_params, in_app_title = nullif(left(d->>'in_app_title', 200), ''),
      active = coalesce((d->>'active')::boolean, active), source = CASE WHEN source = 'custom' OR source LIKE '% (edited)' THEN source ELSE source || ' (edited)' END, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Message rule not found'; END IF;
  END IF;
  RETURN core.msg_overview(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION core.msg_rule_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT core.msg_is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change message rules'; END IF;
  DELETE FROM core.msg_rules WHERE id = p_id AND tenant_id = p_tenant;
  RETURN core.msg_overview(p_tenant);
END $$;

-- Sends one rule right now to a number and/or email the admin types, with sample values
CREATE OR REPLACE FUNCTION core.msg_rule_test(p_tenant UUID, p_id UUID, p_phone TEXT, p_email TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r core.msg_rules; ch TEXT; d JSONB; n INT := 0; v_store TEXT; v_params TEXT[];
BEGIN
  IF NOT core.msg_is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can send tests'; END IF;
  SELECT * INTO r FROM core.msg_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Message rule not found'; END IF;
  SELECT name INTO v_store FROM public.tenants WHERE id = p_tenant;
  d := jsonb_build_object('store', v_store, 'customer_name', 'Sample Customer', 'first_name', 'Sample', 'number', '1001', 'total', '25.00',
    'currency', 'USD', 'date', to_char(now(), 'DD Mon YYYY'), 'time', to_char(now(), 'HH24:MI'), 'ticket', 'T-1001', 'pickup_date', to_char(now() + interval '2 days', 'DD Mon'),
    'tracking', 'TRACK123', 'due_date', to_char(now() + interval '14 days', 'DD Mon YYYY'), 'balance', '25.00', 'service', 'Appointment',
    'title', 'Sample alert', 'body', 'This is a test of your message rule.', 'items', '2 items', 'details', 'Sample details',
    'return_date', to_char(now() + interval '1 day', 'DD Mon'), 'warranty_end', to_char(now() + interval '30 days', 'DD Mon YYYY'), 'decision', 'approved', 'message', 'Test message');
  FOREACH ch IN ARRAY r.channels LOOP
    CONTINUE WHEN ch = 'in_app';
    CONTINUE WHEN ch = 'email' AND coalesce(btrim(p_email), '') = '';
    CONTINUE WHEN ch IN ('sms', 'whatsapp') AND coalesce(btrim(p_phone), '') = '';
    SELECT coalesce(array_agg(core.msg_fill(x, d) ORDER BY o), '{}') INTO v_params FROM unnest(r.wa_params) WITH ORDINALITY u(x, o);
    PERFORM core.msg_queue(p_tenant, r.id, r.event_key, ch, CASE WHEN ch = 'email' THEN p_email ELSE p_phone END, 'Test',
      '[Test] ' || coalesce(core.msg_fill(r.email_subject, d), r.name),
      CASE WHEN ch = 'email' THEN core.msg_fill(r.email_body, d) ELSE core.msg_fill(r.sms_body, d) END,
      r.wa_template_id, v_params, 0, 'test', NULL, NULL);
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'Type a mobile number or an email address that matches this rule''s channels'; END IF;
  PERFORM core.msg_kick();
  RETURN core.msg_overview(p_tenant);
END $$;

-- Lets an open screen push the queue along (members, own company only)
CREATE OR REPLACE FUNCTION core.msg_can_send(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN EXISTS (SELECT 1 FROM core.msg_outbox WHERE tenant_id = p_tenant AND channel IN ('sms', 'whatsapp') AND status = 'queued' AND next_attempt_at <= now());
END $$;

REVOKE ALL ON FUNCTION core.msg_fill(TEXT, JSONB), core.msg_first_name(TEXT),
  core.msg_queue(UUID, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, UUID, TEXT[], INT, TEXT, TEXT, TEXT),
  core.msg_event(UUID, TEXT, JSONB, TEXT, TEXT), core.msg_event_safe(UUID, TEXT, JSONB, TEXT, TEXT),
  core.msg_start_sequences(UUID, TEXT, JSONB), core.msg_tick(), core.msg_kick(),
  marketing.msg_srv_claim(TEXT, UUID, INT), marketing.msg_srv_result(TEXT, UUID, TEXT, BOOLEAN, TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION marketing.msg_srv_claim(TEXT, UUID, INT), marketing.msg_srv_result(TEXT, UUID, TEXT, BOOLEAN, TEXT, BOOLEAN) TO anon, service_role;
REVOKE ALL ON FUNCTION core.msg_overview(UUID), core.msg_rule_save(UUID, JSONB), core.msg_rule_delete(UUID, UUID),
  core.msg_rule_test(UUID, UUID, TEXT, TEXT), core.msg_send_event(UUID, TEXT, JSONB), core.msg_can_send(UUID), core.msg_is_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.msg_overview(UUID), core.msg_rule_save(UUID, JSONB), core.msg_rule_delete(UUID, UUID),
  core.msg_rule_test(UUID, UUID, TEXT, TEXT), core.msg_send_event(UUID, TEXT, JSONB), core.msg_can_send(UUID) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('messages-hub') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'messages-hub');
  PERFORM cron.schedule('messages-hub', '* * * * *', 'SELECT core.msg_kick()');
END $$;
