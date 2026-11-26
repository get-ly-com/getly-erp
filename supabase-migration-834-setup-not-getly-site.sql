-- 834: The Setup Assistant must not research Get-ly's own website for a customer company.
-- On 2026-11-12 Northwind's profile was set to get-ly.com, so the AI install made Get-ly's features into
-- Northwind products and Get-ly's competitors into Northwind CRM companies (all undone 2026-11-20).
-- Rule: a Get-ly website (get-ly.com, getly.com and their subdomains) can only be saved or installed from by a
-- platform admin (sysadmin.admins), who sets up Get-ly's own companies. Everyone else is asked for their own site.

CREATE OR REPLACE FUNCTION accounting.is_getly_site(p_site text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(
    regexp_replace(regexp_replace(lower(btrim(coalesce(p_site, ''))), '^[a-z]+://', ''), '[/:?#].*$', '')
      ~ '(^|\.)get-?ly\.(com|ai|app|io|co|net|org)$', false);
$$;

CREATE OR REPLACE FUNCTION public.am_platform_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = auth.uid());
$$;
REVOKE EXECUTE ON FUNCTION public.am_platform_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.am_platform_admin() TO authenticated;
REVOKE EXECUTE ON FUNCTION accounting.is_getly_site(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.is_getly_site(text) TO authenticated;

-- Every write of a company website goes through this
CREATE OR REPLACE FUNCTION accounting.block_getly_website()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF accounting.is_getly_site(NEW.website)
     AND (TG_OP = 'INSERT' OR NEW.website IS DISTINCT FROM OLD.website)
     AND NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'That is Get-ly''s own website. Enter your company''s website instead, like yourcompany.com';
  END IF;
  RETURN NEW;
END $$;
REVOKE EXECUTE ON FUNCTION accounting.block_getly_website() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS block_getly_website ON accounting.company_profiles;
CREATE TRIGGER block_getly_website BEFORE INSERT OR UPDATE OF website ON accounting.company_profiles
  FOR EACH ROW EXECUTE FUNCTION accounting.block_getly_website();

-- The AI install refuses a plan built from a Get-ly website (saved profile or the plan itself)
DO $m$
DECLARE d text; n text;
BEGIN
  d := pg_get_functiondef('accounting.ai_install(uuid,jsonb)'::regprocedure);
  IF position('is_getly_site' IN d) > 0 THEN RETURN; END IF;
  n := replace(d, E'  PERFORM accounting.require_manager(p_tenant);\n',
    E'  PERFORM accounting.require_manager(p_tenant);\n'
    || E'  IF (accounting.is_getly_site(p_plan->>''website'')\n'
    || E'      OR accounting.is_getly_site((SELECT website FROM accounting.company_profiles WHERE tenant_id = p_tenant)))\n'
    || E'     AND NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = auth.uid()) THEN\n'
    || E'    RAISE EXCEPTION ''This plan came from Get-ly''''s own website, not your company''''s. Run the Setup Assistant again with your website'';\n'
    || E'  END IF;\n');
  IF n = d THEN RAISE EXCEPTION 'ai_install: insert point not found'; END IF;
  EXECUTE n;
END $m$;

-- Northwind's profile still points at get-ly.com; clear it (the trigger allows clearing)
UPDATE accounting.company_profiles SET website = '' WHERE tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74' AND accounting.is_getly_site(website);
