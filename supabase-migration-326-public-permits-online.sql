-- 326: Public sector (pack public_sector): online permit applications with payment, automatic renewal reminder emails,
-- and inspections tied to permits. Run after 193b, 323 (ind_pay_token) and 062 (email through Resend).
-- 1. Online applications: the organisation publishes a link. Residents pick a permit type, give their details and
--    apply; the fee invoice is raised at once and, when card payments are on, they get a pay-now link. They can check
--    the status later with their application number and email.
-- 2. Renewal reminders: when switched on, every day at 07:20 each approved permit that expires within the reminder
--    window gets one email (to the holder's email on file), sent every 5 minutes through the same Resend connection as
--    invoice reminders. Each permit is reminded once per expiry.
-- 3. Inspections: site visits booked against a permit with an inspector and date; the result (passed / failed with
--    findings) is recorded, and a failed visit can book its follow-up visit.

ALTER TABLE accounting.ps_settings ADD COLUMN IF NOT EXISTS permit_portal_token text UNIQUE;
ALTER TABLE accounting.ps_settings ADD COLUMN IF NOT EXISTS auto_remind boolean NOT NULL DEFAULT false;
ALTER TABLE accounting.ps_settings ADD COLUMN IF NOT EXISTS remind_reply_to text CHECK (remind_reply_to IS NULL OR remind_reply_to ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$');
ALTER TABLE accounting.ps_permits ADD COLUMN IF NOT EXISTS source text NOT NULL DEFAULT 'staff';

CREATE TABLE accounting.ps_permit_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  permit_id uuid NOT NULL REFERENCES accounting.ps_permits(id) ON DELETE CASCADE,
  expires_on date NOT NULL,
  to_address text NOT NULL,
  subject text NOT NULL,
  body text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed')),
  request_id bigint,
  error text,
  attempts int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz,
  UNIQUE (permit_id, expires_on)
);

CREATE TABLE accounting.ps_inspections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  permit_id uuid NOT NULL REFERENCES accounting.ps_permits(id) ON DELETE CASCADE,
  kind text NOT NULL DEFAULT 'Site visit' CHECK (length(btrim(kind)) BETWEEN 1 AND 80),
  scheduled_on date NOT NULL,
  inspector text CHECK (length(inspector) <= 120),
  status text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'passed', 'failed', 'cancelled')),
  findings text CHECK (length(findings) <= 2000),
  done_on date,
  follow_up_of uuid REFERENCES accounting.ps_inspections(id),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.ps_inspections (tenant_id, scheduled_on);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ps_permit_emails', 'ps_inspections'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Settings for the new parts
CREATE OR REPLACE FUNCTION accounting.ps_permit_online_save(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ps_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE accounting.ps_settings SET
    auto_remind = coalesce((p_data->>'auto_remind')::boolean, auto_remind),
    remind_days = coalesce(nullif(p_data->>'remind_days', '')::int, remind_days),
    remind_reply_to = CASE WHEN p_data ? 'remind_reply_to' THEN nullif(lower(btrim(p_data->>'remind_reply_to')), '') ELSE remind_reply_to END,
    permit_portal_token = CASE WHEN (p_data->>'publish')::boolean IS TRUE AND permit_portal_token IS NULL THEN encode(extensions.gen_random_bytes(24), 'hex')
                               WHEN (p_data->>'publish')::boolean IS FALSE THEN NULL ELSE permit_portal_token END,
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN (SELECT jsonb_build_object('auto_remind', auto_remind, 'remind_days', remind_days, 'remind_reply_to', remind_reply_to, 'permit_portal_token', permit_portal_token)
    FROM accounting.ps_settings WHERE tenant_id = p_tenant);
END;
$$;

-- Online applications (no sign-in) ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ps_permit_portal(p_token text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE permit_portal_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This application page isn’t available'; END IF;
  RETURN jsonb_build_object('organisation', (SELECT name FROM public.tenants WHERE id = s.tenant_id), 'currency', accounting.base_currency(s.tenant_id),
    'types', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'fee', t.fee, 'valid_months', t.valid_months, 'conditions', t.conditions) ORDER BY t.name)
      FROM accounting.ps_permit_types t WHERE t.tenant_id = s.tenant_id AND t.is_active), '[]'));
END;
$$;

-- p_data: {type_id, name, email, phone, address, site, details}
CREATE OR REPLACE FUNCTION accounting.ps_permit_portal_apply(p_token text, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings; t accounting.ps_permit_types; v_cust uuid; v_id uuid; v_no text; v_inv uuid; v_cc uuid; v_email text := lower(btrim(p_data->>'email'));
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE permit_portal_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This application page isn’t available'; END IF;
  SELECT * INTO t FROM accounting.ps_permit_types WHERE id = nullif(p_data->>'type_id', '')::uuid AND tenant_id = s.tenant_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose what you are applying for'; END IF;
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF coalesce(v_email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF btrim(coalesce(p_data->>'site', '')) = '' THEN RAISE EXCEPTION 'Enter the address or place the permit is for'; END IF;
  IF (SELECT count(*) FROM accounting.ps_permits WHERE tenant_id = s.tenant_id AND source = 'online' AND created_at > now() - interval '1 hour') >= 100 THEN
    RAISE EXCEPTION 'Too many applications right now. Please try again later.';
  END IF;
  SELECT id INTO v_cust FROM accounting.customers WHERE tenant_id = s.tenant_id AND lower(email) = v_email ORDER BY created_at LIMIT 1;
  IF v_cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone, address)
      VALUES (s.tenant_id, btrim(left(p_data->>'name', 160)), v_email, nullif(btrim(left(p_data->>'phone', 40)), ''), nullif(btrim(left(p_data->>'address', 300)), ''))
      RETURNING id INTO v_cust;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(s.tenant_id::text, 19303));
  v_no := 'PMT-' || lpad(((SELECT count(*) FROM accounting.ps_permits WHERE tenant_id = s.tenant_id) + 1)::text, 5, '0');
  INSERT INTO accounting.ps_permits (tenant_id, number, type_id, customer_id, site, details, applied_on, fee, source)
    VALUES (s.tenant_id, v_no, t.id, v_cust, btrim(left(p_data->>'site', 300)), nullif(btrim(left(p_data->>'details', 2000)), ''), current_date, t.fee, 'online')
    RETURNING id INTO v_id;
  IF t.fee > 0 THEN
    SELECT cost_center_id INTO v_cc FROM accounting.funds WHERE id = t.fund_id;
    v_inv := accounting.issue_invoice_from_lines(s.tenant_id, v_cust, current_date, current_date + 14, NULL, NULL, v_cc,
      jsonb_build_array(jsonb_build_object('description', left(format('%s fee, %s, %s', t.name, v_no, btrim(p_data->>'site')), 500), 'quantity', 1, 'unit_price', t.fee)),
      left(format('%s %s', t.name, v_no), 500), true);
    UPDATE accounting.ps_permits SET invoice_id = v_inv WHERE id = v_id;
  END IF;
  RETURN jsonb_build_object('number', v_no, 'fee', t.fee, 'invoice', (SELECT invoice_number FROM accounting.invoices WHERE id = v_inv),
    'pay_token', CASE WHEN v_inv IS NOT NULL THEN accounting.ind_pay_token(s.tenant_id, v_inv) END);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_permit_portal_status(p_token text, p_number text, p_email text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings; p accounting.ps_permits; v_inv accounting.invoices;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE permit_portal_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This application page isn’t available'; END IF;
  SELECT pm.* INTO p FROM accounting.ps_permits pm JOIN accounting.customers c ON c.id = pm.customer_id
    WHERE pm.tenant_id = s.tenant_id AND upper(pm.number) = upper(btrim(p_number)) AND lower(c.email) = lower(btrim(p_email));
  IF NOT FOUND THEN RAISE EXCEPTION 'We couldn’t find an application with that number and email'; END IF;
  SELECT * INTO v_inv FROM accounting.invoices WHERE id = p.invoice_id;
  RETURN jsonb_build_object('number', p.number, 'type', (SELECT name FROM accounting.ps_permit_types WHERE id = p.type_id), 'site', p.site,
    'status', CASE WHEN p.status = 'approved' AND p.expires_on < current_date THEN 'expired' ELSE p.status END, 'applied_on', p.applied_on,
    'decided_on', p.decided_on, 'note', p.decision_note, 'starts_on', p.starts_on, 'expires_on', p.expires_on,
    'fee', p.fee, 'paid', v_inv.status = 'paid', 'pay_token', CASE WHEN v_inv.id IS NOT NULL THEN accounting.ind_pay_token(s.tenant_id, v_inv.id) END,
    'inspections', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', i.kind, 'scheduled_on', i.scheduled_on, 'status', i.status) ORDER BY i.scheduled_on)
      FROM accounting.ps_inspections i WHERE i.permit_id = p.id AND i.status <> 'cancelled'), '[]'));
END;
$$;

-- Renewal reminder emails -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ps_queue_permit_reminders()
 RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE n int;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN 0; END IF;
  WITH due AS (
    SELECT p.id, p.tenant_id, p.number, p.expires_on, p.site, c.email, c.name AS holder, t.name AS type_name, tn.name AS org,
      coalesce(t.renewal_fee, t.fee) AS fee
    FROM accounting.ps_permits p JOIN accounting.ps_settings s ON s.tenant_id = p.tenant_id AND s.auto_remind
    JOIN accounting.customers c ON c.id = p.customer_id JOIN accounting.ps_permit_types t ON t.id = p.type_id JOIN public.tenants tn ON tn.id = p.tenant_id
    WHERE p.status = 'approved' AND p.expires_on IS NOT NULL AND p.expires_on BETWEEN current_date AND current_date + s.remind_days
      AND c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND NOT coalesce(demo.is_demo_tenant(p.tenant_id), false)),
  ins AS (
    INSERT INTO accounting.ps_permit_emails (tenant_id, permit_id, expires_on, to_address, subject, body)
    SELECT tenant_id, id, expires_on, email, left(format('Your %s %s expires on %s', type_name, number, to_char(expires_on, 'DD Mon YYYY')), 200),
      format(E'Dear %s,\n\nYour %s (%s)%s expires on %s.\n\nTo keep it valid, please renew it before then. The renewal fee is %s.\nReply to this email if you have questions.\n\n%s',
        holder, type_name, number, coalesce(' for ' || site, ''), to_char(expires_on, 'DD Mon YYYY'), to_char(fee, 'FM999G999G990D00'), org)
    FROM due ON CONFLICT (permit_id, expires_on) DO NOTHING RETURNING permit_id)
  UPDATE accounting.ps_permits SET reminded_at = now() WHERE id IN (SELECT permit_id FROM ins);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_send_permit_emails()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; api_key text; sender text; sent int := 0; request bigint;
BEGIN
  FOR r IN SELECT g.id, g.sent_at, h.status_code, h.content, h.error_msg, h.timed_out
    FROM accounting.ps_permit_emails g LEFT JOIN net._http_response h ON h.id = g.request_id WHERE g.status = 'sending' LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN UPDATE accounting.ps_permit_emails SET status = 'sent', error = NULL WHERE id = r.id;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE accounting.ps_permit_emails SET status = 'failed', error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer'), 300) WHERE id = r.id;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN UPDATE accounting.ps_permit_emails SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN RETURN jsonb_build_object('sent', 0, 'connected', false); END IF;
  FOR r IN SELECT g.*, t.name AS org, s.remind_reply_to FROM accounting.ps_permit_emails g JOIN public.tenants t ON t.id = g.tenant_id
      LEFT JOIN accounting.ps_settings s ON s.tenant_id = g.tenant_id WHERE g.status = 'queued' ORDER BY g.created_at LIMIT 50 LOOP
    request := net.http_post(url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object('from', '"' || replace(left(r.org, 80), '"', '') || '" <' || sender || '>', 'to', jsonb_build_array(r.to_address),
        'subject', r.subject, 'text', r.body, 'reply_to', r.remind_reply_to)),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
    UPDATE accounting.ps_permit_emails SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', sent, 'connected', true);
END;
$$;

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('ps-permit-reminders-queue', 'ps-permit-reminders-send');
  PERFORM cron.schedule('ps-permit-reminders-queue', '20 7 * * *', 'SELECT accounting.ps_queue_permit_reminders()');
  PERFORM cron.schedule('ps-permit-reminders-send', '*/5 * * * *', 'SELECT accounting.ps_send_permit_emails()');
END $$;

-- Inspections -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ps_inspection_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF nullif(p_data->>'scheduled_on', '') IS NULL THEN RAISE EXCEPTION 'Choose the visit date'; END IF;
  IF v_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.ps_permits WHERE id = nullif(p_data->>'permit_id', '')::uuid AND tenant_id = p_tenant AND status IN ('applied', 'approved')) THEN
      RAISE EXCEPTION 'Choose an open application or approved permit';
    END IF;
    INSERT INTO accounting.ps_inspections (tenant_id, permit_id, kind, scheduled_on, inspector)
      VALUES (p_tenant, (p_data->>'permit_id')::uuid, coalesce(nullif(btrim(left(p_data->>'kind', 80)), ''), 'Site visit'), (p_data->>'scheduled_on')::date,
        nullif(btrim(left(p_data->>'inspector', 120)), '')) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_inspections SET kind = coalesce(nullif(btrim(left(p_data->>'kind', 80)), ''), kind), scheduled_on = (p_data->>'scheduled_on')::date,
      inspector = nullif(btrim(left(p_data->>'inspector', 120)), ''), status = CASE WHEN p_data->>'status' = 'cancelled' THEN 'cancelled' ELSE status END
    WHERE id = v_id AND tenant_id = p_tenant AND status = 'scheduled';
    IF NOT FOUND THEN RAISE EXCEPTION 'Only booked visits can be changed'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_inspection_result(p_tenant uuid, p_id uuid, p_result text, p_findings text, p_follow_up date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE i accounting.ps_inspections; v_new uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_result NOT IN ('passed', 'failed') THEN RAISE EXCEPTION 'Record passed or failed'; END IF;
  IF p_result = 'failed' AND btrim(coalesce(p_findings, '')) = '' THEN RAISE EXCEPTION 'Write down what failed'; END IF;
  SELECT * INTO i FROM accounting.ps_inspections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR i.status <> 'scheduled' THEN RAISE EXCEPTION 'Only booked visits can get a result'; END IF;
  UPDATE accounting.ps_inspections SET status = p_result, findings = nullif(btrim(left(p_findings, 2000)), ''), done_on = current_date WHERE id = i.id;
  IF p_result = 'failed' AND p_follow_up IS NOT NULL THEN
    IF p_follow_up < current_date THEN RAISE EXCEPTION 'The follow-up visit must be today or later'; END IF;
    INSERT INTO accounting.ps_inspections (tenant_id, permit_id, kind, scheduled_on, inspector, follow_up_of)
      VALUES (p_tenant, i.permit_id, 'Follow-up: ' || left(i.kind, 68), p_follow_up, i.inspector, i.id) RETURNING id INTO v_new;
  END IF;
  RETURN v_new;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_inspections_list(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant),
    'online', (SELECT jsonb_build_object('auto_remind', auto_remind, 'remind_days', remind_days, 'remind_reply_to', remind_reply_to, 'permit_portal_token', permit_portal_token)
      FROM accounting.ps_settings WHERE tenant_id = p_tenant),
    'email_connected', accounting.email_connected(),
    'permits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'type', t.name, 'site', p.site, 'status', p.status, 'source', p.source) ORDER BY p.number DESC)
      FROM accounting.ps_permits p JOIN accounting.ps_permit_types t ON t.id = p.type_id WHERE p.tenant_id = p_tenant AND p.status IN ('applied', 'approved')), '[]'),
    'inspections', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'permit_id', i.permit_id, 'permit', p.number, 'site', p.site, 'kind', i.kind, 'scheduled_on', i.scheduled_on,
        'inspector', i.inspector, 'status', i.status, 'findings', i.findings, 'done_on', i.done_on, 'follow_up', i.follow_up_of IS NOT NULL) ORDER BY i.status <> 'scheduled', i.scheduled_on DESC)
      FROM accounting.ps_inspections i JOIN accounting.ps_permits p ON p.id = i.permit_id WHERE i.tenant_id = p_tenant), '[]'),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('permit', p.number, 'to', e.to_address, 'subject', e.subject, 'status', e.status, 'error', e.error, 'created_at', e.created_at) ORDER BY e.created_at DESC)
      FROM (SELECT * FROM accounting.ps_permit_emails WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) e JOIN accounting.ps_permits p ON p.id = e.permit_id), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION accounting.ps_queue_permit_reminders(), accounting.ps_send_permit_emails() FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['ps_permit_online_save(uuid,jsonb)', 'ps_inspection_save(uuid,jsonb)', 'ps_inspection_result(uuid,uuid,text,text,date)', 'ps_inspections_list(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['ps_permit_portal(text)', 'ps_permit_portal_apply(text,jsonb)', 'ps_permit_portal_status(text,text,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
