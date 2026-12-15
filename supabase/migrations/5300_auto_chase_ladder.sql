-- 5300 Auto-Chase Ladder (wave 1, pain: "customers pay late")
-- The chase list (1101) ranked who to chase but nothing sent it on a schedule. This sends a polite ladder of
-- reminders per overdue invoice through the messaging hub (core.msg_queue, 1570) on email, SMS or WhatsApp,
-- with the pay-all link when online payments are on. It stops on its own: paid, credited or disputed invoices
-- drop out of accounting.coll_open_items, and an open promise or a "next date" on the chase list pauses it.
-- Each step is sent once per invoice (msg_outbox dedupe key).

CREATE TABLE IF NOT EXISTS accounting.autochase_settings (
  tenant_id     uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled       boolean NOT NULL DEFAULT false,
  steps         int[]   NOT NULL DEFAULT '{1,7,14,30}',
  use_email     boolean NOT NULL DEFAULT true,
  use_sms       boolean NOT NULL DEFAULT false,
  use_whatsapp  boolean NOT NULL DEFAULT false,
  wa_template   uuid,
  min_amount    numeric NOT NULL DEFAULT 0,
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT autochase_steps_ok CHECK (cardinality(steps) BETWEEN 1 AND 8)
);
ALTER TABLE accounting.autochase_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.autochase_settings FROM PUBLIC, anon, authenticated;

-- The text for one step: gentle first, firmer later, always with what is owed and how to pay
CREATE OR REPLACE FUNCTION accounting.autochase_text(p_step_no int, p_steps int, p_name text, p_number text,
  p_amount text, p_days int, p_link text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT format('Hello %s, ', coalesce(nullif(btrim(p_name), ''), 'there'))
    || CASE
         WHEN p_step_no = 1 THEN format('a friendly reminder that invoice %s for %s was due %s day%s ago.', p_number, p_amount, p_days, CASE WHEN p_days = 1 THEN '' ELSE 's' END)
         WHEN p_step_no < p_steps THEN format('invoice %s for %s is now %s days overdue. Please arrange payment or reply if anything is wrong.', p_number, p_amount, p_days)
         ELSE format('invoice %s for %s is %s days overdue and this is our final reminder before we follow up by phone.', p_number, p_amount, p_days)
       END
    || CASE WHEN p_link IS NOT NULL THEN ' Pay online: ' || p_link ELSE '' END
    || ' Thank you.'
$$;

-- Queue today's reminders for one company. Returns how many messages were queued.
CREATE OR REPLACE FUNCTION accounting.autochase_run(p_tenant uuid)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s accounting.autochase_settings;
  r record;
  v_steps int[];
  v_step_no int;
  v_link text;
  v_body text;
  v_cur text := accounting.base_currency(p_tenant);
  v_n int := 0;
  v_id uuid;
BEGIN
  SELECT * INTO s FROM accounting.autochase_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.enabled THEN RETURN 0; END IF;
  SELECT array_agg(x ORDER BY x) INTO v_steps FROM (SELECT DISTINCT unnest(s.steps) x) d WHERE x >= 0;

  FOR r IN
    SELECT o.*, c.name, c.email, c.phone
    FROM accounting.coll_open_items(p_tenant) o
    JOIN accounting.customers c ON c.id = o.customer_id
    WHERE NOT o.disputed AND o.days >= 0 AND o.base_balance >= s.min_amount
      -- paused while a promise is open or someone set a later follow-up date
      AND NOT EXISTS (SELECT 1 FROM accounting.payment_promises p WHERE p.tenant_id = p_tenant AND p.customer_id = o.customer_id
                      AND p.status = 'open' AND p.promised_date >= current_date)
      AND NOT EXISTS (SELECT 1 FROM (SELECT DISTINCT ON (customer_id) next_date FROM accounting.followup_notes
                      WHERE tenant_id = p_tenant AND customer_id = o.customer_id ORDER BY customer_id, created_at DESC) n
                      WHERE n.next_date > current_date)
  LOOP
    v_step_no := array_position(v_steps, r.days);
    CONTINUE WHEN v_step_no IS NULL;   -- only on a ladder day
    v_link := CASE WHEN accounting.online_payments_on(p_tenant)
                THEN accounting.app_url() || '/pay/statement/' || accounting.statement_pay_token(p_tenant, r.customer_id) END;
    v_body := accounting.autochase_text(v_step_no, cardinality(v_steps), r.name, r.invoice_number,
                accounting.doc_money(r.balance, r.currency), r.days, v_link);

    IF s.use_email AND coalesce(r.email, '') <> '' THEN
      v_id := core.msg_queue(p_tenant, NULL, 'autochase', 'email', r.email, r.name,
        format('Reminder: invoice %s', r.invoice_number), v_body, NULL, NULL, 0,
        'accounting.invoices', r.invoice_id::text, format('autochase:%s:%s:email', r.invoice_id, r.days));
      IF v_id IS NOT NULL THEN v_n := v_n + 1; END IF;
    END IF;
    IF s.use_sms AND coalesce(r.phone, '') <> '' THEN
      v_id := core.msg_queue(p_tenant, NULL, 'autochase', 'sms', r.phone, r.name, NULL, v_body, NULL, NULL, 0,
        'accounting.invoices', r.invoice_id::text, format('autochase:%s:%s:sms', r.invoice_id, r.days));
      IF v_id IS NOT NULL THEN v_n := v_n + 1; END IF;
    END IF;
    IF s.use_whatsapp AND s.wa_template IS NOT NULL AND coalesce(r.phone, '') <> '' THEN
      v_id := core.msg_queue(p_tenant, NULL, 'autochase', 'whatsapp', r.phone, r.name, NULL, v_body, s.wa_template,
        ARRAY[coalesce(r.name, ''), r.invoice_number, accounting.doc_money(r.balance, r.currency), r.days::text, coalesce(v_link, '')],
        0, 'accounting.invoices', r.invoice_id::text, format('autochase:%s:%s:whatsapp', r.invoice_id, r.days));
      IF v_id IS NOT NULL THEN v_n := v_n + 1; END IF;
    END IF;
  END LOOP;
  RETURN v_n;
END $$;

CREATE OR REPLACE FUNCTION accounting.autochase_run_all()
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t uuid; n int := 0;
BEGIN
  FOR t IN SELECT tenant_id FROM accounting.autochase_settings WHERE enabled LOOP
    BEGIN
      n := n + accounting.autochase_run(t);
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Auto-chase for % failed: %', t, SQLERRM;
    END;
  END LOOP;
  RETURN n;
END $$;

-- Screen: settings, what is lined up for today, and what was sent in the last 30 days
CREATE OR REPLACE FUNCTION accounting.autochase_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s accounting.autochase_settings; v_steps int[];
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM accounting.autochase_settings WHERE tenant_id = p_tenant;
  v_steps := coalesce(s.steps, '{1,7,14,30}');
  RETURN jsonb_build_object(
    'settings', jsonb_build_object('enabled', coalesce(s.enabled, false), 'steps', to_jsonb(v_steps),
      'use_email', coalesce(s.use_email, true), 'use_sms', coalesce(s.use_sms, false),
      'use_whatsapp', coalesce(s.use_whatsapp, false), 'wa_template', s.wa_template, 'min_amount', coalesce(s.min_amount, 0)),
    'currency', accounting.base_currency(p_tenant),
    'online_payments', accounting.online_payments_on(p_tenant),
    'overdue', (SELECT jsonb_build_object('count', count(*), 'amount', coalesce(sum(base_balance), 0))
                FROM accounting.coll_open_items(p_tenant) WHERE days > 0 AND NOT disputed),
    'due_today', (SELECT count(*) FROM accounting.coll_open_items(p_tenant) o
                  WHERE NOT o.disputed AND o.days = ANY(v_steps) AND o.base_balance >= coalesce(s.min_amount, 0)),
    'sent', (SELECT jsonb_build_object(
               'count', count(*) FILTER (WHERE status = 'sent'),
               'skipped', count(*) FILTER (WHERE status = 'skipped'),
               'failed', count(*) FILTER (WHERE status = 'failed'))
             FROM core.msg_outbox WHERE tenant_id = p_tenant AND event_key = 'autochase' AND created_at >= now() - interval '30 days'),
    -- money that came in on invoices after at least one reminder went out
    'collected_after', (SELECT coalesce(sum(i.base_settled), 0) FROM accounting.invoices i
                        WHERE i.tenant_id = p_tenant AND i.id::text IN (
                          SELECT source_id FROM core.msg_outbox WHERE tenant_id = p_tenant AND event_key = 'autochase'
                            AND status = 'sent' AND created_at >= now() - interval '90 days')),
    'recent', (SELECT coalesce(jsonb_agg(jsonb_build_object('at', created_at, 'channel', channel, 'to', to_name,
                 'status', status, 'error', error, 'invoice_id', source_id) ORDER BY created_at DESC), '[]')
               FROM (SELECT * FROM core.msg_outbox WHERE tenant_id = p_tenant AND event_key = 'autochase'
                     ORDER BY created_at DESC LIMIT 50) m));
END $$;

CREATE OR REPLACE FUNCTION accounting.autochase_save(p_tenant uuid, p_enabled boolean, p_steps int[],
  p_use_email boolean, p_use_sms boolean, p_use_whatsapp boolean, p_wa_template uuid, p_min_amount numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_steps int[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change auto-chase';
  END IF;
  SELECT array_agg(x ORDER BY x) INTO v_steps FROM (SELECT DISTINCT unnest(p_steps) x) d WHERE x BETWEEN 0 AND 365;
  IF v_steps IS NULL OR cardinality(v_steps) > 8 THEN RAISE EXCEPTION 'Pick 1 to 8 reminder days between 0 and 365'; END IF;
  IF p_use_whatsapp AND p_wa_template IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM marketing.wa_templates WHERE id = p_wa_template AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'WhatsApp template not found';
  END IF;
  IF p_use_whatsapp AND p_wa_template IS NULL THEN RAISE EXCEPTION 'Pick an approved WhatsApp template to send on WhatsApp'; END IF;
  INSERT INTO accounting.autochase_settings AS a (tenant_id, enabled, steps, use_email, use_sms, use_whatsapp, wa_template, min_amount, updated_at)
  VALUES (p_tenant, coalesce(p_enabled, false), v_steps, coalesce(p_use_email, true), coalesce(p_use_sms, false),
          coalesce(p_use_whatsapp, false), p_wa_template, greatest(coalesce(p_min_amount, 0), 0), now())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = excluded.enabled, steps = excluded.steps, use_email = excluded.use_email,
    use_sms = excluded.use_sms, use_whatsapp = excluded.use_whatsapp, wa_template = excluded.wa_template,
    min_amount = excluded.min_amount, updated_at = now();
  RETURN accounting.autochase_overview(p_tenant);
END $$;

REVOKE ALL ON FUNCTION accounting.autochase_run(uuid), accounting.autochase_run_all(),
  accounting.autochase_text(int, int, text, text, text, int, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.autochase_overview(uuid),
  accounting.autochase_save(uuid, boolean, int[], boolean, boolean, boolean, uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.autochase_overview(uuid),
  accounting.autochase_save(uuid, boolean, int[], boolean, boolean, boolean, uuid, numeric) TO authenticated;

-- Daily at 06:00 UTC, after the promise check (05:05)
SELECT cron.unschedule('ar-autochase-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'ar-autochase-daily');
SELECT cron.schedule('ar-autochase-daily', '0 6 * * *', $$SELECT accounting.autochase_run_all()$$);
