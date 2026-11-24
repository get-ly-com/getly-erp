-- 1152: "Require SSO" was only checked on the login page, so a password sign-in made straight against the auth API
-- still worked. The app now asks on every load whether this session is allowed: a session for an email domain whose
-- company requires SSO must have come through SSO (the token's amr says how the person signed in).
CREATE OR REPLACE FUNCTION integrations.sso_session_ok()
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_email text := lower(coalesce(auth.jwt()->>'email', '')); v_amr jsonb := coalesce(auth.jwt()->'amr', '[]'::jsonb);
BEGIN
  IF v_email = '' OR NOT EXISTS (SELECT 1 FROM integrations.sso_configs s
      WHERE s.enforce_sso AND s.provider_id IS NOT NULL AND split_part(v_email, '@', 2) = ANY (s.domains)) THEN
    RETURN true;
  END IF;
  RETURN EXISTS (SELECT 1 FROM jsonb_array_elements(v_amr) a WHERE a->>'method' LIKE 'sso%');
END;
$function$;
REVOKE ALL ON FUNCTION integrations.sso_session_ok() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION integrations.sso_session_ok() TO authenticated;
