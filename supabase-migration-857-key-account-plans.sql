-- 857: Key account plans (CRM). One plan per key customer for a period (usually a year).
-- A plan links to existing records and never copies them:
-- * the company (crm.companies), stakeholders (crm.contacts), opportunities (crm.deals, created by the usual
--   POST /api/crm/deals), action plan items (crm.activities tasks, created by the usual POST /api/crm/activities)
-- * revenue actual comes live from accounting.invoices (sent, part paid or paid) for the company's linked customers,
--   the same rule crm.billing uses on the company page.
-- Quarterly reviews set the plan's RAG and the next review date. A daily job rings the bell for the plan owner
-- when a review is due within 7 days or late (same crm.notifications dedupe pattern as migrations 800 and 812).
-- Writers: any team member who can edit CRM (accounting.require_member, so Access rules apply as crm.*).
-- Deleting a whole plan: its owner, whoever created it, or an owner/admin.

-- ============================================================ tables
CREATE TABLE IF NOT EXISTS crm.account_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  owner_id UUID,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  tier TEXT NOT NULL DEFAULT 'key' CHECK (tier IN ('strategic', 'key', 'growth')),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('draft', 'active', 'closed')),
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  rag TEXT CHECK (rag IN ('green', 'amber', 'red')),
  relationship_summary TEXT,
  business_goals TEXT,
  revenue_target NUMERIC(18, 2) CHECK (revenue_target >= 0),
  wallet_estimate NUMERIC(18, 2) CHECK (wallet_estimate >= 0),
  share_target NUMERIC(5, 2) CHECK (share_target >= 0 AND share_target <= 100),
  cross_sell TEXT[] NOT NULL DEFAULT '{}',
  review_every_months INT NOT NULL DEFAULT 3 CHECK (review_every_months BETWEEN 1 AND 12),
  next_review_on DATE,
  last_reviewed_on DATE,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end > period_start)
);
CREATE INDEX IF NOT EXISTS crm_account_plans_tenant ON crm.account_plans (tenant_id, status, next_review_on);
CREATE INDEX IF NOT EXISTS crm_account_plans_company ON crm.account_plans (company_id);

CREATE TABLE IF NOT EXISTS crm.account_plan_objectives (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  measure TEXT,
  target NUMERIC(18, 2),
  actual NUMERIC(18, 2),
  unit TEXT,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'on_track' CHECK (status IN ('on_track', 'at_risk', 'achieved', 'missed')),
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crm_account_plan_objectives_plan ON crm.account_plan_objectives (plan_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_objectives_tenant ON crm.account_plan_objectives (tenant_id);

CREATE TABLE IF NOT EXISTS crm.account_plan_stakeholders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  role TEXT NOT NULL DEFAULT 'influencer' CHECK (role IN ('decision_maker', 'influencer', 'champion', 'blocker', 'user')),
  attitude TEXT NOT NULL DEFAULT 'neutral' CHECK (attitude IN ('supporter', 'neutral', 'detractor')),
  strength INT NOT NULL DEFAULT 3 CHECK (strength BETWEEN 1 AND 5),
  our_owner_id UUID,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (plan_id, contact_id)
);
CREATE INDEX IF NOT EXISTS crm_account_plan_stakeholders_contact ON crm.account_plan_stakeholders (contact_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_stakeholders_tenant ON crm.account_plan_stakeholders (tenant_id);

CREATE TABLE IF NOT EXISTS crm.account_plan_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  product TEXT,
  estimated_value NUMERIC(18, 2) CHECK (estimated_value >= 0),
  expected_on DATE,
  dropped BOOLEAN NOT NULL DEFAULT false,
  deal_id UUID REFERENCES crm.deals(id) ON DELETE SET NULL,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crm_account_plan_opps_plan ON crm.account_plan_opportunities (plan_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_opps_deal ON crm.account_plan_opportunities (deal_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_opps_tenant ON crm.account_plan_opportunities (tenant_id);
CREATE UNIQUE INDEX IF NOT EXISTS crm_account_plan_opps_one_deal ON crm.account_plan_opportunities (plan_id, deal_id) WHERE deal_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS crm.account_plan_risks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  likelihood TEXT NOT NULL DEFAULT 'medium' CHECK (likelihood IN ('low', 'medium', 'high')),
  impact TEXT NOT NULL DEFAULT 'medium' CHECK (impact IN ('low', 'medium', 'high')),
  mitigation TEXT,
  owner_id UUID,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crm_account_plan_risks_plan ON crm.account_plan_risks (plan_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_risks_tenant ON crm.account_plan_risks (tenant_id);

-- Action plan: a link to a CRM task (crm.activities). The task itself lives in Activities.
CREATE TABLE IF NOT EXISTS crm.account_plan_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  activity_id UUID NOT NULL REFERENCES crm.activities(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (plan_id, activity_id)
);
CREATE INDEX IF NOT EXISTS crm_account_plan_actions_activity ON crm.account_plan_actions (activity_id);
CREATE INDEX IF NOT EXISTS crm_account_plan_actions_tenant ON crm.account_plan_actions (tenant_id);

CREATE TABLE IF NOT EXISTS crm.account_plan_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES crm.account_plans(id) ON DELETE CASCADE,
  review_on DATE NOT NULL,
  rag TEXT NOT NULL CHECK (rag IN ('green', 'amber', 'red')),
  notes TEXT,
  next_steps TEXT,
  next_review_on DATE,
  revenue_at_review NUMERIC(18, 2),
  reviewed_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS crm_account_plan_reviews_plan ON crm.account_plan_reviews (plan_id, review_on DESC);
CREATE INDEX IF NOT EXISTS crm_account_plan_reviews_tenant ON crm.account_plan_reviews (tenant_id);

ALTER TABLE crm.account_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_objectives ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_stakeholders ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_risks ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.account_plan_reviews ENABLE ROW LEVEL SECURITY;
-- Everything goes through the functions below
REVOKE ALL ON crm.account_plans, crm.account_plan_objectives, crm.account_plan_stakeholders, crm.account_plan_opportunities,
  crm.account_plan_risks, crm.account_plan_actions, crm.account_plan_reviews FROM anon, authenticated;

-- ============================================================ helpers
-- Readers: any team member, unless an Access rule denies CRM viewing
CREATE OR REPLACE FUNCTION crm.account_plan_reader(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF access.gate(p_tenant, 'crm.view') = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, 'crm.view') USING ERRCODE = '42501';
  END IF;
END $$;

-- Same rule as accounting.require_member: not a viewer (or an Access allow lifts a viewer), and no Access deny
CREATE OR REPLACE FUNCTION crm.account_plan_can_write(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'crm.edit') <> 'deny'
    AND (EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer')
      OR access.gate(p_tenant, 'crm.edit') = 'allow');
$$;

-- Invoiced revenue (base currency) for a CRM company in a date range: the company's own customer and its contacts' customers
CREATE OR REPLACE FUNCTION crm.account_plan_revenue(p_tenant UUID, p_company UUID, p_from DATE, p_to DATE)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH customers AS (
    SELECT customer_id FROM crm.companies WHERE tenant_id = p_tenant AND id = p_company AND customer_id IS NOT NULL
    UNION
    SELECT customer_id FROM crm.contacts WHERE tenant_id = p_tenant AND company_id = p_company AND customer_id IS NOT NULL
  )
  SELECT coalesce(sum(i.base_amount), 0)::numeric
  FROM accounting.invoices i
  WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid')
    AND i.customer_id IN (SELECT customer_id FROM customers)
    AND i.invoice_date >= p_from AND i.invoice_date <= p_to;
$$;

CREATE OR REPLACE FUNCTION crm.account_plan_review_state(p crm.account_plans)
RETURNS TEXT LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT CASE WHEN p.status <> 'active' OR p.next_review_on IS NULL THEN 'none'
    WHEN p.next_review_on < current_date THEN 'late'
    WHEN p.next_review_on <= current_date + 7 THEN 'due'
    ELSE 'ok' END;
$$;

CREATE OR REPLACE FUNCTION crm.account_plan_bell(p_tenant UUID, p_user UUID, p_title TEXT, p_body TEXT, p_plan UUID, p_key TEXT)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, p_user, left(p_title, 200), left(p_body, 1000), '/saas/crm/account-plans?plan=' || p_plan, p_key
  WHERE p_user IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

CREATE OR REPLACE FUNCTION crm.account_plan_member(p_tenant UUID, p_user UUID, p_what TEXT)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN
    RAISE EXCEPTION 'Choose a team member as the %', p_what;
  END IF;
END $$;

-- ============================================================ list
CREATE OR REPLACE FUNCTION crm.account_plans_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM crm.account_plan_reader(p_tenant);
  RETURN jsonb_build_object(
    'can_write', crm.account_plan_can_write(p_tenant),
    'me', auth.uid(),
    'plans', coalesce((SELECT jsonb_agg(x ORDER BY x->>'status' = 'closed', x->>'next_review_on' NULLS LAST, x->>'company') FROM (
      SELECT jsonb_build_object('id', p.id, 'title', p.title, 'company_id', p.company_id, 'company', c.name,
        'owner_id', p.owner_id, 'owner', CASE WHEN p.owner_id IS NULL THEN NULL ELSE grc.person_name(p.owner_id) END,
        'tier', p.tier, 'status', p.status, 'rag', p.rag, 'period_start', p.period_start, 'period_end', p.period_end,
        'revenue_target', p.revenue_target,
        'revenue_actual', crm.account_plan_revenue(p_tenant, p.company_id, p.period_start, p.period_end),
        'next_review_on', p.next_review_on, 'last_reviewed_on', p.last_reviewed_on, 'review_state', crm.account_plan_review_state(p),
        'stakeholders', (SELECT count(*) FROM crm.account_plan_stakeholders s WHERE s.plan_id = p.id),
        'open_risks', (SELECT count(*) FROM crm.account_plan_risks r WHERE r.plan_id = p.id AND r.status = 'open'),
        'open_pipeline', (SELECT coalesce(sum(d.value), 0) FROM crm.deals d JOIN crm.stages st ON st.id = d.stage_id
          WHERE d.tenant_id = p_tenant AND d.company_id = p.company_id AND st.kind = 'open')) AS x
      FROM crm.account_plans p JOIN crm.companies c ON c.id = p.company_id
      WHERE p.tenant_id = p_tenant) q), '[]'::jsonb),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'owner_id', c.owner_id,
        'linked_to_accounts', c.customer_id IS NOT NULL) ORDER BY c.name)
      FROM (SELECT * FROM crm.companies WHERE tenant_id = p_tenant ORDER BY name LIMIT 3000) c), '[]'::jsonb),
    'people', grc.people(p_tenant)::jsonb
  );
END $$;

-- ============================================================ detail
CREATE OR REPLACE FUNCTION crm.account_plan_detail(p_tenant UUID, p_plan UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p crm.account_plans; v_actual NUMERIC; v_quarters JSONB;
BEGIN
  PERFORM crm.account_plan_reader(p_tenant);
  SELECT * INTO p FROM crm.account_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account plan not found'; END IF;
  v_actual := crm.account_plan_revenue(p_tenant, p.company_id, p.period_start, p.period_end);
  -- Revenue by quarter of the plan period
  SELECT coalesce(jsonb_agg(jsonb_build_object('from', q.qs, 'to', least(q.qe, p.period_end),
      'actual', crm.account_plan_revenue(p_tenant, p.company_id, q.qs, least(q.qe, p.period_end))) ORDER BY q.qs), '[]'::jsonb)
    INTO v_quarters
  FROM (SELECT g::date AS qs, (g + interval '3 months' - interval '1 day')::date AS qe
        FROM generate_series(p.period_start::timestamp, p.period_end::timestamp, interval '3 months') g LIMIT 16) q;

  RETURN jsonb_build_object(
    'can_write', crm.account_plan_can_write(p_tenant),
    'can_delete', crm.account_plan_can_write(p_tenant) AND (p.owner_id IS NOT DISTINCT FROM auth.uid() OR p.created_by IS NOT DISTINCT FROM auth.uid()
      OR EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))),
    'plan', to_jsonb(p) || jsonb_build_object('owner', CASE WHEN p.owner_id IS NULL THEN NULL ELSE grc.person_name(p.owner_id) END,
      'review_state', crm.account_plan_review_state(p)),
    'company', (SELECT jsonb_build_object('id', c.id, 'name', c.name, 'industry', c.industry, 'website', c.website, 'phone', c.phone,
        'linked_to_accounts', c.customer_id IS NOT NULL) FROM crm.companies c WHERE c.id = p.company_id),
    'revenue', jsonb_build_object('actual', v_actual, 'target', p.revenue_target, 'wallet', p.wallet_estimate,
      'share', CASE WHEN coalesce(p.wallet_estimate, 0) > 0 THEN round(100 * v_actual / p.wallet_estimate, 1) END,
      'share_target', p.share_target,
      'last_year', crm.account_plan_revenue(p_tenant, p.company_id, (p.period_start - interval '1 year')::date, (p.period_end - interval '1 year')::date),
      'quarters', v_quarters),
    'objectives', coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.position, o.created_at)
      FROM crm.account_plan_objectives o WHERE o.plan_id = p.id), '[]'::jsonb),
    'stakeholders', coalesce((SELECT jsonb_agg(to_jsonb(s) || jsonb_build_object('name', ct.name, 'job_title', ct.job_title, 'email', ct.email,
        'phone', ct.phone, 'our_owner', CASE WHEN s.our_owner_id IS NULL THEN NULL ELSE grc.person_name(s.our_owner_id) END)
        ORDER BY array_position(ARRAY['decision_maker', 'champion', 'influencer', 'blocker', 'user'], s.role), ct.name)
      FROM crm.account_plan_stakeholders s JOIN crm.contacts ct ON ct.id = s.contact_id WHERE s.plan_id = p.id), '[]'::jsonb),
    'opportunities', coalesce((SELECT jsonb_agg(to_jsonb(o) || jsonb_build_object('deal_title', d.title, 'deal_value', d.value,
        'deal_stage', st.name, 'deal_kind', st.kind,
        'state', CASE WHEN o.dropped THEN 'dropped' WHEN d.id IS NULL THEN 'idea' ELSE coalesce(st.kind, 'open') END) ORDER BY o.created_at)
      FROM crm.account_plan_opportunities o LEFT JOIN crm.deals d ON d.id = o.deal_id LEFT JOIN crm.stages st ON st.id = d.stage_id
      WHERE o.plan_id = p.id), '[]'::jsonb),
    -- The company's deals, live from the pipeline
    'deals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'value', d.value, 'stage', st.name, 'kind', st.kind,
        'expected_close', d.expected_close, 'owner_id', d.owner_id,
        'in_plan', EXISTS (SELECT 1 FROM crm.account_plan_opportunities o WHERE o.plan_id = p.id AND o.deal_id = d.id))
        ORDER BY st.kind = 'open' DESC, d.created_at DESC)
      FROM (SELECT * FROM crm.deals WHERE tenant_id = p_tenant AND company_id = p.company_id ORDER BY created_at DESC LIMIT 200) d
      LEFT JOIN crm.stages st ON st.id = d.stage_id), '[]'::jsonb),
    'risks', coalesce((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('owner', CASE WHEN r.owner_id IS NULL THEN NULL ELSE grc.person_name(r.owner_id) END)
        ORDER BY r.status, array_position(ARRAY['high', 'medium', 'low'], r.impact), r.created_at)
      FROM crm.account_plan_risks r WHERE r.plan_id = p.id), '[]'::jsonb),
    'actions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'activity_id', t.id, 'kind', t.kind, 'subject', t.subject, 'due_on', t.due_on,
        'done_at', t.done_at, 'owner_id', t.owner_id, 'owner', CASE WHEN t.owner_id IS NULL THEN NULL ELSE grc.person_name(t.owner_id) END,
        'contact_id', t.contact_id, 'deal_id', t.deal_id) ORDER BY t.done_at IS NOT NULL, t.due_on NULLS LAST)
      FROM crm.account_plan_actions a JOIN crm.activities t ON t.id = a.activity_id WHERE a.plan_id = p.id), '[]'::jsonb),
    'reviews', coalesce((SELECT jsonb_agg(to_jsonb(v) || jsonb_build_object('reviewed_by_name', CASE WHEN v.reviewed_by IS NULL THEN NULL ELSE grc.person_name(v.reviewed_by) END)
        ORDER BY v.review_on DESC, v.created_at DESC)
      FROM crm.account_plan_reviews v WHERE v.plan_id = p.id), '[]'::jsonb),
    -- Contacts to pick stakeholders from: the company's people first
    'contacts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', ct.id, 'name', ct.name, 'job_title', ct.job_title, 'in_company', ct.company_id = p.company_id)
        ORDER BY ct.company_id = p.company_id DESC, ct.name)
      FROM (SELECT * FROM crm.contacts WHERE tenant_id = p_tenant ORDER BY (company_id = p.company_id) DESC, name LIMIT 2000) ct), '[]'::jsonb),
    'people', grc.people(p_tenant)::jsonb
  );
END $$;

-- ============================================================ save the plan
CREATE OR REPLACE FUNCTION crm.save_account_plan(p_tenant UUID, p_plan UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v crm.account_plans; n crm.account_plans; v_id UUID; v_cross TEXT[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_plan IS NOT NULL THEN
    SELECT * INTO v FROM crm.account_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Account plan not found'; END IF;
    n := v;
  END IF;
  IF p_plan IS NULL OR p_data ? 'company_id' THEN n.company_id := nullif(p_data->>'company_id', '')::uuid; END IF;
  IF n.company_id IS NULL THEN RAISE EXCEPTION 'Choose the company this plan is for'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.companies WHERE id = n.company_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Company not found'; END IF;
  IF p_plan IS NULL OR p_data ? 'owner_id' THEN n.owner_id := coalesce(nullif(p_data->>'owner_id', '')::uuid, CASE WHEN p_plan IS NULL THEN auth.uid() END); END IF;
  PERFORM crm.account_plan_member(p_tenant, n.owner_id, 'plan owner');
  IF p_plan IS NULL OR p_data ? 'title' THEN n.title := left(nullif(btrim(p_data->>'title'), ''), 200); END IF;
  IF p_plan IS NULL OR p_data ? 'tier' THEN n.tier := coalesce(nullif(p_data->>'tier', ''), 'key'); END IF;
  IF n.tier NOT IN ('strategic', 'key', 'growth') THEN RAISE EXCEPTION 'Choose strategic, key or growth'; END IF;
  IF p_plan IS NULL OR p_data ? 'status' THEN n.status := coalesce(nullif(p_data->>'status', ''), 'active'); END IF;
  IF n.status NOT IN ('draft', 'active', 'closed') THEN RAISE EXCEPTION 'Choose draft, active or closed'; END IF;
  IF p_plan IS NULL OR p_data ? 'period_start' THEN n.period_start := coalesce(nullif(p_data->>'period_start', '')::date, date_trunc('year', current_date)::date); END IF;
  IF p_plan IS NULL OR p_data ? 'period_end' THEN n.period_end := coalesce(nullif(p_data->>'period_end', '')::date, (n.period_start + interval '1 year' - interval '1 day')::date); END IF;
  IF n.period_end <= n.period_start THEN RAISE EXCEPTION 'The plan has to end after it starts'; END IF;
  IF n.period_end > n.period_start + interval '3 years' THEN RAISE EXCEPTION 'Keep a plan to three years or less'; END IF;
  IF p_data ? 'rag' THEN n.rag := nullif(p_data->>'rag', ''); END IF;
  IF n.rag IS NOT NULL AND n.rag NOT IN ('green', 'amber', 'red') THEN RAISE EXCEPTION 'Choose green, amber or red'; END IF;
  IF p_data ? 'relationship_summary' THEN n.relationship_summary := left(nullif(btrim(p_data->>'relationship_summary'), ''), 5000); END IF;
  IF p_data ? 'business_goals' THEN n.business_goals := left(nullif(btrim(p_data->>'business_goals'), ''), 5000); END IF;
  IF p_data ? 'revenue_target' THEN n.revenue_target := nullif(p_data->>'revenue_target', '')::numeric; END IF;
  IF p_data ? 'wallet_estimate' THEN n.wallet_estimate := nullif(p_data->>'wallet_estimate', '')::numeric; END IF;
  IF p_data ? 'share_target' THEN n.share_target := nullif(p_data->>'share_target', '')::numeric; END IF;
  IF n.revenue_target < 0 OR n.wallet_estimate < 0 THEN RAISE EXCEPTION 'Amounts can''t be negative'; END IF;
  IF n.share_target < 0 OR n.share_target > 100 THEN RAISE EXCEPTION 'Share of wallet is a percentage from 0 to 100'; END IF;
  IF p_data ? 'cross_sell' THEN
    SELECT coalesce(array_agg(DISTINCT left(btrim(x), 100)) FILTER (WHERE btrim(x) <> ''), '{}') INTO v_cross
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'cross_sell') = 'array' THEN p_data->'cross_sell' ELSE '[]'::jsonb END) x;
    IF cardinality(v_cross) > 30 THEN RAISE EXCEPTION 'List up to 30 products to cross-sell'; END IF;
    n.cross_sell := v_cross;
  END IF;
  n.cross_sell := coalesce(n.cross_sell, '{}');
  IF p_plan IS NULL OR p_data ? 'review_every_months' THEN n.review_every_months := coalesce(nullif(p_data->>'review_every_months', '')::int, 3); END IF;
  IF n.review_every_months NOT BETWEEN 1 AND 12 THEN RAISE EXCEPTION 'Review every 1 to 12 months'; END IF;
  IF p_data ? 'next_review_on' THEN n.next_review_on := nullif(p_data->>'next_review_on', '')::date; END IF;
  IF p_plan IS NULL AND n.next_review_on IS NULL THEN
    n.next_review_on := (greatest(n.period_start, current_date) + make_interval(months => n.review_every_months))::date;
  END IF;
  IF n.title IS NULL THEN
    n.title := left((SELECT name FROM crm.companies WHERE id = n.company_id) || ' account plan ' || to_char(n.period_start, 'YYYY'), 200);
  END IF;
  IF n.status <> 'closed' AND EXISTS (SELECT 1 FROM crm.account_plans o WHERE o.tenant_id = p_tenant AND o.company_id = n.company_id
      AND o.status <> 'closed' AND o.id IS DISTINCT FROM p_plan AND o.period_start <= n.period_end AND o.period_end >= n.period_start) THEN
    RAISE EXCEPTION 'This company already has an open plan for these dates. Close it or change the dates.';
  END IF;

  IF p_plan IS NULL THEN
    INSERT INTO crm.account_plans (tenant_id, company_id, owner_id, title, tier, status, period_start, period_end, rag, relationship_summary,
      business_goals, revenue_target, wallet_estimate, share_target, cross_sell, review_every_months, next_review_on, created_by)
    VALUES (p_tenant, n.company_id, n.owner_id, n.title, n.tier, n.status, n.period_start, n.period_end, n.rag, n.relationship_summary,
      n.business_goals, n.revenue_target, n.wallet_estimate, n.share_target, n.cross_sell, n.review_every_months, n.next_review_on, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE crm.account_plans SET company_id = n.company_id, owner_id = n.owner_id, title = n.title, tier = n.tier, status = n.status,
      period_start = n.period_start, period_end = n.period_end, rag = n.rag, relationship_summary = n.relationship_summary,
      business_goals = n.business_goals, revenue_target = n.revenue_target, wallet_estimate = n.wallet_estimate, share_target = n.share_target,
      cross_sell = n.cross_sell, review_every_months = n.review_every_months, next_review_on = n.next_review_on, updated_at = now()
    WHERE id = p_plan;
    v_id := p_plan;
  END IF;
  -- Tell a new owner (not the person saving)
  IF n.owner_id IS NOT NULL AND n.owner_id IS DISTINCT FROM auth.uid() AND (p_plan IS NULL OR n.owner_id IS DISTINCT FROM v.owner_id) THEN
    PERFORM crm.account_plan_bell(p_tenant, n.owner_id, 'You own an account plan: ' || n.title,
      'You are now the owner of this key account plan.', v_id, 'account-plan-owner:' || v_id || ':' || n.owner_id);
  END IF;
  RETURN v_id;
END $$;

-- ============================================================ objectives, stakeholders, opportunities, risks
CREATE OR REPLACE FUNCTION crm.save_account_plan_item(p_tenant UUID, p_plan UUID, p_kind TEXT, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_plan crm.account_plans; v_id UUID; v_contact UUID; v_deal UUID; v_title TEXT; v_owner UUID; v_num NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v_plan FROM crm.account_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account plan not found'; END IF;
  v_title := nullif(btrim(p_data->>'title'), '');

  IF p_kind = 'objective' THEN
    IF v_title IS NULL THEN RAISE EXCEPTION 'Say what the objective is'; END IF;
    IF p_id IS NULL THEN
      INSERT INTO crm.account_plan_objectives (tenant_id, plan_id, title, position) VALUES (p_tenant, p_plan, left(v_title, 300),
        coalesce((SELECT max(position) + 1 FROM crm.account_plan_objectives WHERE plan_id = p_plan), 0)) RETURNING id INTO v_id;
    ELSE
      SELECT id INTO v_id FROM crm.account_plan_objectives WHERE id = p_id AND plan_id = p_plan;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Objective not found'; END IF;
    END IF;
    IF coalesce(p_data->>'status', 'on_track') NOT IN ('on_track', 'at_risk', 'achieved', 'missed') THEN RAISE EXCEPTION 'Choose a status'; END IF;
    UPDATE crm.account_plan_objectives SET title = left(v_title, 300), measure = left(nullif(btrim(p_data->>'measure'), ''), 200),
      target = nullif(p_data->>'target', '')::numeric, actual = nullif(p_data->>'actual', '')::numeric,
      unit = left(nullif(btrim(p_data->>'unit'), ''), 30), due_on = nullif(p_data->>'due_on', '')::date,
      status = coalesce(nullif(p_data->>'status', ''), 'on_track')
    WHERE id = v_id;

  ELSIF p_kind = 'stakeholder' THEN
    v_contact := nullif(p_data->>'contact_id', '')::uuid;
    IF v_contact IS NULL THEN RAISE EXCEPTION 'Choose a contact'; END IF;
    IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
    IF coalesce(p_data->>'role', 'influencer') NOT IN ('decision_maker', 'influencer', 'champion', 'blocker', 'user') THEN RAISE EXCEPTION 'Choose a role'; END IF;
    IF coalesce(p_data->>'attitude', 'neutral') NOT IN ('supporter', 'neutral', 'detractor') THEN RAISE EXCEPTION 'Choose supporter, neutral or detractor'; END IF;
    IF coalesce(nullif(p_data->>'strength', '')::int, 3) NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Relationship strength is 1 to 5'; END IF;
    v_owner := nullif(p_data->>'our_owner_id', '')::uuid;
    PERFORM crm.account_plan_member(p_tenant, v_owner, 'relationship owner');
    IF EXISTS (SELECT 1 FROM crm.account_plan_stakeholders WHERE plan_id = p_plan AND contact_id = v_contact AND id IS DISTINCT FROM p_id) THEN
      RAISE EXCEPTION 'This person is already on the stakeholder map';
    END IF;
    IF p_id IS NULL THEN
      INSERT INTO crm.account_plan_stakeholders (tenant_id, plan_id, contact_id) VALUES (p_tenant, p_plan, v_contact) RETURNING id INTO v_id;
    ELSE
      SELECT id INTO v_id FROM crm.account_plan_stakeholders WHERE id = p_id AND plan_id = p_plan;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Stakeholder not found'; END IF;
    END IF;
    UPDATE crm.account_plan_stakeholders SET contact_id = v_contact, role = coalesce(nullif(p_data->>'role', ''), 'influencer'),
      attitude = coalesce(nullif(p_data->>'attitude', ''), 'neutral'), strength = coalesce(nullif(p_data->>'strength', '')::int, 3),
      our_owner_id = v_owner, notes = left(nullif(btrim(p_data->>'notes'), ''), 2000)
    WHERE id = v_id;

  ELSIF p_kind = 'opportunity' THEN
    v_deal := nullif(p_data->>'deal_id', '')::uuid;
    IF v_deal IS NOT NULL THEN
      IF NOT EXISTS (SELECT 1 FROM crm.deals WHERE id = v_deal AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Deal not found'; END IF;
      IF EXISTS (SELECT 1 FROM crm.account_plan_opportunities WHERE plan_id = p_plan AND deal_id = v_deal AND id IS DISTINCT FROM p_id) THEN
        RAISE EXCEPTION 'This deal is already in the plan';
      END IF;
      v_title := coalesce(v_title, (SELECT title FROM crm.deals WHERE id = v_deal));
    END IF;
    IF v_title IS NULL THEN RAISE EXCEPTION 'Name the opportunity'; END IF;
    v_num := nullif(p_data->>'estimated_value', '')::numeric;
    IF v_num < 0 THEN RAISE EXCEPTION 'The value can''t be negative'; END IF;
    IF p_id IS NULL THEN
      INSERT INTO crm.account_plan_opportunities (tenant_id, plan_id, title) VALUES (p_tenant, p_plan, left(v_title, 200)) RETURNING id INTO v_id;
    ELSE
      SELECT id INTO v_id FROM crm.account_plan_opportunities WHERE id = p_id AND plan_id = p_plan;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Opportunity not found'; END IF;
    END IF;
    UPDATE crm.account_plan_opportunities SET title = left(v_title, 200), product = left(nullif(btrim(p_data->>'product'), ''), 200),
      estimated_value = v_num, expected_on = nullif(p_data->>'expected_on', '')::date,
      dropped = coalesce((p_data->>'dropped')::boolean, false), deal_id = v_deal, notes = left(nullif(btrim(p_data->>'notes'), ''), 2000)
    WHERE id = v_id;

  ELSIF p_kind = 'risk' THEN
    IF v_title IS NULL THEN RAISE EXCEPTION 'Describe the risk'; END IF;
    IF coalesce(p_data->>'likelihood', 'medium') NOT IN ('low', 'medium', 'high') OR coalesce(p_data->>'impact', 'medium') NOT IN ('low', 'medium', 'high') THEN
      RAISE EXCEPTION 'Choose low, medium or high';
    END IF;
    IF coalesce(p_data->>'status', 'open') NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Choose open or closed'; END IF;
    v_owner := nullif(p_data->>'owner_id', '')::uuid;
    PERFORM crm.account_plan_member(p_tenant, v_owner, 'risk owner');
    IF p_id IS NULL THEN
      INSERT INTO crm.account_plan_risks (tenant_id, plan_id, title) VALUES (p_tenant, p_plan, left(v_title, 300)) RETURNING id INTO v_id;
    ELSE
      SELECT id INTO v_id FROM crm.account_plan_risks WHERE id = p_id AND plan_id = p_plan;
      IF v_id IS NULL THEN RAISE EXCEPTION 'Risk not found'; END IF;
    END IF;
    UPDATE crm.account_plan_risks SET title = left(v_title, 300), likelihood = coalesce(nullif(p_data->>'likelihood', ''), 'medium'),
      impact = coalesce(nullif(p_data->>'impact', ''), 'medium'), mitigation = left(nullif(btrim(p_data->>'mitigation'), ''), 2000),
      owner_id = v_owner, status = coalesce(nullif(p_data->>'status', ''), 'open')
    WHERE id = v_id;

  ELSE
    RAISE EXCEPTION 'Unknown part of the plan';
  END IF;
  UPDATE crm.account_plans SET updated_at = now() WHERE id = p_plan;
  RETURN v_id;
END $$;

-- ============================================================ action plan (links to CRM tasks)
CREATE OR REPLACE FUNCTION crm.link_account_plan_action(p_tenant UUID, p_plan UUID, p_activity UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.account_plans WHERE id = p_plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Account plan not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.activities WHERE id = p_activity AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Task not found'; END IF;
  INSERT INTO crm.account_plan_actions (tenant_id, plan_id, activity_id) VALUES (p_tenant, p_plan, p_activity)
    ON CONFLICT (plan_id, activity_id) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN SELECT id INTO v_id FROM crm.account_plan_actions WHERE plan_id = p_plan AND activity_id = p_activity; END IF;
  RETURN v_id;
END $$;

-- ============================================================ quarterly review
CREATE OR REPLACE FUNCTION crm.add_account_plan_review(p_tenant UUID, p_plan UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p crm.account_plans; v_id UUID; v_on DATE; v_rag TEXT; v_next DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM crm.account_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account plan not found'; END IF;
  v_on := coalesce(nullif(p_data->>'review_on', '')::date, current_date);
  IF v_on > current_date + 1 THEN RAISE EXCEPTION 'Record a review on or after the day it took place'; END IF;
  v_rag := nullif(p_data->>'rag', '');
  IF v_rag IS NULL OR v_rag NOT IN ('green', 'amber', 'red') THEN RAISE EXCEPTION 'Choose green, amber or red for how the account is going'; END IF;
  v_next := coalesce(nullif(p_data->>'next_review_on', '')::date, (v_on + make_interval(months => p.review_every_months))::date);
  IF v_next <= v_on THEN RAISE EXCEPTION 'The next review has to be after this one'; END IF;
  INSERT INTO crm.account_plan_reviews (tenant_id, plan_id, review_on, rag, notes, next_steps, next_review_on, revenue_at_review, reviewed_by)
  VALUES (p_tenant, p_plan, v_on, v_rag, left(nullif(btrim(p_data->>'notes'), ''), 5000), left(nullif(btrim(p_data->>'next_steps'), ''), 5000),
    v_next, crm.account_plan_revenue(p_tenant, p.company_id, p.period_start, least(p.period_end, v_on)), auth.uid())
  RETURNING id INTO v_id;
  -- The newest review sets where the plan stands
  IF p.last_reviewed_on IS NULL OR v_on >= p.last_reviewed_on THEN
    UPDATE crm.account_plans SET rag = v_rag, last_reviewed_on = v_on, next_review_on = v_next, updated_at = now() WHERE id = p_plan;
  END IF;
  RETURN v_id;
END $$;

-- ============================================================ delete path
-- kind: plan, objective, stakeholder, opportunity, risk, action (unlinks; the CRM task stays in Activities), review
CREATE OR REPLACE FUNCTION crm.delete_account_plan_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p crm.account_plans; v_plan UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind = 'plan' THEN
    SELECT * INTO p FROM crm.account_plans WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Account plan not found'; END IF;
    IF p.owner_id IS DISTINCT FROM auth.uid() AND p.created_by IS DISTINCT FROM auth.uid() THEN
      PERFORM accounting.require_manager(p_tenant);
    END IF;
    DELETE FROM crm.account_plans WHERE id = p_id;
    RETURN;
  END IF;
  v_plan := CASE p_kind
    WHEN 'objective' THEN (SELECT plan_id FROM crm.account_plan_objectives WHERE id = p_id AND tenant_id = p_tenant)
    WHEN 'stakeholder' THEN (SELECT plan_id FROM crm.account_plan_stakeholders WHERE id = p_id AND tenant_id = p_tenant)
    WHEN 'opportunity' THEN (SELECT plan_id FROM crm.account_plan_opportunities WHERE id = p_id AND tenant_id = p_tenant)
    WHEN 'risk' THEN (SELECT plan_id FROM crm.account_plan_risks WHERE id = p_id AND tenant_id = p_tenant)
    WHEN 'action' THEN (SELECT plan_id FROM crm.account_plan_actions WHERE id = p_id AND tenant_id = p_tenant)
    WHEN 'review' THEN (SELECT plan_id FROM crm.account_plan_reviews WHERE id = p_id AND tenant_id = p_tenant)
  END;
  IF v_plan IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  CASE p_kind
    WHEN 'objective' THEN DELETE FROM crm.account_plan_objectives WHERE id = p_id;
    WHEN 'stakeholder' THEN DELETE FROM crm.account_plan_stakeholders WHERE id = p_id;
    WHEN 'opportunity' THEN DELETE FROM crm.account_plan_opportunities WHERE id = p_id;
    WHEN 'risk' THEN DELETE FROM crm.account_plan_risks WHERE id = p_id;
    WHEN 'action' THEN DELETE FROM crm.account_plan_actions WHERE id = p_id;
    WHEN 'review' THEN DELETE FROM crm.account_plan_reviews WHERE id = p_id;
  END CASE;
  UPDATE crm.account_plans SET updated_at = now() WHERE id = v_plan;
END $$;

-- ============================================================ review reminders (bell)
-- Daily: the plan owner hears when a review is due in the next 7 days, and again once it is late
CREATE OR REPLACE FUNCTION crm.account_plan_reminders()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p crm.account_plans; v_late BOOLEAN;
BEGIN
  FOR p IN SELECT * FROM crm.account_plans WHERE status = 'active' AND next_review_on IS NOT NULL
      AND next_review_on <= current_date + 7 AND owner_id IS NOT NULL LOOP
    v_late := p.next_review_on < current_date;
    PERFORM crm.account_plan_bell(p.tenant_id, p.owner_id,
      CASE WHEN v_late THEN 'Account review late: ' ELSE 'Account review due: ' END || p.title,
      CASE WHEN v_late THEN 'The quarterly review was due on ' ELSE 'The quarterly review is due on ' END || to_char(p.next_review_on, 'DD Mon YYYY') || '.',
      p.id, 'account-plan-review:' || p.id || ':' || p.next_review_on || ':' || CASE WHEN v_late THEN 'late' ELSE 'soon' END);
  END LOOP;
END $$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION crm.account_plan_reader(UUID), crm.account_plan_can_write(UUID), crm.account_plan_revenue(UUID, UUID, DATE, DATE),
  crm.account_plan_review_state(crm.account_plans), crm.account_plan_bell(UUID, UUID, TEXT, TEXT, UUID, TEXT), crm.account_plan_member(UUID, UUID, TEXT),
  crm.account_plans_list(UUID), crm.account_plan_detail(UUID, UUID), crm.save_account_plan(UUID, UUID, JSONB),
  crm.save_account_plan_item(UUID, UUID, TEXT, UUID, JSONB), crm.link_account_plan_action(UUID, UUID, UUID),
  crm.add_account_plan_review(UUID, UUID, JSONB), crm.delete_account_plan_record(UUID, TEXT, UUID), crm.account_plan_reminders()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION crm.account_plans_list(UUID), crm.account_plan_detail(UUID, UUID), crm.save_account_plan(UUID, UUID, JSONB),
  crm.save_account_plan_item(UUID, UUID, TEXT, UUID, JSONB), crm.link_account_plan_action(UUID, UUID, UUID),
  crm.add_account_plan_review(UUID, UUID, JSONB), crm.delete_account_plan_record(UUID, TEXT, UUID)
  TO authenticated;

SELECT cron.unschedule('account-plan-reviews') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'account-plan-reviews');
SELECT cron.schedule('account-plan-reviews', '35 6 * * *', 'SELECT crm.account_plan_reminders()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
