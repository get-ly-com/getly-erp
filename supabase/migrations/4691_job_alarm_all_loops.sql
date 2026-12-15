-- 4691: the failure alarm (4660) now covers every per-company scheduled job, and a
-- daily watchdog reports jobs that crash outright.
--
-- Part A: 18 more jobs loop over companies (or records) and swallow each error.
-- Each now counts what worked and what failed and calls platform.note_job_run.
-- Logic is otherwise unchanged (copied from the live definitions on 2026-12-12).
--
--   finance-reminders-queue      accounting.queue_reminders           hourly
--   finance-reminders-whatsapp   accounting.queue_whatsapp_reminders  hourly
--   subscription-emails-daily    billing.sub_email_daily
--   fpa-contributor-reminders    accounting.fpa_reminders_daily
--   expansion-ledger-daily       planning.exp_settle_daily
--   platform-lifecycle-advance   platform.lifecycle_advance
--   field-estimate-followups     field.est_followup_run
--   crm-health-daily             crm.health_daily
--   marketing-segments-nightly   marketing.segments_refresh_due
--   watch-flags-nightly          core.watch_nightly
--   ceo-watch-nightly            intelligence.ceo_watch_tick (scheduled call only)
--   intelligence-daily-refresh   intelligence.refresh_all
--   explain-daily-snapshot       explain.snapshot_all
--   analytics-daily-rollup       analytics.rollup_all
--   fix-profit-checks            analytics.fix_check_all
--   brain-autonomy-daily         brain.autonomy_daily
--   grc-evidence-collectors      grc.xc_daily
--   abc-classification-monthly   inventory.abc_monthly
--
-- Part B: platform.cron_failure_watch() runs daily at 06:55 UTC. For every job that
-- cron itself marked failed in the last 24 hours it calls note_job_run('cron:<job>'),
-- so a job that fails more than 10% of its runs (or a daily job that crashed) alarms.

-- ---------------------------------------------------------------- Part A

CREATE OR REPLACE FUNCTION accounting.queue_reminders()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  co RECORD;
  r RECORD;
  queued INT := 0;
  today_count INT;
  link TEXT;
  txt RECORD;
  j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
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
      j_ok := j_ok + 1;
    EXCEPTION WHEN others THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'Reminders for % failed: %', co.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('finance-reminders-queue', j_ok, j_failed, j_err);
  RETURN queued;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.queue_whatsapp_reminders()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  co RECORD;
  r RECORD;
  v_phone TEXT;
  v_link TEXT;
  v_vals TEXT[];
  v_campaign UUID;
  today_count INT;
  queued INT := 0;
  j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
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
      j_ok := j_ok + 1;
    EXCEPTION WHEN others THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'WhatsApp reminders for % failed: %', co.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('finance-reminders-whatsapp', j_ok, j_failed, j_err);
  RETURN queued;
END;
$function$;

CREATE OR REPLACE FUNCTION billing.sub_email_daily()
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r RECORD; v_res TEXT; trials INT := 0; renewals INT := 0;
  j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR r IN
    SELECT s.id, coalesce(s.trial_end, s.next_billing_date) AS d
    FROM billing.subscriptions s LEFT JOIN billing.email_settings e ON e.tenant_id = s.tenant_id
    WHERE s.status = 'trial' AND NOT s.cancel_at_period_end AND coalesce(e.trial_ending, true)
      AND coalesce(s.trial_end, s.next_billing_date) BETWEEN current_date AND current_date + coalesce(e.trial_days, 3)
      AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM billing.email_log g WHERE g.subscription_id = s.id AND g.kind = 'trial_ending' AND g.key = coalesce(s.trial_end, s.next_billing_date)::text)
  LOOP
    BEGIN
      v_res := billing.sub_email_queue(r.id, 'trial_ending', r.d::text, NULL);
      IF v_res = 'queued' THEN trials := trials + 1; END IF;
      j_ok := j_ok + 1;
    EXCEPTION WHEN others THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'Trial email for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;

  FOR r IN
    SELECT s.id, s.next_billing_date AS d
    FROM billing.subscriptions s LEFT JOIN billing.email_settings e ON e.tenant_id = s.tenant_id
    WHERE s.status = 'active' AND s.auto_renew AND NOT s.cancel_at_period_end AND coalesce(e.renewal, true)
      AND (NOT coalesce(e.renewal_yearly_only, true) OR s.interval_unit = 'year' OR (s.interval_unit = 'month' AND s.interval_count >= 12))
      AND s.next_billing_date BETWEEN current_date + 1 AND current_date + coalesce(e.renewal_days, 7)
      AND (s.end_date IS NULL OR s.next_billing_date < s.end_date)
      AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM billing.email_log g WHERE g.subscription_id = s.id AND g.kind = 'renewal' AND g.key = s.next_billing_date::text)
  LOOP
    BEGIN
      v_res := billing.sub_email_queue(r.id, 'renewal', r.d::text, NULL);
      IF v_res = 'queued' THEN renewals := renewals + 1; END IF;
      j_ok := j_ok + 1;
    EXCEPTION WHEN others THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'Renewal email for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('subscription-emails-daily', j_ok, j_failed, j_err);
  RETURN json_build_object('trial_ending', trials, 'renewal', renewals);
END $function$;

CREATE OR REPLACE FUNCTION accounting.fpa_reminders_daily()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_tenant UUID; j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR v_tenant IN SELECT DISTINCT a.tenant_id FROM accounting.fpa_assignments a
      WHERE a.due_date IS NOT NULL AND a.due_date <= current_date + 3
        AND a.status IN ('not_started', 'in_progress', 'returned') LOOP
    BEGIN
      PERFORM accounting.fpa_reminders_for(v_tenant);
      j_ok := j_ok + 1;
    EXCEPTION WHEN OTHERS THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'fpa_reminders_daily: tenant % failed: %', v_tenant, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('fpa-contributor-reminders', j_ok, j_failed, j_err);
END;
$function$;

CREATE OR REPLACE FUNCTION planning.exp_settle_daily()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; n int := 0; j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in select distinct pt.tenant_id from planning.expansion_points pt
             join planning.expansion_scenarios sc on sc.id = pt.scenario_id and sc.status in ('going_ahead', 'finished')
            where pt.actual is null
             and (pt.month + interval '1 month' + interval '7 days')::date <= current_date loop
    begin
      n := n + planning.exp_settle_tenant(t);
      j_ok := j_ok + 1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      raise warning 'Expansion ledger for % failed: %', t, sqlerrm;
    end;
  end loop;
  perform platform.note_job_run('expansion-ledger-daily', j_ok, j_failed, j_err);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION platform.lifecycle_advance()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare r record; v_auto boolean := (select auto_advance from platform.lifecycle_policy where id);
  v_closed int := 0; v_moved int := 0; v_failed int := 0; v_to text; j_err jsonb := '{}'::jsonb;
begin
  for r in select l.tenant_id, l.state from platform.company_lifecycle l
           where l.deletion_due_at <= now() and l.state <> 'deleted' order by l.deletion_due_at limit 200 loop
    begin
      perform platform.lifecycle_move(r.tenant_id, 'deleted', 'Closed at the end of the 30-day grace after the owner asked for deletion.', true);
      v_closed := v_closed + 1;
    exception when others then
      v_failed := v_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
    end;
  end loop;
  if v_auto then
    for r in select l.tenant_id, l.state from platform.company_lifecycle l
             where l.next_step_at <= now() and l.state in ('trial', 'past_due', 'suspended', 'export_window')
             order by l.next_step_at limit 200 loop
      v_to := case r.state when 'trial' then 'past_due' when 'past_due' then 'suspended' when 'suspended' then 'export_window' else 'deleted' end;
      begin
        perform platform.lifecycle_move(r.tenant_id, v_to, case r.state
          when 'trial' then 'Trial ended without a plan.' when 'past_due' then 'Payment still overdue after the grace period.'
          when 'suspended' then 'Suspension period ended; data can be exported before closing.' else 'Export window ended.' end, false);
        v_moved := v_moved + 1;
      exception when others then
        v_failed := v_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      end;
    end loop;
  end if;
  perform platform.note_job_run('platform-lifecycle-advance', v_closed + v_moved, v_failed, j_err);
  return jsonb_build_object('closed_on_request', v_closed, 'moved_by_date', v_moved, 'failed', v_failed, 'auto_advance', v_auto);
end $function$;

CREATE OR REPLACE FUNCTION field.est_followup_run()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record; v_send BIGINT; n INT := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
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
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'Estimate follow-up for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('field-estimate-followups', n, j_failed, j_err);
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION crm.health_daily()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t uuid; v_n int := 0; v_rows int; j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT d.tenant_id FROM (SELECT DISTINCT c.tenant_id FROM crm.companies c) d WHERE core.insights_on(d.tenant_id) LOOP
    BEGIN
      PERFORM core.insights_ran(t, 'crm_health');
      INSERT INTO crm.health_snapshots (tenant_id, company_id, on_date, score, band, signals)
        SELECT t, h.company_id, current_date, h.score, h.band, h.signals FROM crm.health_scores(t) h
      ON CONFLICT (company_id, on_date) DO UPDATE SET score = EXCLUDED.score, band = EXCLUDED.band, signals = EXCLUDED.signals;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_n := v_n + v_rows;
      j_ok := j_ok + 1;
    EXCEPTION WHEN OTHERS THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'crm.health_daily: tenant % skipped: %', t, SQLERRM;
    END;
  END LOOP;
  DELETE FROM crm.health_snapshots WHERE on_date < current_date - 400;
  UPDATE crm.nps_rounds SET status = 'closed', closed_at = now() WHERE status = 'open' AND closes_on < current_date;
  PERFORM platform.note_job_run('crm-health-daily', j_ok, j_failed, j_err);
  RETURN v_n;
END $function$;

CREATE OR REPLACE FUNCTION marketing.segments_refresh_due()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '15min'
AS $function$
DECLARE
  r record;
  done int := 0;
  j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR r IN SELECT id FROM marketing.segments WHERE auto_refresh ORDER BY refreshed_at NULLS FIRST LOOP
    BEGIN
      PERFORM marketing.segment_refresh_core(r.id);
      done := done + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE marketing.segments SET last_error = left(SQLERRM, 500) WHERE id = r.id;
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
    END;
  END LOOP;
  PERFORM platform.note_job_run('marketing-segments-nightly', done, j_failed, j_err);
  RETURN done;
END $function$;

CREATE OR REPLACE FUNCTION core.watch_nightly()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare s record; n int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for s in
    select t.id from public.tenants t
    left join core.watch_runs w on w.tenant_id = t.id
    where core.insights_on(t.id)
      and (exists (select 1 from accounting.bills b where b.tenant_id = t.id)
       or exists (select 1 from accounting.journal_entries j where j.tenant_id = t.id)
       or exists (select 1 from hr.pay_lines l where l.tenant_id = t.id)
       or exists (select 1 from hr.expense_claims c where c.tenant_id = t.id))
    order by w.last_scan_at nulls first
    limit 300
  loop
    begin
      perform core.insights_ran(s.id, 'money_watch');
      perform core.watch_scan_tenant(s.id);
      n := n + 1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      insert into core.watch_runs (tenant_id, last_scan_at, last_error) values (s.id, now(), left(sqlerrm, 300))
      on conflict (tenant_id) do update set last_scan_at = excluded.last_scan_at, last_error = excluded.last_error;
      raise warning 'Watch scan for % failed: %', s.id, sqlerrm;
    end;
  end loop;
  perform platform.note_job_run('watch-flags-nightly', n, j_failed, j_err);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION intelligence.ceo_watch_tick(p_only uuid DEFAULT NULL::uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; first_run boolean; now_rows jsonb; new_rows jsonb; n_new int; companies int := 0; notified int := 0; seeded int := 0; failed int := 0;
  v_body text; m record; j_err jsonb := '{}'::jsonb;
begin
  for t in select d.company_id from (
             select distinct s.company_id from intelligence.company_snapshots s
             join public.tenants tn on tn.id = s.company_id
             where s.snapshot_date > current_date - 7 and (p_only is null or s.company_id = p_only)) d
           where core.insights_on(d.company_id) loop
    begin
      companies := companies + 1;
      perform core.insights_ran(t, 'ceo_watch');
      first_run := not exists (select 1 from intelligence.watch_runs where tenant_id = t);

      select coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'text', f.text)), '[]'::jsonb) into now_rows
        from (select distinct on (f0.key) f0.key, f0.text from intelligence.watch_flags(t) f0 order by f0.key) f;

      select coalesce(jsonb_agg(e order by e->>'key'), '[]'::jsonb), count(*) into new_rows, n_new
        from jsonb_array_elements(now_rows) e
        where not exists (select 1 from intelligence.watch_state st where st.tenant_id = t and st.key = e->>'key');

      delete from intelligence.watch_state st where st.tenant_id = t
        and not exists (select 1 from jsonb_array_elements(now_rows) e where e->>'key' = st.key);
      insert into intelligence.watch_state(tenant_id, key, text)
        select t, e->>'key', e->>'text' from jsonb_array_elements(now_rows) e
        on conflict (tenant_id, key) do update set last_seen = now(), text = excluded.text;

      if first_run then
        seeded := seeded + 1;
      elsif n_new > 0 then
        select string_agg('- ' || (e->>'text'), E'\n') into v_body from jsonb_array_elements(new_rows) e;
        for m in select tm.user_id from public.tenant_members tm
                 where tm.tenant_id = t and access.base_role(t, tm.user_id) in ('owner','admin') loop
          insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
          values (t, m.user_id,
                  case when n_new = 1 then 'New on your CEO view: 1 thing got worse' else 'New on your CEO view: ' || n_new || ' things got worse' end,
                  left(v_body, 1000), '/saas/analytics/ceo', 'ceo-watch:' || t || ':' || current_date, 'strategy', now());
          notified := notified + 1;
        end loop;
      end if;

      insert into intelligence.watch_runs(tenant_id, last_run, last_notified) values (t, now(), case when first_run then 0 else n_new end)
        on conflict (tenant_id) do update set last_run = now(), last_notified = excluded.last_notified;
    exception when others then
      failed := failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      raise warning 'ceo_watch_tick skipped %: %', t, sqlerrm;
    end;
  end loop;
  if p_only is null then
    perform platform.note_job_run('ceo-watch-nightly', companies - failed, failed, j_err);
  end if;
  return jsonb_build_object('companies', companies, 'first_runs', seeded, 'notifications', notified, 'failed', failed);
end $function$;

CREATE OR REPLACE FUNCTION intelligence.refresh_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; n int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in select d.tenant_id from (select distinct jl.tenant_id from accounting.journal_lines jl) d where core.insights_on(d.tenant_id) loop
    begin perform core.insights_ran(t, 'ceo_view'); perform intelligence.refresh_company(t); perform intelligence.build_plan(t); n := n+1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      raise warning 'intelligence refresh failed for %: %', t, sqlerrm;
    end;
  end loop;
  perform intelligence.refresh_peer_stats();
  perform intelligence.rebuild_department_tables();
  perform platform.note_job_run('intelligence-daily-refresh', n, j_failed, j_err);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION explain.snapshot_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; n int := 0; j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in select d.tenant_id from (select distinct tm.tenant_id from public.tenant_members tm) d where core.insights_on(d.tenant_id) loop
    begin
      perform core.insights_ran(t, 'kpi_history');
      n := n + explain.snapshot(t);
      j_ok := j_ok + 1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
    end;
  end loop;
  delete from explain.kpi_history where day < current_date - 400;
  perform platform.note_job_run('explain-daily-snapshot', j_ok, j_failed, j_err);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION analytics.rollup_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare
  t uuid;
  n integer := 0;
  j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in
    select x.id from public.tenants x
    where x.is_active is not false
      and (exists (select 1 from accounting.journal_lines l where l.tenant_id = x.id)
        or exists (select 1 from accounting.invoices i where i.tenant_id = x.id)
        or exists (select 1 from hr.employees e where e.tenant_id = x.id))
  loop
    begin
      n := n + analytics.rollup_refresh(t, current_date - 400, current_date - 1);
      j_ok := j_ok + 1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      raise warning 'daily rollup skipped %: %', t, sqlerrm;
    end;
  end loop;
  delete from analytics.daily_rollup where day < current_date - 400;
  perform platform.note_job_run('analytics-daily-rollup', j_ok, j_failed, j_err);
  return n;
end;
$function$;

CREATE OR REPLACE FUNCTION analytics.fix_check_all()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; n int := 0; j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in select distinct f.tenant_id from analytics.fix_plan_items f where f.checked_at is null loop
    begin
      n := n + analytics.fix_check_core(t);
      j_ok := j_ok + 1;
    exception when others then
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, sqlerrm);
      raise warning 'fix_check_all % failed: %', t, sqlerrm;
    end;
  end loop;
  perform platform.note_job_run('fix-profit-checks', j_ok, j_failed, j_err);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION brain.autonomy_daily()
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare t uuid; learned int := 0; suggested int := 0; errors int := 0; j_ok int := 0; j_err jsonb := '{}'::jsonb;
begin
  for t in select distinct x.tenant_id from (
             select tenant_id from brain.autonomy_levels
             union select tenant_id from planning.agent_proposals where decided_at > now() - interval '180 days') x
           where core.insights_on(x.tenant_id) loop
    begin
      perform core.insights_ran(t, 'brain_learning');
      learned := learned + brain.autonomy_learn(t);
      suggested := suggested + brain.autonomy_suggest(t);
      j_ok := j_ok + 1;
    exception when others then
      errors := errors + 1; j_err := platform.job_error_add(j_err, sqlerrm);
    end;
  end loop;
  perform platform.note_job_run('brain-autonomy-daily', j_ok, errors, j_err);
  return json_build_object('rules', learned, 'suggestions', suggested, 'errors', errors);
end $function$;

CREATE OR REPLACE FUNCTION grc.xc_daily()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  t uuid;
  n integer := 0;
  j_ok int := 0; j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR t IN SELECT DISTINCT tenant_id FROM grc.company_frameworks LOOP
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM grc.collector_runs WHERE tenant_id = t AND trigger = 'daily' AND collected_at > now() - interval '20 hours') THEN
        PERFORM grc.xc_collect(t, NULL, 'daily', NULL);
        n := n + 1;
      END IF;
      j_ok := j_ok + 1;
    EXCEPTION WHEN others THEN -- one company failing must not stop the others
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
    END;
  END LOOP;
  DELETE FROM grc.collector_runs WHERE collected_at < now() - interval '400 days';
  PERFORM platform.note_job_run('grc-evidence-collectors', j_ok, j_failed, j_err);
  RETURN n;
END;
$function$;

CREATE OR REPLACE FUNCTION inventory.abc_monthly()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  t UUID;
  done INT := 0;
  j_failed int := 0; j_err jsonb := '{}'::jsonb;
BEGIN
  FOR t IN
    SELECT d.tenant_id FROM (
      SELECT DISTINCT m.tenant_id FROM inventory.movements m
      WHERE m.change < 0 AND m.created_at >= date_trunc('month', current_date) - interval '12 months'
        AND NOT EXISTS (SELECT 1 FROM inventory.abc_runs r WHERE r.tenant_id = m.tenant_id AND r.source = 'monthly'
          AND r.created_at >= date_trunc('month', current_date))) d
    WHERE core.insights_on(d.tenant_id)
  LOOP
    BEGIN
      PERFORM core.insights_ran(t, 'stock_abc');
      PERFORM inventory.abc_run_internal(t, 'monthly', NULL);
      done := done + 1;
    EXCEPTION WHEN OTHERS THEN
      j_failed := j_failed + 1; j_err := platform.job_error_add(j_err, SQLERRM);
      RAISE WARNING 'ABC classification failed for %: %', t, SQLERRM;
    END;
  END LOOP;
  PERFORM platform.note_job_run('abc-classification-monthly', done, j_failed, j_err);
  RETURN done;
END;
$function$;

-- ---------------------------------------------------------------- Part B

CREATE OR REPLACE FUNCTION platform.cron_failure_watch()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE j record; j_err jsonb; n int := 0;
BEGIN
  FOR j IN
    SELECT c.jobname,
           count(*) FILTER (WHERE d.status = 'succeeded') AS ok,
           count(*) FILTER (WHERE d.status = 'failed') AS failed
      FROM cron.job c
      JOIN cron.job_run_details d ON d.jobid = c.jobid
     WHERE c.active AND d.start_time > now() - interval '24 hours'
       AND c.jobname <> 'cron-failure-watch'
     GROUP BY c.jobname
    HAVING count(*) FILTER (WHERE d.status = 'failed') > 0
  LOOP
    SELECT coalesce(jsonb_object_agg(x.msg, x.k), '{}'::jsonb) INTO j_err
      FROM (SELECT left(coalesce(d.return_message, 'unknown'), 150) AS msg, count(*) AS k
              FROM cron.job c JOIN cron.job_run_details d ON d.jobid = c.jobid
             WHERE c.jobname = j.jobname AND d.status = 'failed' AND d.start_time > now() - interval '24 hours'
             GROUP BY 1) x;
    PERFORM platform.note_job_run('cron:' || j.jobname, j.ok::int, j.failed::int, j_err);
    n := n + 1;
  END LOOP;
  RETURN n;
END $function$;

REVOKE ALL ON FUNCTION platform.cron_failure_watch() FROM PUBLIC, anon, authenticated;

SELECT cron.unschedule('cron-failure-watch') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cron-failure-watch');
SELECT cron.schedule('cron-failure-watch', '55 6 * * *', 'SELECT platform.cron_failure_watch()');
