-- 4507: let the public website (erpjoy.com one-box builder) run the trade search.
-- Visitors (anon) have no access to the core schema, so core.find_industry cannot be reached from the site.
-- This wrapper in public runs only that search over the public trade list. It reads no company data,
-- caps the input length, and is the only thing granted to anon here.

CREATE OR REPLACE FUNCTION public.erpjoy_find_trade(p_text text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT core.find_industry(left(coalesce(p_text, ''), 200));
$function$;

REVOKE ALL ON FUNCTION public.erpjoy_find_trade(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.erpjoy_find_trade(text) TO anon, authenticated;
