-- Run after supabase-migration-061.
-- Automatic payment reminders, with a pay-now link, sent by email without anyone lifting a finger.
-- * Each company turns them on and chooses: a few days before the due date, on the due date, and
--   after it on the steps in Follow-ups (accounting.followup_levels, or the default three).
-- * Every hour (pg_cron) the latest step each open invoice has reached is queued once. Steps it
--   skipped are not sent late, nothing goes out twice for the same step, at most one reminder per
--   invoice every 4 days, and at most 100 a company a day. Demo companies never send.
-- * Every 5 minutes the queue is sent through Resend with pg_net, and the answer is recorded.
--   The Resend key and sender address live in Supabase Vault as 'resend_api_key' and
--   'reminder_email_from' (an address on a domain verified in Resend). Without both, nothing is
--   queued and the screen says email isn't connected.
-- * If the company takes card payments, each email carries the invoice's pay-now link.

CREATE TABLE accounting.reminder_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  days_before INT CHECK (days_before IS NULL OR days_before BETWEEN 1 AND 30),
  on_due BOOLEAN NOT NULL DEFAULT true,
  include_pay_link BOOLEAN NOT NULL DEFAULT true,
  reply_to TEXT CHECK (reply_to IS NULL OR reply_to ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  send_hour INT NOT NULL DEFAULT 9 CHECK (send_hour BETWEEN 0 AND 23),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE accounting.reminder_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  step TEXT NOT NULL CHECK (step ~ '^(before|due|after:[0-9]{1,4})$'),
  step_label TEXT NOT NULL,
  to_address TEXT NOT NULL,
  subject TEXT NOT NULL,
  body TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed')),
  request_id BIGINT,
  provider_id TEXT,
  error TEXT,
  attempts INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ,
  UNIQUE (invoice_id, step)
);
CREATE INDEX idx_reminder_log_tenant ON accounting.reminder_log (tenant_id, created_at DESC);
CREATE INDEX idx_reminder_log_status ON accounting.reminder_log (status) WHERE status IN ('queued', 'sending');

ALTER TABLE accounting.reminder_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.reminder_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.reminder_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.reminder_log FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.reminder_settings, accounting.reminder_log TO authenticated;

-- Where pay-now links point. The pay page is part of the app.
CREATE FUNCTION accounting.app_url()
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'https://api.get-ly.com' $$;

CREATE FUNCTION accounting.email_connected()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'resend_api_key')
     AND EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'reminder_email_from');
$$;

CREATE FUNCTION accounting.online_payments_on(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM accounting.settings s
    JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
    WHERE s.tenant_id = p_tenant AND a.is_cash AND a.is_active
  );
$$;

-- Every reminder step for every open invoice, with the date it falls on
CREATE FUNCTION accounting.reminder_steps(p_tenant UUID)
RETURNS TABLE (invoice_id UUID, customer_id UUID, number TEXT, customer TEXT, email TEXT, amount NUMERIC, currency TEXT,
  due DATE, step TEXT, step_label TEXT, step_date DATE, message TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH st AS (
    SELECT coalesce(r.days_before, 0) AS days_before, coalesce(r.on_due, true) AS on_due
    FROM (SELECT 1) one LEFT JOIN accounting.reminder_settings r ON r.tenant_id = p_tenant
  ),
  levels AS (
    SELECT l.days_overdue, l.name, l.message FROM accounting.followup_levels l WHERE l.tenant_id = p_tenant
    UNION ALL
    SELECT d.days_overdue, d.name, d.message FROM accounting.default_followup_levels() d
    WHERE NOT EXISTS (SELECT 1 FROM accounting.followup_levels WHERE tenant_id = p_tenant)
  ),
  inv AS (
    SELECT i.id, i.customer_id, i.invoice_number, coalesce(c.name, i.customer_name) AS customer,
      nullif(btrim(coalesce(c.email, i.customer_email)), '') AS email,
      i.amount - i.amount_paid - i.amount_credited AS amount,
      coalesce(nullif(i.currency, ''), accounting.base_currency(p_tenant)) AS currency,
      coalesce(i.due_date, i.invoice_date) AS due
    FROM accounting.invoices i
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0
  )
  SELECT inv.id, inv.customer_id, inv.invoice_number, inv.customer, inv.email, inv.amount, inv.currency, inv.due, s.step, s.label, s.d, s.message
  FROM inv CROSS JOIN st
  CROSS JOIN LATERAL (
    SELECT 'before' AS step, 'Before due date' AS label, inv.due - st.days_before AS d, NULL::text AS message WHERE st.days_before > 0
    UNION ALL
    SELECT 'due', 'On the due date', inv.due, NULL WHERE st.on_due
    UNION ALL
    SELECT 'after:' || l.days_overdue, l.name, inv.due + l.days_overdue, l.message FROM levels l
  ) s;
$$;

-- Subject and text for one reminder. p_link is the pay-now URL or null.
CREATE FUNCTION accounting.reminder_text(p_tenant UUID, p_step TEXT, p_message TEXT, p_customer TEXT, p_number TEXT,
  p_amount NUMERIC, p_currency TEXT, p_due DATE, p_link TEXT, OUT subject TEXT, OUT body TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  company TEXT := (SELECT name FROM public.tenants WHERE id = p_tenant);
  amount TEXT := p_currency || ' ' || to_char(p_amount, 'FM999,999,999,990.00');
  due TEXT := to_char(p_due, 'FMDD Mon YYYY');
  days INT := greatest(current_date - p_due, 0);
  pay TEXT := CASE WHEN p_link IS NULL THEN '' ELSE E'\n\nPay online in a minute: ' || p_link END;
  hello TEXT := 'Hello ' || coalesce(nullif(btrim(p_customer), ''), 'there') || ',';
BEGIN
  IF p_step = 'before' THEN
    subject := 'Invoice ' || p_number || ' from ' || company || ' is due on ' || due;
    body := hello || E'\n\nA quick note that invoice ' || p_number || ' for ' || amount || ' is due on ' || due || '.' || pay
      || E'\n\nIf you have already paid, thank you, and please ignore this message.\n\n' || company;
  ELSIF p_step = 'due' THEN
    subject := 'Invoice ' || p_number || ' from ' || company || ' is due today';
    body := hello || E'\n\nInvoice ' || p_number || ' for ' || amount || ' is due today.' || pay
      || E'\n\nIf you have already paid, thank you, and please ignore this message.\n\n' || company;
  ELSE
    subject := 'Payment reminder: invoice ' || p_number || ' from ' || company;
    body := replace(replace(replace(replace(replace(coalesce(p_message, hello || E'\n\nInvoice {invoices} is now past due.\n\n{company}'),
      '{customer}', coalesce(nullif(btrim(p_customer), ''), 'there')),
      '{invoices}', p_number || ': ' || amount || ', due ' || due),
      '{total}', amount),
      '{days}', days::text),
      '{company}', company) || pay;
  END IF;
END;
$$;

CREATE FUNCTION accounting.pay_token(p_tenant UUID, p_invoice UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t TEXT;
BEGIN
  SELECT token INTO t FROM accounting.payment_links WHERE invoice_id = p_invoice AND tenant_id = p_tenant;
  IF t IS NULL THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token)
      VALUES (p_tenant, p_invoice, encode(extensions.gen_random_bytes(32), 'hex'))
      ON CONFLICT (invoice_id) DO NOTHING;
    SELECT token INTO t FROM accounting.payment_links WHERE invoice_id = p_invoice;
  END IF;
  RETURN t;
END;
$$;

-- pg_cron, hourly: queue the latest step each open invoice has reached, once
CREATE FUNCTION accounting.queue_reminders()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  co RECORD;
  r RECORD;
  queued INT := 0;
  today_count INT;
  link TEXT;
  txt RECORD;
BEGIN
  IF NOT accounting.email_connected() THEN RETURN 0; END IF;
  FOR co IN
    SELECT s.* FROM accounting.reminder_settings s
    WHERE s.enabled AND extract(hour FROM now() AT TIME ZONE 'UTC') >= s.send_hour
      AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
  LOOP
    BEGIN
      SELECT count(*) INTO today_count FROM accounting.reminder_log WHERE tenant_id = co.tenant_id AND created_at >= date_trunc('day', now());
      FOR r IN
        SELECT DISTINCT ON (x.invoice_id) x.*
        FROM accounting.reminder_steps(co.tenant_id) x
        WHERE x.email IS NOT NULL AND x.step_date <= current_date
          -- A before-the-due-date note is no use once the day has come
          AND NOT (x.step = 'before' AND current_date >= x.due)
          AND NOT (x.step = 'due' AND current_date > x.due + 2)
          AND NOT EXISTS (SELECT 1 FROM accounting.reminder_log g WHERE g.invoice_id = x.invoice_id AND g.created_at > now() - interval '4 days')
        ORDER BY x.invoice_id, x.step_date DESC
      LOOP
        EXIT WHEN today_count >= 100;
        CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.reminder_log g WHERE g.invoice_id = r.invoice_id AND g.step = r.step);
        link := CASE WHEN co.include_pay_link AND accounting.online_payments_on(co.tenant_id)
          THEN accounting.app_url() || '/pay/' || accounting.pay_token(co.tenant_id, r.invoice_id) END;
        SELECT * INTO txt FROM accounting.reminder_text(co.tenant_id, r.step, r.message, r.customer, r.number, r.amount, r.currency, r.due, link);
        INSERT INTO accounting.reminder_log (tenant_id, invoice_id, customer_id, step, step_label, to_address, subject, body)
          VALUES (co.tenant_id, r.invoice_id, r.customer_id, r.step, r.step_label, r.email, txt.subject, txt.body)
          ON CONFLICT (invoice_id, step) DO NOTHING;
        IF FOUND THEN queued := queued + 1; today_count := today_count + 1; END IF;
      END LOOP;
    EXCEPTION WHEN others THEN
      -- One company's problem must not stop the others
      RAISE WARNING 'Reminders for % failed: %', co.tenant_id, SQLERRM;
    END;
  END LOOP;
  RETURN queued;
END;
$$;

-- pg_cron, every 5 minutes: record Resend's answers, then send what is queued
CREATE FUNCTION accounting.send_reminders()
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  api_key TEXT;
  sender TEXT;
  sent INT := 0;
  collected INT := 0;
  request BIGINT;
BEGIN
  -- Answers for what was sent
  FOR r IN
    SELECT g.id, g.sent_at, h.status_code, h.content, h.error_msg, h.timed_out
    FROM accounting.reminder_log g
    LEFT JOIN net._http_response h ON h.id = g.request_id
    WHERE g.status = 'sending'
  LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN
      UPDATE accounting.reminder_log SET status = 'sent', provider_id = left(substring(r.content FROM '"id"\s*:\s*"([^"]+)"'), 100), error = NULL WHERE id = r.id;
      collected := collected + 1;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE accounting.reminder_log SET status = 'failed',
        error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer from the email service'), 300)
        WHERE id = r.id;
      collected := collected + 1;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN
      UPDATE accounting.reminder_log SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;

  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN
    RETURN json_build_object('collected', collected, 'sent', 0, 'connected', false);
  END IF;

  FOR r IN
    SELECT g.*, t.name AS company, s.reply_to
    FROM accounting.reminder_log g
    JOIN public.tenants t ON t.id = g.tenant_id
    LEFT JOIN accounting.reminder_settings s ON s.tenant_id = g.tenant_id
    WHERE g.status = 'queued' AND NOT coalesce(demo.is_demo_tenant(g.tenant_id), false)
    ORDER BY g.created_at
    LIMIT 50
  LOOP
    request := net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object(
        'from', '"' || replace(left(r.company, 80), '"', '') || '" <' || sender || '>',
        'to', jsonb_build_array(r.to_address),
        'subject', r.subject,
        'text', r.body,
        'reply_to', r.reply_to
      )),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
      timeout_milliseconds := 8000
    );
    UPDATE accounting.reminder_log SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN json_build_object('collected', collected, 'sent', sent, 'connected', true);
END;
$$;

-- What the Reminders screen shows: settings, whether email and card payments are connected,
-- the next 14 days, what was sent, and whether reminders get invoices paid
CREATE FUNCTION accounting.reminder_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  WITH st AS (
    SELECT coalesce(r.enabled, false) AS enabled, r.days_before, coalesce(r.on_due, true) AS on_due,
      coalesce(r.include_pay_link, true) AS include_pay_link, r.reply_to, coalesce(r.send_hour, 9) AS send_hour
    FROM (SELECT 1) one LEFT JOIN accounting.reminder_settings r ON r.tenant_id = p_tenant
  ),
  steps AS (SELECT * FROM accounting.reminder_steps(p_tenant)),
  -- The step each invoice will get next, if it falls in the next 14 days
  upcoming AS (
    SELECT DISTINCT ON (x.invoice_id) x.invoice_id, x.number, x.customer, x.email, x.amount, x.currency, x.due, x.step, x.step_label,
      greatest(x.step_date, current_date) AS send_on, x.step_date < current_date AS catching_up
    FROM steps x
    WHERE NOT EXISTS (SELECT 1 FROM accounting.reminder_log g WHERE g.invoice_id = x.invoice_id AND g.step = x.step)
      AND NOT (x.step = 'before' AND current_date >= x.due)
      AND NOT (x.step = 'due' AND current_date > x.due + 2)
      AND x.step_date <= current_date + 14
      -- skipped earlier steps never go out late
      AND NOT EXISTS (SELECT 1 FROM steps y WHERE y.invoice_id = x.invoice_id AND y.step_date > x.step_date AND y.step_date <= current_date)
    ORDER BY x.invoice_id, x.step_date
  ),
  results AS (
    SELECT count(DISTINCT g.invoice_id) AS reminded,
      count(DISTINCT g.invoice_id) FILTER (WHERE i.status = 'paid' AND i.paid_at > g.sent_at) AS paid_after,
      avg(EXTRACT(epoch FROM (i.paid_at - g.sent_at)) / 86400) FILTER (WHERE i.status = 'paid' AND i.paid_at > g.sent_at) AS days_to_pay
    FROM accounting.reminder_log g JOIN accounting.invoices i ON i.id = g.invoice_id
    WHERE g.tenant_id = p_tenant AND g.status = 'sent' AND g.sent_at > now() - interval '90 days'
  )
  SELECT json_build_object(
    'settings', (SELECT row_to_json(st) FROM st),
    'email_connected', accounting.email_connected(),
    'online_payments', accounting.online_payments_on(p_tenant),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'upcoming', coalesce((SELECT json_agg(u ORDER BY u.send_on, u.number) FROM upcoming u), '[]'::json),
    'log', coalesce((SELECT json_agg(l ORDER BY l.created_at DESC) FROM (
      SELECT g.id, g.step_label, g.to_address, g.subject, g.status, g.error, g.created_at, g.sent_at, i.invoice_number AS number
      FROM accounting.reminder_log g JOIN accounting.invoices i ON i.id = g.invoice_id
      WHERE g.tenant_id = p_tenant ORDER BY g.created_at DESC LIMIT 50) l), '[]'::json),
    'results', (SELECT row_to_json(results) FROM results),
    'levels', coalesce((SELECT json_agg(json_build_object('days', d.days_overdue, 'name', d.name) ORDER BY d.days_overdue) FROM (
      SELECT days_overdue, name FROM accounting.followup_levels WHERE tenant_id = p_tenant
      UNION ALL SELECT days_overdue, name FROM accounting.default_followup_levels()
      WHERE NOT EXISTS (SELECT 1 FROM accounting.followup_levels WHERE tenant_id = p_tenant)) d), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- The email one invoice would get at a step, exactly as it would be sent
CREATE FUNCTION accounting.reminder_preview(p_tenant UUID, p_invoice UUID, p_step TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r RECORD;
  txt RECORD;
  link TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO r FROM accounting.reminder_steps(p_tenant) x WHERE x.invoice_id = p_invoice AND x.step = p_step;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT accounting.app_url() || '/pay/' || token INTO link FROM accounting.payment_links WHERE invoice_id = p_invoice;
  IF link IS NULL AND accounting.online_payments_on(p_tenant)
    AND coalesce((SELECT include_pay_link FROM accounting.reminder_settings WHERE tenant_id = p_tenant), true) THEN
    link := accounting.app_url() || '/pay/…';
  END IF;
  SELECT * INTO txt FROM accounting.reminder_text(p_tenant, r.step, r.message, r.customer, r.number, r.amount, r.currency, r.due, link);
  RETURN json_build_object('to', r.email, 'subject', txt.subject, 'body', txt.body);
END;
$$;

CREATE FUNCTION accounting.save_reminder_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_before INT := nullif(p_data->>'days_before', '')::int;
  v_reply TEXT := nullif(btrim(coalesce(p_data->>'reply_to', '')), '');
  v_hour INT := coalesce(nullif(p_data->>'send_hour', '')::int, 9);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_before IS NOT NULL AND v_before NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'Send the early reminder between 1 and 30 days before the due date'; END IF;
  IF v_reply IS NOT NULL AND v_reply !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid reply-to email address'; END IF;
  IF v_hour NOT BETWEEN 0 AND 23 THEN RAISE EXCEPTION 'Choose an hour between 0 and 23'; END IF;
  INSERT INTO accounting.reminder_settings (tenant_id, enabled, days_before, on_due, include_pay_link, reply_to, send_hour)
  VALUES (p_tenant, coalesce((p_data->>'enabled')::boolean, false), v_before, coalesce((p_data->>'on_due')::boolean, true),
    coalesce((p_data->>'include_pay_link')::boolean, true), v_reply, v_hour)
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = excluded.enabled, days_before = excluded.days_before, on_due = excluded.on_due,
    include_pay_link = excluded.include_pay_link, reply_to = excluded.reply_to, send_hour = excluded.send_hour, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION accounting.app_url(), accounting.email_connected(), accounting.online_payments_on(UUID),
  accounting.reminder_steps(UUID), accounting.reminder_text(UUID, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, DATE, TEXT),
  accounting.pay_token(UUID, UUID), accounting.queue_reminders(), accounting.send_reminders(),
  accounting.reminder_overview(UUID), accounting.reminder_preview(UUID, UUID, TEXT), accounting.save_reminder_settings(UUID, JSONB)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.reminder_overview(UUID), accounting.reminder_preview(UUID, UUID, TEXT),
  accounting.save_reminder_settings(UUID, JSONB) TO authenticated;

SELECT cron.schedule('finance-reminders-queue', '10 * * * *', 'SELECT accounting.queue_reminders()');
SELECT cron.schedule('finance-reminders-send', '*/5 * * * *', 'SELECT accounting.send_reminders()');
NOTIFY pgrst, 'reload schema';
