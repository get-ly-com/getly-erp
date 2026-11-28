-- 1607 Security posture checklist for the open company.
-- One read-only function that turns data the company already has (members, two-step sign-in factors,
-- sign-in dates, invites, API keys, single sign-on, access reviews, security policy, vulnerabilities)
-- into a plain checklist with a fix for each item. Rules only, no AI, no new tables, nothing is changed.
-- Owners and admins only (same check as the Access page).

create or replace function public.security_posture(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_items jsonb := '[]'::jsonb;
  v_pol access.policy;
  v_sso integrations.sso_configs;
  v_n int; v_total int; v_people jsonb; v_last timestamptz;
  v_old int; v_unused int; v_open_write int;
  v_role text := access.base_role(p_tenant, auth.uid());
begin
  if v_role is null then raise exception 'Not found'; end if;
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can see this'; end if;
  select * into v_pol from access.policy where tenant_id = p_tenant;
  select * into v_sso from integrations.sso_configs where tenant_id = p_tenant;

  -- 1. Owners and admins with no verified authenticator
  select count(*), coalesce(jsonb_agg(u.email order by u.email) filter (where u.email is not null), '[]'::jsonb)
    into v_n, v_people
    from public.tenant_members m join auth.users u on u.id = m.user_id
   where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
     and not exists (select 1 from auth.mfa_factors f where f.user_id = m.user_id and f.status = 'verified');
  v_items := v_items || jsonb_build_object('key', 'mfa_admins', 'title', 'Two-step sign-in for owners and admins',
    'status', case when v_n = 0 then 'ok' else 'fail' end,
    'detail', case when v_n = 0 then 'Every owner and admin has an authenticator app set up'
                   else v_n || ' owner or admin account(s) have no authenticator app' end,
    'fix', 'Each person sets one up on their Security page', 'link', '/dashboard/security', 'people', v_people);

  -- 2. Everyone else
  select count(*), count(*) filter (where not exists (select 1 from auth.mfa_factors f where f.user_id = m.user_id and f.status = 'verified'))
    into v_total, v_n
    from public.tenant_members m where m.tenant_id = p_tenant and m.role not in ('owner', 'admin');
  if v_total > 0 then
    select coalesce(jsonb_agg(u.email order by u.email), '[]'::jsonb) into v_people
      from (select u.email from public.tenant_members m join auth.users u on u.id = m.user_id
             where m.tenant_id = p_tenant and m.role not in ('owner', 'admin')
               and not exists (select 1 from auth.mfa_factors f where f.user_id = m.user_id and f.status = 'verified')
             order by u.email limit 25) u;
    v_items := v_items || jsonb_build_object('key', 'mfa_members', 'title', 'Two-step sign-in for other members',
      'status', case when v_n = 0 then 'ok' else 'warn' end,
      'detail', (v_total - v_n) || ' of ' || v_total || ' other member(s) have an authenticator app'
                || case when coalesce(v_pol.mfa_everyone, false) then '; it is required for everyone' else '' end,
      'fix', 'Ask them to set one up, or require it on the Access page, Controls tab', 'link', '/dashboard/access', 'people', v_people);
  end if;

  -- 3. Number of owners
  select count(*) into v_n from public.tenant_members where tenant_id = p_tenant and role = 'owner';
  v_items := v_items || jsonb_build_object('key', 'owners', 'title', 'Number of owners',
    'status', case when v_n = 2 then 'ok' when v_n > 2 then 'warn' else 'info' end,
    'detail', v_n || ' owner(s)',
    'fix', case when v_n > 2 then 'Keep two owners; give others an admin role'
                when v_n < 2 then 'Add a second owner so the company is never locked out if one person leaves'
                else 'Nothing to do' end,
    'link', '/dashboard/team');

  -- 4. Members who have not signed in for 90 days
  select count(*), coalesce(jsonb_agg(email order by email) filter (where rn <= 25), '[]'::jsonb) into v_n, v_people
    from (select u.email, row_number() over (order by u.email) rn
            from public.tenant_members m join auth.users u on u.id = m.user_id
           where m.tenant_id = p_tenant and (u.last_sign_in_at is null or u.last_sign_in_at < now() - interval '90 days')) s;
  v_items := v_items || jsonb_build_object('key', 'stale_members', 'title', 'Members who no longer sign in',
    'status', case when v_n = 0 then 'ok' else 'warn' end,
    'detail', case when v_n = 0 then 'Everyone has signed in within 90 days'
                   else v_n || ' member(s) have not signed in for 90 days or more' end,
    'fix', 'Remove people who have left on the Team page', 'link', '/dashboard/team', 'people', v_people);

  -- 5. Invites still open after 14 days
  select count(*) into v_n from public.tenant_invites
   where tenant_id = p_tenant and accepted_at is null and created_at < now() - interval '14 days';
  v_items := v_items || jsonb_build_object('key', 'old_invites', 'title', 'Old invitations',
    'status', case when v_n = 0 then 'ok' else 'warn' end,
    'detail', case when v_n = 0 then 'No invitation has been waiting more than 14 days'
                   else v_n || ' invitation(s) were never accepted after 14 days' end,
    'fix', 'Cancel invitations nobody is going to use', 'link', '/dashboard/team');

  -- 6. API keys
  select count(*) filter (where k.created_at < now() - interval '365 days'),
         count(*) filter (where coalesce(k.last_used_at, k.created_at) < now() - interval '60 days'),
         count(*) filter (where k.scope = 'write' and k.expires_at is null),
         count(*)
    into v_old, v_unused, v_open_write, v_total
    from integrations.api_keys k
   where k.tenant_id = p_tenant and k.revoked_at is null and (k.expires_at is null or k.expires_at > now());
  v_items := v_items || jsonb_build_object('key', 'api_keys', 'title', 'API keys',
    'status', case when v_total = 0 or (v_old + v_unused + v_open_write) = 0 then 'ok' else 'warn' end,
    'detail', case when v_total = 0 then 'No active API keys'
                   else v_total || ' active key(s): ' || v_old || ' older than a year, ' || v_unused || ' unused for 60 days, '
                        || v_open_write || ' can write and never expire' end,
    'fix', 'Switch off keys you do not use and give write keys an end date', 'link', '/dashboard/access');

  -- 7. Single sign-on (optional; shown for information)
  v_items := v_items || jsonb_build_object('key', 'sso', 'title', 'Single sign-on',
    'status', case when v_sso.tenant_id is null then 'info'
                   when v_sso.status = 'registered' and v_sso.enforce_sso then 'ok'
                   when v_sso.status = 'error' then 'warn' else 'info' end,
    'detail', case when v_sso.tenant_id is null then 'Not set up. Optional: people sign in with a password and two-step sign-in'
                   when v_sso.status = 'registered' and v_sso.enforce_sso then 'Set up and required for your email domains'
                   when v_sso.status = 'registered' then 'Set up but not required, so passwords still work'
                   when v_sso.status = 'error' then 'Set up with an error: ' || coalesce(v_sso.last_error, 'unknown')
                   else 'Started but not finished' end,
    'fix', 'Manage it on the Single sign-on page', 'link', '/dashboard/integrations/sso');

  -- 8. Access review in the last 90 days
  select max(created_at) into v_last from access.reviews where tenant_id = p_tenant;
  v_items := v_items || jsonb_build_object('key', 'access_review', 'title', 'Access review',
    'status', case when v_last is not null and v_last > now() - interval '90 days' then 'ok' else 'warn' end,
    'detail', case when v_last is null then 'No access review has been done yet'
                   else 'Last review started ' || to_char(v_last, 'YYYY-MM-DD') end,
    'fix', 'Start one every quarter on the Access page, Reviews tab', 'link', '/dashboard/access');

  -- 9. Session length
  v_items := v_items || jsonb_build_object('key', 'session', 'title', 'Session length',
    'status', case when v_pol.session_minutes is null then 'info' when v_pol.session_minutes <= 720 then 'ok' else 'warn' end,
    'detail', case when v_pol.session_minutes is null then 'Not set; the default applies'
                   else 'People are signed out after ' || v_pol.session_minutes || ' minutes' end,
    'fix', 'Keep it to 12 hours (720 minutes) or less on the Access page, Controls tab', 'link', '/dashboard/access');

  -- 10. Vulnerabilities past their due date
  select count(*) filter (where severity in ('critical', 'high')), count(*) into v_n, v_total
    from grc.vulnerabilities
   where tenant_id = p_tenant and status in ('open', 'in_progress') and due_on is not null and due_on < current_date;
  v_items := v_items || jsonb_build_object('key', 'vulnerabilities', 'title', 'Overdue vulnerabilities',
    'status', case when v_n > 0 then 'fail' when v_total > 0 then 'warn' else 'ok' end,
    'detail', case when v_total = 0 then 'No open vulnerability is past its due date'
                   else v_total || ' open past their due date, ' || v_n || ' of them critical or high' end,
    'fix', 'Fix them or record an accepted risk', 'link', '/dashboard/governance/vulnerabilities');

  return jsonb_build_object(
    'checked_at', now(),
    'passed', (select count(*) from jsonb_array_elements(v_items) i where i ->> 'status' = 'ok'),
    'counted', (select count(*) from jsonb_array_elements(v_items) i where i ->> 'status' <> 'info'),
    'items', v_items);
end;
$$;

revoke all on function public.security_posture(uuid) from public, anon;
grant execute on function public.security_posture(uuid) to authenticated;

notify pgrst, 'reload schema';
