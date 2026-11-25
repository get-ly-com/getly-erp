-- 850: Customer health scores and NPS in CRM (/saas/crm/health). Round 6 item 1.
-- Nothing like this was built before: no health or NPS tables, RPCs or pages existed. marketing.surveys (with
-- marketing.responses) has no public answer page, no submit function and no "one answer per person" rule in the
-- database, so NPS gets its own small tables here and reuses the patterns of the public emissions survey link
-- (public.emissions_survey) instead. Marketing is untouched.
--
-- What the score reads (nothing is copied, every number is worked out from the source tables when asked):
--   CRM           crm.companies (the customer), crm.contacts, crm.activities (last call, email or meeting)
--   Sales         accounting.invoices, commerce.orders and revenue.orders not yet invoiced, by the company's linked
--                 accounting customer (crm.companies.customer_id). Last 90 days against the 90 days before.
--   Usage         billing.usage on the customer's subscriptions, last 30 days against the 30 days before
--   Subscriptions billing.subscriptions (cancelling, cancelled, past due) and billing.events (mrr down, churn) in 90 days
--   Support       chat.tickets (open, overdue against due_at or first response due), ticket CSAT (csat_rating) and
--                 chat conversation ratings (chat.conversations.rating, the ratings page), last 180 days
--   Payments      open invoices past due (worst days late, ageing buckets: current, 1-30, 31-60, 61-90, over 90 days,
--                 the same buckets as accounting.aged_balances) and average days late on invoices paid in 180 days
--   NPS           each contact's latest answer in the last 12 months (crm.nps_responses)
--
-- Score: each signal is scored 0 to 100. Signals with no data for that customer are left out and the others are
-- re-weighted, so a customer without subscriptions is not punished for it. Weights are set per company in
-- crm.health_settings (defaults: usage 20, payments 20, tickets 15, NPS 15, ratings 10, contact 10, subscription 10).
-- Bands: healthy from 70, critical below 40, at risk in between (both thresholds per company).
-- Trend: a daily cron (crm.health_daily, 05:10 UTC) saves each customer's score in crm.health_snapshots; the list
-- compares today's score with the snapshot from 30 days ago (or the closest one up to 37 days ago).
--
-- NPS: a round invites every contact with an email at the chosen companies (all, customers only, or picked ones), and
-- can skip anyone who answered in the last N days. The page emails each invite through the existing CRM email
-- endpoint (/api/crm/emails, so daily limits, the timeline and the sender all work as for any CRM email) and marks
-- it sent here, or copies the private link. The contact answers on /nps/<token> with no sign-in: 0 to 10 plus an
-- optional comment. One answer per contact per round: crm.nps_invites is unique on (round_id, contact_id),
-- crm.nps_responses is unique on invite_id and on (round_id, contact_id), and nps_submit locks the invite first.
-- Promoters 9-10, passives 7-8, detractors 0-6 (stored as a generated column). NPS = % promoters - % detractors.
--
-- RPCs (p_tenant first, SECURITY DEFINER, search_path ''):
--   crm.health_overview(p_tenant)                      list sorted by risk, band counts, settings, NPS trend, people
--   crm.health_detail(p_tenant, p_company)             signal by signal contribution, 120-day history, NPS answers, open tasks
--   crm.health_save_settings(p_tenant, p_data)         owners and admins: weights and band thresholds
--   crm.nps_overview(p_tenant)                         rounds with promoters / passives / detractors / NPS, audience sizes
--   crm.nps_round_detail(p_tenant, p_id)               invites (links for writers) and answers with comments
--   crm.nps_round_save(p_tenant, p_data)               new round and its invites (members who are not viewers); edit name, question, close date
--   crm.nps_invites_sent(p_tenant, p_round, p_sent)    marks invites emailed, with the CRM activity of the email
--   crm.nps_round_status(p_tenant, p_id, p_status)     open or closed
--   crm.nps_round_delete(p_tenant, p_id)               owners and admins; removes its invites and answers
--   crm.nps_response_delete(p_tenant, p_id)            owners and admins; one answer
--   public.nps_survey(p_token), public.nps_submit(p_token, p_score, p_comment)   the public answer page (anon)
--   crm.health_daily()                                 cron only
-- Tasks from the page use the existing CRM activities endpoint (POST /api/crm/activities, kind 'task').
-- Tables are read only through these functions; RLS is on and the tables are not granted to anyone.

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS crm.health_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  weights jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(weights) = 'object'),
  healthy_from smallint NOT NULL DEFAULT 70 CHECK (healthy_from BETWEEN 1 AND 100),
  critical_below smallint NOT NULL DEFAULT 40 CHECK (critical_below BETWEEN 0 AND 99),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (critical_below < healthy_from)
);

CREATE TABLE IF NOT EXISTS crm.health_snapshots (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  on_date date NOT NULL,
  score smallint CHECK (score BETWEEN 0 AND 100),
  band text NOT NULL CHECK (band IN ('healthy', 'at_risk', 'critical', 'unknown')),
  signals jsonb NOT NULL DEFAULT '[]'::jsonb,
  PRIMARY KEY (company_id, on_date)
);
CREATE INDEX IF NOT EXISTS crm_health_snapshots_tenant ON crm.health_snapshots (tenant_id, on_date);

CREATE TABLE IF NOT EXISTS crm.nps_rounds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  question text NOT NULL CHECK (length(btrim(question)) BETWEEN 1 AND 300),
  audience text NOT NULL DEFAULT 'customers' CHECK (audience IN ('all', 'customers', 'companies')),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closes_on date,
  opened_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crm_nps_rounds_tenant ON crm.nps_rounds (tenant_id, opened_at DESC);

CREATE TABLE IF NOT EXISTS crm.nps_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  round_id uuid NOT NULL REFERENCES crm.nps_rounds(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  company_id uuid REFERENCES crm.companies(id) ON DELETE SET NULL,
  email text,
  token text NOT NULL UNIQUE CHECK (length(token) >= 40),
  sent_at timestamptz,
  activity_id uuid REFERENCES crm.activities(id) ON DELETE SET NULL,   -- the CRM email activity, kept out of "last contact"
  responded_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (round_id, contact_id)
);
CREATE INDEX IF NOT EXISTS crm_nps_invites_tenant ON crm.nps_invites (tenant_id, round_id);
CREATE INDEX IF NOT EXISTS crm_nps_invites_contact ON crm.nps_invites (contact_id);
CREATE INDEX IF NOT EXISTS crm_nps_invites_company ON crm.nps_invites (company_id);
CREATE INDEX IF NOT EXISTS crm_nps_invites_activity ON crm.nps_invites (activity_id) WHERE activity_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS crm.nps_responses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  round_id uuid NOT NULL REFERENCES crm.nps_rounds(id) ON DELETE CASCADE,
  invite_id uuid NOT NULL UNIQUE REFERENCES crm.nps_invites(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  company_id uuid REFERENCES crm.companies(id) ON DELETE SET NULL,
  score smallint NOT NULL CHECK (score BETWEEN 0 AND 10),
  category text GENERATED ALWAYS AS (CASE WHEN score >= 9 THEN 'promoter' WHEN score >= 7 THEN 'passive' ELSE 'detractor' END) STORED,
  comment text CHECK (comment IS NULL OR length(comment) <= 2000),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (round_id, contact_id)
);
CREATE INDEX IF NOT EXISTS crm_nps_responses_tenant ON crm.nps_responses (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS crm_nps_responses_company ON crm.nps_responses (company_id, created_at DESC);
CREATE INDEX IF NOT EXISTS crm_nps_responses_contact ON crm.nps_responses (contact_id);

ALTER TABLE crm.health_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.health_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.nps_rounds ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.nps_invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.nps_responses ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.health_settings, crm.health_snapshots, crm.nps_rounds, crm.nps_invites, crm.nps_responses FROM anon, authenticated;

-- ============================================================ helpers
CREATE OR REPLACE FUNCTION crm.health_role(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v text;
BEGIN
  SELECT role INTO v FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF auth.uid() IS NULL OR v IS NULL THEN
    RAISE EXCEPTION 'You don''t have access to customer health in this company' USING ERRCODE = '42501';
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION crm.health_default_weights()
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT '{"usage": 20, "payments": 20, "tickets": 15, "nps": 15, "ratings": 10, "contact": 10, "subscription": 10}'::jsonb;
$$;

CREATE OR REPLACE FUNCTION crm.health_weights(p_tenant uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT crm.health_default_weights() || coalesce((SELECT s.weights FROM crm.health_settings s WHERE s.tenant_id = p_tenant), '{}'::jsonb);
$$;

-- Recent against earlier: same as before scores 75, half as much 37, a third more or better 100, nothing either time null
CREATE OR REPLACE FUNCTION crm.health_ratio_score(p_recent numeric, p_prior numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN coalesce(p_recent, 0) <= 0 AND coalesce(p_prior, 0) <= 0 THEN NULL
              WHEN coalesce(p_prior, 0) <= 0 THEN 100
              ELSE least(100, round(75 * greatest(p_recent, 0) / p_prior)) END;
$$;

CREATE OR REPLACE FUNCTION crm.health_band(p_score numeric, p_healthy int, p_critical int)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_score IS NULL THEN 'unknown' WHEN p_score >= p_healthy THEN 'healthy'
              WHEN p_score < p_critical THEN 'critical' ELSE 'at_risk' END;
$$;

-- The score of every company (or one), with each signal's score, weight share, points and the facts behind it.
-- No access check: only called by the functions below, which check first.
CREATE OR REPLACE FUNCTION crm.health_scores(p_tenant uuid, p_company uuid DEFAULT NULL)
RETURNS TABLE (company_id uuid, score int, band text, signals jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
#variable_conflict use_column
DECLARE
  w jsonb := crm.health_weights(p_tenant);
  v_healthy int := 70; v_critical int := 40;
BEGIN
  SELECT s.healthy_from, s.critical_below INTO v_healthy, v_critical FROM crm.health_settings s WHERE s.tenant_id = p_tenant;
  v_healthy := coalesce(v_healthy, 70); v_critical := coalesce(v_critical, 40);
  RETURN QUERY
  WITH co AS (
    SELECT c.id, c.customer_id, c.created_at FROM crm.companies c
    WHERE c.tenant_id = p_tenant AND (p_company IS NULL OR c.id = p_company)
  ),
  f0 AS (
    SELECT co.id, co.customer_id, co.created_at, sa.*, us.*, tk.*, cv.*, py.*, np.*, lc.*, sb.*
    FROM co
    LEFT JOIN LATERAL (
      SELECT coalesce(sum(v.amt) FILTER (WHERE v.d > current_date - 90), 0) AS s_recent,
             coalesce(sum(v.amt) FILTER (WHERE v.d <= current_date - 90), 0) AS s_prior,
             count(*) FILTER (WHERE v.d > current_date - 90) AS s_recent_n,
             count(*) FILTER (WHERE v.d <= current_date - 90) AS s_prior_n,
             (SELECT max(coalesce(i.invoice_date, i.created_at::date)) FROM accounting.invoices i
               WHERE i.tenant_id = p_tenant AND i.customer_id = co.customer_id AND i.status NOT IN ('draft', 'void')) AS s_last
      FROM (
        SELECT coalesce(i.invoice_date, i.created_at::date) AS d, coalesce(i.base_amount, i.amount) AS amt
          FROM accounting.invoices i
          WHERE i.tenant_id = p_tenant AND i.customer_id = co.customer_id AND i.status NOT IN ('draft', 'void')
            AND coalesce(i.invoice_date, i.created_at::date) > current_date - 180
        UNION ALL
        SELECT o.created_at::date, o.total FROM commerce.orders o
          WHERE o.tenant_id = p_tenant AND o.customer_id = co.customer_id AND o.invoice_id IS NULL
            AND o.status NOT IN ('cancelled', 'refunded') AND o.created_at > now() - interval '180 days'
        UNION ALL
        SELECT o.order_date, o.total FROM revenue.orders o
          WHERE o.tenant_id = p_tenant AND o.customer_id = co.customer_id AND o.invoice_id IS NULL
            AND o.status <> 'cancelled' AND o.order_date > current_date - 180
      ) v
    ) sa ON true
    LEFT JOIN LATERAL (
      SELECT coalesce(sum(u.quantity) FILTER (WHERE u.recorded_at > now() - interval '30 days'), 0) AS u_recent,
             coalesce(sum(u.quantity) FILTER (WHERE u.recorded_at <= now() - interval '30 days'), 0) AS u_prior
      FROM billing.usage u JOIN billing.subscriptions s ON s.id = u.subscription_id
      WHERE u.tenant_id = p_tenant AND s.customer_id = co.customer_id AND u.recorded_at > now() - interval '60 days'
    ) us ON true
    LEFT JOIN LATERAL (
      SELECT count(*) FILTER (WHERE t.status NOT IN ('solved', 'closed')) AS t_open,
             count(*) FILTER (WHERE t.status NOT IN ('solved', 'closed') AND (t.due_at < now()
               OR (t.first_responded_at IS NULL AND t.first_response_due_at < now()))) AS t_overdue,
             count(*) FILTER (WHERE t.created_at > now() - interval '90 days') AS t_recent,
             count(t.csat_rating) FILTER (WHERE t.csat_at > now() - interval '180 days') AS r_tn,
             coalesce(sum(t.csat_rating) FILTER (WHERE t.csat_at > now() - interval '180 days'), 0) AS r_tsum
      FROM chat.tickets t JOIN crm.contacts c ON c.id = t.contact_id
      WHERE t.tenant_id = p_tenant AND c.company_id = co.id AND t.merged_into IS NULL
    ) tk ON true
    LEFT JOIN LATERAL (
      SELECT count(*) AS r_cn, coalesce(sum(v.rating), 0) AS r_csum
      FROM chat.conversations v JOIN crm.contacts c ON c.id = v.contact_id
      WHERE v.tenant_id = p_tenant AND c.company_id = co.id AND v.rating IS NOT NULL AND v.rated_at > now() - interval '180 days'
    ) cv ON true
    LEFT JOIN LATERAL (
      SELECT count(*) AS p_n,
             max(current_date - i.due) FILTER (WHERE i.bal > 0 AND i.due < current_date) AS p_worst,
             count(*) FILTER (WHERE i.bal > 0 AND i.due < current_date) AS p_late_n,
             coalesce(round(sum(i.bal_base) FILTER (WHERE i.bal > 0 AND i.due >= current_date), 2), 0) AS a_current,
             coalesce(round(sum(i.bal_base) FILTER (WHERE i.bal > 0 AND current_date - i.due BETWEEN 1 AND 30), 2), 0) AS a_1_30,
             coalesce(round(sum(i.bal_base) FILTER (WHERE i.bal > 0 AND current_date - i.due BETWEEN 31 AND 60), 2), 0) AS a_31_60,
             coalesce(round(sum(i.bal_base) FILTER (WHERE i.bal > 0 AND current_date - i.due BETWEEN 61 AND 90), 2), 0) AS a_61_90,
             coalesce(round(sum(i.bal_base) FILTER (WHERE i.bal > 0 AND current_date - i.due > 90), 2), 0) AS a_90,
             round(avg(greatest(0, i.paid_at::date - i.due)) FILTER (WHERE i.status = 'paid' AND i.paid_at > now() - interval '180 days'), 1) AS p_avg_late
      FROM (
        SELECT i.status, i.paid_at, coalesce(i.due_date, i.invoice_date, i.created_at::date) AS due,
               CASE WHEN i.status IN ('sent', 'partial') THEN greatest(0, i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) ELSE 0 END AS bal,
               CASE WHEN i.status IN ('sent', 'partial') THEN greatest(0, i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) * coalesce(i.exchange_rate, 1) ELSE 0 END AS bal_base
        FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.customer_id = co.customer_id AND i.status NOT IN ('draft', 'void')
          AND (i.status IN ('sent', 'partial') OR i.created_at > now() - interval '365 days')
      ) i
    ) py ON true
    LEFT JOIN LATERAL (
      SELECT count(*) AS n_n, round(avg(r.score), 1) AS n_avg,
             count(*) FILTER (WHERE r.score >= 9) AS n_prom, count(*) FILTER (WHERE r.score <= 6) AS n_det
      FROM (SELECT DISTINCT ON (r.contact_id) r.score FROM crm.nps_responses r
            WHERE r.tenant_id = p_tenant AND r.company_id = co.id AND r.created_at > now() - interval '365 days'
            ORDER BY r.contact_id, r.created_at DESC) r
    ) np ON true
    LEFT JOIN LATERAL (
      SELECT max(a.done_at) AS c_last FROM crm.activities a
      WHERE a.tenant_id = p_tenant AND a.done_at IS NOT NULL AND a.kind IN ('call', 'email', 'meeting')
        AND (a.company_id = co.id OR a.contact_id IN (SELECT c.id FROM crm.contacts c WHERE c.tenant_id = p_tenant AND c.company_id = co.id))
        AND NOT EXISTS (SELECT 1 FROM crm.nps_invites n WHERE n.activity_id = a.id)
    ) lc ON true
    LEFT JOIN LATERAL (
      SELECT count(*) AS b_n,
             count(*) FILTER (WHERE s.status IN ('trial', 'active', 'past_due', 'paused')) AS b_live,
             count(*) FILTER (WHERE s.status = 'past_due') AS b_past_due,
             count(*) FILTER (WHERE s.cancel_at_period_end AND s.status IN ('trial', 'active', 'past_due', 'paused')) AS b_cancelling,
             count(*) FILTER (WHERE s.status IN ('cancelled', 'expired') AND coalesce(s.ended_at, s.created_at) > now() - interval '180 days') AS b_ended,
             coalesce(sum(s.mrr) FILTER (WHERE s.status IN ('trial', 'active', 'past_due')), 0) AS b_mrr,
             (SELECT count(*) FROM billing.events e JOIN billing.subscriptions s2 ON s2.id = e.subscription_id
               WHERE e.tenant_id = p_tenant AND s2.customer_id = co.customer_id AND e.at > now() - interval '90 days'
                 AND (e.mrr_after < e.mrr_before OR e.movement IN ('contraction', 'churn'))) AS b_down
      FROM billing.subscriptions s WHERE s.tenant_id = p_tenant AND s.customer_id = co.customer_id
    ) sb ON true
  ),
  f AS (
    SELECT f0.*, crm.health_ratio_score(f0.s_recent, f0.s_prior) AS ss, crm.health_ratio_score(f0.u_recent, f0.u_prior) AS uu,
           current_date - coalesce(f0.c_last::date, f0.created_at::date) AS c_days,
           f0.r_tn + f0.r_cn AS r_n
    FROM f0
  ),
  sig AS (
    SELECT f.id, x.ord, x.key, x.label, x.raw::numeric AS raw, x.detail, x.facts, greatest(coalesce((w ->> x.key)::numeric, 0), 0) AS weight
    FROM f CROSS JOIN LATERAL (VALUES
      (1, 'usage', 'Orders and usage',
        CASE WHEN f.ss IS NULL AND f.uu IS NULL THEN CASE WHEN f.s_last IS NOT NULL THEN 0 END
             ELSE round((coalesce(f.ss, 0) + coalesce(f.uu, 0)) / ((f.ss IS NOT NULL)::int + (f.uu IS NOT NULL)::int)) END,
        CASE WHEN f.customer_id IS NULL THEN 'Not linked to a customer record, so orders and invoices can''t be matched'
             WHEN f.ss IS NULL AND f.uu IS NULL AND f.s_last IS NOT NULL THEN 'No orders or usage in the last 6 months. Last invoice ' || to_char(f.s_last, 'DD Mon YYYY')
             WHEN f.ss IS NULL AND f.uu IS NULL THEN 'No orders, invoices or usage yet'
             ELSE concat_ws('. ',
               CASE WHEN f.ss IS NOT NULL THEN f.s_recent_n || ' orders or invoices in the last 90 days, against ' || f.s_prior_n || ' in the 90 days before' END,
               CASE WHEN f.uu IS NOT NULL THEN 'Usage ' || CASE WHEN f.u_prior > 0 THEN round(100 * (f.u_recent - f.u_prior) / f.u_prior) || '% against the month before' ELSE 'started this month' END END) END,
        jsonb_build_object('recent_value', round(f.s_recent, 2), 'prior_value', round(f.s_prior, 2), 'recent_count', f.s_recent_n,
          'prior_count', f.s_prior_n, 'last_invoice', f.s_last, 'usage_recent', f.u_recent, 'usage_prior', f.u_prior)),
      (2, 'tickets', 'Open tickets',
        greatest(0, 100 - 15 * (f.t_open - f.t_overdue) - 30 * f.t_overdue),
        CASE WHEN f.t_open = 0 THEN 'No open tickets' || CASE WHEN f.t_recent > 0 THEN ', ' || f.t_recent || ' in the last 90 days' ELSE '' END
             ELSE f.t_open || ' open ' || CASE WHEN f.t_open = 1 THEN 'ticket' ELSE 'tickets' END
               || CASE WHEN f.t_overdue > 0 THEN ', ' || f.t_overdue || ' overdue' ELSE '' END END,
        jsonb_build_object('open', f.t_open, 'overdue', f.t_overdue, 'last_90_days', f.t_recent)),
      (3, 'ratings', 'Support ratings',
        CASE WHEN f.r_n > 0 THEN round(((f.r_tsum + f.r_csum)::numeric / f.r_n - 1) * 25) END,
        CASE WHEN f.r_n = 0 THEN 'No ticket or chat ratings in the last 6 months'
             ELSE 'Average ' || round((f.r_tsum + f.r_csum)::numeric / f.r_n, 1) || ' of 5 from ' || f.r_n || CASE WHEN f.r_n = 1 THEN ' rating' ELSE ' ratings' END END,
        jsonb_build_object('count', f.r_n, 'average', CASE WHEN f.r_n > 0 THEN round((f.r_tsum + f.r_csum)::numeric / f.r_n, 2) END)),
      (4, 'payments', 'Paying on time',
        CASE WHEN f.p_n > 0 THEN greatest(0, round(100 - greatest(coalesce(f.p_worst, 0), coalesce(f.p_avg_late, 0)) * 100.0 / 60)) END,
        CASE WHEN f.customer_id IS NULL THEN 'Not linked to a customer record, so invoices can''t be matched'
             WHEN f.p_n = 0 THEN 'No invoices in the last 12 months'
             ELSE concat_ws('. ',
               CASE WHEN f.p_late_n > 0 THEN f.p_late_n || CASE WHEN f.p_late_n = 1 THEN ' invoice' ELSE ' invoices' END || ' overdue, the oldest ' || f.p_worst || ' days late'
                    ELSE 'Nothing overdue' END,
               CASE WHEN f.p_avg_late > 0 THEN 'Paid ' || f.p_avg_late || ' days late on average in the last 6 months' END) END,
        jsonb_build_object('invoices', f.p_n, 'overdue_invoices', f.p_late_n, 'worst_days_late', f.p_worst, 'average_days_late', f.p_avg_late,
          'ageing', jsonb_build_object('current', f.a_current, 'd1_30', f.a_1_30, 'd31_60', f.a_31_60, 'd61_90', f.a_61_90, 'over_90', f.a_90))),
      (5, 'nps', 'NPS',
        CASE WHEN f.n_n > 0 THEN round(f.n_avg * 10) END,
        CASE WHEN f.n_n = 0 THEN 'No NPS answers in the last 12 months'
             ELSE 'Average ' || f.n_avg || ' of 10 from ' || f.n_n || CASE WHEN f.n_n = 1 THEN ' contact' ELSE ' contacts' END
               || ' (' || f.n_prom || ' promoters, ' || f.n_det || ' detractors)' END,
        jsonb_build_object('answers', f.n_n, 'average', f.n_avg, 'promoters', f.n_prom, 'detractors', f.n_det,
          'nps', CASE WHEN f.n_n > 0 THEN round(100.0 * (f.n_prom - f.n_det) / f.n_n) END)),
      (6, 'contact', 'Last contact',
        CASE WHEN f.c_days <= 14 THEN 100 WHEN f.c_days >= 120 THEN 0 ELSE round(100 - (f.c_days - 14) * 100.0 / 106) END,
        CASE WHEN f.c_last IS NULL THEN 'No calls, emails or meetings logged. Added ' || f.c_days || ' days ago'
             WHEN f.c_days = 0 THEN 'Last call, email or meeting today'
             ELSE 'Last call, email or meeting ' || f.c_days || CASE WHEN f.c_days = 1 THEN ' day ago' ELSE ' days ago' END END,
        jsonb_build_object('last_contact', f.c_last, 'days', f.c_days)),
      (7, 'subscription', 'Subscription',
        CASE WHEN f.b_n = 0 THEN NULL WHEN f.b_live = 0 AND f.b_ended > 0 THEN 0 WHEN f.b_live = 0 THEN NULL
             WHEN f.b_cancelling > 0 THEN 20 WHEN f.b_down > 0 THEN 50 WHEN f.b_past_due > 0 THEN 60 ELSE 100 END,
        CASE WHEN f.b_n = 0 OR (f.b_live = 0 AND f.b_ended = 0) THEN 'No current subscriptions'
             WHEN f.b_live = 0 THEN 'Subscription cancelled in the last 6 months'
             WHEN f.b_cancelling > 0 THEN 'Set to cancel at the end of the period'
             WHEN f.b_down > 0 THEN 'Downgraded, paused or cancelled a subscription in the last 90 days'
             WHEN f.b_past_due > 0 THEN 'A subscription payment is past due'
             ELSE f.b_live || CASE WHEN f.b_live = 1 THEN ' active subscription' ELSE ' active subscriptions' END || ', no downgrades in 90 days' END,
        jsonb_build_object('subscriptions', f.b_n, 'live', f.b_live, 'cancelling', f.b_cancelling, 'downgrades_90_days', f.b_down,
          'past_due', f.b_past_due, 'mrr', f.b_mrr))
    ) x(ord, key, label, raw, detail, facts)
  ),
  tot AS (SELECT sig.id, sum(sig.weight) FILTER (WHERE sig.raw IS NOT NULL) AS wsum FROM sig GROUP BY sig.id),
  pts AS (
    SELECT sig.*, CASE WHEN sig.raw IS NULL OR coalesce(tot.wsum, 0) = 0 THEN NULL ELSE sig.weight * 100.0 / tot.wsum END AS share
    FROM sig JOIN tot ON tot.id = sig.id
  ),
  q AS (
    SELECT pts.id, round(sum(pts.share * pts.raw / 100.0))::int AS sc,
      jsonb_agg(jsonb_build_object('key', pts.key, 'label', pts.label, 'score', pts.raw, 'weight', pts.weight,
        'share', round(pts.share, 1), 'points', round(pts.share * pts.raw / 100.0, 1),
        'lost', round(pts.share - pts.share * pts.raw / 100.0, 1), 'detail', pts.detail, 'facts', pts.facts) ORDER BY pts.ord) AS sg
    FROM pts GROUP BY pts.id
  )
  SELECT q.id, q.sc, crm.health_band(q.sc, v_healthy, v_critical), q.sg FROM q;
END $$;

-- ============================================================ health
CREATE OR REPLACE FUNCTION crm.health_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); v_settings crm.health_settings;
BEGIN
  SELECT * INTO v_settings FROM crm.health_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'can_write', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin'),
    'company_name', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'settings', jsonb_build_object('weights', crm.health_weights(p_tenant), 'defaults', crm.health_default_weights(),
      'healthy_from', coalesce(v_settings.healthy_from, 70), 'critical_below', coalesce(v_settings.critical_below, 40),
      'updated_at', v_settings.updated_at),
    'first_snapshot', (SELECT min(s.on_date) FROM crm.health_snapshots s WHERE s.tenant_id = p_tenant),
    'customers', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'industry', c.industry, 'owner_id', c.owner_id,
          'owner', CASE WHEN c.owner_id IS NOT NULL THEN grc.person_name(c.owner_id) END,
          'linked', c.customer_id IS NOT NULL, 'score', h.score, 'band', h.band,
          'previous', p.score, 'previous_on', p.on_date, 'change', h.score - p.score,
          'reasons', (SELECT coalesce(jsonb_agg(r.x ORDER BY (r.x ->> 'lost')::numeric DESC), '[]'::jsonb) FROM (
              SELECT e AS x FROM jsonb_array_elements(h.signals) e
              WHERE e ->> 'score' IS NOT NULL AND (e ->> 'lost')::numeric >= 3
              ORDER BY (e ->> 'lost')::numeric DESC LIMIT 2) r),
          'nps', (SELECT e -> 'facts' -> 'nps' FROM jsonb_array_elements(h.signals) e WHERE e ->> 'key' = 'nps'))
        ORDER BY CASE h.band WHEN 'critical' THEN 0 WHEN 'at_risk' THEN 1 WHEN 'healthy' THEN 2 ELSE 3 END, h.score NULLS LAST, c.name)
      FROM crm.health_scores(p_tenant) h
      JOIN crm.companies c ON c.id = h.company_id
      LEFT JOIN LATERAL (SELECT s.score, s.on_date FROM crm.health_snapshots s
          WHERE s.company_id = c.id AND s.on_date BETWEEN current_date - 37 AND current_date - 30
          ORDER BY s.on_date DESC LIMIT 1) p ON true), '[]'::jsonb),
    'nps_trend', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'opened_at', r.opened_at,
          'answers', x.n, 'nps', CASE WHEN x.n > 0 THEN round(100.0 * (x.prom - x.det) / x.n) END) ORDER BY r.opened_at)
        FROM crm.nps_rounds r CROSS JOIN LATERAL (SELECT count(*) AS n, count(*) FILTER (WHERE s.score >= 9) AS prom,
          count(*) FILTER (WHERE s.score <= 6) AS det FROM crm.nps_responses s WHERE s.round_id = r.id) x
        WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'people', grc.people(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION crm.health_detail(p_tenant uuid, p_company uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); c crm.companies; h record;
BEGIN
  SELECT * INTO c FROM crm.companies WHERE id = p_company AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
  SELECT * INTO h FROM crm.health_scores(p_tenant, p_company);
  RETURN jsonb_build_object(
    'id', c.id, 'name', c.name, 'industry', c.industry, 'owner_id', c.owner_id,
    'owner', CASE WHEN c.owner_id IS NOT NULL THEN grc.person_name(c.owner_id) END,
    'linked', c.customer_id IS NOT NULL, 'score', h.score, 'band', h.band, 'signals', h.signals,
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('on', s.on_date, 'score', s.score, 'band', s.band) ORDER BY s.on_date)
      FROM crm.health_snapshots s WHERE s.company_id = c.id AND s.on_date > current_date - 120), '[]'::jsonb),
    'nps_rounds', coalesce((SELECT jsonb_agg(jsonb_build_object('round', r.name, 'opened_at', r.opened_at, 'answers', x.n,
          'average', x.avg, 'nps', CASE WHEN x.n > 0 THEN round(100.0 * (x.prom - x.det) / x.n) END) ORDER BY r.opened_at)
      FROM crm.nps_rounds r CROSS JOIN LATERAL (SELECT count(*) AS n, round(avg(s.score), 1) AS avg,
          count(*) FILTER (WHERE s.score >= 9) AS prom, count(*) FILTER (WHERE s.score <= 6) AS det
          FROM crm.nps_responses s WHERE s.round_id = r.id AND s.company_id = c.id) x
      WHERE r.tenant_id = p_tenant AND x.n > 0), '[]'::jsonb),
    'answers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'contact', ct.name, 'score', s.score, 'category', s.category,
          'comment', s.comment, 'at', s.created_at, 'round', r.name) ORDER BY s.created_at DESC)
      FROM crm.nps_responses s JOIN crm.contacts ct ON ct.id = s.contact_id JOIN crm.nps_rounds r ON r.id = s.round_id
      WHERE s.tenant_id = p_tenant AND s.company_id = c.id), '[]'::jsonb),
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', ct.id, 'name', ct.name, 'email', ct.email, 'job_title', ct.job_title) ORDER BY ct.name)
      FROM crm.contacts ct WHERE ct.tenant_id = p_tenant AND ct.company_id = c.id), '[]'::jsonb),
    'open_tasks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'subject', a.subject, 'due_on', a.due_on,
          'owner', CASE WHEN a.owner_id IS NOT NULL THEN grc.person_name(a.owner_id) END) ORDER BY a.due_on NULLS LAST, a.created_at)
      FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.kind = 'task' AND a.done_at IS NULL
        AND (a.company_id = c.id OR a.contact_id IN (SELECT ct.id FROM crm.contacts ct WHERE ct.company_id = c.id))), '[]'::jsonb),
    'can_write', v_role <> 'viewer'
  );
END $$;

CREATE OR REPLACE FUNCTION crm.health_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); k text; v_w jsonb := '{}'::jsonb; v_n numeric; v_sum numeric := 0;
  v_healthy int := coalesce(nullif(p_data ->> 'healthy_from', '')::int, 70);
  v_critical int := coalesce(nullif(p_data ->> 'critical_below', '')::int, 40);
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change how health is scored');
  FOR k IN SELECT jsonb_object_keys(crm.health_default_weights()) LOOP
    v_n := coalesce(nullif(p_data -> 'weights' ->> k, '')::numeric, (crm.health_default_weights() ->> k)::numeric);
    IF v_n < 0 OR v_n > 100 OR v_n <> trunc(v_n) THEN RAISE EXCEPTION 'Enter each weight as a whole number from 0 to 100'; END IF;
    v_w := v_w || jsonb_build_object(k, v_n::int);
    v_sum := v_sum + v_n;
  END LOOP;
  IF v_sum = 0 THEN RAISE EXCEPTION 'Give at least one signal a weight'; END IF;
  IF v_healthy < 1 OR v_healthy > 100 OR v_critical < 0 OR v_critical >= v_healthy THEN
    RAISE EXCEPTION 'Healthy must start above critical, and both between 0 and 100';
  END IF;
  INSERT INTO crm.health_settings (tenant_id, weights, healthy_from, critical_below, updated_by, updated_at)
    VALUES (p_tenant, v_w, v_healthy, v_critical, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET weights = EXCLUDED.weights, healthy_from = EXCLUDED.healthy_from,
    critical_below = EXCLUDED.critical_below, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN jsonb_build_object('weights', v_w, 'healthy_from', v_healthy, 'critical_below', v_critical);
END $$;

-- Daily snapshot of every company's score (cron). Keeps 13 months.
CREATE OR REPLACE FUNCTION crm.health_daily()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t uuid; v_n int := 0; v_rows int;
BEGIN
  FOR t IN SELECT DISTINCT c.tenant_id FROM crm.companies c LOOP
    BEGIN
      INSERT INTO crm.health_snapshots (tenant_id, company_id, on_date, score, band, signals)
        SELECT t, h.company_id, current_date, h.score, h.band, h.signals FROM crm.health_scores(t) h
      ON CONFLICT (company_id, on_date) DO UPDATE SET score = EXCLUDED.score, band = EXCLUDED.band, signals = EXCLUDED.signals;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_n := v_n + v_rows;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'crm.health_daily: tenant % skipped: %', t, SQLERRM;
    END;
  END LOOP;
  DELETE FROM crm.health_snapshots WHERE on_date < current_date - 400;
  -- Rounds past their close date stop taking answers
  UPDATE crm.nps_rounds SET status = 'closed', closed_at = now() WHERE status = 'open' AND closes_on < current_date;
  RETURN v_n;
END $$;

-- ============================================================ NPS
CREATE OR REPLACE FUNCTION crm.nps_round_json(r crm.nps_rounds)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(r) - 'tenant_id' || jsonb_build_object(
    'invited', (SELECT count(*) FROM crm.nps_invites i WHERE i.round_id = r.id),
    'sent', (SELECT count(*) FROM crm.nps_invites i WHERE i.round_id = r.id AND i.sent_at IS NOT NULL),
    'answers', x.n, 'promoters', x.prom, 'passives', x.pas, 'detractors', x.det, 'average', x.avg,
    'nps', CASE WHEN x.n > 0 THEN round(100.0 * (x.prom - x.det) / x.n) END,
    'created_by_name', CASE WHEN r.created_by IS NOT NULL THEN grc.person_name(r.created_by) END)
  FROM (SELECT count(*) AS n, count(*) FILTER (WHERE s.category = 'promoter') AS prom, count(*) FILTER (WHERE s.category = 'passive') AS pas,
          count(*) FILTER (WHERE s.category = 'detractor') AS det, round(avg(s.score), 1) AS avg
        FROM crm.nps_responses s WHERE s.round_id = r.id) x;
$$;

CREATE OR REPLACE FUNCTION crm.nps_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'can_write', v_role <> 'viewer', 'can_manage', v_role IN ('owner', 'admin'),
    'company_name', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'rounds', coalesce((SELECT jsonb_agg(crm.nps_round_json(r) ORDER BY r.opened_at DESC) FROM crm.nps_rounds r WHERE r.tenant_id = p_tenant), '[]'::jsonb),
    'audience', jsonb_build_object(
      'all', (SELECT count(*) FROM crm.contacts ct WHERE ct.tenant_id = p_tenant AND ct.company_id IS NOT NULL AND nullif(btrim(ct.email), '') IS NOT NULL),
      'customers', (SELECT count(*) FROM crm.contacts ct JOIN crm.companies c ON c.id = ct.company_id
        WHERE ct.tenant_id = p_tenant AND c.customer_id IS NOT NULL AND nullif(btrim(ct.email), '') IS NOT NULL)),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name,
        'contacts', (SELECT count(*) FROM crm.contacts ct WHERE ct.company_id = c.id AND nullif(btrim(ct.email), '') IS NOT NULL)) ORDER BY c.name)
      FROM crm.companies c WHERE c.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION crm.nps_round_detail(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); r crm.nps_rounds;
BEGIN
  SELECT * INTO r FROM crm.nps_rounds WHERE id = p_id AND tenant_id = p_tenant;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Survey round not found'; END IF;
  RETURN crm.nps_round_json(r) || jsonb_build_object(
    'invites', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'contact_id', i.contact_id, 'contact', ct.name, 'email', i.email,
        'company_id', i.company_id, 'company', c.name, 'sent_at', i.sent_at, 'responded_at', i.responded_at,
        'token', CASE WHEN v_role <> 'viewer' AND i.responded_at IS NULL THEN i.token END) ORDER BY c.name NULLS LAST, ct.name)
      FROM crm.nps_invites i JOIN crm.contacts ct ON ct.id = i.contact_id LEFT JOIN crm.companies c ON c.id = i.company_id
      WHERE i.round_id = r.id), '[]'::jsonb),
    'responses', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'contact', ct.name, 'company_id', s.company_id, 'company', c.name,
        'score', s.score, 'category', s.category, 'comment', s.comment, 'at', s.created_at) ORDER BY s.created_at DESC)
      FROM crm.nps_responses s JOIN crm.contacts ct ON ct.id = s.contact_id LEFT JOIN crm.companies c ON c.id = s.company_id
      WHERE s.round_id = r.id), '[]'::jsonb),
    'can_write', v_role <> 'viewer', 'can_manage', v_role IN ('owner', 'admin'));
END $$;

CREATE OR REPLACE FUNCTION crm.nps_round_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant);
  v_id uuid := nullif(p_data ->> 'id', '')::uuid;
  v_name text := left(nullif(btrim(p_data ->> 'name'), ''), 160);
  v_question text := coalesce(left(nullif(btrim(p_data ->> 'question'), ''), 300),
    'How likely are you to recommend us to a friend or colleague?');
  v_closes date := nullif(p_data ->> 'closes_on', '')::date;
  v_audience text := coalesce(nullif(p_data ->> 'audience', ''), 'customers');
  v_skip int := coalesce(nullif(p_data ->> 'skip_recent_days', '')::int, 0);
  v_companies uuid[] := coalesce((SELECT array_agg(x::uuid) FROM jsonb_array_elements_text(coalesce(p_data -> 'company_ids', '[]'::jsonb)) x), '{}');
  r crm.nps_rounds; v_n int;
BEGIN
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Viewers can''t send NPS surveys');
  IF v_name IS NULL THEN RAISE EXCEPTION 'Name the survey round'; END IF;
  IF v_closes IS NOT NULL AND v_closes < current_date THEN RAISE EXCEPTION 'The close date is in the past'; END IF;
  IF v_id IS NOT NULL THEN
    UPDATE crm.nps_rounds SET name = v_name, question = v_question, closes_on = v_closes
      WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Survey round not found'; END IF;
    RETURN jsonb_build_object('id', r.id, 'invited', 0);
  END IF;
  IF v_audience NOT IN ('all', 'customers', 'companies') THEN RAISE EXCEPTION 'Choose who to ask'; END IF;
  IF v_audience = 'companies' AND cardinality(v_companies) = 0 THEN RAISE EXCEPTION 'Choose at least one company'; END IF;
  IF v_skip < 0 OR v_skip > 730 THEN RAISE EXCEPTION 'Enter up to 730 days for recent answers'; END IF;

  INSERT INTO crm.nps_rounds (tenant_id, name, question, audience, closes_on)
    VALUES (p_tenant, v_name, v_question, v_audience, v_closes) RETURNING * INTO r;
  INSERT INTO crm.nps_invites (tenant_id, round_id, contact_id, company_id, email, token)
    SELECT p_tenant, r.id, ct.id, ct.company_id, lower(btrim(ct.email)),
      replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
    FROM crm.contacts ct JOIN crm.companies c ON c.id = ct.company_id AND c.tenant_id = p_tenant
    WHERE ct.tenant_id = p_tenant AND nullif(btrim(ct.email), '') IS NOT NULL
      AND (v_audience = 'all' OR (v_audience = 'customers' AND c.customer_id IS NOT NULL) OR (v_audience = 'companies' AND c.id = ANY (v_companies)))
      AND (v_skip = 0 OR NOT EXISTS (SELECT 1 FROM crm.nps_responses s WHERE s.contact_id = ct.id AND s.created_at > now() - make_interval(days => v_skip)));
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN RAISE EXCEPTION 'No contacts with an email address match. Add emails to contacts first.'; END IF;
  RETURN jsonb_build_object('id', r.id, 'invited', v_n);
END $$;

-- p_sent: [{"id": invite id, "activity_id": the CRM email activity or null}]
CREATE OR REPLACE FUNCTION crm.nps_invites_sent(p_tenant uuid, p_round uuid, p_sent jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); v_n int;
BEGIN
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Viewers can''t send NPS surveys');
  IF jsonb_typeof(p_sent) <> 'array' THEN RAISE EXCEPTION 'Nothing to mark as sent'; END IF;
  UPDATE crm.nps_invites i SET sent_at = now(),
      activity_id = coalesce((SELECT a.id FROM crm.activities a WHERE a.id = nullif(x ->> 'activity_id', '')::uuid AND a.tenant_id = p_tenant), i.activity_id)
    FROM jsonb_array_elements(p_sent) x
    WHERE i.id = nullif(x ->> 'id', '')::uuid AND i.round_id = p_round AND i.tenant_id = p_tenant;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END $$;

CREATE OR REPLACE FUNCTION crm.nps_round_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Viewers can''t change survey rounds');
  IF p_status NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Choose open or closed'; END IF;
  UPDATE crm.nps_rounds SET status = p_status, closed_at = CASE WHEN p_status = 'closed' THEN now() END,
      closes_on = CASE WHEN p_status = 'open' AND closes_on < current_date THEN NULL ELSE closes_on END
    WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Survey round not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION crm.nps_round_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant);
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can delete survey rounds');
  DELETE FROM crm.nps_rounds WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Survey round not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION crm.nps_response_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := crm.health_role(p_tenant); v_invite uuid;
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can delete answers');
  DELETE FROM crm.nps_responses WHERE id = p_id AND tenant_id = p_tenant RETURNING invite_id INTO v_invite;
  IF v_invite IS NULL THEN RAISE EXCEPTION 'Answer not found'; END IF;
  -- The link stays used, so the same person can't answer this round again
END $$;

-- ============================================================ public answer page
CREATE OR REPLACE FUNCTION public.nps_survey(p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE i crm.nps_invites; r crm.nps_rounds; v_name text;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO i FROM crm.nps_invites WHERE token = p_token;
  IF i.id IS NULL THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO r FROM crm.nps_rounds WHERE id = i.round_id;
  SELECT split_part(btrim(ct.name), ' ', 1) INTO v_name FROM crm.contacts ct WHERE ct.id = i.contact_id;
  RETURN json_build_object('company', (SELECT t.name FROM public.tenants t WHERE t.id = i.tenant_id),
    'question', r.question, 'first_name', v_name,
    'open', r.status = 'open' AND (r.closes_on IS NULL OR r.closes_on >= current_date),
    'answered', i.responded_at IS NOT NULL);
END $$;

CREATE OR REPLACE FUNCTION public.nps_submit(p_token text, p_score integer, p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i crm.nps_invites; r crm.nps_rounds;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  SELECT * INTO i FROM crm.nps_invites WHERE token = p_token FOR UPDATE;
  IF i.id IS NULL THEN RAISE EXCEPTION 'This link isn''t valid'; END IF;
  IF i.responded_at IS NOT NULL OR EXISTS (SELECT 1 FROM crm.nps_responses s WHERE s.round_id = i.round_id AND s.contact_id = i.contact_id) THEN
    RAISE EXCEPTION 'You have already answered. Thank you.';
  END IF;
  SELECT * INTO r FROM crm.nps_rounds WHERE id = i.round_id;
  IF r.status <> 'open' OR (r.closes_on IS NOT NULL AND r.closes_on < current_date) THEN RAISE EXCEPTION 'This survey has closed'; END IF;
  IF p_score IS NULL OR p_score < 0 OR p_score > 10 THEN RAISE EXCEPTION 'Choose a score from 0 to 10'; END IF;
  IF length(coalesce(p_comment, '')) > 2000 THEN RAISE EXCEPTION 'Keep the comment under 2,000 characters'; END IF;
  INSERT INTO crm.nps_responses (tenant_id, round_id, invite_id, contact_id, company_id, score, comment)
    VALUES (i.tenant_id, i.round_id, i.id, i.contact_id, coalesce(i.company_id, (SELECT ct.company_id FROM crm.contacts ct WHERE ct.id = i.contact_id)),
      p_score, nullif(btrim(p_comment), ''));
  UPDATE crm.nps_invites SET responded_at = now() WHERE id = i.id;
END $$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION crm.health_role(uuid), crm.health_default_weights(), crm.health_weights(uuid),
  crm.health_ratio_score(numeric, numeric), crm.health_band(numeric, integer, integer), crm.health_scores(uuid, uuid),
  crm.health_daily(), crm.nps_round_json(crm.nps_rounds)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION crm.health_overview(uuid), crm.health_detail(uuid, uuid), crm.health_save_settings(uuid, jsonb),
  crm.nps_overview(uuid), crm.nps_round_detail(uuid, uuid), crm.nps_round_save(uuid, jsonb), crm.nps_invites_sent(uuid, uuid, jsonb),
  crm.nps_round_status(uuid, uuid, text), crm.nps_round_delete(uuid, uuid), crm.nps_response_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION crm.health_overview(uuid), crm.health_detail(uuid, uuid), crm.health_save_settings(uuid, jsonb),
  crm.nps_overview(uuid), crm.nps_round_detail(uuid, uuid), crm.nps_round_save(uuid, jsonb), crm.nps_invites_sent(uuid, uuid, jsonb),
  crm.nps_round_status(uuid, uuid, text), crm.nps_round_delete(uuid, uuid), crm.nps_response_delete(uuid, uuid)
  TO authenticated;
REVOKE ALL ON FUNCTION public.nps_survey(text), public.nps_submit(text, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nps_survey(text), public.nps_submit(text, integer, text) TO anon, authenticated;

-- ============================================================ daily snapshot
SELECT cron.unschedule('crm-health-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'crm-health-daily');
SELECT cron.schedule('crm-health-daily', '10 5 * * *', 'SELECT crm.health_daily()');
-- First snapshot today, so the 30-day trend starts now
SELECT crm.health_daily();
