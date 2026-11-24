-- 610: Setup > Roles page runs on Access Brain (tenant uuid) instead of the legacy
-- bigint company tables (public.roles / user_roles). Tenants have no company number,
-- so the old page was empty and refused every assign.
--   roles_page(tenant)                 members + their Access Brain roles + the company's roles (owner/admin only)
--   roles_page_assign(tenant, user, role, until, remove)  give / take a role (wraps access_assign)
--   roles_page_log(tenant, limit)      role changes from access.events (owner/admin only)
-- Owner-only rules kept: only an owner may change another owner's roles or give/take
-- admin or super admin tier roles; access_assign still blocks super admin for non-owners
-- and enforces segregation-of-duties rules.

CREATE OR REPLACE FUNCTION public.roles_page(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, access, pg_temp AS $$
DECLARE v_me text := access.require_manager(p_tenant);
BEGIN
  RETURN jsonb_build_object(
    'my_role', v_me,
    'is_owner', v_me = 'owner',
    'roles', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'tier', r.tier, 'description', r.description) ORDER BY r.name), '[]'::jsonb)
              FROM access.roles r WHERE r.tenant_id = p_tenant),
    'templates', (SELECT coalesce(jsonb_agg(DISTINCT industry), '[]'::jsonb) FROM access.roles WHERE tenant_id IS NULL AND industry IS NOT NULL),
    'members', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'user_id', m.user_id, 'email', u.email,
        'name', coalesce(u.raw_user_meta_data ->> 'full_name', u.raw_user_meta_data ->> 'name'),
        'base_role', m.role, 'is_me', m.user_id = auth.uid(), 'joined_at', m.created_at,
        'roles', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'tier', r.tier, 'valid_until', mr.valid_until, 'granted_at', mr.granted_at) ORDER BY r.name), '[]'::jsonb)
                  FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id
                  WHERE mr.tenant_id = p_tenant AND mr.user_id = m.user_id)
      ) ORDER BY (m.role = 'owner') DESC, u.email), '[]'::jsonb)
      FROM public.tenant_members m LEFT JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION public.roles_page_assign(p_tenant uuid, p_user uuid, p_role uuid,
  p_until timestamptz DEFAULT NULL, p_remove boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, access, pg_temp AS $$
DECLARE v_me text := access.require_manager(p_tenant); v_target text; v_tier text;
BEGIN
  v_target := access.base_role(p_tenant, p_user);
  IF v_target IS NULL THEN RAISE EXCEPTION 'That person is not in this company'; END IF;
  SELECT tier INTO v_tier FROM access.roles WHERE id = p_role AND tenant_id = p_tenant;
  IF v_tier IS NULL THEN RAISE EXCEPTION 'Role not found'; END IF;
  IF v_me <> 'owner' AND v_target = 'owner' THEN RAISE EXCEPTION 'Only owners can change an owner''s roles'; END IF;
  IF v_me <> 'owner' AND v_tier IN ('admin', 'super_admin') THEN RAISE EXCEPTION 'Only owners can give or remove admin roles'; END IF;
  IF p_until IS NOT NULL AND p_until <= now() AND NOT p_remove THEN RAISE EXCEPTION 'The end date must be in the future'; END IF;
  RETURN public.access_assign(p_tenant, p_user, p_role, p_until, p_remove);
END $$;

CREATE OR REPLACE FUNCTION public.roles_page_log(p_tenant uuid, p_limit int DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, access, pg_temp AS $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', e.kind, 'by', u.email, 'target', ut.email,
            'role', r.name, 'until', e.detail ->> 'until', 'at', e.created_at) ORDER BY e.created_at DESC), '[]'::jsonb)
    FROM (SELECT * FROM access.events WHERE tenant_id = p_tenant AND kind IN ('role_assigned', 'role_removed')
          ORDER BY created_at DESC LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)) e
    LEFT JOIN auth.users u ON u.id = e.user_id
    LEFT JOIN auth.users ut ON ut.id = e.target_user
    LEFT JOIN access.roles r ON r.id = (e.detail ->> 'role_id')::uuid);
END $$;

REVOKE ALL ON FUNCTION public.roles_page(uuid) FROM public, anon;
REVOKE ALL ON FUNCTION public.roles_page_assign(uuid, uuid, uuid, timestamptz, boolean) FROM public, anon;
REVOKE ALL ON FUNCTION public.roles_page_log(uuid, int) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.roles_page(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.roles_page_assign(uuid, uuid, uuid, timestamptz, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.roles_page_log(uuid, int) TO authenticated;

-- Role tests: add 2 checks for the roles page to sysadmin.role_tests_body, keeping every
-- existing test. The body is patched in place (inserted just before the final tally) so
-- the 21k-character suite is not copied here; it is skipped if already present.
DO $mig$
DECLARE v_def text; v_marker text := E'  IF failed <> '''' THEN\n    RAISE EXCEPTION ''ROLE TESTS FAILED';
  v_tests text := $t$
  -- 610: Setup > Roles page (Access Brain)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN
    j := public.roles_page(t_a);
    IF jsonb_path_exists(j -> 'members', '$[*] ? (@.user_id == $v)', jsonb_build_object('v', viewer))
       AND jsonb_path_exists(j -> 'members', '$[*] ? (@.user_id == $v && @.base_role == "owner")', jsonb_build_object('v', owner_a))
    THEN passed := passed + 1; ELSE failed := failed || E'\n- roles page did not list the company''s members'; END IF;
  EXCEPTION WHEN others THEN failed := failed || E'\n- owner could not open the roles page: ' || sqlerrm; END;
  BEGIN
    INSERT INTO access.roles (tenant_id, name, tier) VALUES (t_a, 'Role test 610 ' || gen_random_uuid(), 'staff') RETURNING id INTO rt_role;
    PERFORM public.roles_page_assign(t_a, viewer, rt_role, NULL, false);
    ok := EXISTS (SELECT 1 FROM access.member_roles WHERE tenant_id = t_a AND user_id = viewer AND role_id = rt_role);
    PERFORM public.roles_page_assign(t_a, viewer, rt_role, NULL, true);
    ok := ok AND NOT EXISTS (SELECT 1 FROM access.member_roles WHERE tenant_id = t_a AND user_id = viewer AND role_id = rt_role);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    BEGIN PERFORM public.roles_page_assign(t_a, viewer, rt_role, NULL, false); ok := false;
    EXCEPTION WHEN others THEN NULL; END;
    BEGIN PERFORM public.roles_page(t_a); ok := false;
    EXCEPTION WHEN others THEN NULL; END;
    IF ok THEN passed := passed + 1; ELSE failed := failed || E'\n- roles page assign/revoke is not owner/admin-only'; END IF;
  EXCEPTION WHEN others THEN failed := failed || E'\n- roles page assign/revoke failed: ' || sqlerrm; END;

$t$;
BEGIN
  v_def := pg_get_functiondef('sysadmin.role_tests_body()'::regprocedure);
  IF position('610: Setup > Roles page' IN v_def) > 0 THEN RETURN; END IF;
  IF position(v_marker IN v_def) = 0 THEN RAISE EXCEPTION 'role_tests_body: final tally not found'; END IF;
  EXECUTE overlay(v_def PLACING v_tests || v_marker FROM position(v_marker IN v_def) FOR length(v_marker));
END $mig$;
