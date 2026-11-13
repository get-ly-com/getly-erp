-- Run after supabase-migration-177.
-- Company profile: what the Setup Assistant learned about a company from its website and
-- competitors (see /api/onboarding/research), after the owner checked and corrected it.
-- * One row per company. Members read it; any member can save it (the owner runs setup).
-- * Saving also fills Discovery's "what you sell" and "ideal customer" when those are still blank,
--   so prospect research starts from the same picture. It never overwrites what someone typed there.
-- * Competitors and sources are stored as given; the route already dropped unsourced claims.

CREATE TABLE IF NOT EXISTS accounting.company_profiles (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  website TEXT NOT NULL DEFAULT '' CHECK (length(website) <= 253),
  profile JSONB NOT NULL DEFAULT '{}'::jsonb,
  competitors JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(competitors) = 'array'),
  edge JSONB NOT NULL DEFAULT '{}'::jsonb,
  sources JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(sources) = 'array'),
  modules TEXT[] NOT NULL DEFAULT '{}',
  team_size TEXT NOT NULL DEFAULT '' CHECK (length(team_size) <= 20),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (pg_column_size(profile) + pg_column_size(competitors) + pg_column_size(edge) + pg_column_size(sources) < 200000)
);

ALTER TABLE accounting.company_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON accounting.company_profiles;
CREATE POLICY tenant_rows ON accounting.company_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.company_profiles TO authenticated;

CREATE OR REPLACE FUNCTION accounting.company_profile(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT json_build_object('website', website, 'profile', profile, 'competitors', competitors, 'edge', edge,
    'sources', sources, 'modules', modules, 'team_size', team_size, 'updated_at', updated_at)
    FROM accounting.company_profiles WHERE tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_company_profile(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_profile JSONB := coalesce(p_data->'profile', '{}'::jsonb);
  v_offer TEXT;
  v_ideal TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(coalesce(p_data->'competitors', '[]'::jsonb)) <> 'array' OR jsonb_typeof(coalesce(p_data->'sources', '[]'::jsonb)) <> 'array' THEN
    RAISE EXCEPTION 'Competitors and sources must be lists';
  END IF;

  INSERT INTO accounting.company_profiles (tenant_id, website, profile, competitors, edge, sources, modules, team_size, updated_by, updated_at)
  VALUES (p_tenant,
    left(lower(btrim(coalesce(p_data->>'website', ''))), 253),
    v_profile,
    coalesce(p_data->'competitors', '[]'::jsonb),
    coalesce(p_data->'edge', '{}'::jsonb),
    coalesce(p_data->'sources', '[]'::jsonb),
    coalesce(ARRAY(SELECT left(x, 40) FROM jsonb_array_elements_text(coalesce(p_data->'modules', '[]'::jsonb)) AS x LIMIT 60), '{}'),
    left(coalesce(p_data->>'team_size', ''), 20),
    auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET website = EXCLUDED.website, profile = EXCLUDED.profile, competitors = EXCLUDED.competitors,
    edge = EXCLUDED.edge, sources = EXCLUDED.sources, modules = EXCLUDED.modules, team_size = EXCLUDED.team_size,
    updated_by = EXCLUDED.updated_by, updated_at = now();

  -- Give Discovery the same starting picture, only where it is still blank
  v_offer := left(btrim(concat_ws('. ', nullif(v_profile->>'summary', ''),
    nullif((SELECT string_agg(x, ', ') FROM jsonb_array_elements_text(coalesce(v_profile->'offerings', '[]'::jsonb)) AS x), ''))), 1000);
  v_ideal := left(btrim(concat_ws('. ', nullif(v_profile->>'customers', ''), nullif(v_profile->>'business_model', ''))), 2000);
  IF to_regclass('discovery.profiles') IS NOT NULL AND (v_offer <> '' OR v_ideal <> '') THEN
    INSERT INTO discovery.profiles (tenant_id, ideal_customer, offer, updated_by, updated_at)
    VALUES (p_tenant, coalesce(v_ideal, ''), coalesce(v_offer, ''), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET
      ideal_customer = CASE WHEN discovery.profiles.ideal_customer = '' THEN EXCLUDED.ideal_customer ELSE discovery.profiles.ideal_customer END,
      offer = CASE WHEN discovery.profiles.offer = '' THEN EXCLUDED.offer ELSE discovery.profiles.offer END,
      updated_at = now();
  END IF;

  RETURN json_build_object('saved', true, 'competitors', jsonb_array_length(coalesce(p_data->'competitors', '[]'::jsonb)));
END;
$$;

REVOKE ALL ON FUNCTION accounting.company_profile(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.save_company_profile(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.company_profile(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_company_profile(UUID, JSONB) TO authenticated;
