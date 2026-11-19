-- Run after supabase-migration-078.
-- Discovery agents: the discovery-service (backend/services/discovery-service) asks Claude to search
-- the web for real companies that fit a tenant's ideal customer, one agent per industry. It replaces
-- the separate "getly-discovery-workers" Railway project, which wrote to its own prospects and
-- agent_runs tables in another Supabase project. Everything now lands in the discovery.* tables:
--
-- * Each agent is one discovery.sources row with kind 'agent' and url 'agent://<code>'. Its
--   last_pulled_at / last_found / last_error are the run history the old agent_runs table kept.
-- * Found companies are discovery.prospects rows, already scored (the search returns a fit score),
--   so they show up in the Discovery page and go to CRM through discovery.add_to_crm as usual.
-- * Only the service role can call discovery.agent_save. There is no signed-in person in a
--   background run, so it skips the membership checks the other discovery functions make.

ALTER TABLE discovery.sources DROP CONSTRAINT IF EXISTS sources_kind_check;
ALTER TABLE discovery.sources ADD CONSTRAINT sources_kind_check CHECK (kind IN ('rss', 'json', 'agent'));
ALTER TABLE discovery.sources DROP CONSTRAINT IF EXISTS sources_url_check;
ALTER TABLE discovery.sources ADD CONSTRAINT sources_url_check CHECK (
  length(url) <= 500 AND (url ~ '^https://' OR (kind = 'agent' AND url ~ '^agent://[A-Z0-9-]{1,60}$')));

-- Agent sources are made by the service, not edited by people
CREATE OR REPLACE FUNCTION discovery.guard_agent_sources()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF auth.role() = 'authenticated' AND (NEW.kind = 'agent' OR (TG_OP = 'UPDATE' AND OLD.kind = 'agent')) THEN
    RAISE EXCEPTION 'Discovery agents are managed by Get-ly';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS guard_agent_sources ON discovery.sources;
CREATE TRIGGER guard_agent_sources BEFORE INSERT OR UPDATE ON discovery.sources
  FOR EACH ROW EXECUTE FUNCTION discovery.guard_agent_sources();

-- One agent run: makes the agent's source if needed, adds new prospects with their score, and
-- records the run on the source. p_items: [{company, website, signal, link, score, reason}]
CREATE OR REPLACE FUNCTION discovery.agent_save(p_tenant UUID, p_code TEXT, p_name TEXT, p_items JSONB, p_error TEXT DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_source UUID; added INT := 0;
BEGIN
  IF p_code !~ '^[A-Z0-9-]{1,60}$' THEN RAISE EXCEPTION 'Bad agent code'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = p_tenant) THEN RAISE EXCEPTION 'Tenant not found'; END IF;
  INSERT INTO discovery.sources (tenant_id, name, kind, url)
  VALUES (p_tenant, left(btrim(p_name), 80), 'agent', 'agent://' || p_code)
  ON CONFLICT (tenant_id, url) DO UPDATE SET name = EXCLUDED.name
  RETURNING id INTO v_source;

  IF p_error IS NULL AND jsonb_typeof(coalesce(p_items, '[]'::jsonb)) = 'array' THEN
    WITH ins AS (
      INSERT INTO discovery.prospects (tenant_id, source_id, external_id, company, website, signal, link, status, score, reason)
      SELECT p_tenant, v_source,
        -- the same company found twice by any agent is one prospect per agent; key on website, else name
        left(lower(coalesce(nullif(regexp_replace(i->>'website', '^https?://(www\.)?|/.*$', '', 'g'), ''), btrim(i->>'company'))), 500),
        left(btrim(i->>'company'), 200), nullif(left(i->>'website', 500), ''), nullif(left(i->>'signal', 1000), ''),
        nullif(left(i->>'link', 500), ''),
        CASE WHEN (i->>'score') ~ '^\d{1,3}$' THEN 'scored' ELSE 'new' END,
        CASE WHEN (i->>'score') ~ '^\d{1,3}$' THEN least((i->>'score')::int, 100) END,
        nullif(left(i->>'reason', 500), '')
      FROM jsonb_array_elements(p_items) i
      WHERE length(btrim(coalesce(i->>'company', ''))) > 0
      LIMIT 50
      ON CONFLICT (tenant_id, source_id, external_id) DO NOTHING
      RETURNING 1)
    SELECT count(*) INTO added FROM ins;
  END IF;

  UPDATE discovery.sources SET last_pulled_at = now(), last_found = CASE WHEN p_error IS NULL THEN added END,
    last_error = left(p_error, 300)
  WHERE id = v_source;
  RETURN json_build_object('source', v_source, 'added', added);
END;
$$;

-- What a run needs: the tenant's ideal customer and the companies this agent already has, to skip
CREATE OR REPLACE FUNCTION discovery.agent_context(p_tenant UUID, p_code TEXT)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'ideal_customer', coalesce((SELECT ideal_customer FROM discovery.profiles WHERE tenant_id = p_tenant), ''),
    'offer', coalesce((SELECT offer FROM discovery.profiles WHERE tenant_id = p_tenant), ''),
    'known', coalesce((SELECT json_agg(p.company) FROM (
      SELECT p.company FROM discovery.prospects p JOIN discovery.sources s ON s.id = p.source_id
      WHERE p.tenant_id = p_tenant AND s.url = 'agent://' || p_code ORDER BY p.created_at DESC LIMIT 300) p), '[]'::json),
    'runs', coalesce((SELECT json_agg(json_build_object('code', substr(url, 9), 'name', name, 'last_pulled_at', last_pulled_at,
        'last_found', last_found, 'last_error', last_error)) FROM discovery.sources WHERE tenant_id = p_tenant AND kind = 'agent'), '[]'::json)
  );
$$;

REVOKE ALL ON FUNCTION discovery.agent_save(UUID, TEXT, TEXT, JSONB, TEXT) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION discovery.agent_context(UUID, TEXT) FROM public, anon, authenticated;
GRANT USAGE ON SCHEMA discovery TO service_role;
GRANT EXECUTE ON FUNCTION discovery.agent_save(UUID, TEXT, TEXT, JSONB, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION discovery.agent_context(UUID, TEXT) TO service_role;

NOTIFY pgrst, 'reload schema';
