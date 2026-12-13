-- 4912: My work and AI staff live under Brain. The module picker (12-11/12-12)
-- saved Brain as off in 9 of 12 companies, and Brain was not a base module,
-- so the new screens showed "Brain is switched off". Founder 2026-12-13:
-- switch it on for every company and make it a default.
CREATE OR REPLACE FUNCTION core.base_modules()
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select array['access', 'analytics', 'assistant', 'brain', 'countries', 'discuss', 'docs', 'import', 'industries',
    'integrations', 'mobile', 'morning', 'security', 'setup', 'team', 'templates', 'today'];
$function$;

UPDATE accounting.tenant_modules
   SET enabled = true, source = 'admin', updated_at = now()
 WHERE core.module_alias(module_key) = 'brain' AND NOT enabled;
