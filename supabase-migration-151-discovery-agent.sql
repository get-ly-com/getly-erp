-- 151 Discovery research agent
-- Turns Discovery into a prospect research engine: Claude (with Anthropic's web search and web
-- fetch tools) turns the ideal customer into searches, finds matching companies on the public
-- web, reads their sites and returns structured prospects. Every claim carries a source URL.
--
-- Rules, enforced here and in /api/discovery/research:
--   * public pages only; robots.txt is respected because Anthropic's web tools do the fetching
--     (we add no scraper of our own)
--   * never LinkedIn or Facebook (blocked in the tool settings, and evidence from them is refused here)
--   * B2B company information only: no personal emails or private details are stored
--   * a claim without a source URL is dropped
--   * budget caps (searches per day, spend per month) are enforced in the database, not the browser
--   * the demo company never calls the model
--
-- Tables: discovery.settings, discovery.research_runs, discovery.evidence; new columns on prospects.
-- Nightly: pg_cron -> discovery.research_kick() -> pg_net POST /api/discovery/research with the
-- server key (X-Einvoice-Key), the same pattern as analytics schedules (148).

-- --------------------------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS discovery.settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  countries TEXT[] NOT NULL DEFAULT '{}',
  languages TEXT[] NOT NULL DEFAULT '{}',
  daily_search_cap INT NOT NULL DEFAULT 20 CHECK (daily_search_cap BETWEEN 0 AND 200),
  monthly_spend_cap NUMERIC(10,2) NOT NULL DEFAULT 10 CHECK (monthly_spend_cap BETWEEN 0 AND 1000),
  run_searches INT NOT NULL DEFAULT 5 CHECK (run_searches BETWEEN 1 AND 20),
  nightly BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS discovery.research_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  mode TEXT NOT NULL DEFAULT 'research' CHECK (mode IN ('research', 'watch')),
  trigger TEXT NOT NULL DEFAULT 'manual' CHECK (trigger IN ('manual', 'nightly')),
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'done', 'failed', 'skipped')),
  queries JSONB NOT NULL DEFAULT '[]',
  max_searches INT NOT NULL DEFAULT 0,
  searches_used INT NOT NULL DEFAULT 0,
  fetches_used INT NOT NULL DEFAULT 0,
  cost_estimate NUMERIC(10,4) NOT NULL DEFAULT 0,
  found INT NOT NULL DEFAULT 0,
  added INT NOT NULL DEFAULT 0,
  merged INT NOT NULL DEFAULT 0,
  in_crm INT NOT NULL DEFAULT 0,
  dropped INT NOT NULL DEFAULT 0,
  error TEXT CHECK (length(error) <= 500),
  started_by UUID,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS research_runs_tenant_idx ON discovery.research_runs (tenant_id, started_at DESC);

CREATE TABLE IF NOT EXISTS discovery.evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prospect_id UUID NOT NULL REFERENCES discovery.prospects(id) ON DELETE CASCADE,
  run_id UUID REFERENCES discovery.research_runs(id) ON DELETE SET NULL,
  claim TEXT NOT NULL CHECK (length(btrim(claim)) BETWEEN 1 AND 500),
  source_url TEXT NOT NULL CHECK (source_url ~ '^https?://[^\s]+$' AND length(source_url) <= 1000
    AND source_url !~* '^https?://([a-z0-9-]+\.)*(linkedin\.com|facebook\.com|fb\.com|instagram\.com)(/|$)'),
  source_title TEXT CHECK (length(source_title) <= 300),
  fetched_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (prospect_id, source_url, claim)
);
CREATE INDEX IF NOT EXISTS evidence_prospect_idx ON discovery.evidence (prospect_id);

ALTER TABLE discovery.prospects
  ADD COLUMN IF NOT EXISTS domain TEXT CHECK (length(domain) <= 253),
  ADD COLUMN IF NOT EXISTS country TEXT CHECK (length(country) <= 80),
  ADD COLUMN IF NOT EXISTS city TEXT CHECK (length(city) <= 120),
  ADD COLUMN IF NOT EXISTS industry TEXT CHECK (length(industry) <= 120),
  ADD COLUMN IF NOT EXISTS size_hint TEXT CHECK (length(size_hint) <= 80),
  ADD COLUMN IF NOT EXISTS opener TEXT CHECK (length(opener) <= 400),
  ADD COLUMN IF NOT EXISTS research_run_id UUID REFERENCES discovery.research_runs(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS watched BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS watched_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS last_checked_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS new_signal_at TIMESTAMPTZ;
CREATE UNIQUE INDEX IF NOT EXISTS prospects_tenant_domain_key ON discovery.prospects (tenant_id, domain) WHERE domain IS NOT NULL;

ALTER TABLE discovery.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE discovery.research_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE discovery.evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discovery.settings, discovery.research_runs, discovery.evidence FROM PUBLIC, anon, authenticated;

-- --------------------------------------------------------------------------------- helpers
-- Is this company already in CRM? Matches by website domain (companies), email domain
-- (contacts, leads; free mail providers ignored) or exact company name (companies, leads).
CREATE OR REPLACE FUNCTION discovery.crm_match(p_tenant UUID, p_domain TEXT, p_name TEXT)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE
    WHEN EXISTS (SELECT 1 FROM crm.companies c WHERE c.tenant_id = p_tenant
      AND ((p_domain IS NOT NULL AND discovery.clean_domain(c.website) = p_domain) OR lower(btrim(c.name)) = lower(btrim(coalesce(p_name, '')))))
      THEN 'company'
    WHEN p_domain IS NOT NULL AND p_domain NOT IN ('gmail.com', 'googlemail.com', 'yahoo.com', 'hotmail.com', 'outlook.com', 'live.com', 'icloud.com', 'aol.com', 'proton.me', 'protonmail.com', 'gmx.com', 'mail.com', 'yandex.com')
      AND EXISTS (SELECT 1 FROM crm.contacts c WHERE c.tenant_id = p_tenant AND lower(split_part(c.email, '@', 2)) = p_domain)
      THEN 'contact'
    WHEN EXISTS (SELECT 1 FROM crm.leads l WHERE l.tenant_id = p_tenant
      AND ((p_domain IS NOT NULL AND p_domain NOT IN ('gmail.com', 'googlemail.com', 'yahoo.com', 'hotmail.com', 'outlook.com', 'live.com', 'icloud.com', 'aol.com', 'proton.me', 'protonmail.com', 'gmx.com', 'mail.com', 'yandex.com')
        AND lower(split_part(l.email, '@', 2)) = p_domain)
        OR lower(btrim(l.company_name)) = lower(btrim(coalesce(p_name, '')))))
      THEN 'lead'
  END;
$$;

CREATE OR REPLACE FUNCTION discovery.require_writer(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r = 'viewer' THEN RAISE EXCEPTION 'Viewers can look, but can’t change Discovery' USING ERRCODE = '42501'; END IF;
  RETURN r;
END;
$$;

-- What is left of the budget. Worst case per search is costed at $0.06 (the $0.01 search fee plus
-- the pages Claude reads), so a run can never push the month past the cap.
CREATE OR REPLACE FUNCTION discovery.budget(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s discovery.settings; today INT; month NUMERIC;
BEGIN
  SELECT * INTO s FROM discovery.settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN s.daily_search_cap := 20; s.monthly_spend_cap := 10; s.run_searches := 5; END IF;
  SELECT coalesce(sum(greatest(searches_used, CASE WHEN status = 'running' THEN max_searches ELSE 0 END)), 0) INTO today
    FROM discovery.research_runs WHERE tenant_id = p_tenant AND started_at >= date_trunc('day', now());
  SELECT coalesce(sum(CASE WHEN status = 'running' THEN greatest(cost_estimate, max_searches * 0.06) ELSE cost_estimate END), 0) INTO month
    FROM discovery.research_runs WHERE tenant_id = p_tenant AND started_at >= date_trunc('month', now());
  RETURN jsonb_build_object(
    'daily_search_cap', s.daily_search_cap, 'searches_today', today,
    'monthly_spend_cap', s.monthly_spend_cap, 'spent_this_month', round(month, 2),
    'run_searches', s.run_searches,
    'searches_left', greatest(0, least(s.daily_search_cap - today, floor((s.monthly_spend_cap - month) / 0.06)::int)));
END;
$$;

-- --------------------------------------------------------------------------------- start / finish (internal)
CREATE OR REPLACE FUNCTION discovery.research_begin(p_tenant UUID, p_mode TEXT, p_trigger TEXT, p_user UUID, p_max INT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  prof discovery.profiles; s discovery.settings; b JSONB; n INT; v_run UUID; v_mode TEXT := coalesce(p_mode, 'research');
BEGIN
  IF v_mode NOT IN ('research', 'watch') THEN RAISE EXCEPTION 'Unknown kind of run'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    INSERT INTO discovery.research_runs (tenant_id, mode, trigger, status, started_by, finished_at, error)
    VALUES (p_tenant, v_mode, p_trigger, 'skipped', p_user, now(), 'The demo company doesn’t search the web. Your own company will.');
    RETURN jsonb_build_object('skipped', true, 'message', 'The demo company doesn’t search the web. In your own company, this finds real prospects.');
  END IF;
  SELECT * INTO prof FROM discovery.profiles WHERE tenant_id = p_tenant;
  IF coalesce(btrim(prof.ideal_customer), '') = '' THEN RAISE EXCEPTION 'Describe your ideal customer first, so research knows what to look for'; END IF;
  -- one run at a time per company (a run stuck for 15 minutes is treated as failed)
  UPDATE discovery.research_runs SET status = 'failed', finished_at = now(), error = 'Didn’t finish in time'
   WHERE tenant_id = p_tenant AND status = 'running' AND started_at < now() - interval '15 minutes';
  PERFORM pg_advisory_xact_lock(hashtext('discovery-research:' || p_tenant));
  IF EXISTS (SELECT 1 FROM discovery.research_runs WHERE tenant_id = p_tenant AND status = 'running') THEN
    RAISE EXCEPTION 'Research is already running. Give it a minute or two';
  END IF;
  SELECT * INTO s FROM discovery.settings WHERE tenant_id = p_tenant;
  b := discovery.budget(p_tenant);
  n := least(coalesce(p_max, (b->>'run_searches')::int), (b->>'run_searches')::int, (b->>'searches_left')::int, 20);
  IF v_mode = 'watch' AND NOT EXISTS (SELECT 1 FROM discovery.prospects WHERE tenant_id = p_tenant AND watched) THEN
    RAISE EXCEPTION 'Nothing on the watch list yet';
  END IF;
  IF n < 1 THEN
    RAISE EXCEPTION 'Today’s research budget is used up (% of % searches, $% of $% this month). It resets tomorrow, or an owner can raise the caps',
      b->>'searches_today', b->>'daily_search_cap', b->>'spent_this_month', b->>'monthly_spend_cap';
  END IF;
  INSERT INTO discovery.research_runs (tenant_id, mode, trigger, max_searches, started_by)
  VALUES (p_tenant, v_mode, p_trigger, n, p_user) RETURNING id INTO v_run;
  RETURN jsonb_build_object(
    'run', v_run, 'mode', v_mode, 'max_searches', n,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'offer', coalesce(prof.offer, ''), 'ideal_customer', prof.ideal_customer,
    'countries', coalesce(to_jsonb(s.countries), '[]'), 'languages', coalesce(to_jsonb(s.languages), '[]'),
    'known', coalesce((SELECT jsonb_agg(d) FROM (SELECT coalesce(domain, discovery.clean_domain(website)) d FROM discovery.prospects
        WHERE tenant_id = p_tenant AND coalesce(domain, discovery.clean_domain(website)) IS NOT NULL ORDER BY created_at DESC LIMIT 200) x), '[]'),
    'watched', CASE WHEN v_mode = 'watch' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('company', company, 'domain', domain,
        'since', coalesce(last_checked_at, watched_at)) ORDER BY last_checked_at NULLS FIRST)
        FROM (SELECT * FROM discovery.prospects WHERE tenant_id = p_tenant AND watched ORDER BY last_checked_at NULLS FIRST LIMIT 10) w), '[]') ELSE '[]' END);
END;
$$;

-- p_items: [{name, domain, website, country, city, industry, size_hint, score, reason, opener,
--            evidence: [{claim, url, title}]}]
CREATE OR REPLACE FUNCTION discovery.research_end(p_tenant UUID, p_run UUID, p_searches INT, p_fetches INT, p_cost NUMERIC,
  p_queries JSONB, p_items JSONB, p_error TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r discovery.research_runs; it JSONB; ev JSONB; d TEXT; v_id UUID; existing discovery.prospects;
  n_found INT := 0; n_added INT := 0; n_merged INT := 0; n_crm INT := 0; n_drop INT := 0; n_ev INT; fresh INT;
  v_url TEXT; v_claim TEXT; v_name TEXT; v_score INT;
BEGIN
  SELECT * INTO r FROM discovery.research_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Run not found'; END IF;
  IF r.status <> 'running' THEN RAISE EXCEPTION 'This run has already finished'; END IF;

  IF p_error IS NULL AND jsonb_typeof(p_items) = 'array' THEN
    FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
      n_found := n_found + 1;
      d := discovery.clean_domain(coalesce(nullif(it->>'domain', ''), it->>'website'));
      v_name := left(btrim(coalesce(it->>'name', '')), 200);
      IF d IS NULL OR d !~ '^[a-z0-9.-]+\.[a-z]{2,}$' OR v_name = ''
         OR d ~ '(^|\.)(linkedin\.com|facebook\.com|fb\.com|instagram\.com)$' THEN n_drop := n_drop + 1; CONTINUE; END IF;
      -- keep only evidence with a source URL
      SELECT coalesce(jsonb_agg(e), '[]') INTO ev FROM jsonb_array_elements(CASE WHEN jsonb_typeof(it->'evidence') = 'array' THEN it->'evidence' ELSE '[]' END) e
       WHERE coalesce(e->>'url', '') ~ '^https?://[^\s]+$' AND length(e->>'url') <= 1000 AND btrim(coalesce(e->>'claim', '')) <> ''
         AND (e->>'url') !~* '^https?://([a-z0-9-]+\.)*(linkedin\.com|facebook\.com|fb\.com|instagram\.com)(/|$)';
      IF jsonb_array_length(ev) = 0 THEN n_drop := n_drop + 1; CONTINUE; END IF;
      v_score := CASE WHEN (it->>'score') ~ '^\d{1,3}$' THEN least((it->>'score')::int, 100) END;

      SELECT * INTO existing FROM discovery.prospects p WHERE p.tenant_id = p_tenant
        AND (p.domain = d OR (p.domain IS NULL AND discovery.clean_domain(p.website) = d))
        ORDER BY (p.domain = d) DESC NULLS LAST, p.created_at LIMIT 1;
      IF existing.id IS NOT NULL THEN
        v_id := existing.id;
        UPDATE discovery.prospects SET
          domain = coalesce(domain, CASE WHEN NOT EXISTS (SELECT 1 FROM discovery.prospects q WHERE q.tenant_id = p_tenant AND q.domain = d) THEN d END),
          country = coalesce(nullif(left(it->>'country', 80), ''), country), city = coalesce(nullif(left(it->>'city', 120), ''), city),
          industry = coalesce(nullif(left(it->>'industry', 120), ''), industry), size_hint = coalesce(nullif(left(it->>'size_hint', 80), ''), size_hint),
          opener = coalesce(nullif(left(it->>'opener', 400), ''), opener),
          score = CASE WHEN status IN ('new', 'scored') THEN coalesce(v_score, score) ELSE score END,
          reason = CASE WHEN status IN ('new', 'scored') AND v_score IS NOT NULL THEN nullif(left(it->>'reason', 500), '') ELSE reason END,
          status = CASE WHEN status = 'new' AND v_score IS NOT NULL THEN 'scored' ELSE status END,
          last_checked_at = now()
        WHERE id = v_id;
        n_merged := n_merged + 1;
      ELSE
        INSERT INTO discovery.prospects (tenant_id, source_id, external_id, company, website, signal, link, status, score, reason,
          domain, country, city, industry, size_hint, opener, research_run_id, last_checked_at)
        VALUES (p_tenant, NULL, 'research:' || d, v_name, 'https://' || d,
          left(ev->0->>'claim', 1000), left(ev->0->>'url', 500),
          CASE WHEN v_score IS NULL THEN 'new' ELSE 'scored' END, v_score, nullif(left(it->>'reason', 500), ''),
          d, nullif(left(it->>'country', 80), ''), nullif(left(it->>'city', 120), ''), nullif(left(it->>'industry', 120), ''),
          nullif(left(it->>'size_hint', 80), ''), nullif(left(it->>'opener', 400), ''), p_run, now())
        RETURNING id INTO v_id;
        n_added := n_added + 1;
      END IF;
      IF discovery.crm_match(p_tenant, d, v_name) IS NOT NULL THEN n_crm := n_crm + 1; END IF;

      fresh := 0;
      FOR n_ev IN 0 .. least(jsonb_array_length(ev), 8) - 1 LOOP
        v_url := ev->n_ev->>'url';
        v_claim := left(btrim(ev->n_ev->>'claim'), 500);
        IF NOT EXISTS (SELECT 1 FROM discovery.evidence x WHERE x.prospect_id = v_id AND x.source_url = v_url) THEN fresh := fresh + 1; END IF;
        INSERT INTO discovery.evidence (tenant_id, prospect_id, run_id, claim, source_url, source_title)
        VALUES (p_tenant, v_id, p_run, v_claim, v_url, nullif(left(ev->n_ev->>'title', 300), ''))
        ON CONFLICT (prospect_id, source_url, claim) DO NOTHING;
      END LOOP;
      -- a watched company with a source we hadn't seen before gets flagged
      IF existing.id IS NOT NULL AND existing.watched AND fresh > 0 THEN
        UPDATE discovery.prospects SET new_signal_at = now() WHERE id = v_id;
      END IF;
      existing := NULL;
    END LOOP;
  END IF;

  IF r.mode = 'watch' THEN
    UPDATE discovery.prospects SET last_checked_at = now() WHERE tenant_id = p_tenant AND watched
      AND id IN (SELECT id FROM discovery.prospects WHERE tenant_id = p_tenant AND watched ORDER BY last_checked_at NULLS FIRST LIMIT 10);
  END IF;

  UPDATE discovery.research_runs SET
    status = CASE WHEN p_error IS NULL THEN 'done' ELSE 'failed' END,
    error = left(p_error, 500),
    searches_used = least(greatest(coalesce(p_searches, 0), 0), 1000),
    fetches_used = least(greatest(coalesce(p_fetches, 0), 0), 1000),
    cost_estimate = least(greatest(coalesce(p_cost, 0), 0), 1000),
    queries = CASE WHEN jsonb_typeof(p_queries) = 'array' THEN (SELECT coalesce(jsonb_agg(left(q #>> '{}', 200)), '[]') FROM (SELECT q FROM jsonb_array_elements(p_queries) q LIMIT 30) z) ELSE '[]' END,
    found = n_found, added = n_added, merged = n_merged, in_crm = n_crm, dropped = n_drop, finished_at = now()
  WHERE id = p_run;
  RETURN jsonb_build_object('found', n_found, 'added', n_added, 'merged', n_merged, 'in_crm', n_crm, 'dropped', n_drop);
END;
$$;

REVOKE ALL ON FUNCTION discovery.research_begin(UUID, TEXT, TEXT, UUID, INT), discovery.research_end(UUID, UUID, INT, INT, NUMERIC, JSONB, JSONB, TEXT),
  discovery.budget(UUID), discovery.crm_match(UUID, TEXT, TEXT), discovery.require_writer(UUID) FROM PUBLIC, anon, authenticated;

-- --------------------------------------------------------------------------------- signed-in API
CREATE OR REPLACE FUNCTION discovery.research_start(p_tenant UUID, p_mode TEXT DEFAULT 'research', p_max INT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  RETURN discovery.research_begin(p_tenant, p_mode, 'manual', auth.uid(), p_max);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.research_finish(p_tenant UUID, p_run UUID, p_searches INT, p_fetches INT, p_cost NUMERIC,
  p_queries JSONB, p_items JSONB, p_error TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM discovery.research_runs WHERE id = p_run AND tenant_id = p_tenant AND started_by = auth.uid()) THEN
    RAISE EXCEPTION 'Run not found';
  END IF;
  RETURN discovery.research_end(p_tenant, p_run, p_searches, p_fetches, p_cost, p_queries, p_items, p_error);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.research_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT; s discovery.settings;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM discovery.settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', jsonb_build_object('countries', coalesce(s.countries, '{}'), 'languages', coalesce(s.languages, '{}'),
      'daily_search_cap', coalesce(s.daily_search_cap, 20), 'monthly_spend_cap', coalesce(s.monthly_spend_cap, 10),
      'run_searches', coalesce(s.run_searches, 5), 'nightly', coalesce(s.nightly, false)),
    'budget', discovery.budget(p_tenant),
    'runs', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.started_at DESC) FROM (
      SELECT rr.id, rr.mode, rr.trigger, rr.status, rr.queries, rr.max_searches, rr.searches_used, rr.fetches_used, rr.cost_estimate,
        rr.found, rr.added, rr.merged, rr.in_crm, rr.dropped, rr.error, rr.started_at, rr.finished_at
      FROM discovery.research_runs rr WHERE rr.tenant_id = p_tenant ORDER BY rr.started_at DESC LIMIT 25) x), '[]'),
    'prospects', coalesce((SELECT jsonb_object_agg(p.id, jsonb_build_object(
        'domain', coalesce(p.domain, discovery.clean_domain(p.website)), 'country', p.country, 'city', p.city, 'industry', p.industry,
        'size_hint', p.size_hint, 'opener', p.opener, 'watched', p.watched,
        'new_signal', p.new_signal_at IS NOT NULL AND p.new_signal_at > now() - interval '7 days',
        'last_checked_at', p.last_checked_at,
        'in_crm', discovery.crm_match(p_tenant, coalesce(p.domain, discovery.clean_domain(p.website)), p.company),
        'researched', p.domain IS NOT NULL AND p.external_id LIKE 'research:%',
        'evidence', coalesce((SELECT jsonb_agg(jsonb_build_object('claim', e.claim, 'url', e.source_url, 'title', e.source_title, 'fetched_at', e.fetched_at)
            ORDER BY e.fetched_at DESC) FROM (SELECT * FROM discovery.evidence e WHERE e.prospect_id = p.id ORDER BY e.fetched_at DESC LIMIT 8) e), '[]')))
      FROM (SELECT * FROM discovery.prospects WHERE tenant_id = p_tenant AND status <> 'dismissed'
        ORDER BY (status = 'added'), score DESC NULLS LAST, created_at DESC LIMIT 300) p), '{}'),
    'sequences', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name) ORDER BY q.name)
      FROM crm.sequences q WHERE q.tenant_id = p_tenant AND q.active), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION discovery.save_research_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT := discovery.require_writer(p_tenant); v_countries TEXT[]; v_languages TEXT[];
BEGIN
  IF r NOT IN ('owner', 'admin') THEN RAISE EXCEPTION 'Only owners and admins can change research settings' USING ERRCODE = '42501'; END IF;
  SELECT coalesce(array_agg(DISTINCT left(btrim(x), 60)) FILTER (WHERE btrim(x) <> ''), '{}') INTO v_countries
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'countries') = 'array' THEN p_data->'countries' ELSE '[]' END) x;
  SELECT coalesce(array_agg(DISTINCT left(btrim(x), 40)) FILTER (WHERE btrim(x) <> ''), '{}') INTO v_languages
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'languages') = 'array' THEN p_data->'languages' ELSE '[]' END) x;
  IF cardinality(v_countries) > 20 OR cardinality(v_languages) > 10 THEN RAISE EXCEPTION 'Pick up to 20 countries and 10 languages'; END IF;
  IF (p_data->>'daily_search_cap') !~ '^\d{1,3}$' OR (p_data->>'daily_search_cap')::int > 200 THEN RAISE EXCEPTION 'Searches a day must be between 0 and 200'; END IF;
  IF (p_data->>'monthly_spend_cap') !~ '^\d{1,4}(\.\d{1,2})?$' OR (p_data->>'monthly_spend_cap')::numeric > 1000 THEN RAISE EXCEPTION 'Monthly spend must be between $0 and $1,000'; END IF;
  IF (p_data->>'run_searches') !~ '^\d{1,2}$' OR (p_data->>'run_searches')::int NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'Searches per run must be between 1 and 20'; END IF;
  INSERT INTO discovery.settings (tenant_id, countries, languages, daily_search_cap, monthly_spend_cap, run_searches, nightly, updated_by, updated_at)
  VALUES (p_tenant, v_countries, v_languages, (p_data->>'daily_search_cap')::int, (p_data->>'monthly_spend_cap')::numeric,
    (p_data->>'run_searches')::int, coalesce((p_data->>'nightly')::boolean, false), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET countries = EXCLUDED.countries, languages = EXCLUDED.languages,
    daily_search_cap = EXCLUDED.daily_search_cap, monthly_spend_cap = EXCLUDED.monthly_spend_cap, run_searches = EXCLUDED.run_searches,
    nightly = EXCLUDED.nightly, updated_by = EXCLUDED.updated_by, updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION discovery.set_watch(p_tenant UUID, p_prospect UUID, p_on BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  IF coalesce(p_on, false) AND (SELECT count(*) FROM discovery.prospects WHERE tenant_id = p_tenant AND watched) >= 50 THEN
    RAISE EXCEPTION 'You can watch up to 50 companies. Stop watching one first';
  END IF;
  UPDATE discovery.prospects SET watched = coalesce(p_on, false),
    watched_at = CASE WHEN coalesce(p_on, false) THEN coalesce(watched_at, now()) END,
    new_signal_at = CASE WHEN coalesce(p_on, false) THEN new_signal_at END
  WHERE id = p_prospect AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
END;
$$;

-- Adds the people already found at this company (Find people) to CRM, then to a CRM sequence
CREATE OR REPLACE FUNCTION discovery.prospect_to_sequence(p_tenant UUID, p_prospect UUID, p_sequence UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p discovery.prospects; ids UUID[]; crm_ids UUID[];
BEGIN
  PERFORM discovery.require_writer(p_tenant);
  SELECT * INTO p FROM discovery.prospects WHERE id = p_prospect AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  SELECT array_agg(c.id) INTO ids FROM discovery.contacts c WHERE c.tenant_id = p_tenant
    AND (c.prospect_id = p.id OR c.domain = coalesce(p.domain, discovery.clean_domain(p.website)));
  IF ids IS NULL THEN RAISE EXCEPTION 'Find people at this company first, then add them to a sequence'; END IF;
  PERFORM discovery.contacts_to_crm(p_tenant, ids[1:100]);
  SELECT array_agg(DISTINCT c.crm_contact_id) INTO crm_ids FROM discovery.contacts c WHERE c.id = ANY (ids) AND c.crm_contact_id IS NOT NULL;
  RETURN crm.enroll_in_sequence(p_tenant, p_sequence, coalesce(crm_ids, '{}'));
END;
$$;

REVOKE ALL ON FUNCTION discovery.research_start(UUID, TEXT, INT), discovery.research_finish(UUID, UUID, INT, INT, NUMERIC, JSONB, JSONB, TEXT),
  discovery.research_overview(UUID), discovery.save_research_settings(UUID, JSONB), discovery.set_watch(UUID, UUID, BOOLEAN),
  discovery.prospect_to_sequence(UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.research_start(UUID, TEXT, INT), discovery.research_finish(UUID, UUID, INT, INT, NUMERIC, JSONB, JSONB, TEXT),
  discovery.research_overview(UUID), discovery.save_research_settings(UUID, JSONB), discovery.set_watch(UUID, UUID, BOOLEAN),
  discovery.prospect_to_sequence(UUID, UUID, UUID) TO authenticated;

-- --------------------------------------------------------------------------------- server (nightly)
-- Every research_srv_* function refuses to run without the server key (einvoice.require_server).
CREATE OR REPLACE FUNCTION discovery.research_srv_next(p_key TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t UUID; v_mode TEXT; ctx JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  -- the next company with nightly research on that hasn't had tonight's run(s)
  FOR t, v_mode IN
    SELECT s.tenant_id, m.mode FROM discovery.settings s
      CROSS JOIN (VALUES ('research'), ('watch')) m(mode)
      JOIN discovery.profiles p ON p.tenant_id = s.tenant_id AND btrim(p.ideal_customer) <> ''
     WHERE s.nightly AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
       AND (m.mode = 'research' OR EXISTS (SELECT 1 FROM discovery.prospects w WHERE w.tenant_id = s.tenant_id AND w.watched))
       AND NOT EXISTS (SELECT 1 FROM discovery.research_runs r WHERE r.tenant_id = s.tenant_id AND r.trigger = 'nightly' AND r.mode = m.mode
         AND r.started_at > now() - interval '20 hours')
       AND (discovery.budget(s.tenant_id)->>'searches_left')::int > 0
     ORDER BY s.tenant_id, m.mode LIMIT 5
  LOOP
    BEGIN
      ctx := discovery.research_begin(t, v_mode, 'nightly', NULL, NULL);
      IF coalesce((ctx->>'skipped')::boolean, false) THEN CONTINUE; END IF;
      RETURN ctx || jsonb_build_object('tenant', t);
    EXCEPTION WHEN others THEN
      INSERT INTO discovery.research_runs (tenant_id, mode, trigger, status, finished_at, error)
      VALUES (t, v_mode, 'nightly', 'skipped', now(), left(SQLERRM, 500));
    END;
  END LOOP;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION discovery.research_srv_finish(p_key TEXT, p_tenant UUID, p_run UUID, p_searches INT, p_fetches INT, p_cost NUMERIC,
  p_queries JSONB, p_items JSONB, p_error TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF NOT EXISTS (SELECT 1 FROM discovery.research_runs WHERE id = p_run AND tenant_id = p_tenant AND trigger = 'nightly') THEN
    RAISE EXCEPTION 'Run not found';
  END IF;
  RETURN discovery.research_end(p_tenant, p_run, p_searches, p_fetches, p_cost, p_queries, p_items, p_error);
END;
$$;

REVOKE ALL ON FUNCTION discovery.research_srv_next(TEXT), discovery.research_srv_finish(TEXT, UUID, UUID, INT, INT, NUMERIC, JSONB, JSONB, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION discovery.research_srv_next(TEXT), discovery.research_srv_finish(TEXT, UUID, UUID, INT, INT, NUMERIC, JSONB, JSONB, TEXT) TO anon, authenticated;

-- Wakes our server when a company is due. Called by pg_cron every 15 minutes overnight (UTC);
-- each call handles one run, so a busy night spreads out instead of timing out.
CREATE OR REPLACE FUNCTION discovery.research_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL THEN RETURN false; END IF;
  -- cheap pre-check; discovery.research_srv_next decides exactly who is due
  IF NOT EXISTS (SELECT 1 FROM discovery.settings s WHERE s.nightly) THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/discovery/research',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{"nightly":true}'::jsonb, timeout_milliseconds := 290000);
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION discovery.research_kick() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'discovery-research') THEN PERFORM cron.unschedule('discovery-research'); END IF;
  PERFORM cron.schedule('discovery-research', '*/15 1-4 * * *', 'SELECT discovery.research_kick()');
END $$;

NOTIFY pgrst, 'reload schema';
