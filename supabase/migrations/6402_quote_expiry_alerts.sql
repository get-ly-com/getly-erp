-- Competitive-gap register: "Quote expiration management" (Quote Management, MEDIUM). Migration 6402.
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Findings before writing a single line here (checked live and against this repo on 2026-12-17,
-- read-only, project tgnlwebvbuppafytztym):
--   - crm.quotes already has valid_until and a status check ('draft','sent','accepted','declined').
--     crm.accept_quote_core already refuses to accept a quote once valid_until < current_date
--     ("This quote has expired. Move it back to draft and change its date.") -- the block exists.
--   - A live pg_cron job, quote-chase-daily -> analytics.quote_chase_notify_all(), already nudges the
--     owner about a 'sent' quote with no follow-up for 3 days, keyed off issue_date. That is a
--     different signal (staleness since sending) and never reads valid_until, so it does not cover
--     a quote that is about to lapse, or one that already has.
--   - Nothing anywhere (grep of backend/services and every migration, and a live cron.job scan for
--     '%quote%' and '%expir%') proactively surfaces a quote's own validity date. A rep can let a quote
--     run past valid_until with no warning until the accept click fails.
--   - public.tenant_members has exactly four roles live: owner, admin, accountant, viewer (verified
--     against pg_policies / the role check constraint, not the comment in any older migration).
--
-- This migration adds only that missing piece, the same next-due / notify / cron shape as
-- compliance.sox_control_overdue (migration 6393) and procure.purchase_contract_alerts (6372):
--   analytics.quote_expiry_status(p_tenant)      read side: every 'sent', uninvoiced quote with its
--                                                 days_to_expiry (negative once past valid_until)
--   analytics.quote_expiry_notify(q, ...)        one notification, deduped by quote + day bucket
--   analytics.quote_expiry_sweep_tenant(p_tenant) sweep for one tenant: warn 3 days before, and once
--                                                 when it first lapses; returns a count
--   analytics.quote_expiry_alerts()              cron target: every tenant with a live quote
--   analytics.quote_expiry_alerts_run(p_tenant)  on-demand version for POST /quotes/expiring/alerts/run
-- No new tables, no change to crm.quotes, crm.accept_quote_core or any existing quote function --
-- this only adds a read view and a notification sweep on top of what already exists.
--
-- Access: owner, admin, accountant, viewer can all call quote_expiry_status (same membership read as
-- crm.quotes' own RLS); only owner, admin or accountant can trigger the on-demand sweep via
-- quote_expiry_alerts_run. No role outside {owner, admin, accountant, viewer} appears anywhere below.

-- Every 'sent', not-yet-invoiced quote for a tenant with its day-count to (or past) valid_until.
CREATE OR REPLACE FUNCTION analytics.quote_expiry_status(p_tenant UUID)
 RETURNS TABLE(id UUID, quote_number TEXT, company_id UUID, valid_until DATE, days_to_expiry INT, expired BOOLEAN)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN QUERY
  SELECT q.id, q.quote_number, q.company_id, q.valid_until,
         (q.valid_until - CURRENT_DATE)::int,
         q.valid_until < CURRENT_DATE
    FROM crm.quotes q
   WHERE q.tenant_id = p_tenant AND q.status = 'sent' AND q.invoice_id IS NULL AND q.valid_until IS NOT NULL
   ORDER BY q.valid_until;
END;
$$;

-- One notification for one quote. Deduped by quote + which bucket fired, so the nightly sweep does not
-- repeat the same warning or the same lapse notice every night.
CREATE OR REPLACE FUNCTION analytics.quote_expiry_notify(q crm.quotes, p_title TEXT, p_body TEXT, p_key TEXT)
 RETURNS VOID
 LANGUAGE SQL SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  SELECT q.tenant_id, m.user_id, p_title, p_body,
         '/dashboard/crm/quotes/' || q.id, 'quote-expiry:' || q.id || ':' || p_key, 'crm'
    FROM public.tenant_members m
   WHERE m.tenant_id = q.tenant_id AND m.role IN ('owner', 'admin', 'accountant')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The sweep for one tenant: a "3 days left" warning once, and an "expired" notice once when it first
-- lapses. Returns a count so an on-demand run can report what it did.
CREATE OR REPLACE FUNCTION analytics.quote_expiry_sweep_tenant(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q crm.quotes;
  v_notified INT := 0;
BEGIN
  FOR q IN
    SELECT * FROM crm.quotes
     WHERE tenant_id = p_tenant AND status = 'sent' AND invoice_id IS NULL AND valid_until IS NOT NULL
       AND valid_until BETWEEN CURRENT_DATE - 1 AND CURRENT_DATE + 3
  LOOP
    IF q.valid_until = CURRENT_DATE + 3 THEN
      PERFORM analytics.quote_expiry_notify(q,
        'Quote ' || q.quote_number || ' expires in 3 days',
        'Valid until ' || to_char(q.valid_until, 'DD Mon YYYY') || '. Extend it or get it accepted before then.',
        'warn:' || to_char(q.valid_until, 'YYYY-MM-DD'));
      v_notified := v_notified + 1;
    ELSIF q.valid_until = CURRENT_DATE - 1 THEN
      PERFORM analytics.quote_expiry_notify(q,
        'Quote ' || q.quote_number || ' has expired',
        'It was valid until ' || to_char(q.valid_until, 'DD Mon YYYY')
          || ' and can no longer be accepted. Move it back to draft and set a new date if the deal is still live.',
        'lapsed');
      v_notified := v_notified + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('checked_tenant', p_tenant, 'notified', v_notified);
END;
$$;

-- Cron target: every tenant that has at least one live quote, once a night.
CREATE OR REPLACE FUNCTION analytics.quote_expiry_alerts()
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_tenant UUID;
BEGIN
  FOR v_tenant IN SELECT DISTINCT tenant_id FROM crm.quotes LOOP
    PERFORM analytics.quote_expiry_sweep_tenant(v_tenant);
  END LOOP;
END;
$$;

-- On-demand run for one tenant (POST /quotes/expiring/alerts/run). Restricted to owner, admin or
-- accountant -- the same set the notifications above are sent to, and never a role outside
-- {owner, admin, accountant, viewer}.
CREATE OR REPLACE FUNCTION analytics.quote_expiry_alerts_run(p_tenant UUID)
 RETURNS JSONB
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_role NOT IN ('owner', 'admin', 'accountant') THEN
    RAISE EXCEPTION 'Only an owner, admin or accountant can run the quote expiry check';
  END IF;
  RETURN analytics.quote_expiry_sweep_tenant(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION analytics.quote_expiry_notify(crm.quotes, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION analytics.quote_expiry_sweep_tenant(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION analytics.quote_expiry_alerts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION analytics.quote_expiry_status(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION analytics.quote_expiry_alerts_run(UUID) TO authenticated;

SELECT cron.schedule('quote-expiry-alerts', '20 6 * * *', 'select analytics.quote_expiry_alerts()');
