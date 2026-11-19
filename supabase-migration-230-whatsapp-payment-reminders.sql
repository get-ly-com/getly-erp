-- 230: Payment reminders on WhatsApp, next to the email ones (062).
-- * Same steps as email: before the due date, on it, and the Follow-ups levels (accounting.reminder_steps).
-- * Off by default. Only goes out when the company's automatic reminders are on (reminder_settings.enabled)
--   AND an owner or admin turns WhatsApp on here and picks an approved utility template.
-- * Uses the WhatsApp send queue from 139: each reminder is a one-message campaign, so consent is
--   re-checked just before sending, test mode simulates, and STOP replies opt the number out.
-- * Template variables, in order: {{1}} customer name, {{2}} invoice number, {{3}} amount due, {{4}} pay-now link.
--   Extra values past the template's own count are dropped.
-- Additive only: two new tables, new functions, one new cron job.

CREATE TABLE IF NOT EXISTS accounting.reminder_whatsapp (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT false,
  template_id UUID REFERENCES marketing.wa_templates(id) ON DELETE SET NULL,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS accounting.reminder_whatsapp_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  step TEXT NOT NULL CHECK (step ~ '^(before|due|after:[0-9]{1,4})$'),
  step_label TEXT NOT NULL,
  phone TEXT NOT NULL,
  campaign_id UUID REFERENCES marketing.wa_campaigns(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (invoice_id, step)
);
CREATE INDEX IF NOT EXISTS idx_reminder_whatsapp_log_tenant ON accounting.reminder_whatsapp_log (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_reminder_whatsapp_log_campaign ON accounting.reminder_whatsapp_log (campaign_id);

ALTER TABLE accounting.reminder_whatsapp ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.reminder_whatsapp_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON accounting.reminder_whatsapp;
DROP POLICY IF EXISTS tenant_rows ON accounting.reminder_whatsapp_log;
CREATE POLICY tenant_rows ON accounting.reminder_whatsapp FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.reminder_whatsapp_log FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.reminder_whatsapp, accounting.reminder_whatsapp_log TO authenticated;

-- Hourly: queue the latest reached step for each open invoice whose customer has an opted-in WhatsApp number
CREATE OR REPLACE FUNCTION accounting.queue_whatsapp_reminders()
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  co RECORD;
  r RECORD;
  v_phone TEXT;
  v_link TEXT;
  v_vals TEXT[];
  v_campaign UUID;
  today_count INT;
  queued INT := 0;
BEGIN
  FOR co IN
    SELECT w.tenant_id, s.include_pay_link, t.id AS template_id, t.body, c.mode, c.country_code
    FROM accounting.reminder_whatsapp w
    JOIN accounting.reminder_settings s ON s.tenant_id = w.tenant_id AND s.enabled
    JOIN marketing.wa_templates t ON t.id = w.template_id AND t.tenant_id = w.tenant_id AND t.category = 'utility'
    JOIN marketing.wa_connections c ON c.tenant_id = w.tenant_id
    WHERE w.enabled
      AND extract(hour FROM now() AT TIME ZONE 'UTC') >= s.send_hour
      AND NOT coalesce(demo.is_demo_tenant(w.tenant_id), false)
  LOOP
    BEGIN
      SELECT count(*) INTO today_count FROM accounting.reminder_whatsapp_log
        WHERE tenant_id = co.tenant_id AND created_at >= date_trunc('day', now());
      FOR r IN
        SELECT DISTINCT ON (x.invoice_id) x.*, cu.phone AS raw_phone
        FROM accounting.reminder_steps(co.tenant_id) x
        JOIN accounting.customers cu ON cu.id = x.customer_id
        WHERE x.step_date <= current_date
          AND NOT (x.step = 'before' AND current_date >= x.due)
          AND NOT (x.step = 'due' AND current_date > x.due + 2)
          AND NOT EXISTS (SELECT 1 FROM accounting.reminder_whatsapp_log g
                          WHERE g.invoice_id = x.invoice_id AND g.created_at > now() - interval '4 days')
        ORDER BY x.invoice_id, x.step_date DESC
      LOOP
        EXIT WHEN today_count >= 100;
        CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.reminder_whatsapp_log g WHERE g.invoice_id = r.invoice_id AND g.step = r.step);
        v_phone := marketing.wa_phone(r.raw_phone, co.country_code);
        CONTINUE WHEN v_phone IS NULL;
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM marketing.wa_consents k
                                  WHERE k.tenant_id = co.tenant_id AND k.phone = v_phone AND k.status = 'opted_in');
        v_link := CASE WHEN co.include_pay_link AND accounting.online_payments_on(co.tenant_id)
          THEN accounting.app_url() || '/pay/' || accounting.pay_token(co.tenant_id, r.invoice_id) END;
        v_vals := (ARRAY[
          coalesce(nullif(btrim(r.customer), ''), 'there'),
          r.number,
          r.currency || ' ' || to_char(r.amount, 'FM999,999,999,990.00'),
          coalesce(v_link, 'reply to this message')
        ])[1:greatest(marketing.wa_variable_count(co.body), 0)];

        INSERT INTO marketing.wa_campaigns (tenant_id, name, template_id, variable_values, status, mode, launched_at)
          VALUES (co.tenant_id, left('Payment reminder ' || r.number || ' (' || r.step_label || ')', 120), co.template_id,
                  coalesce(v_vals, '{}'), 'sending', co.mode, now())
          RETURNING id INTO v_campaign;
        INSERT INTO marketing.wa_messages (tenant_id, campaign_id, phone, name)
          VALUES (co.tenant_id, v_campaign, v_phone, r.customer);
        INSERT INTO accounting.reminder_whatsapp_log (tenant_id, invoice_id, step, step_label, phone, campaign_id)
          VALUES (co.tenant_id, r.invoice_id, r.step, r.step_label, v_phone, v_campaign)
          ON CONFLICT (invoice_id, step) DO NOTHING;
        queued := queued + 1;
        today_count := today_count + 1;
      END LOOP;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'WhatsApp reminders for % failed: %', co.tenant_id, SQLERRM;
    END;
  END LOOP;
  RETURN queued;
END;
$$;
REVOKE ALL ON FUNCTION accounting.queue_whatsapp_reminders() FROM PUBLIC, anon, authenticated;

-- What the Reminders screen shows for WhatsApp
CREATE OR REPLACE FUNCTION accounting.whatsapp_reminder_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'enabled', coalesce((SELECT enabled FROM accounting.reminder_whatsapp WHERE tenant_id = p_tenant), false),
    'template_id', (SELECT template_id FROM accounting.reminder_whatsapp WHERE tenant_id = p_tenant),
    'connection', (SELECT mode FROM marketing.wa_connections WHERE tenant_id = p_tenant),
    'can_change', coalesce((SELECT role IN ('owner', 'admin') FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), false),
    'templates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'language', t.language, 'body', t.body) ORDER BY t.name)
                           FROM marketing.wa_templates t WHERE t.tenant_id = p_tenant AND t.category = 'utility'), '[]'::json),
    'log', coalesce((SELECT json_agg(l ORDER BY l.created_at DESC) FROM (
      SELECT g.id, g.step_label, g.phone, g.created_at, i.invoice_number AS number, m.status, m.error, m.simulated
      FROM accounting.reminder_whatsapp_log g
      JOIN accounting.invoices i ON i.id = g.invoice_id
      LEFT JOIN marketing.wa_messages m ON m.campaign_id = g.campaign_id
      WHERE g.tenant_id = p_tenant ORDER BY g.created_at DESC LIMIT 50) l), '[]'::json)
  );
END;
$$;

-- The owner switch: only owners and admins turn WhatsApp reminders on or off
CREATE OR REPLACE FUNCTION accounting.save_whatsapp_reminders(p_tenant UUID, p_enabled BOOLEAN, p_template UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF coalesce((SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()), '') NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can turn WhatsApp reminders on or off';
  END IF;
  IF p_template IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM marketing.wa_templates WHERE id = p_template AND tenant_id = p_tenant AND category = 'utility') THEN
    RAISE EXCEPTION 'Choose a utility template from WhatsApp templates';
  END IF;
  IF coalesce(p_enabled, false) AND p_template IS NULL THEN
    RAISE EXCEPTION 'Choose the WhatsApp template reminders use';
  END IF;
  IF coalesce(p_enabled, false) AND NOT EXISTS (SELECT 1 FROM marketing.wa_connections WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Connect WhatsApp in Marketing first';
  END IF;
  INSERT INTO accounting.reminder_whatsapp (tenant_id, enabled, template_id, updated_by)
    VALUES (p_tenant, coalesce(p_enabled, false), p_template, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = excluded.enabled, template_id = excluded.template_id,
    updated_by = excluded.updated_by, updated_at = now();
END;
$$;
REVOKE ALL ON FUNCTION accounting.whatsapp_reminder_overview(UUID), accounting.save_whatsapp_reminders(UUID, BOOLEAN, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.whatsapp_reminder_overview(UUID), accounting.save_whatsapp_reminders(UUID, BOOLEAN, UUID) TO authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'finance-reminders-whatsapp') THEN PERFORM cron.unschedule('finance-reminders-whatsapp'); END IF;
  PERFORM cron.schedule('finance-reminders-whatsapp', '15 * * * *', 'SELECT accounting.queue_whatsapp_reminders()');
END $$;
