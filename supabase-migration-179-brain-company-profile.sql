-- Run after supabase-migration-178.
-- The Brain reads the company profile the Setup Assistant saved (website research, competitors,
-- where-you-can-win moves) so its ideas are grounded in the company's market, not only its numbers.
-- Service role only, like brain.company_facts. Returns NULL when there is no profile yet.
CREATE OR REPLACE FUNCTION brain.company_profile(p_tenant UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'website', website,
    'summary', profile->>'summary',
    'industry', profile->>'industry',
    'country', profile->>'country',
    'offerings', profile->'offerings',
    'customers', profile->>'customers',
    'business_model', profile->>'business_model',
    'channels', profile->'channels',
    'competitors', (SELECT coalesce(json_agg(json_build_object('name', c->>'name', 'strength', c->>'strength', 'weakness', c->>'weakness')), '[]'::json)
                    FROM (SELECT c FROM jsonb_array_elements(competitors) AS c LIMIT 8) AS t),
    'position', edge->>'position',
    'gaps', edge->'gaps',
    'moves', edge->'moves',
    'focus_modules', modules,
    'updated_at', updated_at)
  FROM accounting.company_profiles WHERE tenant_id = p_tenant;
$$;

REVOKE ALL ON FUNCTION brain.company_profile(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION brain.company_profile(UUID) TO service_role;
