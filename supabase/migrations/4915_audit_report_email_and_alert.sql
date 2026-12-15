-- 4915: when an AI staff audit finishes (planning.staff_audit, 4914):
--   1. the person who ran it gets the report summary by email, with a link back to the full page
--   2. ErpJoy's platform admins get an alert (who, which company, which trade, what it found)
--   3. the company becomes a lead in the sales desk (core.sales_desk), once per email, so someone calls
-- Both emails go through ErpJoy's own sales desk outbox (core.msg_queue), so they come from ErpJoy and
-- wait in the queue if email is down. A failure here never stops the audit itself.

ALTER TABLE planning.staff_audits ADD COLUMN IF NOT EXISTS notified jsonb;

CREATE OR REPLACE FUNCTION planning.staff_audit_notify(p_audit uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  a planning.staff_audits;
  r jsonb;
  v_desk uuid := core.sales_desk();
  v_email text;
  v_company text;
  v_trade text;
  v_money text := '';
  v_top text := '';
  v_body text;
  v_owner_mail uuid;
  v_admin_mails int := 0;
  v_lead uuid;
  m jsonb;
  t jsonb;
  ad record;
BEGIN
  SELECT * INTO a FROM planning.staff_audits WHERE id = p_audit;
  IF NOT FOUND THEN RETURN NULL; END IF;
  r := a.report;
  SELECT u.email INTO v_email FROM auth.users u WHERE u.id = a.run_by;
  SELECT t2.name INTO v_company FROM public.tenants t2 WHERE t2.id = a.tenant_id;
  SELECT x.name INTO v_trade FROM core.tenant_industry i JOIN core.industry_taxonomy x ON x.code = i.code
   WHERE i.tenant_id = a.tenant_id LIMIT 1;
  v_company := coalesce(v_company, 'your company');

  FOR m IN SELECT * FROM jsonb_array_elements(coalesce(r->'money', '[]'::jsonb)) LOOP
    IF (m->>'amount')::numeric > 0 THEN
      v_money := v_money || '- ' || (m->>'label') || ': ' || coalesce(r->>'currency', '') || ' '
        || to_char((m->>'amount')::numeric, 'FM999,999,999,990') || E'\n';
    END IF;
  END LOOP;
  FOR t IN SELECT * FROM jsonb_array_elements(coalesce(r->'top', '[]'::jsonb)) LIMIT 5 LOOP
    v_top := v_top || '- ' || (t->>'what') || ' (' || (t->>'staff') || ')'
      || CASE WHEN (t->>'amount') IS NOT NULL THEN ', ' || coalesce(r->>'currency', '') || ' ' || to_char((t->>'amount')::numeric, 'FM999,999,999,990') ELSE '' END
      || E'\n';
  END LOOP;

  -- 1. The report, to the person who ran it
  IF v_email IS NOT NULL AND a.found > 0 THEN
    v_body := 'Hello,' || E'\n\n'
      || 'Your AI staff checked the records of ' || v_company || ' and found ' || a.found || ' jobs, about '
      || (r->>'hours') || ' hours of work to find and prepare by hand. ' || a.on_its_own
      || ' of them they could finish on their own once you allow it.' || E'\n\n'
      || CASE WHEN v_money <> '' THEN 'Money involved:' || E'\n' || v_money || E'\n' ELSE '' END
      || CASE WHEN v_top <> '' THEN 'The biggest jobs:' || E'\n' || v_top || E'\n' ELSE '' END
      || 'See the full report, print it or save it as a PDF:' || E'\n' || 'https://app.erpjoy.com/dashboard/brain/audit' || E'\n\n'
      || 'Hours are estimates: a few minutes for each job a person would otherwise find and get ready. The jobs wait for you in My work, unless you have already let your AI staff finish that kind of job on their own.' || E'\n\n'
      || 'A specialist from ErpJoy will be in touch to talk you through it.' || E'\n\n' || 'ErpJoy';
    v_owner_mail := core.msg_queue(v_desk, NULL, 'audit.report', 'email', v_email, NULL,
      'Your AI staff audit: ' || a.found || ' jobs found at ' || v_company, v_body,
      NULL, NULL, 0, 'planning.staff_audits', a.id::text, 'audit-report:' || a.id);
  END IF;

  -- 2. The alert, to ErpJoy's platform admins (never to the company itself)
  FOR ad IN SELECT u.email FROM sysadmin.admins s JOIN auth.users u ON u.id = s.user_id
             WHERE u.email IS NOT NULL AND s.user_id IS DISTINCT FROM a.run_by LOOP
    PERFORM core.msg_queue(v_desk, NULL, 'audit.alert', 'email', ad.email, NULL,
      'Audit run: ' || v_company || ' (' || a.found || ' jobs)',
      'An AI staff audit just finished.' || E'\n\n'
      || 'Company: ' || v_company || E'\n' || 'Trade: ' || coalesce(v_trade, 'not set') || E'\n'
      || 'Run by: ' || coalesce(v_email, 'unknown') || E'\n'
      || 'Jobs: ' || a.found || ', about ' || (r->>'hours') || ' h, ' || a.on_its_own || ' could run on their own' || E'\n'
      || CASE WHEN v_money <> '' THEN E'\n' || v_money ELSE '' END
      || E'\nAll audits: https://app.erpjoy.com/dashboard/brain/audit',
      NULL, NULL, 0, 'planning.staff_audits', a.id::text, 'audit-alert:' || a.id || ':' || ad.email);
    v_admin_mails := v_admin_mails + 1;
  END LOOP;

  -- 3. A lead in the sales desk, once per email address
  IF v_email IS NOT NULL AND a.tenant_id IS DISTINCT FROM v_desk THEN
    SELECT l.id INTO v_lead FROM crm.leads l
     WHERE l.tenant_id = v_desk AND lower(l.email) = lower(v_email) AND l.campaign = 'free-audit' LIMIT 1;
    IF v_lead IS NULL THEN
      INSERT INTO crm.leads (tenant_id, name, email, company_name, source, campaign, notes, industry)
      VALUES (v_desk, left(v_company, 200), v_email, left(v_company, 200), 'AI staff audit', 'free-audit',
        left('Ran the free AI staff audit: ' || a.found || ' jobs, about ' || (r->>'hours') || ' h, '
             || a.on_its_own || ' could run on their own.' || E'\n' || v_money || v_top, 4000),
        left(v_trade, 200))
      RETURNING id INTO v_lead;
    END IF;
  END IF;

  UPDATE planning.staff_audits SET notified = jsonb_build_object('at', now(), 'report_email', v_owner_mail,
    'admin_emails', v_admin_mails, 'lead', v_lead) WHERE id = a.id;
  RETURN jsonb_build_object('report_email', v_owner_mail, 'admin_emails', v_admin_mails, 'lead', v_lead);
END $$;

-- staff_audit (4914) now also sends the report and the alert. Sending never stops the audit.
CREATE OR REPLACE FUNCTION planning.staff_audit(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r jsonb; v_id uuid; v_sent jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM planning.ai_staff_runs WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Run the AI staff first';
  END IF;
  r := planning.staff_audit_build(p_tenant);
  INSERT INTO planning.staff_audits (tenant_id, run_by, found, minutes, on_its_own, money, currency, report)
  VALUES (p_tenant, auth.uid(), (r->>'found')::int, (r->>'minutes')::numeric, (r->>'on_its_own')::int,
          (SELECT coalesce(sum((m->>'amount')::numeric), 0) FROM jsonb_array_elements(r->'money') m), r->>'currency', r)
  RETURNING id INTO v_id;
  BEGIN
    v_sent := planning.staff_audit_notify(v_id);
  EXCEPTION WHEN OTHERS THEN
    v_sent := jsonb_build_object('error', SQLERRM);
    UPDATE planning.staff_audits SET notified = v_sent || jsonb_build_object('at', now()) WHERE id = v_id;
  END;
  RETURN r || jsonb_build_object('id', v_id, 'emailed', (v_sent->>'report_email') IS NOT NULL);
END $$;

REVOKE ALL ON FUNCTION planning.staff_audit_notify(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.staff_audit(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.staff_audit(uuid) TO authenticated;
