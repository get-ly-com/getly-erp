-- 143: Partner lead sharing (owners offer CRM leads to partners, partners answer in their portal)
--      and Today upgrades (one approvals inbox, snooze and pin per person).
-- Additive only.

-- ============================================================
-- Part 1: partner lead sharing
-- ============================================================

CREATE TABLE IF NOT EXISTS market.partner_leads (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lead_id UUID NOT NULL REFERENCES crm.leads(id) ON DELETE CASCADE,
  partner_id UUID NOT NULL REFERENCES market.partners(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'offered'
    CHECK (status IN ('offered', 'accepted', 'declined', 'won', 'lost', 'expired', 'withdrawn')),
  notes TEXT,                       -- what the owner tells the partner about this lead
  offered_by UUID,
  offered_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  respond_by TIMESTAMPTZ NOT NULL,  -- the answer SLA; unanswered offers expire after this
  responded_at TIMESTAMPTZ,
  decline_reason TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Only one partner works a lead at a time
CREATE UNIQUE INDEX IF NOT EXISTS partner_leads_one_live
  ON market.partner_leads (lead_id) WHERE status IN ('offered', 'accepted');
CREATE INDEX IF NOT EXISTS partner_leads_tenant ON market.partner_leads (tenant_id, status);
CREATE INDEX IF NOT EXISTS partner_leads_partner ON market.partner_leads (partner_id, status);
CREATE INDEX IF NOT EXISTS partner_leads_due ON market.partner_leads (respond_by) WHERE status = 'offered';

-- What the partner reports back once they've taken a lead
CREATE TABLE IF NOT EXISTS market.partner_lead_updates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  partner_lead_id UUID NOT NULL REFERENCES market.partner_leads(id) ON DELETE CASCADE,
  status TEXT CHECK (status IN ('accepted', 'declined', 'won', 'lost', 'expired', 'withdrawn', 'offered')),
  body TEXT,
  by_partner BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS partner_lead_updates_share ON market.partner_lead_updates (partner_lead_id, created_at);

ALTER TABLE market.partner_leads ENABLE ROW LEVEL SECURITY;
ALTER TABLE market.partner_lead_updates ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON market.partner_leads, market.partner_lead_updates FROM PUBLIC, anon, authenticated;

-- Close offers nobody answered in time. Runs on a schedule and before every read.
CREATE OR REPLACE FUNCTION market.expire_lead_offers(p_tenant UUID DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  WITH gone AS (
    UPDATE market.partner_leads SET status = 'expired', updated_at = now()
    WHERE status = 'offered' AND respond_by < now() AND (p_tenant IS NULL OR tenant_id = p_tenant)
    RETURNING id, tenant_id
  ), logged AS (
    INSERT INTO market.partner_lead_updates (tenant_id, partner_lead_id, status, body, by_partner)
    SELECT tenant_id, id, 'expired', 'No answer in time, so the offer closed.', false FROM gone
    RETURNING 1
  )
  SELECT count(*) INTO n FROM logged;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION market.share_updates(p_share UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(json_agg(json_build_object('status', u.status, 'body', u.body, 'by_partner', u.by_partner, 'created_at', u.created_at)
    ORDER BY u.created_at DESC), '[]'::json)
  FROM market.partner_lead_updates u WHERE u.partner_lead_id = p_share;
$$;

-- Owner view: every share, the open leads that could be shared, and active partners
CREATE OR REPLACE FUNCTION market.lead_shares(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM market.require_reader(p_tenant);
  PERFORM market.expire_lead_offers(p_tenant);
  RETURN json_build_object(
    'shares', coalesce((SELECT json_agg(x ORDER BY x.status <> 'offered', x.status <> 'accepted', x.offered_at DESC) FROM (
      SELECT s.id, s.lead_id, s.partner_id, s.status, s.notes, s.offered_at, s.respond_by, s.responded_at, s.decline_reason, s.updated_at,
        l.name AS lead_name, l.company_name, l.email, l.status AS lead_status,
        p.name AS partner, p.kind AS partner_kind,
        discuss.display_name(p_tenant, s.offered_by) AS offered_by_name,
        market.share_updates(s.id) AS updates
      FROM market.partner_leads s
      JOIN crm.leads l ON l.id = s.lead_id
      JOIN market.partners p ON p.id = s.partner_id
      WHERE s.tenant_id = p_tenant
      ORDER BY s.offered_at DESC LIMIT 500) x), '[]'::json),
    'leads', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT l.id, l.name, l.company_name, l.email, l.status, l.source, l.score, l.created_at
      FROM crm.leads l
      WHERE l.tenant_id = p_tenant AND l.status NOT IN ('converted', 'disqualified')
        AND NOT EXISTS (SELECT 1 FROM market.partner_leads s WHERE s.lead_id = l.id AND s.status IN ('offered', 'accepted'))
      ORDER BY l.created_at DESC LIMIT 500) x), '[]'::json),
    'partners', coalesce((SELECT json_agg(json_build_object('id', p.id, 'name', p.name, 'kind', p.kind,
        'portal', p.portal_enabled AND p.portal_token IS NOT NULL) ORDER BY p.name)
      FROM market.partners p WHERE p.tenant_id = p_tenant AND p.status = 'active'), '[]'::json)
  );
END;
$$;

CREATE OR REPLACE FUNCTION market.offer_lead(p_tenant UUID, p_lead UUID, p_partner UUID, p_hours INT, p_notes TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  l crm.leads;
  p market.partners;
  v_id UUID;
  v_hours INT := coalesce(p_hours, 48);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role = 'viewer') THEN
    RAISE EXCEPTION 'Viewers can''t share leads';
  END IF;
  SELECT * INTO l FROM crm.leads WHERE id = p_lead AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That lead isn''t here any more'; END IF;
  IF l.status IN ('converted', 'disqualified') THEN RAISE EXCEPTION 'Only open leads can be shared'; END IF;
  SELECT * INTO p FROM market.partners WHERE id = p_partner AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a partner'; END IF;
  IF p.status <> 'active' THEN RAISE EXCEPTION '% isn''t active, so they can''t take leads', p.name; END IF;
  IF NOT p.portal_enabled OR p.portal_token IS NULL THEN
    RAISE EXCEPTION '% has no portal link yet. Make one on their partner page first.', p.name;
  END IF;
  IF v_hours < 1 OR v_hours > 720 THEN RAISE EXCEPTION 'Give them between 1 hour and 30 days to answer'; END IF;
  IF length(coalesce(p_notes, '')) > 2000 THEN RAISE EXCEPTION 'Keep the note under 2000 characters'; END IF;
  IF EXISTS (SELECT 1 FROM market.partner_leads WHERE lead_id = p_lead AND status IN ('offered', 'accepted')) THEN
    RAISE EXCEPTION 'This lead is already with a partner. Withdraw it first.';
  END IF;
  INSERT INTO market.partner_leads (tenant_id, lead_id, partner_id, notes, offered_by, respond_by)
  VALUES (p_tenant, p_lead, p_partner, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid(), now() + make_interval(hours => v_hours))
  RETURNING id INTO v_id;
  INSERT INTO market.partner_lead_updates (tenant_id, partner_lead_id, status, body, by_partner)
  VALUES (p_tenant, v_id, 'offered', 'Offered to ' || p.name, false);
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION market.withdraw_lead_offer(p_tenant UUID, p_share UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s market.partner_leads;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role = 'viewer') THEN
    RAISE EXCEPTION 'Viewers can''t change shared leads';
  END IF;
  SELECT * INTO s FROM market.partner_leads WHERE id = p_share AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF s.status NOT IN ('offered', 'accepted') THEN RAISE EXCEPTION 'This lead is no longer with the partner'; END IF;
  UPDATE market.partner_leads SET status = 'withdrawn', updated_at = now() WHERE id = p_share;
  INSERT INTO market.partner_lead_updates (tenant_id, partner_lead_id, status, body, by_partner)
  VALUES (p_tenant, p_share, 'withdrawn', 'Taken back by ' || coalesce(discuss.display_name(p_tenant, auth.uid()), 'the team'), false);
END;
$$;

-- CRM lead page: who has this lead and what they've said
CREATE OR REPLACE FUNCTION market.lead_partner_history(p_tenant UUID, p_lead UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM market.require_reader(p_tenant);
  PERFORM market.expire_lead_offers(p_tenant);
  RETURN coalesce((SELECT json_agg(x ORDER BY x.offered_at DESC) FROM (
    SELECT s.id, s.status, s.notes, s.offered_at, s.respond_by, s.responded_at, s.decline_reason,
      p.id AS partner_id, p.name AS partner, market.share_updates(s.id) AS updates
    FROM market.partner_leads s JOIN market.partners p ON p.id = s.partner_id
    WHERE s.tenant_id = p_tenant AND s.lead_id = p_lead) x), '[]'::json);
END;
$$;

-- Portal (no sign-in, private link): leads offered to this partner.
-- Contact details are only shown once the partner accepts.
CREATE OR REPLACE FUNCTION market.portal_leads(p_token TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p market.partners := market.portal_partner(p_token);
BEGIN
  PERFORM market.expire_lead_offers(p.tenant_id);
  RETURN coalesce((SELECT json_agg(x ORDER BY x.status <> 'offered', x.status <> 'accepted', x.offered_at DESC) FROM (
    SELECT s.id, s.status, s.notes, s.offered_at, s.respond_by, s.responded_at,
      l.name, l.company_name, l.job_title,
      CASE WHEN s.status IN ('accepted', 'won', 'lost') THEN l.email END AS email,
      CASE WHEN s.status IN ('accepted', 'won', 'lost') THEN l.phone END AS phone,
      (SELECT coalesce(json_agg(json_build_object('status', u.status, 'body', u.body, 'created_at', u.created_at) ORDER BY u.created_at DESC), '[]'::json)
        FROM market.partner_lead_updates u WHERE u.partner_lead_id = s.id AND u.by_partner) AS updates
    FROM market.partner_leads s JOIN crm.leads l ON l.id = s.lead_id
    WHERE s.partner_id = p.id AND s.status IN ('offered', 'accepted', 'won', 'lost')
    ORDER BY s.offered_at DESC LIMIT 200) x), '[]'::json);
END;
$$;

CREATE OR REPLACE FUNCTION market.portal_lead_respond(p_token TEXT, p_share UUID, p_accept BOOLEAN, p_reason TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p market.partners := market.portal_partner(p_token);
  s market.partner_leads;
BEGIN
  IF p.status <> 'active' THEN RAISE EXCEPTION 'Your account is paused. Please contact us.'; END IF;
  PERFORM market.expire_lead_offers(p.tenant_id);
  SELECT * INTO s FROM market.partner_leads WHERE id = p_share AND partner_id = p.id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This lead isn''t available'; END IF;
  IF s.status = 'expired' OR (s.status = 'offered' AND s.respond_by < now()) THEN RAISE EXCEPTION 'Sorry, the time to answer this one has passed'; END IF;
  IF s.status <> 'offered' THEN RAISE EXCEPTION 'You''ve already answered this one'; END IF;
  IF length(coalesce(p_reason, '')) > 500 THEN RAISE EXCEPTION 'Keep the reason under 500 characters'; END IF;
  UPDATE market.partner_leads
    SET status = CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END, responded_at = now(), updated_at = now(),
        decline_reason = CASE WHEN p_accept THEN NULL ELSE nullif(btrim(coalesce(p_reason, '')), '') END
    WHERE id = p_share;
  INSERT INTO market.partner_lead_updates (tenant_id, partner_lead_id, status, body)
  VALUES (s.tenant_id, p_share, CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END, nullif(btrim(coalesce(p_reason, '')), ''));
  RETURN json_build_object('status', CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END);
END;
$$;

-- Partner posts progress on an accepted lead, optionally marking it won or lost
CREATE OR REPLACE FUNCTION market.portal_lead_update(p_token TEXT, p_share UUID, p_status TEXT, p_note TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p market.partners := market.portal_partner(p_token);
  s market.partner_leads;
  v_note TEXT := nullif(btrim(coalesce(p_note, '')), '');
  v_status TEXT := nullif(p_status, '');
BEGIN
  SELECT * INTO s FROM market.partner_leads WHERE id = p_share AND partner_id = p.id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This lead isn''t available'; END IF;
  IF s.status <> 'accepted' THEN RAISE EXCEPTION 'You can only post updates on leads you''re working'; END IF;
  IF v_status IS NOT NULL AND v_status NOT IN ('won', 'lost') THEN RAISE EXCEPTION 'Pick won or lost'; END IF;
  IF v_note IS NULL AND v_status IS NULL THEN RAISE EXCEPTION 'Write an update first'; END IF;
  IF length(coalesce(v_note, '')) > 2000 THEN RAISE EXCEPTION 'Keep the update under 2000 characters'; END IF;
  IF (SELECT count(*) FROM market.partner_lead_updates u JOIN market.partner_leads x ON x.id = u.partner_lead_id
      WHERE x.partner_id = p.id AND u.by_partner AND u.created_at > now() - interval '1 day') >= 100 THEN
    RAISE EXCEPTION 'You''ve posted a lot of updates today. Please try again tomorrow.';
  END IF;
  IF v_status IS NOT NULL THEN
    UPDATE market.partner_leads SET status = v_status, updated_at = now() WHERE id = p_share;
  ELSE
    UPDATE market.partner_leads SET updated_at = now() WHERE id = p_share;
  END IF;
  INSERT INTO market.partner_lead_updates (tenant_id, partner_lead_id, status, body)
  VALUES (s.tenant_id, p_share, v_status, v_note);
  RETURN json_build_object('status', coalesce(v_status, s.status));
END;
$$;

REVOKE ALL ON FUNCTION market.expire_lead_offers(UUID), market.share_updates(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION market.lead_shares(UUID), market.offer_lead(UUID, UUID, UUID, INT, TEXT),
  market.withdraw_lead_offer(UUID, UUID), market.lead_partner_history(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION market.lead_shares(UUID), market.offer_lead(UUID, UUID, UUID, INT, TEXT),
  market.withdraw_lead_offer(UUID, UUID), market.lead_partner_history(UUID, UUID) TO authenticated;
-- Portal functions follow the existing portal pattern: the 64-character private token is the key
REVOKE ALL ON FUNCTION market.portal_leads(TEXT), market.portal_lead_respond(TEXT, UUID, BOOLEAN, TEXT),
  market.portal_lead_update(TEXT, UUID, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION market.portal_leads(TEXT), market.portal_lead_respond(TEXT, UUID, BOOLEAN, TEXT),
  market.portal_lead_update(TEXT, UUID, TEXT, TEXT) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'market-lead-offers-expire') THEN
    PERFORM cron.unschedule('market-lead-offers-expire');
  END IF;
  PERFORM cron.schedule('market-lead-offers-expire', '*/15 * * * *', 'SELECT market.expire_lead_offers(NULL)');
END $$;

-- ============================================================
-- Part 2: Today, one approvals inbox plus snooze and pin
-- ============================================================

CREATE TABLE IF NOT EXISTS core.today_snoozes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  item_key TEXT NOT NULL CHECK (length(item_key) BETWEEN 1 AND 200),
  snoozed_until TIMESTAMPTZ,
  pinned BOOLEAN NOT NULL DEFAULT false,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, item_key)
);
ALTER TABLE core.today_snoozes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.today_snoozes FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION core.today_require_member(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- My snoozed and pinned items (only the ones still in effect)
CREATE OR REPLACE FUNCTION core.today_marks(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.today_require_member(p_tenant);
  DELETE FROM core.today_snoozes
   WHERE tenant_id = p_tenant AND user_id = auth.uid() AND NOT pinned AND (snoozed_until IS NULL OR snoozed_until < now());
  RETURN coalesce((SELECT json_agg(json_build_object('key', item_key, 'snoozed_until',
      CASE WHEN snoozed_until > now() THEN snoozed_until END, 'pinned', pinned))
    FROM core.today_snoozes WHERE tenant_id = p_tenant AND user_id = auth.uid()), '[]'::json);
END;
$$;

-- Snooze until a time (the browser works out "later today", "tomorrow", "next week" in the person's own time zone),
-- clear a snooze (p_until null with p_clear), or pin/unpin.
CREATE OR REPLACE FUNCTION core.today_mark(p_tenant UUID, p_key TEXT, p_until TIMESTAMPTZ, p_pin BOOLEAN, p_clear BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.today_require_member(p_tenant);
  IF p_key IS NULL OR length(p_key) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'That item can''t be saved'; END IF;
  IF p_until IS NOT NULL AND (p_until <= now() OR p_until > now() + interval '60 days') THEN
    RAISE EXCEPTION 'Pick a time in the next 60 days';
  END IF;
  IF (SELECT count(*) FROM core.today_snoozes WHERE tenant_id = p_tenant AND user_id = auth.uid()) >= 500
     AND NOT EXISTS (SELECT 1 FROM core.today_snoozes WHERE tenant_id = p_tenant AND user_id = auth.uid() AND item_key = p_key) THEN
    RAISE EXCEPTION 'You have a lot of snoozed and pinned items. Clear a few first.';
  END IF;
  INSERT INTO core.today_snoozes (tenant_id, user_id, item_key, snoozed_until, pinned)
  VALUES (p_tenant, auth.uid(), p_key, p_until, coalesce(p_pin, false))
  ON CONFLICT (tenant_id, user_id, item_key) DO UPDATE SET
    snoozed_until = CASE WHEN p_clear THEN NULL WHEN p_until IS NOT NULL THEN p_until ELSE core.today_snoozes.snoozed_until END,
    pinned = coalesce(p_pin, core.today_snoozes.pinned),
    updated_at = now();
  DELETE FROM core.today_snoozes
   WHERE tenant_id = p_tenant AND user_id = auth.uid() AND item_key = p_key AND NOT pinned AND snoozed_until IS NULL;
END;
$$;

-- Everything across the apps waiting on a decision from me. Each source only lists what I'm allowed to decide,
-- using that app's own rule, and leaves out things I asked for myself.
CREATE OR REPLACE FUNCTION core.approvals_inbox(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me UUID := auth.uid();
  my_role TEXT;
  items JSONB := '[]'::jsonb;
  part JSONB;
  skipped TEXT[] := '{}';
BEGIN
  PERFORM core.today_require_member(p_tenant);
  SELECT role INTO my_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = me;
  IF my_role = 'viewer' THEN RETURN json_build_object('items', '[]'::json, 'skipped', '[]'::json); END IF;

  -- Leave
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'leave:' || r.id, 'kind', 'leave',
      'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' wants ' || trim(to_char(r.days, 'FM999990.##')) || CASE WHEN r.days = 1 THEN ' day' ELSE ' days' END || ' off',
      'detail', coalesce(t.name, 'Leave') || ', ' || to_char(r.start_date, 'DD Mon') || CASE WHEN r.end_date <> r.start_date THEN ' to ' || to_char(r.end_date, 'DD Mon') ELSE '' END,
      'link', '/saas/hr/leave', 'since', r.created_at, 'amount', NULL)), '[]'::jsonb) INTO part
    FROM hr.leave_requests r JOIN hr.employees e ON e.id = r.employee_id LEFT JOIN hr.leave_types t ON t.id = r.leave_type_id
    WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND hr.decides_for(p_tenant, r.employee_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'leave'::text;
  END;

  -- Expense claims
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'expense:' || c.id, 'kind', 'expense',
      'title', btrim(e.first_name || ' ' || coalesce(e.last_name, '')) || ' claimed an expense',
      'detail', coalesce(c.claim_number || ' · ', '') || left(coalesce(c.description, ''), 120),
      'link', '/saas/hr/expenses', 'since', c.created_at, 'amount', c.amount)), '[]'::jsonb) INTO part
    FROM hr.expense_claims c JOIN hr.employees e ON e.id = c.employee_id
    WHERE c.tenant_id = p_tenant AND c.status = 'submitted' AND hr.decides_for(p_tenant, c.employee_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'expenses'::text;
  END;

  -- Bills awaiting approval
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'bill:' || a.bill_id, 'kind', 'bill',
      'title', 'Approve a bill from ' || coalesce(v.name, 'a supplier'),
      'detail', coalesce(b.bill_number, b.vendor_ref, 'Bill') || CASE WHEN a.match_status = 'exceptions' THEN ' · doesn''t match its order' ELSE '' END,
      'link', '/saas/accounting/bill-approvals', 'since', a.created_at, 'amount', coalesce(a.amount, b.amount))), '[]'::jsonb) INTO part
    FROM accounting.ap_bill_approvals a JOIN accounting.bills b ON b.id = a.bill_id LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE a.tenant_id = p_tenant AND a.status = 'pending' AND a.created_by IS DISTINCT FROM me
      AND accounting.ap_can_approve(p_tenant, a.rule_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'bills'::text;
  END;

  -- Purchase orders
  IF my_role IN ('owner', 'admin') THEN
    BEGIN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'po:' || o.id, 'kind', 'purchase_order',
        'title', 'Approve purchase order ' || coalesce(o.po_number, ''),
        'detail', coalesce(v.name, 'Supplier') || coalesce(' · asked by ' || discuss.display_name(p_tenant, o.requested_by), ''),
        'link', '/saas/accounting/purchase-orders', 'since', o.created_at, 'amount', o.amount)), '[]'::jsonb) INTO part
      FROM accounting.purchase_orders o LEFT JOIN accounting.vendors v ON v.id = o.vendor_id
      WHERE o.tenant_id = p_tenant AND o.status = 'pending' AND o.requested_by IS DISTINCT FROM me;
      items := items || part;
    EXCEPTION WHEN OTHERS THEN skipped := skipped || 'purchase orders'::text;
    END;
  END IF;

  -- Purchase requests
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'request:' || r.id, 'kind', 'purchase_request',
      'title', 'Purchase request: ' || coalesce(nullif(r.title, ''), 'request ' || r.number::text),
      'detail', 'Request ' || r.number::text || coalesce(' · asked by ' || discuss.display_name(p_tenant, r.requested_by), ''),
      'link', '/saas/inventory/requests', 'since', coalesce(r.submitted_at, r.created_at), 'amount', r.total)), '[]'::jsonb) INTO part
    FROM procure.requests r
    WHERE r.tenant_id = p_tenant AND r.status = 'pending' AND r.requested_by IS DISTINCT FROM me
      AND (my_role = 'owner' OR (my_role = 'admin' AND r.needs IS DISTINCT FROM 'owner'));
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'purchase requests'::text;
  END;

  -- Contractor timesheets
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'timesheet:' || t.id, 'kind', 'timesheet',
      'title', coalesce(c.full_name, 'A contractor') || ' sent a timesheet',
      'detail', trim(to_char(t.total_hours, 'FM99990.##')) || ' hours, week of ' || to_char(t.week_start, 'DD Mon') || ' · ' || coalesce(g.title, ''),
      'link', '/saas/workforce/engagements/' || g.id, 'since', t.submitted_at, 'amount', NULL)), '[]'::jsonb) INTO part
    FROM workforce.timesheets t JOIN workforce.engagements g ON g.id = t.engagement_id LEFT JOIN workforce.contractors c ON c.id = g.contractor_id
    WHERE t.tenant_id = p_tenant AND t.status = 'submitted' AND workforce.can_decide(p_tenant, t.engagement_id);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'contractor timesheets'::text;
  END;

  -- Contractor job requests
  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'job:' || j.id, 'kind', 'job_request',
      'title', 'Approve hiring a ' || coalesce(j.role, 'contractor'),
      'detail', coalesce(j.request_number, '') || coalesce(' · asked by ' || discuss.display_name(p_tenant, j.requested_by), ''),
      'link', '/saas/workforce/requests/' || j.id, 'since', j.created_at, 'amount', j.budget)), '[]'::jsonb) INTO part
    FROM workforce.job_requests j
    WHERE j.tenant_id = p_tenant AND j.status = 'submitted' AND j.requested_by IS DISTINCT FROM me AND workforce.can_manage(p_tenant);
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'contractor requests'::text;
  END;

  -- Project time, one item per person and week
  BEGIN
    SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO part FROM (
      SELECT jsonb_build_object('key', 'time:' || e.user_id || ':' || date_trunc('week', e.entry_date)::date, 'kind', 'project_time',
        'title', coalesce(projects.person_name(p_tenant, e.user_id), 'Someone') || ' sent ' || trim(to_char(sum(e.hours), 'FM99990.##')) || ' hours',
        'detail', 'Week of ' || to_char(date_trunc('week', e.entry_date), 'DD Mon') || ' · ' || string_agg(DISTINCT p.name, ', '),
        'link', '/saas/projects/approvals', 'since', min(e.created_at), 'amount', NULL) AS x
      FROM projects.time_entries e JOIN projects.projects p ON p.id = e.project_id
      WHERE e.tenant_id = p_tenant AND e.status = 'submitted'
        AND (projects.is_manager(p_tenant) OR (p.manager_id = me AND e.user_id <> me AND projects.role_of(p_tenant) <> 'viewer'))
      GROUP BY e.user_id, date_trunc('week', e.entry_date)) q;
    items := items || part;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'project time'::text;
  END;

  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY (i->>'since')::timestamptz NULLS LAST) FROM jsonb_array_elements(items) i), '[]'::json),
    'skipped', to_json(skipped));
END;
$$;

REVOKE ALL ON FUNCTION core.today_require_member(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION core.today_marks(UUID), core.today_mark(UUID, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN), core.approvals_inbox(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.today_marks(UUID), core.today_mark(UUID, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN), core.approvals_inbox(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
