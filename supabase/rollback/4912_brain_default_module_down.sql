-- Undo 4912's base list only. The rows switched on stay on (re-off them in Setup > Modules).
CREATE OR REPLACE FUNCTION core.base_modules()
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select array['access', 'analytics', 'assistant', 'countries', 'discuss', 'docs', 'import', 'industries',
    'integrations', 'mobile', 'morning', 'security', 'setup', 'team', 'templates', 'today'];
$function$;
