-- 475: Platform admin actions need a two-factor sign-in.
-- Every platform_* function (except platform_admin_me, which only says whether to show the link)
-- calls sysadmin.require_admin(), so checking the session's assurance level here covers them all:
-- a stolen admin password alone can no longer reset passwords, suspend users or add admins.
-- The page sends an admin without two-factor to /mfa to set it up first, so nobody is locked out.

CREATE OR REPLACE FUNCTION sysadmin.require_admin()
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF (SELECT auth.uid()) IS NULL OR NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = (SELECT auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF coalesce((SELECT auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' THEN
    RAISE EXCEPTION 'Two-factor sign-in needed' USING ERRCODE = '42501';
  END IF;
  RETURN (SELECT auth.uid());
END;
$function$;
