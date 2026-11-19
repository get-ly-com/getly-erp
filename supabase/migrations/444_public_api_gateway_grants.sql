-- The api-gateway calls the public API functions with the anon key. api_list and api_get were
-- already open to anon, but api_log, api_allowed and api_create_once were service_role only, so
-- every call failed with "permission denied": nothing was logged, the monthly cap check failed
-- open, and POST /api/v1/contacts|leads could not work. Each function checks the gk_ key itself.
-- Applied to production 2026-11-17.
DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'integrations' AND p.proname IN ('api_log', 'api_allowed', 'api_create_once')
  LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f);
  END LOOP;
END $$;
