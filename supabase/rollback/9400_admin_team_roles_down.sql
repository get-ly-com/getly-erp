-- Undo 9400. Before 9400 everyone on the list could do everything, so only owners stay on it.
do $$ declare f text; v_def text; begin
  foreach f in array array['platform.env_of', 'public.companies_api', 'public.platform_api_clients', 'public.platform_file_scan_open', 'public.eng_change_approve', 'public.market_publisher_decide',
      'public.market_review_save', 'core.books_check_latest', 'platform.tell_admins', 'guard.alert', 'planning.staff_audit_notify', 'public.security_reset_member_mfa',
      'public.am_platform_admin', 'planning.staff_audits_all', 'planning.staff_audit_funnel', 'public.tenant_plan_status', 'grc.shield_add_rules', 'public.platform_lc_signals'] loop
    v_def := pg_get_functiondef(to_regproc(f));
    if strpos(v_def, '/*team*/') = 0 then raise exception 'No 9400 change found in %', f; end if;
    execute regexp_replace(v_def, ' /\*team\*/.*?/\*team-end\*/', '', 'g');
  end loop;
end $$;

select sysadmin.end_support_of(user_id, 'admin_removed') from sysadmin.admins where role <> 'owner';
delete from sysadmin.admins where role <> 'owner';

drop function public.platform_my_role(), public.platform_team(), public.platform_team_invite(text, text), public.platform_team_invite_cancel(uuid), public.my_admin_invite(),
  public.accept_admin_invite(uuid), public.platform_team_set_role(uuid, text), public.platform_team_reset_two_step(uuid);

create or replace function sysadmin.require_admin() returns uuid language plpgsql stable security definer set search_path to '' as $function$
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

create or replace function public.platform_add_admin(p_email text) returns void language plpgsql security definer set search_path to '' as $function$
DECLARE v_user uuid;
BEGIN
  PERFORM sysadmin.require_admin();
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = lower(trim(p_email));
  IF v_user IS NULL THEN RAISE EXCEPTION 'No account with that email. They must sign up first.'; END IF;
  INSERT INTO sysadmin.admins (user_id, added_by) VALUES (v_user, (SELECT auth.uid())) ON CONFLICT DO NOTHING;
  PERFORM sysadmin.log('admin_added', v_user, NULL);
END;
$function$;

create or replace function public.platform_remove_admin(p_user uuid) returns void language plpgsql security definer set search_path to '' as $function$
DECLARE sid uuid;
BEGIN
  PERFORM sysadmin.require_admin();
  IF (SELECT count(*) FROM sysadmin.admins) <= 1 THEN RAISE EXCEPTION 'There must be at least one platform admin'; END IF;
  FOR sid IN SELECT id FROM sysadmin.support_sessions WHERE admin_id = p_user AND ended_at IS NULL LOOP
    PERFORM sysadmin.support_close(sid, 'admin_removed');
  END LOOP;
  UPDATE sysadmin.support_requests SET status = 'cancelled', decided_at = now() WHERE admin_id = p_user AND status IN ('pending', 'approved');
  DELETE FROM sysadmin.admins WHERE user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM sysadmin.log('admin_removed', p_user, NULL);
END;
$function$;

drop function sysadmin.require_owner(), sysadmin.require_new_code(), sysadmin.tell_team(text, text), sysadmin.end_support_of(uuid, text), sysadmin.keep_test_companies(uuid, uuid), sysadmin.my_invites(), sysadmin.role_name(text), sysadmin.role_may(text, text);
drop table sysadmin.admin_invites, sysadmin.admin_actions, sysadmin.admin_role_areas;
alter table sysadmin.admins drop column role;
