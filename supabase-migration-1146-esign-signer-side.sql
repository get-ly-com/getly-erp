-- 1146: the signer's side of e-signatures, through the Supabase Edge Function "esign"
-- (supabase/functions/esign). The database functions (docs.sign_open / sign_submit / sign_decline / sign_audit /
-- sign_finalized) already existed; nothing called them, so a signer had no page to sign on and no signed copy or
-- certificate was ever made. The Edge Function runs with the service role inside Supabase (no new secrets on Vercel or
-- Railway) and records the real client IP and browser from the request.
-- This adds the one check its "finalize" retry needs: is this Get-ly's server key?

CREATE OR REPLACE FUNCTION docs.sign_server_key_ok(p_key text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN true;
EXCEPTION WHEN others THEN
  RETURN false;
END;
$function$;
REVOKE ALL ON FUNCTION docs.sign_server_key_ok(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION docs.sign_server_key_ok(text) TO service_role;
