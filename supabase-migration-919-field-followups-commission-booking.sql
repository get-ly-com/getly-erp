-- 919: Field service. Estimate follow-up reminders, technician commission and customer online booking of service visits.
--
-- Estimate follow-ups (/saas/field/estimate-follow-ups)
--   Estimates already go out as a link (field.send_estimate sets status 'sent' and sent_at; the customer approves or
--   declines on /estimate/<token>). Nothing chased an estimate the customer had not answered. This adds:
--   * field.estimate_followup_settings: switched off by default. When on, a daily job emails the customer a short
--     reminder with the same estimate link on the chosen days after sending (default 3, 7 and 14), only while the
--     estimate is still waiting, not expired and has an email address. Each reminder goes through the existing
--     transactional email queue (marketing.sends), so 911's company sender identity applies automatically.
--     Demo companies never send. If there is no email address the person who made the estimate (or the owners and
--     admins) gets a bell note to chase it by phone instead.
--   * field.estimate_followups: the chase log. Automatic reminders (with the step number), reminders sent now by
--     hand, and calls, WhatsApp messages or visits logged by staff.
--   RPCs: est_followups (list), est_followup_log, est_followup_send, est_followup_delete, est_followup_save_settings,
--   and est_followup_run() for cron (daily 07:05 UTC).
--
-- Technician commission (/saas/hr/commissions, existing page)
--   hr.commission_lines gains a fourth source: completed field jobs whose invoice has been issued (sent, part paid or
--   paid). The sale is the invoice subtotal before tax, dated on the invoice date, credited to the job's technician
--   (field.technicians.user_id; technicians with no login are skipped because statements are per person).
--   New rule scope 'field' ("Field jobs") on hr.commission_rules (appended to the check, nothing removed);
--   a rule for "All sales" also covers field jobs. commission_report and approve_commissions read commission_lines,
--   so lines, statements and the payable report pick field jobs up with no other change.
--
-- Online booking (/book/field/<key> public, set up on /saas/field/booking)
--   Same idea as the scheduler booking page /book/<key>, for site visits: the customer picks a job type, a day and an
--   arrival window (for example Morning 08:00 to 12:00), gives name, phone, site address and the problem. That makes
--   a field job with status 'new', source 'online' (appended to the jobs source check) and the window set, so the
--   dispatcher assigns a technician on the dispatch board as usual. Windows fill up at the chosen number of visits per
--   window (every job, online or not, that is scheduled or windowed into it counts). Lead time and days ahead limit
--   what is offered. The customer gets the job tracking link (/job/<token>, existing) on screen and by email if they
--   gave one; owners and admins get a bell note. Public RPCs run as anon through the Supabase client, like the
--   public estimate page, with a honeypot field and per company and per contact limits.
--   RPCs: booking_setup, booking_save_settings, booking_new_link (staff); booking_page, booking_slots, booking_request
--   (public). Cancelling an online booking uses the existing field.cancel_job.
--
-- Gates: members read; editors log and send follow-ups; owners and admins (or Access managers) change settings and
-- delete log rows made by others. Tables have RLS with a member read policy; writes only through functions.

-- Check constraints: append only -------------------------------------------------------------------------------------

DO $$
DECLARE d text;
BEGIN
  SELECT pg_get_constraintdef(oid) INTO d FROM pg_constraint WHERE conrelid = 'field.jobs'::regclass AND conname = 'jobs_source_check';
  IF d IS NOT NULL AND position('''online''' IN d) = 0 THEN
    d := regexp_replace(d, '\]\)\)\)$', ', ''online''::text])))');
    EXECUTE 'ALTER TABLE field.jobs DROP CONSTRAINT jobs_source_check, ADD CONSTRAINT jobs_source_check ' || d;
  END IF;
  SELECT pg_get_constraintdef(oid) INTO d FROM pg_constraint WHERE conrelid = 'hr.commission_rules'::regclass AND conname = 'commission_rules_applies_to_check';
  IF d IS NOT NULL AND position('''field''' IN d) = 0 THEN
    d := regexp_replace(d, '\]\)\)\)$', ', ''field''::text])))');
    EXECUTE 'ALTER TABLE hr.commission_rules DROP CONSTRAINT commission_rules_applies_to_check, ADD CONSTRAINT commission_rules_applies_to_check ' || d;
  END IF;
END $$;

-- Tables ---------------------------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS field.estimate_followup_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  days SMALLINT[] NOT NULL DEFAULT '{3,7,14}' CHECK (cardinality(days) BETWEEN 1 AND 5),
  note TEXT CHECK (char_length(note) <= 500),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID
);

CREATE TABLE IF NOT EXISTS field.estimate_followups (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  estimate_id UUID NOT NULL REFERENCES field.estimates(id) ON DELETE CASCADE,
  step SMALLINT CHECK (step BETWEEN 1 AND 5),
  channel TEXT NOT NULL CHECK (channel IN ('email', 'phone', 'whatsapp', 'sms', 'visit', 'other')),
  auto BOOLEAN NOT NULL DEFAULT false,
  note TEXT CHECK (char_length(note) <= 500),
  send_id BIGINT,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS estimate_followups_step_key ON field.estimate_followups (estimate_id, step) WHERE step IS NOT NULL;
CREATE INDEX IF NOT EXISTS estimate_followups_tenant_idx ON field.estimate_followups (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS field.booking_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  key TEXT NOT NULL UNIQUE DEFAULT encode(gen_random_bytes(12), 'hex') CHECK (key ~ '^[0-9a-f]{24}$'),
  welcome TEXT CHECK (char_length(welcome) <= 1000),
  job_type_ids UUID[] NOT NULL DEFAULT '{}' CHECK (cardinality(job_type_ids) <= 50),
  days SMALLINT[] NOT NULL DEFAULT '{1,2,3,4,5}' CHECK (cardinality(days) BETWEEN 1 AND 7 AND days <@ '{1,2,3,4,5,6,7}'::smallint[]),
  windows JSONB NOT NULL DEFAULT '[{"label":"Morning","from":"08:00","to":"12:00"},{"label":"Afternoon","from":"12:00","to":"17:00"}]'
    CHECK (jsonb_typeof(windows) = 'array' AND jsonb_array_length(windows) BETWEEN 1 AND 6),
  per_window INT NOT NULL DEFAULT 2 CHECK (per_window BETWEEN 1 AND 100),
  lead_hours INT NOT NULL DEFAULT 24 CHECK (lead_hours BETWEEN 0 AND 720),
  max_days_ahead INT NOT NULL DEFAULT 30 CHECK (max_days_ahead BETWEEN 1 AND 180),
  send_email BOOLEAN NOT NULL DEFAULT true,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID
);

CREATE INDEX IF NOT EXISTS jobs_online_idx ON field.jobs (tenant_id, created_at DESC) WHERE source = 'online';

ALTER TABLE field.estimate_followup_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.estimate_followups ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.booking_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON field.estimate_followup_settings;
CREATE POLICY tenant_rows ON field.estimate_followup_settings FOR SELECT TO authenticated USING (field.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON field.estimate_followups;
CREATE POLICY tenant_rows ON field.estimate_followups FOR SELECT TO authenticated USING (field.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON field.booking_settings;
CREATE POLICY tenant_rows ON field.booking_settings FOR SELECT TO authenticated USING (field.is_member(tenant_id));
REVOKE ALL ON field.estimate_followup_settings, field.estimate_followups, field.booking_settings FROM anon, authenticated;
GRANT SELECT ON field.estimate_followup_settings, field.estimate_followups, field.booking_settings TO authenticated;

-- Estimate follow-ups -------------------------------------------------------------------------------------------------

-- Queues one reminder email for a waiting estimate. Returns the send id, or NULL when it cannot or must not be sent.
CREATE OR REPLACE FUNCTION field.est_followup_email(p_estimate uuid)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  e field.estimates; fs field.estimate_followup_settings; v_company TEXT; v_link TEXT; v_hello TEXT; v_text TEXT; v_html TEXT;
  v_label TEXT; v_until TEXT; v_note TEXT; out_id BIGINT;
BEGIN
  SELECT * INTO e FROM field.estimates WHERE id = p_estimate;
  IF NOT FOUND OR e.status <> 'sent' THEN RETURN NULL; END IF;
  IF e.valid_until IS NOT NULL AND e.valid_until < current_date THEN RETURN NULL; END IF;
  IF coalesce(e.customer_email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RETURN NULL; END IF;
  IF coalesce(demo.is_demo_tenant(e.tenant_id), false) THEN RETURN NULL; END IF;
  SELECT * INTO fs FROM field.estimate_followup_settings WHERE tenant_id = e.tenant_id;
  v_company := coalesce(marketing.company_name(e.tenant_id), (SELECT name FROM public.tenants WHERE id = e.tenant_id), 'us');
  v_link := accounting.app_url() || '/estimate/' || e.token;
  v_label := 'EST-' || lpad(e.number::text, 4, '0');
  v_hello := 'Hi ' || coalesce(nullif(split_part(btrim(e.customer_name), ' ', 1), ''), 'there') || ',';
  v_until := CASE WHEN e.valid_until IS NOT NULL THEN 'It is valid until ' || to_char(e.valid_until, 'FMDD Mon YYYY') || '.' END;
  v_note := nullif(btrim(coalesce(fs.note, '')), '');
  v_text := v_hello || E'\n\n' || 'Just checking you saw your estimate ' || v_label || ' for ' || e.title || ' from ' || v_company || '.'
    || ' Pick the option that suits you and approve it here, or tell us if it is not right for you: ' || v_link
    || coalesce(E'\n\n' || v_until, '') || coalesce(E'\n\n' || v_note, '') || E'\n\n' || v_company;
  v_html := '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;">' || marketing.esc(v_hello) || '</p>'
    || '<p style="margin:0 0 16px;">Just checking you saw your estimate ' || marketing.esc(v_label) || ' for ' || marketing.esc(e.title) || ' from ' || marketing.esc(v_company) || '.</p>'
    || '<p style="margin:0 0 16px;">Pick the option that suits you and approve it, or tell us if it is not right for you.</p>'
    || coalesce('<p style="margin:0 0 16px;">' || marketing.esc(v_until) || '</p>', '')
    || coalesce('<p style="margin:0 0 16px;">' || marketing.esc(v_note) || '</p>', '')
    || '<p style="margin:0 0 8px;"><a href="' || marketing.esc(v_link) || '" style="display:inline-block;background:#16140f;color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">See my estimate</a></p>'
    || '</td></tr><tr><td style="padding:0 32px 24px;font-size:12px;color:#8a8a94;">' || marketing.esc(v_company) || '</td></tr></table></body></html>';
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (e.tenant_id, 'transactional', 'email', lower(btrim(e.customer_email)), left(e.customer_name, 120),
      left('Your estimate for ' || e.title, 200), v_text, v_html, auth.uid())
    RETURNING id INTO out_id;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION field.est_followups(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE fs field.estimate_followup_settings; v_days SMALLINT[];
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO fs FROM field.estimate_followup_settings WHERE tenant_id = p_tenant;
  v_days := coalesce(fs.days, '{3,7,14}');
  RETURN jsonb_build_object(
    'is_manager', field.is_manager(p_tenant),
    'settings', jsonb_build_object('enabled', coalesce(fs.enabled, false), 'days', to_jsonb(v_days), 'note', fs.note),
    'waiting', coalesce((SELECT jsonb_agg(w ORDER BY (w->>'days_waiting')::int DESC) FROM (
      SELECT jsonb_build_object('id', e.id, 'label', 'EST-' || lpad(e.number::text, 4, '0'), 'title', e.title,
        'customer_name', e.customer_name, 'customer_phone', e.customer_phone, 'customer_email', e.customer_email,
        'token', e.token, 'sent_at', e.sent_at, 'viewed_at', e.viewed_at, 'valid_until', e.valid_until,
        'expired', e.valid_until IS NOT NULL AND e.valid_until < current_date,
        'days_waiting', (current_date - e.sent_at::date),
        'high_total', (SELECT max((x->>'total')::numeric) FROM jsonb_array_elements(e.options) x), 'currency', e.currency,
        'chases', (SELECT count(*) FROM field.estimate_followups f WHERE f.estimate_id = e.id),
        'last_chased_at', (SELECT max(f.created_at) FROM field.estimate_followups f WHERE f.estimate_id = e.id),
        'reminders_sent', (SELECT count(*) FROM field.estimate_followups f WHERE f.estimate_id = e.id AND f.auto),
        'next_reminder_on', CASE WHEN coalesce(fs.enabled, false) AND coalesce(e.customer_email, '') <> '' THEN
          (SELECT (e.sent_at::date + d) FROM unnest(v_days) WITH ORDINALITY u(d, n)
            WHERE n > coalesce((SELECT max(f.step) FROM field.estimate_followups f WHERE f.estimate_id = e.id), 0)
              AND (e.valid_until IS NULL OR e.sent_at::date + d <= e.valid_until)
            ORDER BY n LIMIT 1) END) w
      FROM field.estimates e WHERE e.tenant_id = p_tenant AND e.status = 'sent' AND e.sent_at IS NOT NULL) q), '[]'),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'estimate_id', f.estimate_id,
        'label', 'EST-' || lpad(e.number::text, 4, '0'), 'title', e.title, 'customer_name', e.customer_name,
        'channel', f.channel, 'auto', f.auto, 'step', f.step, 'note', f.note, 'created_at', f.created_at,
        'by', CASE WHEN f.auto THEN 'Automatic' ELSE coalesce(inventory.rt_user_name(f.created_by), 'Someone') END,
        'mine', f.created_by = auth.uid()) ORDER BY f.created_at DESC)
      FROM (SELECT * FROM field.estimate_followups WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) f
      JOIN field.estimates e ON e.id = f.estimate_id), '[]'));
END $$;

CREATE OR REPLACE FUNCTION field.est_followup_log(p_tenant uuid, p_estimate uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_channel TEXT := coalesce(nullif(p_data->>'channel', ''), 'phone'); v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), ''); out_id UUID;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF v_channel NOT IN ('email', 'phone', 'whatsapp', 'sms', 'visit', 'other') THEN RAISE EXCEPTION 'Choose how you got in touch'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM field.estimates WHERE id = p_estimate AND tenant_id = p_tenant AND status <> 'draft') THEN
    RAISE EXCEPTION 'Estimate not found, or it has not been sent yet';
  END IF;
  INSERT INTO field.estimate_followups (tenant_id, estimate_id, channel, auto, note)
    VALUES (p_tenant, p_estimate, v_channel, false, v_note) RETURNING id INTO out_id;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION field.est_followup_send(p_tenant uuid, p_estimate uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE e field.estimates; v_send BIGINT;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO e FROM field.estimates WHERE id = p_estimate AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Estimate not found'; END IF;
  IF e.status <> 'sent' THEN RAISE EXCEPTION 'Only estimates waiting for the customer can be chased'; END IF;
  IF e.valid_until IS NOT NULL AND e.valid_until < current_date THEN RAISE EXCEPTION 'This estimate has expired. Change the valid until date first'; END IF;
  IF coalesce(e.customer_email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'This estimate has no email address. Call or message the customer instead'; END IF;
  IF EXISTS (SELECT 1 FROM field.estimate_followups WHERE estimate_id = e.id AND channel = 'email' AND created_at > now() - interval '12 hours') THEN
    RAISE EXCEPTION 'A reminder went to this customer in the last 12 hours. Give them time to answer';
  END IF;
  v_send := field.est_followup_email(e.id);
  INSERT INTO field.estimate_followups (tenant_id, estimate_id, channel, auto, note, send_id)
    VALUES (p_tenant, e.id, 'email', false, CASE WHEN v_send IS NULL THEN 'Not emailed: demo company' ELSE 'Reminder email sent' END, v_send);
  RETURN jsonb_build_object('sent', v_send IS NOT NULL, 'to', e.customer_email);
END $$;

CREATE OR REPLACE FUNCTION field.est_followup_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f field.estimate_followups;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO f FROM field.estimate_followups WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That note is not there any more'; END IF;
  IF f.auto THEN RAISE EXCEPTION 'Automatic reminders stay in the log'; END IF;
  IF f.created_by IS DISTINCT FROM auth.uid() THEN PERFORM field.require_manager(p_tenant); END IF;
  DELETE FROM field.estimate_followups WHERE id = p_id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION field.est_followup_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_days SMALLINT[]; v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF jsonb_typeof(p_data->'days') <> 'array' THEN RAISE EXCEPTION 'Choose when reminders go out'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_data->'days') d WHERE d !~ '^\d{1,3}$' OR d::int NOT BETWEEN 1 AND 90) THEN
    RAISE EXCEPTION 'Use days from 1 to 90 after sending';
  END IF;
  SELECT array_agg(DISTINCT d::smallint ORDER BY d::smallint) INTO v_days FROM jsonb_array_elements_text(p_data->'days') d;
  IF coalesce(cardinality(v_days), 0) NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Choose from one to five reminder days'; END IF;
  IF char_length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  INSERT INTO field.estimate_followup_settings (tenant_id, enabled, days, note, updated_at, updated_by)
    VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v_days, v_note, now(), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, days = EXCLUDED.days, note = EXCLUDED.note,
    updated_at = now(), updated_by = auth.uid();
  RETURN jsonb_build_object('enabled', coalesce((p_data->>'enabled')::boolean, false), 'days', to_jsonb(v_days));
END $$;

-- Daily: send the latest reminder step that has come due and not been sent. One email per estimate per run.
CREATE OR REPLACE FUNCTION field.est_followup_run()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r record; v_send BIGINT; n INT := 0;
BEGIN
  FOR r IN
    SELECT e.id, e.tenant_id, e.number, e.title, e.customer_name, e.customer_email, e.created_by, due.step
    FROM field.estimates e
    JOIN field.estimate_followup_settings fs ON fs.tenant_id = e.tenant_id AND fs.enabled
    CROSS JOIN LATERAL (
      SELECT max(u.n)::smallint AS step FROM unnest(fs.days) WITH ORDINALITY u(d, n) WHERE e.sent_at::date + u.d <= current_date
    ) due
    WHERE e.status = 'sent' AND e.sent_at IS NOT NULL AND due.step IS NOT NULL
      AND (e.valid_until IS NULL OR e.valid_until >= current_date)
      AND due.step > coalesce((SELECT max(f.step) FROM field.estimate_followups f WHERE f.estimate_id = e.id), 0)
    LIMIT 2000
  LOOP
    BEGIN
      IF coalesce(r.customer_email, '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        v_send := field.est_followup_email(r.id);
        INSERT INTO field.estimate_followups (tenant_id, estimate_id, step, channel, auto, note, send_id, created_by)
          VALUES (r.tenant_id, r.id, r.step, 'email', true,
            CASE WHEN v_send IS NULL THEN 'Not emailed: demo company' ELSE 'Reminder ' || r.step || ' emailed' END, v_send, NULL)
          ON CONFLICT DO NOTHING;
      ELSE
        INSERT INTO field.estimate_followups (tenant_id, estimate_id, step, channel, auto, note, created_by)
          VALUES (r.tenant_id, r.id, r.step, 'other', true, 'No email address, so staff were asked to call', NULL)
          ON CONFLICT DO NOTHING;
      END IF;
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      SELECT r.tenant_id, m.user_id,
        left(CASE WHEN coalesce(r.customer_email, '') = '' THEN 'Chase estimate ' ELSE 'Reminder sent for estimate ' END
          || 'EST-' || lpad(r.number::text, 4, '0') || ' for ' || r.customer_name, 200),
        CASE WHEN coalesce(r.customer_email, '') = '' THEN 'The customer has not answered ' || r.title || ' and there is no email address. Give them a call.'
          ELSE 'The customer has not answered ' || r.title || ' yet, so a reminder email went out. A call often helps too.' END,
        '/saas/field/estimate-follow-ups', 'field-est-followup:' || r.id || ':' || r.step
      FROM public.tenant_members m
      WHERE m.tenant_id = r.tenant_id
        AND (m.user_id = r.created_by OR (NOT EXISTS (SELECT 1 FROM public.tenant_members x WHERE x.tenant_id = r.tenant_id AND x.user_id = r.created_by)
             AND m.role IN ('owner', 'admin')))
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
      n := n + 1;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Estimate follow-up for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;
  RETURN n;
END $$;

-- Technician commission ------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.commission_lines(p_tenant uuid, p_from date, p_to date)
 RETURNS TABLE(user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH sales AS (
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0)
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.user_id = b.staff_id AND st.tenant_id = b.tenant_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
    UNION ALL
    SELECT t.staff_user, 'Tip', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, NULL, 'Tip: ' || sv.name, 'tips', t.amount
    FROM scheduler.booking_tips t JOIN scheduler.bookings b ON b.id = t.booking_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE t.tenant_id = p_tenant AND b.starts_at::date BETWEEN p_from AND p_to
    UNION ALL
    -- 919: completed field jobs, once invoiced, credited to the job's technician on the invoice subtotal before tax
    SELECT tc.user_id, 'Field job', field.label(j.number), inv.invoice_date, NULL, NULL, j.title, 'field',
      round(coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0), 0), 2)
    FROM field.jobs j JOIN field.technicians tc ON tc.id = j.technician_id JOIN accounting.invoices inv ON inv.id = j.invoice_id
    WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND tc.user_id IS NOT NULL
      AND inv.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND inv.invoice_date BETWEEN p_from AND p_to
  )
  SELECT s.uid, s.src, s.ref, s.d, s.label, s.kind, s.value,
    CASE WHEN s.kind = 'tips' THEN 100 ELSE r.rate_pct END,
    CASE WHEN s.kind = 'tips' THEN s.value ELSE round(s.value * coalesce(r.rate_pct, 0) / 100, 2) END
  FROM sales s
  LEFT JOIN LATERAL (
    SELECT cr.rate_pct FROM hr.commission_rules cr
    WHERE s.kind <> 'tips' AND cr.tenant_id = p_tenant AND cr.active AND (cr.user_id IS NULL OR cr.user_id = s.uid)
      AND (cr.applies_to = 'all' OR cr.applies_to = s.kind
           OR (cr.applies_to = 'item' AND cr.item_id = s.item_id) OR (cr.applies_to = 'service' AND cr.service_id = s.service_id))
    ORDER BY (cr.user_id IS NOT NULL) DESC, CASE WHEN cr.applies_to IN ('item','service') THEN 0 WHEN cr.applies_to = 'all' THEN 2 ELSE 1 END, cr.created_at
    LIMIT 1
  ) r ON true
  WHERE s.value <> 0;
$function$;

CREATE OR REPLACE FUNCTION hr.save_commission_rule(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE out_id uuid; who uuid := nullif(p_data->>'user_id', '')::uuid; kind text := p_data->>'applies_to';
  itm uuid := nullif(p_data->>'item_id', '')::uuid; svc uuid := nullif(p_data->>'service_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF kind NOT IN ('all','products','services','item','service','field') THEN RAISE EXCEPTION 'Choose what the rule covers'; END IF;
  IF coalesce(p_data->>'rate_pct', '') !~ '^\d+(\.\d+)?$' OR (p_data->>'rate_pct')::numeric > 100 THEN RAISE EXCEPTION 'Enter a rate from 0 to 100%%'; END IF;
  IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'That person is not on the team'; END IF;
  IF kind = 'item' AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = itm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a product'; END IF;
  IF kind = 'service' AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = svc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a service'; END IF;
  IF kind <> 'item' THEN itm := NULL; END IF;
  IF kind <> 'service' THEN svc := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.commission_rules (tenant_id, user_id, applies_to, item_id, service_id, rate_pct, active)
      VALUES (p_tenant, who, kind, itm, svc, (p_data->>'rate_pct')::numeric, coalesce((p_data->>'active')::boolean, true)) RETURNING id INTO out_id;
  ELSE
    UPDATE hr.commission_rules SET user_id = who, applies_to = kind, item_id = itm, service_id = svc, rate_pct = (p_data->>'rate_pct')::numeric,
        active = coalesce((p_data->>'active')::boolean, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN out_id;
END $function$;

-- Online booking -------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.booking_types(p_tenant uuid, p_ids uuid[])
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'duration_minutes', t.duration_minutes) ORDER BY t.name), '[]')
  FROM field.job_types t
  WHERE t.tenant_id = p_tenant AND t.active AND (cardinality(p_ids) = 0 OR t.id = ANY(p_ids));
$$;

-- Every arrival window from p_from for p_days, with how many visits it already holds.
CREATE OR REPLACE FUNCTION field.booking_windows(p_tenant uuid, p_from date, p_days int)
RETURNS TABLE(day date, idx int, label text, t_from text, t_to text, starts timestamptz, ends timestamptz, used int, cap int, open boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE bs field.booking_settings; zone TEXT := field.zone(p_tenant); today DATE; v_last DATE; earliest TIMESTAMPTZ;
BEGIN
  SELECT * INTO bs FROM field.booking_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN; END IF;
  today := (now() AT TIME ZONE zone)::date;
  v_last := today + bs.max_days_ahead;
  earliest := now() + bs.lead_hours * interval '1 hour';
  RETURN QUERY
  WITH days AS (
    SELECT g::date AS d FROM generate_series(greatest(p_from, today), least(greatest(p_from, today) + greatest(least(p_days, 31), 1) - 1, v_last), interval '1 day') g
    WHERE extract(isodow FROM g)::smallint = ANY(bs.days)
  ), wins AS (
    SELECT d.d, (w.n - 1)::int AS i, w.x->>'label' AS lbl, w.x->>'from' AS f, w.x->>'to' AS t,
      (d.d + (w.x->>'from')::time) AT TIME ZONE zone AS ws, (d.d + (w.x->>'to')::time) AT TIME ZONE zone AS we
    FROM days d CROSS JOIN LATERAL jsonb_array_elements(bs.windows) WITH ORDINALITY w(x, n)
  )
  SELECT w.d, w.i, w.lbl, w.f, w.t, w.ws, w.we,
    (SELECT count(*)::int FROM field.jobs j WHERE j.tenant_id = p_tenant AND j.status <> 'cancelled'
       AND coalesce(j.scheduled_start, j.window_start) >= w.ws AND coalesce(j.scheduled_start, j.window_start) < w.we),
    bs.per_window,
    w.ws >= earliest
  FROM wins w ORDER BY w.d, w.ws;
END $$;

CREATE OR REPLACE FUNCTION field.booking_setup(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bs field.booking_settings; zone TEXT := field.zone(p_tenant);
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO bs FROM field.booking_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    -- Settings start switched off; making the row here gives the company its link
    INSERT INTO field.booking_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
    SELECT * INTO bs FROM field.booking_settings WHERE tenant_id = p_tenant;
  END IF;
  RETURN jsonb_build_object(
    'is_manager', field.is_manager(p_tenant),
    'time_zone', zone,
    'settings', jsonb_build_object('enabled', bs.enabled, 'key', bs.key, 'welcome', bs.welcome, 'job_type_ids', to_jsonb(bs.job_type_ids),
      'days', to_jsonb(bs.days), 'windows', bs.windows, 'per_window', bs.per_window, 'lead_hours', bs.lead_hours,
      'max_days_ahead', bs.max_days_ahead, 'send_email', bs.send_email),
    'job_types', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'duration_minutes', duration_minutes) ORDER BY name)
      FROM field.job_types WHERE tenant_id = p_tenant AND active), '[]'),
    'week', coalesce((SELECT jsonb_agg(jsonb_build_object('date', w.day, 'label', w.label, 'from', w.t_from, 'to', w.t_to, 'used', w.used, 'cap', w.cap) ORDER BY w.starts)
      FROM field.booking_windows(p_tenant, (now() AT TIME ZONE zone)::date, 7) w), '[]'),
    'requests', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', field.label(j.number), 'title', j.title,
        'customer_name', j.customer_name, 'customer_phone', j.customer_phone, 'site_address', j.site_address, 'status', j.status,
        'window_date', to_char(j.window_start AT TIME ZONE zone, 'YYYY-MM-DD'), 'window_from', to_char(j.window_start AT TIME ZONE zone, 'HH24:MI'),
        'window_to', to_char(j.window_end AT TIME ZONE zone, 'HH24:MI'), 'technician', (SELECT t.display_name FROM field.technicians t WHERE t.id = j.technician_id),
        'scheduled_start', j.scheduled_start, 'created_at', j.created_at) ORDER BY j.created_at DESC)
      FROM (SELECT * FROM field.jobs WHERE tenant_id = p_tenant AND source = 'online' ORDER BY created_at DESC LIMIT 100) j), '[]'));
END $$;

CREATE OR REPLACE FUNCTION field.booking_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_days SMALLINT[]; v_types UUID[]; v_windows JSONB := '[]'; w JSONB; v_label TEXT; v_from TIME; v_to TIME;
  v_per INT; v_lead INT; v_ahead INT; v_welcome TEXT := nullif(btrim(coalesce(p_data->>'welcome', '')), '');
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF jsonb_typeof(p_data->'days') <> 'array' OR jsonb_typeof(p_data->'windows') <> 'array' OR jsonb_typeof(coalesce(p_data->'job_type_ids', '[]')) <> 'array' THEN
    RAISE EXCEPTION 'Something in the form is missing. Reload the page and try again';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_data->'days') d WHERE d !~ '^[1-7]$') THEN RAISE EXCEPTION 'Choose the days you take visits'; END IF;
  SELECT array_agg(DISTINCT d::smallint ORDER BY d::smallint) INTO v_days FROM jsonb_array_elements_text(p_data->'days') d;
  IF v_days IS NULL THEN RAISE EXCEPTION 'Choose at least one day you take visits'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(p_data->'job_type_ids', '[]')) x
             WHERE x !~ '^[0-9a-f-]{36}$' OR NOT EXISTS (SELECT 1 FROM field.job_types t WHERE t.id = x::uuid AND t.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'One of the job types is not there any more. Reload the page';
  END IF;
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_types FROM jsonb_array_elements_text(coalesce(p_data->'job_type_ids', '[]')) x;
  IF jsonb_array_length(p_data->'windows') NOT BETWEEN 1 AND 6 THEN RAISE EXCEPTION 'Add from one to six arrival windows'; END IF;
  FOR w IN SELECT x FROM jsonb_array_elements(p_data->'windows') x LOOP
    v_label := btrim(coalesce(w->>'label', ''));
    IF char_length(v_label) NOT BETWEEN 1 AND 40 THEN RAISE EXCEPTION 'Give each arrival window a short name'; END IF;
    IF coalesce(w->>'from', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' OR coalesce(w->>'to', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' THEN
      RAISE EXCEPTION 'Enter the times for %', v_label;
    END IF;
    v_from := (w->>'from')::time; v_to := (w->>'to')::time;
    IF v_to <= v_from THEN RAISE EXCEPTION 'The end of % must be after its start', v_label; END IF;
    v_windows := v_windows || jsonb_build_array(jsonb_build_object('label', v_label, 'from', to_char(v_from, 'HH24:MI'), 'to', to_char(v_to, 'HH24:MI')));
  END LOOP;
  SELECT jsonb_agg(x ORDER BY x->>'from') INTO v_windows FROM jsonb_array_elements(v_windows) x;
  v_per := CASE WHEN coalesce(p_data->>'per_window', '') ~ '^\d{1,3}$' THEN (p_data->>'per_window')::int END;
  v_lead := CASE WHEN coalesce(p_data->>'lead_hours', '') ~ '^\d{1,3}$' THEN (p_data->>'lead_hours')::int END;
  v_ahead := CASE WHEN coalesce(p_data->>'max_days_ahead', '') ~ '^\d{1,3}$' THEN (p_data->>'max_days_ahead')::int END;
  IF v_per IS NULL OR v_per NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Visits per window must be from 1 to 100'; END IF;
  IF v_lead IS NULL OR v_lead NOT BETWEEN 0 AND 720 THEN RAISE EXCEPTION 'Notice must be from 0 to 720 hours'; END IF;
  IF v_ahead IS NULL OR v_ahead NOT BETWEEN 1 AND 180 THEN RAISE EXCEPTION 'Days ahead must be from 1 to 180'; END IF;
  IF char_length(v_welcome) > 1000 THEN RAISE EXCEPTION 'Keep the welcome message under 1,000 characters'; END IF;
  INSERT INTO field.booking_settings (tenant_id, enabled, welcome, job_type_ids, days, windows, per_window, lead_hours, max_days_ahead, send_email, updated_at, updated_by)
    VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v_welcome, v_types, v_days, v_windows, v_per, v_lead, v_ahead,
      coalesce((p_data->>'send_email')::boolean, true), now(), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, welcome = EXCLUDED.welcome, job_type_ids = EXCLUDED.job_type_ids,
    days = EXCLUDED.days, windows = EXCLUDED.windows, per_window = EXCLUDED.per_window, lead_hours = EXCLUDED.lead_hours,
    max_days_ahead = EXCLUDED.max_days_ahead, send_email = EXCLUDED.send_email, updated_at = now(), updated_by = auth.uid();
  RETURN field.booking_setup(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION field.booking_new_link(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_key TEXT;
BEGIN
  PERFORM field.require_manager(p_tenant);
  INSERT INTO field.booking_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  UPDATE field.booking_settings SET key = encode(extensions.gen_random_bytes(12), 'hex'), updated_at = now(), updated_by = auth.uid()
    WHERE tenant_id = p_tenant RETURNING key INTO v_key;
  RETURN jsonb_build_object('key', v_key);
END $$;

-- Public -------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION field.booking_page(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE bs field.booking_settings; zone TEXT;
BEGIN
  IF p_key IS NULL OR p_key !~ '^[0-9a-f]{24}$' THEN RETURN NULL; END IF;
  SELECT * INTO bs FROM field.booking_settings WHERE key = p_key AND enabled;
  IF NOT FOUND THEN RETURN NULL; END IF;
  zone := field.zone(bs.tenant_id);
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = bs.tenant_id),
    'welcome', bs.welcome, 'time_zone', zone, 'today', (now() AT TIME ZONE zone)::date, 'max_days_ahead', bs.max_days_ahead,
    'windows', bs.windows, 'job_types', field.booking_types(bs.tenant_id, bs.job_type_ids));
END $$;

CREATE OR REPLACE FUNCTION field.booking_slots(p_key text, p_from date, p_days int)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE bs field.booking_settings;
BEGIN
  IF p_key IS NULL OR p_key !~ '^[0-9a-f]{24}$' THEN RETURN '[]'; END IF;
  SELECT * INTO bs FROM field.booking_settings WHERE key = p_key AND enabled;
  IF NOT FOUND THEN RETURN '[]'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('date', w.day, 'window', w.idx, 'label', w.label, 'from', w.t_from, 'to', w.t_to,
      'left', greatest(w.cap - w.used, 0)) ORDER BY w.starts)
    FROM field.booking_windows(bs.tenant_id, coalesce(p_from, current_date), coalesce(p_days, 7)) w
    WHERE w.open AND w.used < w.cap), '[]');
END $$;

CREATE OR REPLACE FUNCTION field.booking_request(p_key text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  bs field.booking_settings; zone TEXT; jt field.job_types; w record; j field.jobs;
  v_name TEXT := left(btrim(coalesce(p_data->>'name', '')), 200);
  v_phone TEXT := left(btrim(coalesce(p_data->>'phone', '')), 40);
  v_email TEXT := lower(left(btrim(coalesce(p_data->>'email', '')), 254));
  v_address TEXT := left(btrim(coalesce(p_data->>'address', '')), 500);
  v_problem TEXT := left(btrim(coalesce(p_data->>'problem', '')), 2000);
  v_type UUID; v_date DATE; v_idx INT; v_customer UUID; v_job UUID; v_company TEXT; v_link TEXT; v_emailed BOOLEAN := false;
  v_when TEXT; v_text TEXT; v_html TEXT;
BEGIN
  IF p_key IS NULL OR p_key !~ '^[0-9a-f]{24}$' THEN RAISE EXCEPTION 'This booking page is not available'; END IF;
  SELECT * INTO bs FROM field.booking_settings WHERE key = p_key AND enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This booking page is not available'; END IF;
  -- The hidden website field is only filled in by bots: answer as if it worked and keep nothing
  IF nullif(btrim(coalesce(p_data->>'website', '')), '') IS NOT NULL THEN RETURN jsonb_build_object('ok', true); END IF;
  zone := field.zone(bs.tenant_id);
  v_company := (SELECT name FROM public.tenants WHERE id = bs.tenant_id);

  IF char_length(v_name) < 2 THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF v_phone !~ '^\+?[0-9 ()\-.]{6,40}$' THEN RAISE EXCEPTION 'Enter a phone number we can call'; END IF;
  IF v_email <> '' AND v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Check your email address'; END IF;
  IF char_length(v_address) < 5 THEN RAISE EXCEPTION 'Enter the address for the visit'; END IF;
  IF coalesce(p_data->>'date', '') !~ '^\d{4}-\d{2}-\d{2}$' OR coalesce(p_data->>'window', '') !~ '^\d$' THEN RAISE EXCEPTION 'Pick a day and an arrival time'; END IF;
  v_date := (p_data->>'date')::date;
  v_idx := (p_data->>'window')::int;

  IF jsonb_array_length(field.booking_types(bs.tenant_id, bs.job_type_ids)) > 0 THEN
    v_type := CASE WHEN coalesce(p_data->>'job_type_id', '') ~ '^[0-9a-f-]{36}$' THEN (p_data->>'job_type_id')::uuid END;
    SELECT * INTO jt FROM field.job_types t WHERE t.id = v_type AND t.tenant_id = bs.tenant_id AND t.active
      AND (cardinality(bs.job_type_ids) = 0 OR t.id = ANY(bs.job_type_ids));
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose what you need help with'; END IF;
  END IF;

  -- Limits: a burst of requests to one company, and the same person asking again and again
  IF (SELECT count(*) FROM field.jobs WHERE tenant_id = bs.tenant_id AND source = 'online' AND created_at > now() - interval '1 hour') >= 30 THEN
    RAISE EXCEPTION 'We are taking a lot of bookings right now. Please try again in a little while, or call %', v_company;
  END IF;
  IF (SELECT count(*) FROM field.jobs WHERE tenant_id = bs.tenant_id AND source = 'online' AND created_at > now() - interval '1 day'
        AND status <> 'cancelled' AND (regexp_replace(customer_phone, '\D', '', 'g') = regexp_replace(v_phone, '\D', '', 'g')
             OR (v_email <> '' AND lower(customer_email) = v_email))) >= 3 THEN
    RAISE EXCEPTION 'You have already asked for visits today. % will be in touch soon', v_company;
  END IF;

  -- One booking at a time per company, so two people cannot take the last place in a window
  PERFORM pg_advisory_xact_lock(hashtextextended(bs.tenant_id::text, 9191));
  SELECT * INTO w FROM field.booking_windows(bs.tenant_id, v_date, 1) x WHERE x.day = v_date AND x.idx = v_idx;
  IF NOT FOUND OR NOT w.open THEN RAISE EXCEPTION 'That time is not available. Please pick another'; END IF;
  IF w.used >= w.cap THEN RAISE EXCEPTION 'That time is no longer free. Please pick another'; END IF;

  IF v_email <> '' THEN
    SELECT id INTO v_customer FROM accounting.customers WHERE tenant_id = bs.tenant_id AND lower(email) = v_email ORDER BY created_at LIMIT 1;
  END IF;

  v_job := field.save_job_core(bs.tenant_id, NULL, jsonb_build_object(
    'title', coalesce(jt.name, 'Service visit'), 'customer_id', v_customer, 'customer_name', v_name,
    'customer_phone', v_phone, 'customer_email', nullif(v_email, ''), 'site_address', v_address, 'job_type_id', jt.id,
    'description', left('Booked online for ' || w.label || ' (' || w.t_from || ' to ' || w.t_to || ').' || coalesce(E'\n\n' || nullif(v_problem, ''), ''), 4000),
    'window_date', v_date, 'window_from', w.t_from, 'window_to', w.t_to), 'online');
  INSERT INTO field.job_events (tenant_id, job_id, status, note)
    VALUES (bs.tenant_id, v_job, 'new', 'Booked online by the customer for ' || to_char(v_date, 'FMDy DD Mon') || ', ' || w.label);
  SELECT * INTO j FROM field.jobs WHERE id = v_job;

  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT bs.tenant_id, m.user_id, left('New online booking: ' || j.title || ' for ' || v_name, 200),
    'Wants a visit on ' || to_char(v_date, 'FMDy DD Mon') || ', ' || w.label || ' (' || w.t_from || ' to ' || w.t_to || '). Assign a technician on the dispatch board.',
    '/saas/field/jobs/' || v_job, 'field-online-booking:' || v_job
  FROM public.tenant_members m WHERE m.tenant_id = bs.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;

  v_link := accounting.app_url() || '/job/' || j.token;
  v_when := to_char(v_date, 'FMDay DD Month YYYY') || ', ' || w.label || ' (arrival between ' || w.t_from || ' and ' || w.t_to || ')';
  IF bs.send_email AND v_email <> '' AND NOT coalesce(demo.is_demo_tenant(bs.tenant_id), false) THEN
    BEGIN
      v_text := 'Hi ' || split_part(v_name, ' ', 1) || ',' || E'\n\n' || 'Thanks for booking with ' || v_company || '. We have your request for '
        || j.title || ' on ' || v_when || '.' || E'\n\n' || 'We will confirm the technician and time. Follow your visit here: ' || v_link
        || E'\n\n' || v_company;
      v_html := '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
        || '<p style="margin:0 0 16px;">Hi ' || marketing.esc(split_part(v_name, ' ', 1)) || ',</p>'
        || '<p style="margin:0 0 16px;">Thanks for booking with ' || marketing.esc(v_company) || '. We have your request for ' || marketing.esc(j.title) || ' on <strong>' || marketing.esc(v_when) || '</strong>.</p>'
        || '<p style="margin:0 0 16px;">We will confirm the technician and time.</p>'
        || '<p style="margin:0 0 8px;"><a href="' || marketing.esc(v_link) || '" style="display:inline-block;background:#16140f;color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">Follow my visit</a></p>'
        || '</td></tr><tr><td style="padding:0 32px 24px;font-size:12px;color:#8a8a94;">' || marketing.esc(v_company) || '</td></tr></table></body></html>';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
        VALUES (bs.tenant_id, 'transactional', 'email', v_email, left(v_name, 120), left('Your visit request with ' || v_company, 200), v_text, v_html, NULL);
      v_emailed := true;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Online booking email for % skipped: %', v_job, SQLERRM;
    END;
  END IF;

  RETURN jsonb_build_object('ok', true, 'company', v_company, 'number', field.label(j.number), 'title', j.title,
    'date', v_date, 'label', w.label, 'from', w.t_from, 'to', w.t_to, 'time_zone', zone, 'token', j.token,
    'name', v_name, 'emailed', v_emailed);
END $$;

-- Grants ---------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION field.est_followup_email(uuid), field.est_followup_run(), field.booking_types(uuid, uuid[]),
  field.booking_windows(uuid, date, int) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION field.est_followups(uuid), field.est_followup_log(uuid, uuid, jsonb), field.est_followup_send(uuid, uuid),
  field.est_followup_delete(uuid, uuid), field.est_followup_save_settings(uuid, jsonb), field.booking_setup(uuid),
  field.booking_save_settings(uuid, jsonb), field.booking_new_link(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION field.est_followups(uuid), field.est_followup_log(uuid, uuid, jsonb), field.est_followup_send(uuid, uuid),
  field.est_followup_delete(uuid, uuid), field.est_followup_save_settings(uuid, jsonb), field.booking_setup(uuid),
  field.booking_save_settings(uuid, jsonb), field.booking_new_link(uuid) TO authenticated;
REVOKE ALL ON FUNCTION field.booking_page(text), field.booking_slots(text, date, int), field.booking_request(text, jsonb) FROM public;
GRANT EXECUTE ON FUNCTION field.booking_page(text), field.booking_slots(text, date, int), field.booking_request(text, jsonb) TO anon, authenticated;

SELECT cron.unschedule('field-estimate-followups') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'field-estimate-followups');
SELECT cron.schedule('field-estimate-followups', '5 7 * * *', 'SELECT field.est_followup_run()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
