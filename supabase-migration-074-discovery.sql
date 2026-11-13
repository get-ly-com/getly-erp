-- Run after supabase-migration-073.
-- Discovery: find companies showing a buying signal in public feeds, score them against the
-- company's own ideal customer, and send the good ones to CRM leads.
--
-- * Sources are public RSS/Atom feeds or JSON APIs that need no login. Only owners and admins add
--   or change them. The Next route /api/discovery/pull fetches a source and hands the items to
--   discovery.add_prospects, so the database never makes outside calls.
-- * /api/discovery/score asks the model to score new prospects (0-100) against the ideal customer
--   saved here, then writes the scores with discovery.save_scores. Without a model, nothing is
--   scored and prospects can still be added by hand.
-- * Adding a prospect creates a CRM lead (source "Discovery: <feed>") and links the two. Outreach
--   happens from CRM and Marketing, which already handle consent and unsubscribes.
CREATE SCHEMA IF NOT EXISTS discovery;
GRANT USAGE ON SCHEMA discovery TO authenticated;

DO $$
DECLARE current_list TEXT;
BEGIN
  SELECT substr(setting, length('pgrst.db_schemas=') + 1) INTO current_list
  FROM pg_roles, unnest(rolconfig) AS setting
  WHERE rolname = 'authenticator' AND setting LIKE 'pgrst.db_schemas=%';
  current_list := coalesce(nullif(current_list, ''), 'public, graphql_public');
  IF NOT ('discovery' = ANY (SELECT trim(x) FROM unnest(string_to_array(current_list, ',')) AS x)) THEN
    EXECUTE format('ALTER ROLE authenticator SET pgrst.db_schemas = %L', current_list || ', discovery');
  END IF;
END $$;

-- ============================================================================ Tables
CREATE TABLE discovery.profiles (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  ideal_customer TEXT NOT NULL DEFAULT '' CHECK (length(ideal_customer) <= 2000),
  offer TEXT NOT NULL DEFAULT '' CHECK (length(offer) <= 1000),
  min_score INT NOT NULL DEFAULT 60 CHECK (min_score BETWEEN 0 AND 100),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE discovery.sources (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  kind TEXT NOT NULL CHECK (kind IN ('rss', 'json')),
  url TEXT NOT NULL CHECK (url ~ '^https://' AND length(url) <= 500),
  -- JSON only: dot path to the list, and dot paths inside each item
  items_path TEXT NOT NULL DEFAULT '' CHECK (length(items_path) <= 120),
  fields JSONB NOT NULL DEFAULT '{}'::jsonb,
  active BOOLEAN NOT NULL DEFAULT true,
  last_pulled_at TIMESTAMPTZ,
  last_found INT,
  last_error TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, url)
);

CREATE TABLE discovery.prospects (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source_id UUID REFERENCES discovery.sources(id) ON DELETE SET NULL,
  external_id TEXT NOT NULL CHECK (length(external_id) <= 500),
  company TEXT NOT NULL CHECK (length(btrim(company)) BETWEEN 1 AND 200),
  website TEXT CHECK (length(website) <= 500),
  signal TEXT CHECK (length(signal) <= 1000),
  link TEXT CHECK (length(link) <= 500),
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'scored', 'added', 'dismissed')),
  score INT CHECK (score BETWEEN 0 AND 100),
  reason TEXT CHECK (length(reason) <= 500),
  lead_id UUID REFERENCES crm.leads(id) ON DELETE SET NULL,
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, source_id, external_id)
);
CREATE INDEX idx_discovery_prospects_tenant ON discovery.prospects (tenant_id, status, score DESC NULLS LAST, created_at DESC);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['profiles', 'sources', 'prospects'] LOOP
    EXECUTE format('ALTER TABLE discovery.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON discovery.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON discovery.%I TO authenticated', t);
  END LOOP;
END $$;

-- ============================================================================ Reading
CREATE FUNCTION discovery.overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT; result JSON;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT json_build_object(
    'role', r,
    'profile', (SELECT json_build_object('ideal_customer', ideal_customer, 'offer', offer, 'min_score', min_score, 'updated_at', updated_at)
      FROM discovery.profiles WHERE tenant_id = p_tenant),
    'sources', coalesce((SELECT json_agg(json_build_object('id', s.id, 'name', s.name, 'kind', s.kind, 'url', s.url,
        'items_path', s.items_path, 'fields', s.fields, 'active', s.active, 'last_pulled_at', s.last_pulled_at,
        'last_found', s.last_found, 'last_error', s.last_error,
        'prospects', (SELECT count(*) FROM discovery.prospects p WHERE p.source_id = s.id),
        'added', (SELECT count(*) FROM discovery.prospects p WHERE p.source_id = s.id AND p.status = 'added')) ORDER BY s.created_at)
      FROM discovery.sources s WHERE s.tenant_id = p_tenant), '[]'::json),
    'prospects', coalesce((SELECT json_agg(x) FROM (
      SELECT p.id, p.company, p.website, p.signal, p.link, p.status, p.score, p.reason, p.lead_id, p.created_at, s.name AS source
      FROM discovery.prospects p LEFT JOIN discovery.sources s ON s.id = p.source_id
      WHERE p.tenant_id = p_tenant AND p.status <> 'dismissed'
      ORDER BY (p.status = 'added'), p.score DESC NULLS LAST, p.created_at DESC LIMIT 300) x), '[]'::json),
    'counts', (SELECT json_build_object(
      'new', count(*) FILTER (WHERE status = 'new'),
      'scored', count(*) FILTER (WHERE status = 'scored'),
      'hot', count(*) FILTER (WHERE status = 'scored' AND score >= coalesce((SELECT min_score FROM discovery.profiles WHERE tenant_id = p_tenant), 60)),
      'added', count(*) FILTER (WHERE status = 'added'),
      'dismissed', count(*) FILTER (WHERE status = 'dismissed'))
      FROM discovery.prospects WHERE tenant_id = p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

-- What the pull route needs to fetch one source
CREATE FUNCTION discovery.get_source(p_tenant UUID, p_source UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT json_build_object('id', id, 'name', name, 'kind', kind, 'url', url, 'items_path', items_path, 'fields', fields, 'active', active)
    INTO result FROM discovery.sources WHERE id = p_source AND tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Source not found'; END IF;
  RETURN result;
END;
$$;

-- What the score route sends to the model: the ideal customer and the newest unscored prospects
CREATE FUNCTION discovery.to_score(p_tenant UUID, p_limit INT DEFAULT 25)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'ideal_customer', coalesce((SELECT ideal_customer FROM discovery.profiles WHERE tenant_id = p_tenant), ''),
    'offer', coalesce((SELECT offer FROM discovery.profiles WHERE tenant_id = p_tenant), ''),
    'prospects', coalesce((SELECT json_agg(json_build_object('id', id, 'company', company, 'website', website, 'signal', signal)) FROM (
      SELECT id, company, website, signal FROM discovery.prospects
      WHERE tenant_id = p_tenant AND status = 'new' ORDER BY created_at DESC LIMIT least(greatest(p_limit, 1), 50)) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================================ Writing
CREATE FUNCTION discovery.save_profile(p_tenant UUID, p_ideal TEXT, p_offer TEXT, p_min_score INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(coalesce(p_ideal, '')) > 2000 THEN RAISE EXCEPTION 'Keep the ideal customer under 2,000 characters'; END IF;
  IF length(coalesce(p_offer, '')) > 1000 THEN RAISE EXCEPTION 'Keep what you sell under 1,000 characters'; END IF;
  INSERT INTO discovery.profiles (tenant_id, ideal_customer, offer, min_score, updated_by, updated_at)
  VALUES (p_tenant, btrim(coalesce(p_ideal, '')), btrim(coalesce(p_offer, '')), least(greatest(coalesce(p_min_score, 60), 0), 100), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET ideal_customer = EXCLUDED.ideal_customer, offer = EXCLUDED.offer,
    min_score = EXCLUDED.min_score, updated_by = EXCLUDED.updated_by, updated_at = now();
END;
$$;

CREATE FUNCTION discovery.save_source(p_tenant UUID, p_source UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_id UUID; v_url TEXT := btrim(coalesce(p_data->>'url', '')); v_kind TEXT := coalesce(p_data->>'kind', 'rss');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_url !~ '^https://[^/\s]+' THEN RAISE EXCEPTION 'Use a full web address starting with https://'; END IF;
  IF v_kind NOT IN ('rss', 'json') THEN RAISE EXCEPTION 'Choose RSS or JSON'; END IF;
  IF length(btrim(coalesce(p_data->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Give the source a name'; END IF;
  IF p_source IS NULL THEN
    INSERT INTO discovery.sources (tenant_id, name, kind, url, items_path, fields, created_by)
    VALUES (p_tenant, btrim(p_data->>'name'), v_kind, v_url, btrim(coalesce(p_data->>'items_path', '')),
      coalesce(p_data->'fields', '{}'::jsonb), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE discovery.sources SET name = btrim(p_data->>'name'), kind = v_kind, url = v_url,
      items_path = btrim(coalesce(p_data->>'items_path', '')), fields = coalesce(p_data->'fields', '{}'::jsonb),
      active = coalesce((p_data->>'active')::boolean, active)
    WHERE id = p_source AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Source not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION discovery.delete_source(p_tenant UUID, p_source UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM discovery.prospects WHERE source_id = p_source AND tenant_id = p_tenant AND status IN ('new', 'scored', 'dismissed');
  DELETE FROM discovery.sources WHERE id = p_source AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Source not found'; END IF;
END;
$$;

-- Items from one pull: [{external_id, company, website, signal, link}]. Ones already seen are skipped.
CREATE FUNCTION discovery.add_prospects(p_tenant UUID, p_source UUID, p_items JSONB, p_error TEXT DEFAULT NULL)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE added INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM discovery.sources WHERE id = p_source AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Source not found'; END IF;
  IF p_error IS NULL AND jsonb_typeof(coalesce(p_items, '[]'::jsonb)) = 'array' THEN
    WITH ins AS (
      INSERT INTO discovery.prospects (tenant_id, source_id, external_id, company, website, signal, link)
      SELECT p_tenant, p_source, left(i->>'external_id', 500), left(btrim(i->>'company'), 200),
        nullif(left(i->>'website', 500), ''), nullif(left(i->>'signal', 1000), ''), nullif(left(i->>'link', 500), '')
      FROM jsonb_array_elements(p_items) i
      WHERE length(btrim(coalesce(i->>'company', ''))) > 0 AND length(coalesce(i->>'external_id', '')) > 0
      LIMIT 200
      ON CONFLICT (tenant_id, source_id, external_id) DO NOTHING
      RETURNING 1)
    SELECT count(*) INTO added FROM ins;
  END IF;
  UPDATE discovery.sources SET last_pulled_at = now(), last_found = CASE WHEN p_error IS NULL THEN added END,
    last_error = left(p_error, 300)
  WHERE id = p_source;
  RETURN added;
END;
$$;

-- Scores from the model: [{id, score, reason}]
CREATE FUNCTION discovery.save_scores(p_tenant UUID, p_scores JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE discovery.prospects p SET status = 'scored',
    score = least(greatest((s->>'score')::int, 0), 100), reason = left(s->>'reason', 500)
  FROM jsonb_array_elements(coalesce(p_scores, '[]'::jsonb)) s
  WHERE p.tenant_id = p_tenant AND p.status = 'new' AND p.id::text = s->>'id' AND (s->>'score') ~ '^\d{1,3}$';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

CREATE FUNCTION discovery.add_to_crm(p_tenant UUID, p_prospect UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p discovery.prospects; src TEXT; v_lead UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM discovery.prospects WHERE id = p_prospect AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  IF p.status = 'added' THEN RETURN p.lead_id; END IF;
  SELECT name INTO src FROM discovery.sources WHERE id = p.source_id;
  INSERT INTO crm.leads (tenant_id, name, company_name, source, notes, owner_id)
  VALUES (p_tenant, p.company, p.company, left('Discovery: ' || coalesce(src, 'feed'), 120),
    concat_ws(E'\n', p.signal, nullif(p.website, ''), nullif(p.link, ''),
      CASE WHEN p.score IS NOT NULL THEN format('Fit score %s/100: %s', p.score, coalesce(p.reason, '')) END),
    auth.uid())
  RETURNING id INTO v_lead;
  UPDATE discovery.prospects SET status = 'added', lead_id = v_lead, decided_by = auth.uid(), decided_at = now() WHERE id = p_prospect;
  RETURN v_lead;
END;
$$;

CREATE FUNCTION discovery.dismiss(p_tenant UUID, p_prospect UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE discovery.prospects SET status = 'dismissed', decided_by = auth.uid(), decided_at = now()
  WHERE id = p_prospect AND tenant_id = p_tenant AND status <> 'added';
  IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
END;
$$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['overview(UUID)', 'get_source(UUID, UUID)', 'to_score(UUID, INT)', 'save_profile(UUID, TEXT, TEXT, INT)',
    'save_source(UUID, UUID, JSONB)', 'delete_source(UUID, UUID)', 'add_prospects(UUID, UUID, JSONB, TEXT)',
    'save_scores(UUID, JSONB)', 'add_to_crm(UUID, UUID)', 'dismiss(UUID, UUID)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION discovery.%s FROM public, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION discovery.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';
