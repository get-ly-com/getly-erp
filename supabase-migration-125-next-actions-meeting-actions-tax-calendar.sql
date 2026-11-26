-- Sprints C and D, built on the Sprint A core schema (migration 116-country-packs-and-record-timeline).
--
-- C1. core.next_actions: what to do next for one contact or employee, worked out live from every app
--     (overdue invoices, unanswered tickets, stalled deals, expiring quotes, paused subscriptions,
--     leave and expenses waiting for approval, certificates about to expire). Shown at the top of
--     the record, so the AI sits inside the work instead of on a separate page.
-- C2. scheduler.meeting_actions: action items taken in a meeting. Each one can be sent on as a CRM
--     task for a contact, so nothing agreed in a call gets lost.
-- D1. Tax filing calendar: each country pack now knows how often sales tax returns are filed and
--     how many days after the period they are due. core.add_tax_dates puts the next returns for
--     every country a company trades in onto Governance > Key dates, which already sends reminders.

-- C1. Next best actions ------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION core.next_actions(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_customer UUID;
  v_out JSONB := '[]'::jsonb;
  r RECORD;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  IF p_kind = 'contact' THEN
    SELECT c.customer_id INTO v_customer FROM crm.contacts c WHERE c.id = p_id AND c.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;

    -- Overdue invoices, oldest first
    IF v_customer IS NOT NULL THEN
      SELECT count(*) n, sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) owed, min(i.due_date) oldest, (array_agg(i.id ORDER BY i.due_date))[1] first_id
        INTO r FROM accounting.invoices i
       WHERE i.tenant_id = p_tenant AND i.customer_id = v_customer AND i.status IN ('sent', 'partial') AND i.due_date < CURRENT_DATE;
      IF r.n > 0 THEN
        v_out := v_out || jsonb_build_object('tone', 'bad', 'module', 'Accounting',
          'title', CASE WHEN r.n = 1 THEN 'Chase 1 overdue invoice' ELSE 'Chase ' || r.n || ' overdue invoices' END,
          'detail', 'Oldest was due ' || to_char(r.oldest, 'DD Mon YYYY') || ', ' || (CURRENT_DATE - r.oldest) || ' days ago',
          'amount', r.owed, 'href', CASE WHEN r.n = 1 THEN '/saas/accounting/invoice/' || r.first_id ELSE '/saas/accounting/follow-ups' END);
      END IF;

      FOR r IN SELECT s.id, s.number FROM billing.subscriptions s WHERE s.tenant_id = p_tenant AND s.customer_id = v_customer AND s.status = 'paused' LOOP
        v_out := v_out || jsonb_build_object('tone', 'warn', 'module', 'Subscriptions', 'title', 'Subscription ' || r.number || ' is paused',
          'detail', 'Ask whether they want to restart it', 'amount', NULL, 'href', '/saas/subscriptions/' || r.id);
      END LOOP;
    END IF;

    -- Tickets still open; the ones waiting longest on us first
    FOR r IN SELECT t.id, t.number, t.subject, t.created_at, t.first_responded_at FROM chat.tickets t
              WHERE t.tenant_id = p_tenant AND t.contact_id = p_id AND t.solved_at IS NULL AND t.closed_at IS NULL AND t.merged_into IS NULL
              ORDER BY coalesce(t.last_customer_at, t.created_at) LIMIT 3 LOOP
      v_out := v_out || jsonb_build_object('tone', CASE WHEN r.first_responded_at IS NULL THEN 'bad' ELSE 'warn' END, 'module', 'Support',
        'title', CASE WHEN r.first_responded_at IS NULL THEN 'Reply to ticket #' || r.number ELSE 'Finish ticket #' || r.number END,
        'detail', r.subject || ' · opened ' || to_char(r.created_at, 'DD Mon'), 'amount', NULL, 'href', '/saas/chat/tickets?id=' || r.id);
    END LOOP;

    -- Quotes sent and about to run out
    FOR r IN SELECT q.id, q.quote_number, q.valid_until, q.total FROM crm.quotes q
              WHERE q.tenant_id = p_tenant AND q.contact_id = p_id AND q.status = 'sent' AND q.valid_until IS NOT NULL AND q.valid_until <= CURRENT_DATE + 7 LOOP
      v_out := v_out || jsonb_build_object('tone', CASE WHEN r.valid_until < CURRENT_DATE THEN 'bad' ELSE 'warn' END, 'module', 'CRM',
        'title', CASE WHEN r.valid_until < CURRENT_DATE THEN 'Quote ' || r.quote_number || ' has expired' ELSE 'Follow up quote ' || r.quote_number END,
        'detail', CASE WHEN r.valid_until < CURRENT_DATE THEN 'Ran out ' || to_char(r.valid_until, 'DD Mon') || '; send a new one or close the deal' ELSE 'Valid until ' || to_char(r.valid_until, 'DD Mon') END,
        'amount', r.total, 'href', '/saas/crm/quote/' || r.id);
    END LOOP;

    -- Open deals with no move in 14 days
    FOR r IN SELECT d.id, d.title, d.value, coalesce(d.stage_changed_at, d.created_at) moved FROM crm.deals d
              WHERE d.tenant_id = p_tenant AND d.contact_id = p_id AND d.closed_at IS NULL AND coalesce(d.stage_changed_at, d.created_at) < now() - interval '14 days'
              ORDER BY d.value DESC NULLS LAST LIMIT 3 LOOP
      v_out := v_out || jsonb_build_object('tone', 'warn', 'module', 'CRM', 'title', 'Move ' || r.title || ' forward',
        'detail', 'No stage change for ' || (CURRENT_DATE - r.moved::date) || ' days', 'amount', r.value, 'href', '/saas/crm/deal/' || r.id);
    END LOOP;

    -- Open tasks that are late
    FOR r IN SELECT a.id, a.subject, a.due_on FROM crm.activities a
              WHERE a.tenant_id = p_tenant AND a.contact_id = p_id AND a.done_at IS NULL AND a.due_on < CURRENT_DATE ORDER BY a.due_on LIMIT 3 LOOP
      v_out := v_out || jsonb_build_object('tone', 'warn', 'module', 'CRM', 'title', r.subject,
        'detail', 'Was due ' || to_char(r.due_on, 'DD Mon'), 'amount', NULL, 'href', '/saas/crm/contact/' || p_id);
    END LOOP;

    -- Open deal but nobody has been in touch for 30 days
    IF EXISTS (SELECT 1 FROM crm.deals d WHERE d.tenant_id = p_tenant AND d.contact_id = p_id AND d.closed_at IS NULL)
       AND NOT EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.contact_id = p_id AND a.created_at > now() - interval '30 days') THEN
      v_out := v_out || jsonb_build_object('tone', 'info', 'module', 'CRM', 'title', 'Get back in touch',
        'detail', 'An open deal, and nothing logged for 30 days', 'amount', NULL, 'href', '/saas/crm/contact/' || p_id);
    END IF;

  ELSIF p_kind = 'employee' THEN
    IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_id AND e.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT hr.is_manager(p_tenant) AND NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_id AND e.user_id = auth.uid()) THEN
      RAISE EXCEPTION 'Only owners, admins or the employee can see this';
    END IF;

    SELECT count(*) n, min(l.start_date) first_day INTO r FROM hr.leave_requests l WHERE l.tenant_id = p_tenant AND l.employee_id = p_id AND l.status = 'pending';
    IF r.n > 0 THEN
      v_out := v_out || jsonb_build_object('tone', 'warn', 'module', 'HR', 'title', CASE WHEN r.n = 1 THEN 'Decide 1 leave request' ELSE 'Decide ' || r.n || ' leave requests' END,
        'detail', 'First one starts ' || to_char(r.first_day, 'DD Mon'), 'amount', NULL, 'href', '/saas/hr/leave');
    END IF;

    SELECT count(*) n, sum(x.amount) total INTO r FROM hr.expense_claims x WHERE x.tenant_id = p_tenant AND x.employee_id = p_id AND x.status = 'submitted';
    IF r.n > 0 THEN
      v_out := v_out || jsonb_build_object('tone', 'warn', 'module', 'HR', 'title', CASE WHEN r.n = 1 THEN 'Approve 1 expense claim' ELSE 'Approve ' || r.n || ' expense claims' END,
        'detail', 'Waiting for a decision', 'amount', r.total, 'href', '/saas/hr/expenses');
    END IF;

    SELECT count(*) n INTO r FROM hr.expense_claims x WHERE x.tenant_id = p_tenant AND x.employee_id = p_id AND x.status = 'approved' AND x.paid_on IS NULL;
    IF r.n > 0 THEN
      v_out := v_out || jsonb_build_object('tone', 'info', 'module', 'HR', 'title', 'Pay ' || r.n || CASE WHEN r.n = 1 THEN ' approved claim' ELSE ' approved claims' END,
        'detail', 'Approved but not paid yet', 'amount', NULL, 'href', '/saas/hr/expenses');
    END IF;

    FOR r IN SELECT c.id, c.number, c.expires_on FROM learning.certificates c
              WHERE c.tenant_id = p_tenant AND c.employee_id = p_id AND c.expires_on IS NOT NULL AND c.expires_on <= CURRENT_DATE + 30 ORDER BY c.expires_on LIMIT 3 LOOP
      v_out := v_out || jsonb_build_object('tone', CASE WHEN r.expires_on < CURRENT_DATE THEN 'bad' ELSE 'warn' END, 'module', 'Learning',
        'title', CASE WHEN r.expires_on < CURRENT_DATE THEN 'Certificate ' || coalesce(r.number, '') || ' has expired' ELSE 'Renew certificate ' || coalesce(r.number, '') END,
        'detail', 'Expires ' || to_char(r.expires_on, 'DD Mon YYYY'), 'amount', NULL, 'href', '/saas/hr/learning/certificate/' || r.id);
    END LOOP;

    SELECT count(*) n, sum(a.amount) total INTO r FROM spend.advances a WHERE a.tenant_id = p_tenant AND a.employee_id = p_id AND a.status IN ('issued', 'open', 'outstanding');
    IF r.n > 0 THEN
      v_out := v_out || jsonb_build_object('tone', 'info', 'module', 'Spend', 'title', 'Settle ' || r.n || CASE WHEN r.n = 1 THEN ' open advance' ELSE ' open advances' END,
        'detail', 'Match receipts or get the money back', 'amount', r.total, 'href', '/saas/spend/advances');
    END IF;
  ELSE
    RAISE EXCEPTION 'Unknown record kind';
  END IF;

  -- Worst first, at most eight
  RETURN coalesce((
    SELECT jsonb_agg(a ORDER BY CASE a->>'tone' WHEN 'bad' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END, ord)
    FROM (SELECT a, ord FROM jsonb_array_elements(v_out) WITH ORDINALITY AS t(a, ord) ORDER BY CASE a->>'tone' WHEN 'bad' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END, ord LIMIT 8) x
  ), '[]'::jsonb);
END;
$$;

-- C2. Meeting action items ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS scheduler.meeting_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID NOT NULL REFERENCES scheduler.meetings(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  contact_id UUID REFERENCES crm.contacts(id) ON DELETE SET NULL,
  activity_id UUID REFERENCES crm.activities(id) ON DELETE SET NULL,
  done_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_meeting_actions_meeting ON scheduler.meeting_actions (meeting_id);
ALTER TABLE scheduler.meeting_actions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON scheduler.meeting_actions;
CREATE POLICY member_rows ON scheduler.meeting_actions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
GRANT SELECT ON scheduler.meeting_actions TO authenticated;

CREATE OR REPLACE FUNCTION scheduler.list_meeting_actions(p_tenant UUID, p_meeting UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'notes', (SELECT mt.notes FROM scheduler.meetings mt WHERE mt.id = p_meeting AND mt.tenant_id = p_tenant),
    'actions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'due_on', a.due_on, 'done_at', a.done_at,
        'contact_id', a.contact_id, 'contact', c.name, 'activity_id', a.activity_id) ORDER BY a.done_at NULLS FIRST, a.due_on NULLS LAST, a.created_at)
      FROM scheduler.meeting_actions a LEFT JOIN crm.contacts c ON c.id = a.contact_id
      WHERE a.tenant_id = p_tenant AND a.meeting_id = p_meeting), '[]'::jsonb));
END;
$$;

-- Saves the notes and the action list in one go. Actions with a contact become CRM tasks (once).
CREATE OR REPLACE FUNCTION scheduler.save_meeting_outcome(p_tenant UUID, p_meeting UUID, p_notes TEXT, p_actions JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a JSONB;
  v_id UUID;
  v_keep UUID[] := '{}';
  v_activity UUID;
  v_title TEXT;
  v_tasks INT := 0;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Your role can only view this company';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.meetings mt WHERE mt.id = p_meeting AND mt.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(coalesce(p_notes, '')) > 2000 THEN RAISE EXCEPTION 'Notes can be up to 2,000 characters'; END IF;
  IF jsonb_array_length(coalesce(p_actions, '[]'::jsonb)) > 50 THEN RAISE EXCEPTION 'Up to 50 actions per meeting'; END IF;

  UPDATE scheduler.meetings SET notes = nullif(btrim(coalesce(p_notes, '')), '') WHERE id = p_meeting AND tenant_id = p_tenant;
  SELECT mt.title INTO v_title FROM scheduler.meetings mt WHERE mt.id = p_meeting;

  FOR a IN SELECT * FROM jsonb_array_elements(coalesce(p_actions, '[]'::jsonb)) LOOP
    IF length(btrim(coalesce(a->>'title', ''))) = 0 THEN CONTINUE; END IF;
    IF nullif(a->>'contact_id', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts c WHERE c.id = (a->>'contact_id')::uuid AND c.tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'That contact isn’t in this company';
    END IF;
    v_id := nullif(a->>'id', '')::uuid;
    IF v_id IS NOT NULL AND EXISTS (SELECT 1 FROM scheduler.meeting_actions x WHERE x.id = v_id AND x.tenant_id = p_tenant AND x.meeting_id = p_meeting) THEN
      UPDATE scheduler.meeting_actions SET title = btrim(a->>'title'), due_on = nullif(a->>'due_on', '')::date,
        contact_id = nullif(a->>'contact_id', '')::uuid,
        done_at = CASE WHEN coalesce((a->>'done')::boolean, false) THEN coalesce(done_at, now()) ELSE NULL END
      WHERE id = v_id;
    ELSE
      INSERT INTO scheduler.meeting_actions (tenant_id, meeting_id, title, owner_id, due_on, contact_id, done_at, created_by)
      VALUES (p_tenant, p_meeting, btrim(a->>'title'), auth.uid(), nullif(a->>'due_on', '')::date, nullif(a->>'contact_id', '')::uuid,
              CASE WHEN coalesce((a->>'done')::boolean, false) THEN now() END, auth.uid())
      RETURNING id INTO v_id;
    END IF;
    v_keep := v_keep || v_id;

    -- Send on to the CRM once, as a task on the contact
    SELECT x.activity_id INTO v_activity FROM scheduler.meeting_actions x WHERE x.id = v_id;
    IF v_activity IS NULL AND nullif(a->>'contact_id', '') IS NOT NULL THEN
      INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id, created_by)
      VALUES (p_tenant, 'task', left(btrim(a->>'title'), 200), 'From the meeting: ' || v_title, nullif(a->>'due_on', '')::date,
              (a->>'contact_id')::uuid, auth.uid(), auth.uid())
      RETURNING id INTO v_activity;
      UPDATE scheduler.meeting_actions SET activity_id = v_activity WHERE id = v_id;
      v_tasks := v_tasks + 1;
    END IF;
  END LOOP;

  DELETE FROM scheduler.meeting_actions x WHERE x.tenant_id = p_tenant AND x.meeting_id = p_meeting AND NOT (x.id = ANY (v_keep));
  RETURN jsonb_build_object('actions', coalesce(array_length(v_keep, 1), 0), 'tasks_created', v_tasks);
END;
$$;

-- D1. Tax filing calendar ----------------------------------------------------------------------

ALTER TABLE core.country_packs ADD COLUMN IF NOT EXISTS tax_return_every TEXT CHECK (tax_return_every IN ('month', 'two_months', 'quarter', 'year'));
ALTER TABLE core.country_packs ADD COLUMN IF NOT EXISTS tax_return_due_days INT CHECK (tax_return_due_days BETWEEN 0 AND 180);

-- The usual filing cycle for a standard-registered business. Larger or smaller businesses can be on
-- another cycle, so every date can be edited or deleted on Key dates.
UPDATE core.country_packs p SET tax_return_every = v.every, tax_return_due_days = v.days
FROM (VALUES
  ('GB','quarter',37),('IE','two_months',19),('DE','month',10),('FR','month',19),('IT','month',16),('ES','quarter',20),('PT','month',20),
  ('NL','quarter',30),('BE','month',20),('AT','month',45),('CH','quarter',60),('PL','month',25),('SE','month',26),('TR','month',28),
  ('SA','quarter',30),('AE','quarter',28),('OM','quarter',30),('BH','quarter',30),('EG','month',30),('NG','month',21),('KE','month',20),
  ('ZA','two_months',25),('PK','month',18),('IN','month',20),('BD','month',15),('MY','two_months',30),('SG','quarter',30),('ID','month',30),
  ('PH','quarter',25),('TH','month',15),('VN','month',20),('JP','year',60),('AU','quarter',28),('NZ','two_months',28),('CA','quarter',30),
  ('MX','month',17)
) AS v(code, every, days)
WHERE p.code = v.code;

-- Adds the next p_count returns for each country the company trades in. Skips any already there.
CREATE OR REPLACE FUNCTION core.add_tax_dates(p_tenant UUID, p_count INT DEFAULT 4)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c RECORD;
  v_months INT;
  v_period_end DATE;
  v_due DATE;
  v_title TEXT;
  v_added INT := 0;
  i INT;
  guard INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can add tax dates';
  END IF;

  FOR c IN SELECT p.* FROM core.country_packs p JOIN core.tenant_countries t ON t.country = p.code AND t.tenant_id = p_tenant
            WHERE p.tax_return_every IS NOT NULL AND p.tax_return_due_days IS NOT NULL LOOP
    v_months := CASE c.tax_return_every WHEN 'month' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarter' THEN 3 ELSE 12 END;
    -- Start with the period that ended most recently, since its return may still be due
    v_period_end := (date_trunc('year', CURRENT_DATE)
                     + make_interval(months => ((extract(month FROM CURRENT_DATE)::int - 1) / v_months) * v_months))::date - 1;
    i := 0; guard := 0;
    WHILE i < least(greatest(coalesce(p_count, 4), 1), 12) AND guard < 30 LOOP
      guard := guard + 1;
      v_due := v_period_end + c.tax_return_due_days;
      IF v_due >= CURRENT_DATE THEN
        v_title := coalesce(c.tax_name, 'Tax') || ' return, ' || c.name || ', period to ' || to_char(v_period_end, 'DD Mon YYYY');
        IF NOT EXISTS (SELECT 1 FROM grc.key_dates k WHERE k.tenant_id = p_tenant AND k.kind = 'tax' AND k.title = v_title) THEN
          INSERT INTO grc.key_dates (tenant_id, title, kind, due_on, repeats, remind_days, owner_id, note)
          VALUES (p_tenant, v_title, 'tax', v_due, 'none', 14, auth.uid(),
                  'Added from the ' || c.name || ' country pack. Usual cycle: every ' || replace(c.tax_return_every, '_', ' ') || ', due '
                  || c.tax_return_due_days || ' days after the period. Check your own filing frequency.');
          v_added := v_added + 1;
        END IF;
        i := i + 1;
      END IF;
      v_period_end := ((v_period_end + 1) + make_interval(months => v_months))::date - 1;
    END LOOP;
  END LOOP;
  RETURN v_added;
END;
$$;

-- country_packs_for now also returns the filing cycle
CREATE OR REPLACE FUNCTION core.country_packs_for(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'code', c.code, 'name', c.name, 'region', c.region, 'currency', c.currency, 'languages', c.languages,
      'tax_name', c.tax_name, 'tax_standard', c.tax_standard, 'tax_reduced', c.tax_reduced, 'tax_note', c.tax_note,
      'tax_return_every', c.tax_return_every, 'tax_return_due_days', c.tax_return_due_days,
      'fiscal_year_start', c.fiscal_year_start, 'week_starts', c.week_starts, 'weekend', c.weekend,
      'date_format', c.date_format, 'phone_prefix', c.phone_prefix, 'checked_on', c.checked_on,
      'active', t.country IS NOT NULL, 'is_home', coalesce(t.is_home, false),
      'coverage', jsonb_build_object(
        'einvoice', EXISTS (SELECT 1 FROM einvoice.schemes s WHERE s.country = c.code),
        'payroll', EXISTS (SELECT 1 FROM hr.rule_packs r WHERE r.tenant_id = p_tenant AND r.country = c.code AND r.is_active),
        'tax', EXISTS (SELECT 1 FROM accounting.tax_jurisdictions j WHERE j.tenant_id = p_tenant AND j.country = c.code AND j.is_active),
        'per_diem', EXISTS (SELECT 1 FROM spend.per_diem_rates d WHERE d.tenant_id = p_tenant AND d.country = c.code)
                    OR EXISTS (SELECT 1 FROM revenue.travel_per_diems d WHERE d.tenant_id = p_tenant AND d.country = c.code),
        'tax_dates', EXISTS (SELECT 1 FROM grc.key_dates k WHERE k.tenant_id = p_tenant AND k.kind = 'tax' AND k.done_on IS NULL AND k.title LIKE '%, ' || c.name || ', period to %')
      )
    ) ORDER BY (t.country IS NULL), NOT coalesce(t.is_home, false), c.name)
    FROM core.country_packs c
    LEFT JOIN core.tenant_countries t ON t.tenant_id = p_tenant AND t.country = c.code
  ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION core.next_actions(UUID, TEXT, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.list_meeting_actions(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.save_meeting_outcome(UUID, UUID, TEXT, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.add_tax_dates(UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.next_actions(UUID, TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.list_meeting_actions(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.save_meeting_outcome(UUID, UUID, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION core.add_tax_dates(UUID, INT) TO authenticated;
NOTIFY pgrst, 'reload schema';
