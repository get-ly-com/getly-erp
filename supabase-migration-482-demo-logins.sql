-- 482: Demo sign-ins for trying every role, all inside the QA test company
-- ("AI QA Tenant (TEST DATA - safe to delete)", 36690c5e-...). Real companies are untouched.
--
--   Staff (password sign-in at /login; passwords are in demo-logins.local.md, never in the repo):
--     demo-admin@get-ly.test        Admin
--     demo-accountant@get-ly.test   Accountant
--     demo-employee@get-ly.test     Viewer + "Customer desk" role
--   Portal (no passwords by design; links are one-time and last 15 minutes):
--     demo-customer@get-ly.test     customer Atlas Logistics, with an open quote
--     demo-supplier@get-ly.test     supplier Silverline Media, with an approved order
--
-- The accounts and portal set-up were created once with SQL on 2026-11-19. This migration adds the
-- platform admin button that opens the demo customer or supplier portal with a fresh sign-in link.
-- Only for platform admins with two-factor (sysadmin.require_admin), only for these two demo users,
-- and every use is in the platform audit log.

CREATE TABLE IF NOT EXISTS sysadmin.demo_portal_users (
  kind text PRIMARY KEY CHECK (kind IN ('customer', 'supplier')),
  portal_user_id uuid NOT NULL REFERENCES marketing.portal_users(id) ON DELETE CASCADE
);
ALTER TABLE sysadmin.demo_portal_users ENABLE ROW LEVEL SECURITY;

INSERT INTO sysadmin.demo_portal_users (kind, portal_user_id)
SELECT kind, id FROM marketing.portal_users
WHERE tenant_id = '36690c5e-9297-452e-af53-3d8031901a92' AND email IN ('demo-customer@get-ly.test', 'demo-supplier@get-ly.test')
ON CONFLICT (kind) DO UPDATE SET portal_user_id = excluded.portal_user_id;

CREATE OR REPLACE FUNCTION public.platform_demo_portal_link(p_kind text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  u marketing.portal_users;
  raw text := encode(extensions.gen_random_bytes(32), 'hex');
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT pu.* INTO u FROM sysadmin.demo_portal_users d JOIN marketing.portal_users pu ON pu.id = d.portal_user_id WHERE d.kind = p_kind;
  IF u.id IS NULL THEN RAISE EXCEPTION 'No demo % is set up', p_kind; END IF;
  INSERT INTO marketing.portal_tokens (tenant_id, user_id, token_hash, preview, expires_at, created_by)
    VALUES (u.tenant_id, u.id, marketing.sha(raw), false, now() + interval '15 minutes', auth.uid());
  PERFORM sysadmin.log('demo_portal_opened', NULL, u.tenant_id, jsonb_build_object('kind', p_kind));
  RETURN '/portal/verify?t=' || raw;
END;
$function$;
REVOKE ALL ON FUNCTION public.platform_demo_portal_link(text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.platform_demo_portal_link(text) TO authenticated;
