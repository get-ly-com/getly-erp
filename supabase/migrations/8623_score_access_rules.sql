-- 8623: the security score's sign-in rule check now reads the Access settings (access.policy: network
-- addresses 3390, office hours, countries 8620/8622), which are checked on every request. Login rules (8650)
-- were folded into Access and are no longer used. Only security.score_setup_checks changes.
-- Undo: re-run security.score_setup_checks from 8670_security_score.sql.

create or replace function security.score_setup_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_items jsonb := '[]'::jsonb;
  v_sso record; v_unverified int := 0; v_n int;
begin
  select s.status, s.domains, s.last_error into v_sso from integrations.sso_configs s where s.tenant_id = p_tenant;
  if not found then
    v_items := v_items || security.score_item('sso', 5, 'skip', 'Single sign-on is working',
      'Not set up. That is fine for most small companies.', 'Single sign-on lets people use their work account, so leavers lose access in one place.',
      'Set up single sign-on', '/dashboard/integrations/sso');
  else
    if to_regprocedure('integrations.sso_domain_verified(uuid,text)') is not null then
      execute 'select count(*) from unnest($2::text[]) d where not coalesce(integrations.sso_domain_verified($1, d), false)'
        into v_unverified using p_tenant, v_sso.domains;
    end if;
    v_items := v_items || security.score_item('sso', 5,
      case when v_sso.status = 'registered' and v_unverified = 0 then 'pass' else 'fail' end,
      'Single sign-on is working',
      case when v_sso.status <> 'registered' then 'Single sign-on is started but not finished (' || v_sso.status || ').'
           when v_unverified > 0 then v_unverified || ' email domain(s) are not verified yet.'
           else 'Single sign-on is set up and its domains are verified.' end,
      'A half-finished setup can let someone claim your email domain, or leave people signing in with old passwords.',
      'Finish single sign-on', '/dashboard/integrations/sso');
  end if;

  -- Access settings: a rule counts when it is enforced (audit/trial mode only records, so it does not count yet).
  select (case when cardinality(p.ip_allow) > 0 and p.ip_mode = 'enforce' then 1 else 0 end)
       + (case when cardinality(p.country_allow) > 0 and p.country_mode = 'enforce' then 1 else 0 end)
       + (case when p.work_hours_from is not null and p.work_hours_to is not null then 1 else 0 end),
         (case when cardinality(p.ip_allow) > 0 and p.ip_mode <> 'enforce' then 1 else 0 end)
       + (case when cardinality(p.country_allow) > 0 and p.country_mode <> 'enforce' then 1 else 0 end)
    into v_n, v_unverified
    from access.policy p where p.tenant_id = p_tenant;
  v_n := coalesce(v_n, 0); v_unverified := coalesce(v_unverified, 0);
  v_items := v_items || security.score_item('login_rules', 5, case when v_n > 0 then 'pass' else 'fail' end,
    'Sign-in rules are on',
    case when v_n > 0 then v_n || ' rule(s) on where or when people can work are switched on.'
         when v_unverified > 0 then 'Rules are set but only in trial mode: they record who would be stopped, they do not stop anyone yet.'
         else 'No rules on network addresses, countries or office hours. Anyone can work from anywhere at any hour.' end,
    'Limiting where and when people can work stops most password attacks from abroad.',
    'Set sign-in rules', '/dashboard/access');

  if to_regclass('security.export_rules') is not null then
    execute 'select count(*) from security.export_rules where tenant_id = $1 and (max_rows_per_export is not null or max_rows_per_day is not null)'
      into v_n using p_tenant;
    v_items := v_items || security.score_item('export_limits', 5, case when v_n > 0 then 'pass' else 'fail' end,
      'Export limits are set',
      case when v_n > 0 then 'Large exports need approval or are stopped.' else 'Anyone allowed to export can download everything at once.' end,
      'A limit means a full copy of your data cannot leave without someone noticing.',
      'Set export limits', '/dashboard/security/export-guard');
  end if;
  return v_items;
end;
$function$;

notify pgrst, 'reload schema';
