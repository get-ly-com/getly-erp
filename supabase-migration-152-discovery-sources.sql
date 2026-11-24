-- 152: Discovery source connectors. A per-company registry of public and bring-your-own-key data
-- sources (registries, maps, buying signals, contact enrichment) that feed discovery.prospects with
-- evidence rows. Keys live in Vault and are only handed to this server (EINVOICE_SERVER_KEY), one
-- run at a time. Every run is counted against a per-company daily cap here in SQL, and every
-- outbound call is logged.

-- Prospects found by a connector carry its code (source_id stays NULL, it points at feeds)
ALTER TABLE discovery.prospects ADD COLUMN IF NOT EXISTS connector_code TEXT CHECK (length(connector_code) <= 40);
CREATE UNIQUE INDEX IF NOT EXISTS discovery_prospects_connector_ext_idx
  ON discovery.prospects (tenant_id, connector_code, external_id) WHERE connector_code IS NOT NULL;

CREATE TABLE IF NOT EXISTS discovery.source_connectors (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code IN ('companies_house', 'opencorporates', 'sec_edgar', 'eu_vies', 'google_places', 'osm_overpass',
    'news_rss', 'job_boards', 'apollo', 'snov', 'dropcontact')),
  is_active BOOLEAN NOT NULL DEFAULT false,
  config JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(config) = 'object' AND length(config::text) <= 4000),
  secret_id UUID,
  daily_cap INT NOT NULL DEFAULT 50 CHECK (daily_cap BETWEEN 0 AND 5000),
  used_today INT NOT NULL DEFAULT 0,
  used_on DATE,
  runs INT NOT NULL DEFAULT 0,
  last_run_at TIMESTAMPTZ,
  last_found INT,
  last_error TEXT CHECK (length(last_error) <= 300),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
ALTER TABLE discovery.source_connectors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discovery.source_connectors FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS discovery.source_calls (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  host TEXT CHECK (length(host) <= 200),
  ok BOOLEAN NOT NULL,
  http_status INT,
  ms INT,
  found INT,
  error TEXT CHECK (length(error) <= 300),
  is_test BOOLEAN NOT NULL DEFAULT false,
  called_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS discovery_source_calls_idx ON discovery.source_calls (tenant_id, code, created_at DESC);
ALTER TABLE discovery.source_calls ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discovery.source_calls FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS discovery.prospect_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prospect_id UUID NOT NULL REFERENCES discovery.prospects(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('registry', 'place', 'news', 'hiring', 'contact', 'vat', 'other')),
  summary TEXT NOT NULL CHECK (length(summary) BETWEEN 1 AND 1000),
  url TEXT CHECK (url ~ '^https?://' AND length(url) <= 1000),
  data JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (length(data::text) <= 8000),
  found_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS discovery_evidence_prospect_idx ON discovery.prospect_evidence (tenant_id, prospect_id);
CREATE UNIQUE INDEX IF NOT EXISTS discovery_evidence_dedupe_idx ON discovery.prospect_evidence (prospect_id, code, md5(summary || coalesce(url, '')));
ALTER TABLE discovery.prospect_evidence ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON discovery.prospect_evidence;
CREATE POLICY member_rows ON discovery.prospect_evidence FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = auth.uid()));
REVOKE ALL ON discovery.prospect_evidence FROM PUBLIC, anon;
GRANT SELECT ON discovery.prospect_evidence TO authenticated;

-- Which sources need a key (the page and the server both read this)
CREATE OR REPLACE FUNCTION discovery.source_needs_key(p_code TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT p_code IN ('companies_house', 'opencorporates', 'google_places', 'apollo', 'snov', 'dropcontact');
$$;

CREATE OR REPLACE FUNCTION discovery.is_admin(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'));
$$;

CREATE OR REPLACE FUNCTION discovery.source_connectors_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'can_manage', discovery.is_admin(p_tenant),
    'connectors', (SELECT coalesce(json_agg(json_build_object(
        'code', c.code, 'is_active', c.is_active, 'config', c.config, 'has_key', c.secret_id IS NOT NULL,
        'daily_cap', c.daily_cap, 'used_today', CASE WHEN c.used_on = current_date THEN c.used_today ELSE 0 END,
        'runs', c.runs, 'last_run_at', c.last_run_at, 'last_found', c.last_found, 'last_error', c.last_error,
        'updated_at', c.updated_at,
        'found_total', (SELECT count(*) FROM discovery.prospects p WHERE p.tenant_id = p_tenant AND p.connector_code = c.code)
      ) ORDER BY c.code), '[]'::json) FROM discovery.source_connectors c WHERE c.tenant_id = p_tenant),
    'calls', (SELECT coalesce(json_agg(json_build_object('code', x.code, 'host', x.host, 'ok', x.ok, 'http_status', x.http_status,
        'ms', x.ms, 'found', x.found, 'error', x.error, 'is_test', x.is_test, 'at', x.created_at) ORDER BY x.created_at DESC), '[]'::json)
      FROM (SELECT * FROM discovery.source_calls k WHERE k.tenant_id = p_tenant ORDER BY k.created_at DESC LIMIT 40) x));
END;
$$;

-- Owners and admins only. p_secret: NULL keeps the key, '' removes it, anything else is stored in Vault.
CREATE OR REPLACE FUNCTION discovery.save_source_connector(p_tenant UUID, p_code TEXT, p_active BOOLEAN DEFAULT NULL,
  p_config JSONB DEFAULT NULL, p_daily_cap INT DEFAULT NULL, p_secret TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE old UUID;
BEGIN
  IF NOT discovery.is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change data sources' USING ERRCODE = '42501'; END IF;
  IF p_code NOT IN ('companies_house', 'opencorporates', 'sec_edgar', 'eu_vies', 'google_places', 'osm_overpass',
    'news_rss', 'job_boards', 'apollo', 'snov', 'dropcontact') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF p_config IS NOT NULL AND (jsonb_typeof(p_config) <> 'object' OR length(p_config::text) > 4000) THEN RAISE EXCEPTION 'Those settings are too long'; END IF;
  IF p_daily_cap IS NOT NULL AND (p_daily_cap < 0 OR p_daily_cap > 5000) THEN RAISE EXCEPTION 'Pick a daily limit between 0 and 5000'; END IF;
  IF p_secret IS NOT NULL AND p_secret <> '' AND (length(btrim(p_secret)) < 8 OR length(btrim(p_secret)) > 400 OR btrim(p_secret) ~ '\s') THEN
    RAISE EXCEPTION 'That doesn’t look like an API key. Copy it again from the provider’s site.';
  END IF;
  IF p_secret IS NOT NULL AND p_secret <> '' AND NOT discovery.source_needs_key(p_code) THEN RAISE EXCEPTION 'This source doesn’t need a key'; END IF;
  INSERT INTO discovery.source_connectors (tenant_id, code, is_active, config, daily_cap, updated_by)
    VALUES (p_tenant, p_code, coalesce(p_active, false), coalesce(p_config, '{}'::jsonb),
      coalesce(p_daily_cap, CASE WHEN discovery.source_needs_key(p_code) THEN 20 ELSE 50 END), auth.uid())
    ON CONFLICT (tenant_id, code) DO UPDATE SET
      is_active = coalesce(p_active, discovery.source_connectors.is_active),
      config = coalesce(p_config, discovery.source_connectors.config),
      daily_cap = coalesce(p_daily_cap, discovery.source_connectors.daily_cap),
      updated_by = auth.uid(), updated_at = now();
  SELECT secret_id INTO old FROM discovery.source_connectors WHERE tenant_id = p_tenant AND code = p_code;
  IF p_secret = '' AND old IS NOT NULL THEN
    UPDATE discovery.source_connectors SET secret_id = NULL, is_active = false, last_error = NULL WHERE tenant_id = p_tenant AND code = p_code;
    DELETE FROM vault.secrets WHERE id = old;
  ELSIF p_secret IS NOT NULL AND p_secret <> '' THEN
    IF old IS NOT NULL THEN PERFORM vault.update_secret(old, btrim(p_secret));
    ELSE
      UPDATE discovery.source_connectors SET secret_id = vault.create_secret(btrim(p_secret), 'discovery_source_' || p_code || '_' || p_tenant || '_' || gen_random_uuid(), 'Discovery source key')
        WHERE tenant_id = p_tenant AND code = p_code;
    END IF;
    UPDATE discovery.source_connectors SET last_error = NULL WHERE tenant_id = p_tenant AND code = p_code;
  END IF;
  IF p_active AND discovery.source_needs_key(p_code)
     AND (SELECT secret_id FROM discovery.source_connectors WHERE tenant_id = p_tenant AND code = p_code) IS NULL THEN
    RAISE EXCEPTION 'Add your API key before switching this source on';
  END IF;
END;
$$;

-- Server only: reserves one run against today's cap and hands the key, settings and a contact
-- address (for providers like SEC that want one in the User-Agent) to the server for one run.
CREATE OR REPLACE FUNCTION discovery.source_server_begin(p_key TEXT, p_tenant UUID, p_code TEXT, p_test BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c discovery.source_connectors; v_secret TEXT; v_email TEXT; v_name TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Viewers can’t run data sources' USING ERRCODE = '42501';
  END IF;
  -- Lock the row so two runs at once can't both slip under the cap
  SELECT * INTO c FROM discovery.source_connectors WHERE tenant_id = p_tenant AND code = p_code FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set this source up first'; END IF;
  IF NOT c.is_active AND NOT p_test THEN RAISE EXCEPTION 'This source is switched off'; END IF;
  IF discovery.source_needs_key(p_code) AND c.secret_id IS NULL THEN RAISE EXCEPTION 'Add your API key for this source first'; END IF;
  IF c.used_on IS DISTINCT FROM current_date THEN c.used_today := 0; END IF;
  IF c.used_today >= c.daily_cap THEN
    RAISE EXCEPTION 'This source has reached its daily limit of % runs. Raise the limit or try again tomorrow.', c.daily_cap;
  END IF;
  UPDATE discovery.source_connectors SET used_today = c.used_today + 1, used_on = current_date WHERE id = c.id;
  IF c.secret_id IS NOT NULL THEN SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id; END IF;
  SELECT u.email INTO v_email FROM auth.users u WHERE u.id = auth.uid();
  SELECT t.name INTO v_name FROM public.tenants t WHERE t.id = p_tenant;
  RETURN json_build_object('code', c.code, 'config', c.config, 'secret', v_secret,
    'contact_email', coalesce(nullif(c.config->>'contact_email', ''), v_email), 'company_name', v_name);
END;
$$;

-- Server only: one row per outbound call
CREATE OR REPLACE FUNCTION discovery.source_server_log(p_key TEXT, p_tenant UUID, p_code TEXT, p_host TEXT, p_ok BOOLEAN,
  p_status INT, p_ms INT, p_found INT, p_error TEXT, p_test BOOLEAN DEFAULT false)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  INSERT INTO discovery.source_calls (tenant_id, code, host, ok, http_status, ms, found, error, is_test, called_by)
    VALUES (p_tenant, left(p_code, 40), left(p_host, 200), coalesce(p_ok, false), p_status, p_ms, p_found, left(p_error, 300), coalesce(p_test, false), auth.uid());
END;
$$;

-- Server only: marks the end of a run on the connector
CREATE OR REPLACE FUNCTION discovery.source_server_finish(p_key TEXT, p_tenant UUID, p_code TEXT, p_found INT, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE discovery.source_connectors SET runs = runs + 1, last_run_at = now(),
    last_found = CASE WHEN p_error IS NULL THEN p_found END, last_error = left(p_error, 300)
  WHERE tenant_id = p_tenant AND code = p_code;
END;
$$;

-- Saves prospects and their evidence. Items:
--   { external_id, company, website?, signal?, link?, prospect_id?, evidence: [{ kind, summary, url?, data? }] }
-- prospect_id attaches evidence to a prospect that already exists (signals and enrichment for a known company).
CREATE OR REPLACE FUNCTION discovery.save_source_results(p_tenant UUID, p_code TEXT, p_items JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE item JSONB; ev JSONB; v_id UUID; added INT := 0; evidence INT := 0; n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Viewers can’t save prospects' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM discovery.source_connectors WHERE tenant_id = p_tenant AND code = p_code) THEN RAISE EXCEPTION 'Source not found'; END IF;
  IF jsonb_typeof(coalesce(p_items, '[]')) <> 'array' OR jsonb_array_length(coalesce(p_items, '[]')) > 200 THEN RAISE EXCEPTION 'Too many results at once'; END IF;
  FOR item IN SELECT e FROM jsonb_array_elements(coalesce(p_items, '[]')) e LOOP
    v_id := NULL;
    IF coalesce(item->>'prospect_id', '') ~ '^[0-9a-f-]{36}$' THEN
      SELECT p.id INTO v_id FROM discovery.prospects p WHERE p.id = (item->>'prospect_id')::uuid AND p.tenant_id = p_tenant;
    END IF;
    IF v_id IS NULL THEN
      CONTINUE WHEN length(btrim(coalesce(item->>'company', ''))) = 0 OR length(coalesce(item->>'external_id', '')) = 0;
      INSERT INTO discovery.prospects (tenant_id, connector_code, external_id, company, website, signal, link)
        VALUES (p_tenant, p_code, left(item->>'external_id', 500), left(btrim(item->>'company'), 200),
          nullif(left(item->>'website', 500), ''), nullif(left(item->>'signal', 1000), ''),
          CASE WHEN coalesce(item->>'link', '') ~ '^https?://' THEN left(item->>'link', 500) END)
        ON CONFLICT (tenant_id, connector_code, external_id) WHERE connector_code IS NOT NULL DO NOTHING
        RETURNING id INTO v_id;
      IF v_id IS NOT NULL THEN added := added + 1;
      ELSE SELECT p.id INTO v_id FROM discovery.prospects p WHERE p.tenant_id = p_tenant AND p.connector_code = p_code AND p.external_id = left(item->>'external_id', 500);
      END IF;
    END IF;
    CONTINUE WHEN v_id IS NULL;
    FOR ev IN SELECT e FROM jsonb_array_elements(CASE WHEN jsonb_typeof(item->'evidence') = 'array' THEN item->'evidence' ELSE '[]'::jsonb END) e LOOP
      CONTINUE WHEN length(btrim(coalesce(ev->>'summary', ''))) = 0;
      INSERT INTO discovery.prospect_evidence (tenant_id, prospect_id, code, kind, summary, url, data)
        VALUES (p_tenant, v_id, p_code,
          CASE WHEN ev->>'kind' IN ('registry', 'place', 'news', 'hiring', 'contact', 'vat') THEN ev->>'kind' ELSE 'other' END,
          left(btrim(ev->>'summary'), 1000),
          CASE WHEN coalesce(ev->>'url', '') ~ '^https?://' THEN left(ev->>'url', 1000) END,
          CASE WHEN jsonb_typeof(ev->'data') = 'object' AND length((ev->'data')::text) <= 8000 THEN ev->'data' ELSE '{}'::jsonb END)
        ON CONFLICT DO NOTHING;
      GET DIAGNOSTICS n = ROW_COUNT; evidence := evidence + n;
    END LOOP;
  END LOOP;
  RETURN json_build_object('added', added, 'evidence', evidence);
END;
$$;

-- Contacts from Apollo / Snov.io / Dropcontact go into the same discovery.contacts list as Hunter's
CREATE OR REPLACE FUNCTION discovery.save_source_contacts(p_tenant UUID, p_code TEXT, p_domain TEXT, p_company TEXT, p_prospect UUID, p_rows JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_domain TEXT := discovery.clean_domain(p_domain); item JSONB; v_email TEXT; saved INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_code NOT IN ('apollo', 'snov', 'dropcontact') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF v_domain IS NULL OR v_domain !~ '^[a-z0-9.-]+\.[a-z]{2,}$' THEN RAISE EXCEPTION 'Enter a company website, like acme.com'; END IF;
  IF p_prospect IS NOT NULL AND NOT EXISTS (SELECT 1 FROM discovery.prospects p WHERE p.id = p_prospect AND p.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  IF jsonb_typeof(coalesce(p_rows, '[]')) <> 'array' OR jsonb_array_length(coalesce(p_rows, '[]')) > 100 THEN RAISE EXCEPTION 'Too many people at once'; END IF;
  FOR item IN SELECT e FROM jsonb_array_elements(coalesce(p_rows, '[]')) e LOOP
    v_email := lower(btrim(coalesce(item->>'email', '')));
    CONTINUE WHEN v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254;
    INSERT INTO discovery.contacts AS c (tenant_id, prospect_id, domain, company, name, title, email, confidence, verified, verify_status, source, created_by)
      VALUES (p_tenant, p_prospect, v_domain, left(nullif(btrim(p_company), ''), 200), left(nullif(btrim(item->>'name'), ''), 200),
        left(nullif(btrim(item->>'title'), ''), 200), v_email,
        CASE WHEN jsonb_typeof(item->'confidence') = 'number' THEN least(100, greatest(0, (item->>'confidence')::numeric::int)) END,
        CASE item->>'verify_status' WHEN 'valid' THEN true WHEN 'invalid' THEN false END,
        left(nullif(item->>'verify_status', ''), 40), p_code, auth.uid())
      ON CONFLICT (tenant_id, email) DO UPDATE SET
        name = coalesce(c.name, EXCLUDED.name), title = coalesce(c.title, EXCLUDED.title),
        confidence = coalesce(EXCLUDED.confidence, c.confidence), prospect_id = coalesce(c.prospect_id, EXCLUDED.prospect_id);
    saved := saved + 1;
  END LOOP;
  RETURN saved;
END;
$$;

-- Evidence for one prospect (the Discovery pages can show it)
CREATE OR REPLACE FUNCTION discovery.prospect_evidence_list(p_tenant UUID, p_prospect UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', e.id, 'code', e.code, 'kind', e.kind, 'summary', e.summary, 'url', e.url,
    'data', e.data, 'found_at', e.found_at) ORDER BY e.found_at DESC), '[]'::json)
    FROM discovery.prospect_evidence e WHERE e.tenant_id = p_tenant AND e.prospect_id = p_prospect);
END;
$$;

REVOKE ALL ON FUNCTION discovery.source_needs_key(TEXT), discovery.is_admin(UUID), discovery.source_connectors_list(UUID),
  discovery.save_source_connector(UUID, TEXT, BOOLEAN, JSONB, INT, TEXT), discovery.source_server_begin(TEXT, UUID, TEXT, BOOLEAN),
  discovery.source_server_log(TEXT, UUID, TEXT, TEXT, BOOLEAN, INT, INT, INT, TEXT, BOOLEAN), discovery.source_server_finish(TEXT, UUID, TEXT, INT, TEXT),
  discovery.save_source_results(UUID, TEXT, JSONB), discovery.save_source_contacts(UUID, TEXT, TEXT, TEXT, UUID, JSONB),
  discovery.prospect_evidence_list(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.source_needs_key(TEXT), discovery.is_admin(UUID), discovery.source_connectors_list(UUID),
  discovery.save_source_connector(UUID, TEXT, BOOLEAN, JSONB, INT, TEXT), discovery.source_server_begin(TEXT, UUID, TEXT, BOOLEAN),
  discovery.source_server_log(TEXT, UUID, TEXT, TEXT, BOOLEAN, INT, INT, INT, TEXT, BOOLEAN), discovery.source_server_finish(TEXT, UUID, TEXT, INT, TEXT),
  discovery.save_source_results(UUID, TEXT, JSONB), discovery.save_source_contacts(UUID, TEXT, TEXT, TEXT, UUID, JSONB),
  discovery.prospect_evidence_list(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
