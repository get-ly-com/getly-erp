-- Platform admin panel (Get-ly staff, above every customer company). Page: /saas/platform.
--
-- Platform admins are a short list kept in sysadmin.admins (not a company role). They sign in with their normal Get-ly
-- account and password; nothing new to remember. The first platform admin is the account with the email below, if it
-- exists. A platform admin can:
--   - see every user and every company (sign-up date, last sign-in, companies and roles, two-step on or off)
--   - suspend or reinstate a user (blocks sign-in and ends their sessions), sign them out everywhere
--   - set a temporary password for a user who is locked out (the admin types it; it is never stored in the log)
--   - suspend or reactivate a company, change a member's role, remove a member (the last owner is protected)
--   - add or remove other platform admins
-- Every action is written to sysadmin.audit. Platform admins cannot suspend, remove or set the password of another
-- platform admin or of themselves (use the normal reset for that). Nothing here is reachable by customers: each function
-- refuses anyone who is not on the list with "Not found".

CREATE SCHEMA IF NOT EXISTS sysadmin;
REVOKE ALL ON SCHEMA sysadmin FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS sysadmin.admins (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  added_by uuid,
  added_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS sysadmin.audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  admin_id uuid NOT NULL,
  action text NOT NULL,
  target_user uuid,
  target_tenant uuid,
  detail jsonb NOT NULL DEFAULT '{}'::jsonb,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sysadmin_audit_at ON sysadmin.audit (at DESC);
ALTER TABLE sysadmin.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE sysadmin.audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sysadmin.admins, sysadmin.audit FROM PUBLIC, anon, authenticated;

INSERT INTO sysadmin.admins (user_id)
SELECT id FROM auth.users WHERE lower(email) = 'boomboomlegacy25@gmail.com'
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION sysadmin.require_admin() RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF (SELECT auth.uid()) IS NULL OR NOT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = (SELECT auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN (SELECT auth.uid());
END;
$$;

CREATE OR REPLACE FUNCTION sysadmin.log(p_action text, p_user uuid, p_tenant uuid, p_detail jsonb DEFAULT '{}') RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO sysadmin.audit (admin_id, action, target_user, target_tenant, detail)
  VALUES ((SELECT auth.uid()), p_action, p_user, p_tenant, coalesce(p_detail, '{}'::jsonb));
$$;

CREATE OR REPLACE FUNCTION sysadmin.guard_target(p_user uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_user = (SELECT auth.uid()) THEN RAISE EXCEPTION 'You cannot do that to your own account here'; END IF;
  IF EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = p_user) THEN RAISE EXCEPTION 'Remove them as a platform admin first'; END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = p_user) THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- ------------------------------------------------------------------ reads
CREATE OR REPLACE FUNCTION public.platform_admin_me() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = (SELECT auth.uid()));
$$;

CREATE OR REPLACE FUNCTION public.platform_overview() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'users', (SELECT count(*) FROM auth.users),
    'users_7d', (SELECT count(*) FROM auth.users WHERE created_at > now() - interval '7 days'),
    'active_30d', (SELECT count(*) FROM auth.users WHERE last_sign_in_at > now() - interval '30 days'),
    'suspended_users', (SELECT count(*) FROM auth.users WHERE banned_until IS NOT NULL AND banned_until > now()),
    'unconfirmed', (SELECT count(*) FROM auth.users WHERE email_confirmed_at IS NULL),
    'companies', (SELECT count(*) FROM public.tenants),
    'companies_active', (SELECT count(*) FROM public.tenants WHERE is_active IS NOT FALSE),
    'companies_suspended', (SELECT count(*) FROM public.tenants WHERE is_active IS FALSE),
    'with_two_step', (SELECT count(DISTINCT user_id) FROM auth.mfa_factors WHERE status = 'verified'),
    'platform_admins', (SELECT count(*) FROM sysadmin.admins),
    'signups', (SELECT coalesce(jsonb_agg(jsonb_build_object('day', d.day, 'n', coalesce(c.n, 0)) ORDER BY d.day), '[]'::jsonb)
      FROM (SELECT generate_series(current_date - 29, current_date, interval '1 day')::date AS day) d
      LEFT JOIN (SELECT created_at::date AS day, count(*) n FROM auth.users GROUP BY 1) c ON c.day = d.day));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_users(p_query text DEFAULT NULL, p_limit int DEFAULT 50, p_offset int DEFAULT 0) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_q text := nullif(trim(coalesce(p_query, '')), '');
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'total', (SELECT count(*) FROM auth.users u WHERE v_q IS NULL OR u.email ILIKE '%' || v_q || '%'),
    'rows', coalesce((
      SELECT jsonb_agg(r ORDER BY r.created_at DESC) FROM (
        SELECT u.id, u.email, u.created_at, u.last_sign_in_at, (u.email_confirmed_at IS NOT NULL) AS confirmed,
          (u.banned_until IS NOT NULL AND u.banned_until > now()) AS suspended,
          EXISTS (SELECT 1 FROM auth.mfa_factors f WHERE f.user_id = u.id AND f.status = 'verified') AS two_step,
          EXISTS (SELECT 1 FROM sysadmin.admins a WHERE a.user_id = u.id) AS platform_admin,
          (SELECT coalesce(jsonb_agg(jsonb_build_object('tenant_id', t.id, 'name', t.name, 'role', m.role, 'active', t.is_active IS NOT FALSE)), '[]'::jsonb)
             FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id WHERE m.user_id = u.id) AS companies
        FROM auth.users u WHERE v_q IS NULL OR u.email ILIKE '%' || v_q || '%'
        ORDER BY u.created_at DESC LIMIT least(greatest(coalesce(p_limit, 50), 1), 200) OFFSET greatest(coalesce(p_offset, 0), 0)) r), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_companies(p_query text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_q text := nullif(trim(coalesce(p_query, '')), '');
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN coalesce((
    SELECT jsonb_agg(r ORDER BY r.created_at DESC) FROM (
      SELECT t.id, t.name, t.created_at, (t.is_active IS NOT FALSE) AS active,
        (SELECT count(*) FROM public.tenant_members m WHERE m.tenant_id = t.id) AS members,
        (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role, 'suspended', u.banned_until IS NOT NULL AND u.banned_until > now()) ORDER BY m.role, u.email), '[]'::jsonb)
           FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = t.id) AS people
      FROM public.tenants t WHERE v_q IS NULL OR t.name ILIKE '%' || v_q || '%'
      ORDER BY t.created_at DESC LIMIT 200) r), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_admins() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', a.user_id, 'email', u.email, 'added_at', a.added_at, 'me', a.user_id = (SELECT auth.uid())) ORDER BY a.added_at)
    FROM sysadmin.admins a JOIN auth.users u ON u.id = a.user_id), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_audit(p_limit int DEFAULT 100) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('at', x.at, 'admin', ua.email, 'action', x.action, 'user', ut.email, 'company', tt.name, 'detail', x.detail) ORDER BY x.at DESC)
    FROM (SELECT * FROM sysadmin.audit ORDER BY at DESC LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)) x
    LEFT JOIN auth.users ua ON ua.id = x.admin_id LEFT JOIN auth.users ut ON ut.id = x.target_user LEFT JOIN public.tenants tt ON tt.id = x.target_tenant), '[]'::jsonb);
END;
$$;

-- ------------------------------------------------------------------ actions
CREATE OR REPLACE FUNCTION public.platform_set_user_suspended(p_user uuid, p_suspended boolean, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  PERFORM sysadmin.guard_target(p_user);
  IF p_suspended THEN
    UPDATE auth.users SET banned_until = now() + interval '100 years' WHERE id = p_user;
    DELETE FROM auth.sessions WHERE user_id = p_user;
  ELSE
    UPDATE auth.users SET banned_until = NULL WHERE id = p_user;
  END IF;
  PERFORM sysadmin.log(CASE WHEN p_suspended THEN 'user_suspended' ELSE 'user_reinstated' END, p_user, NULL, jsonb_build_object('reason', p_reason));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_sign_out_user(p_user uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  PERFORM sysadmin.guard_target(p_user);
  DELETE FROM auth.sessions WHERE user_id = p_user;
  PERFORM sysadmin.log('user_signed_out', p_user, NULL);
END;
$$;

-- Sets a new password for someone locked out. The password is hashed here and never written to the audit log.
CREATE OR REPLACE FUNCTION public.platform_set_user_password(p_user uuid, p_password text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  PERFORM sysadmin.guard_target(p_user);
  IF p_password IS NULL OR length(p_password) < 10 OR length(p_password) > 72 THEN
    RAISE EXCEPTION 'Use a password of 10 to 72 characters';
  END IF;
  IF p_password !~ '[A-Za-z]' OR p_password !~ '[0-9]' THEN
    RAISE EXCEPTION 'Use letters and numbers';
  END IF;
  UPDATE auth.users SET encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now() WHERE id = p_user;
  DELETE FROM auth.sessions WHERE user_id = p_user;
  PERFORM sysadmin.log('password_set', p_user, NULL, jsonb_build_object('note', 'password not recorded'));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_set_company_active(p_tenant uuid, p_active boolean, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  UPDATE public.tenants SET is_active = p_active WHERE id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM sysadmin.log(CASE WHEN p_active THEN 'company_reactivated' ELSE 'company_suspended' END, NULL, p_tenant, jsonb_build_object('reason', p_reason));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_set_member_role(p_tenant uuid, p_user uuid, p_role text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_old text;
BEGIN
  PERFORM sysadmin.require_admin();
  IF p_role NOT IN ('owner', 'admin', 'accountant', 'viewer') THEN RAISE EXCEPTION 'Choose owner, admin, accountant or viewer'; END IF;
  SELECT role INTO v_old FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
  IF v_old IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_old = 'owner' AND p_role <> 'owner' AND (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant AND role = 'owner') <= 1 THEN
    RAISE EXCEPTION 'A company must keep at least one owner';
  END IF;
  UPDATE public.tenant_members SET role = p_role WHERE tenant_id = p_tenant AND user_id = p_user;
  PERFORM sysadmin.log('member_role', p_user, p_tenant, jsonb_build_object('from', v_old, 'to', p_role));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_remove_member(p_tenant uuid, p_user uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_old text;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT role INTO v_old FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
  IF v_old IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_old = 'owner' AND (SELECT count(*) FROM public.tenant_members WHERE tenant_id = p_tenant AND role = 'owner') <= 1 THEN
    RAISE EXCEPTION 'A company must keep at least one owner';
  END IF;
  DELETE FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user;
  PERFORM sysadmin.log('member_removed', p_user, p_tenant, jsonb_build_object('role', v_old));
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_add_admin(p_email text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user uuid;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = lower(trim(p_email));
  IF v_user IS NULL THEN RAISE EXCEPTION 'No account with that email. They must sign up first.'; END IF;
  INSERT INTO sysadmin.admins (user_id, added_by) VALUES (v_user, (SELECT auth.uid())) ON CONFLICT DO NOTHING;
  PERFORM sysadmin.log('admin_added', v_user, NULL);
END;
$$;

CREATE OR REPLACE FUNCTION public.platform_remove_admin(p_user uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  IF (SELECT count(*) FROM sysadmin.admins) <= 1 THEN RAISE EXCEPTION 'There must be at least one platform admin'; END IF;
  DELETE FROM sysadmin.admins WHERE user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM sysadmin.log('admin_removed', p_user, NULL);
END;
$$;

DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'sysadmin' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname LIKE 'platform\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
  END LOOP;
END $$;
