-- Fix for migration 155: Stripe calls the issuing webhook with nobody signed in (the anon role),
-- and anon has no USAGE on the spend schema, so every call failed and every authorization would
-- have been declined. Opening the whole schema would also expose spend helper functions to the
-- internet, so instead these three public wrappers are the only way in. Each one only passes
-- through to the spend function, which still refuses anything without the server key.

CREATE OR REPLACE FUNCTION public.spend_issuing_webhook_secret(p_key TEXT, p_tenant UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$ SELECT spend.issuing_webhook_secret(p_key, p_tenant); $$;

CREATE OR REPLACE FUNCTION public.spend_issuing_decide(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$ SELECT spend.issuing_decide(p_key, p_tenant, p_data); $$;

CREATE OR REPLACE FUNCTION public.spend_issuing_record_txn(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$ SELECT spend.issuing_record_txn(p_key, p_tenant, p_data); $$;

REVOKE ALL ON FUNCTION public.spend_issuing_webhook_secret(TEXT, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.spend_issuing_decide(TEXT, UUID, JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.spend_issuing_record_txn(TEXT, UUID, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.spend_issuing_webhook_secret(TEXT, UUID) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.spend_issuing_decide(TEXT, UUID, JSONB) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.spend_issuing_record_txn(TEXT, UUID, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- Same problem for the nightly Discovery research (migration 151): pg_cron calls the route with
-- nobody signed in, and anon had no USAGE on discovery. Safe to grant: anon can execute only the two
-- server-key functions (research_srv_next / research_srv_finish) and has no table grants there.
GRANT USAGE ON SCHEMA discovery TO anon;
NOTIFY pgrst, 'reload schema';
