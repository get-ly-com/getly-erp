-- 9400: Admin team roles.
-- Until now everyone on sysadmin.admins could do everything, and any admin could add another in one step.
--   * Every admin has one role: owner, support, billing, technical or viewer.
--   * sysadmin.require_admin(), which every admin action already calls, now also checks the role. It looks up the action
--     PostgREST says was called. An action that is not listed below is for owners only, so a new one starts closed.
--   * A second admin is invited, and gets in only by signing in as that person, with two steps, and accepting.
--   * Changing the team needs a two-step code from the last 10 minutes, and every owner is told by email.
-- The small changes to other functions sit between /*team*/ and /*team-end*/. Keep them when replacing those functions.

-- ------------------------------------------------------------------ Roles and what they reach
alter table sysadmin.admins add column role text not null default 'viewer'
  check (role in ('owner', 'support', 'billing', 'technical', 'viewer'));
update sysadmin.admins set role = 'owner' where true;   -- everyone on the list today keeps everything

create table sysadmin.admin_role_areas (
  role text not null check (role in ('support', 'billing', 'technical', 'viewer')),
  area text not null check (area in ('overview', 'companies', 'help', 'status', 'money', 'technical', 'audit')),
  can_change boolean not null default false,
  primary key (role, area)
);
insert into sysadmin.admin_role_areas (role, area, can_change) values
  ('support', 'overview', false), ('support', 'companies', true), ('support', 'help', true), ('support', 'status', true), ('support', 'technical', false),
  ('billing', 'overview', false), ('billing', 'companies', false), ('billing', 'money', true),
  ('technical', 'overview', false), ('technical', 'companies', false), ('technical', 'status', true), ('technical', 'technical', true),
  ('viewer', 'overview', false), ('viewer', 'companies', false), ('viewer', 'help', false), ('viewer', 'status', false),
  ('viewer', 'money', false), ('viewer', 'technical', false), ('viewer', 'audit', false);

create table sysadmin.admin_actions (
  action text primary key,
  area text not null check (area in ('overview', 'companies', 'help', 'status', 'money', 'technical', 'audit')),
  changes boolean not null
);
insert into sysadmin.admin_actions (action, area, changes)
select unnest(names), area, changes from (values
  ('overview', false, array['platform_overview', 'platform_traction', 'platform_failure_feed']),
  ('audit', false, array['platform_audit']),
  ('companies', false, array['platform_users', 'platform_companies', 'platform_lifecycle', 'platform_lifecycle_erasures', 'platform_lc_health',
    'platform_lc_health_history', 'platform_lc_signals', 'platform_lc_drafts',
    'platform_deployment_requests', 'platform_support_requests', 'platform_temp_access_overview', 'platform_temp_access_activity']),
  ('companies', true, array['platform_support_request', 'platform_support_cancel', 'platform_support_begin', 'platform_sign_out_user',
    'platform_note_password_reset', 'platform_demo_portal_link']),
  ('help', false, array['platform_help_list', 'platform_help_feedback']),
  ('help', true, array['platform_help_save', 'platform_help_delete', 'platform_help_miss_clear']),
  ('status', false, array['platform_status_admin', 'platform_status_subscriptions']),
  ('status', true, array['platform_status_incident_save', 'platform_status_incident_delete', 'platform_status_update_delete', 'platform_status_incident_scope_set']),
  ('money', false, array['platform_module_requests', 'platform_upgrade_requests', 'platform_billing', 'platform_billing_overview', 'platform_billing_dunning', 'platform_billing_modules', 'platform_billing_recovery',
    'platform_billing_retries_due', 'platform_billing_truth', 'platform_company_profit', 'platform_contracts', 'platform_contract_versions',
    'platform_contract_modules', 'platform_cost_months', 'platform_founder', 'platform_money_movements', 'platform_unit_economics']),
  ('money', true, array['platform_billing_agree', 'platform_cash_save', 'platform_contract_save', 'platform_contract_change', 'platform_contract_modules_save',
    'platform_cost_save', 'platform_unit_cost_save', 'platform_set_tenant_plan', 'platform_set_quote', 'platform_give_trial', 'platform_billing_retry_mark']),
  ('technical', false, array['platform_app_errors', 'platform_robot', 'books_check_latest', 'platform_flags', 'platform_flag_detail',
    'platform_flag_find_company', 'platform_flag_health', 'platform_early_access', 'platform_api_limits', 'platform_shield',
    'platform_sandbox_overview', 'shield_overview', 'shield_access', 'shield_ip_history']),
  ('technical', true, array['platform_app_error_set', 'platform_robot_run', 'platform_robot_save', 'platform_flag_save', 'platform_flag_company',
    'platform_flag_stop_save', 'platform_early_access_set', 'platform_api_limit_set', 'platform_shield_set', 'shield_add_rules',
    'shield_rule_active', 'shield_rule_delete'])
) v(area, changes, names);

-- May this role do this? No role, no action, or an action nobody listed: no.
create function sysadmin.role_may(p_role text, p_action text) returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(p_role = 'owner' or exists (
    select 1 from sysadmin.admin_actions x join sysadmin.admin_role_areas r on r.area = x.area
     where x.action = p_action and r.role = p_role and (r.can_change or not x.changes)), false);
$$;

create or replace function sysadmin.require_admin() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := (select auth.uid()); v_role text;
begin
  select a.role into v_role from sysadmin.admins a where a.user_id = v_me;
  if v_role is null then raise exception 'Not found'; end if;
  if coalesce((select auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' then
    raise exception 'Two-factor sign-in needed' using errcode = '42501';
  end if;
  -- Signed out, removed or reset: the token would otherwise keep working until it runs out
  if (select auth.jwt()) ? 'session_id' and not exists (select 1 from auth.sessions s where s.id::text = (select auth.jwt()) ->> 'session_id' and s.user_id = v_me) then
    raise exception 'You were signed out. Sign in again.' using errcode = 'PT403';
  end if;
  -- request.path is set by PostgREST for each call, never by the person. Anything but a plain function name finds nothing.
  if not sysadmin.role_may(v_role, substring(current_setting('request.path', true) from '^/rpc/([a-z0-9_]+)$')) then
    raise exception 'Your admin role doesn''t include this. Ask an owner.' using errcode = 'PT403';
  end if;
  return v_me;
end $$;

-- Owners only, also when called from somewhere that has no action name
create function sysadmin.require_owner() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_admin();
begin
  if not exists (select 1 from sysadmin.admins where user_id = v_me and role = 'owner') then
    raise exception 'Only an owner can do this.' using errcode = 'PT403';
  end if;
  return v_me;
end $$;

-- A stolen, still open sign-in must not be enough to change the team. Whoever holds one could add an authenticator of
-- their own and give a code from that, so the code must come from one that has been there for a day.
create function sysadmin.require_new_code() returns void language plpgsql stable security definer set search_path = '' as $$
declare v_amr jsonb := (select auth.jwt()) -> 'amr'; v_at numeric;
begin
  if jsonb_typeof(v_amr) = 'array' then
    select max((x ->> 'timestamp')::numeric) into v_at from jsonb_array_elements(v_amr) x
     where x ->> 'method' in ('totp', 'mfa/phone', 'mfa/webauthn') and x ->> 'timestamp' ~ '^[0-9]{1,12}$';
  end if;
  if v_at is null or v_at < extract(epoch from now() - interval '10 minutes') then
    raise exception 'Enter a new two-step code first' using errcode = 'PT403', hint = 'new_code';
  end if;
  if not exists (select 1 from auth.sessions s join auth.mfa_factors f on f.id = s.factor_id and f.user_id = s.user_id
                 where s.id::text = (select auth.jwt()) ->> 'session_id' and s.user_id = (select auth.uid())
                   and f.status = 'verified' and f.created_at <= now() - interval '24 hours') then
    raise exception 'This two-step sign-in was set up less than 24 hours ago. For safety, you can change the team only after that.' using errcode = 'PT403';
  end if;
end $$;

-- ------------------------------------------------------------------ Invitations
create table sysadmin.admin_invites (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(btrim(email)) and char_length(email) <= 254),
  role text not null check (role in ('support', 'billing', 'technical', 'viewer')),
  invited_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '3 days',
  accepted_at timestamptz,
  cancelled_at timestamptz
);
create unique index admin_invites_open on sysadmin.admin_invites (email) where accepted_at is null and cancelled_at is null;
alter table sysadmin.admin_role_areas enable row level security;
alter table sysadmin.admin_actions enable row level security;
alter table sysadmin.admin_invites enable row level security;
revoke all on sysadmin.admin_role_areas, sysadmin.admin_actions, sysadmin.admin_invites from public, anon, authenticated;

create function sysadmin.role_name(p_role text) returns text language sql immutable set search_path = '' as $$
  select case p_role when 'owner' then 'Owner' when 'support' then 'Support' when 'billing' then 'Billing' when 'technical' then 'Technical' else 'Read only' end;
$$;

create function sysadmin.tell_team(p_title text, p_body text) returns void language sql security definer set search_path = '' as $$
  select platform.tell_admins(p_title, p_body || ' If this was not you or another owner, remove them now and change your password.',
    '/dashboard/platform?tab=admins', 'team:' || gen_random_uuid(), true);
$$;

-- Ends what someone had open when they leave the team or lose the right to help companies
create function sysadmin.end_support_of(p_user uuid, p_how text) returns void language plpgsql security definer set search_path = '' as $$
declare sid uuid;
begin
  for sid in select id from sysadmin.support_sessions where admin_id = p_user and ended_at is null loop
    perform sysadmin.support_close(sid, p_how);
  end loop;
  update sysadmin.support_requests set status = 'cancelled', decided_at = now() where admin_id = p_user and status in ('pending', 'approved');
end $$;

-- An owner's own companies count as test companies. Mark them as test before that owner steps down or leaves, or they would
-- turn into customers in the money figures.
create function sysadmin.keep_test_companies(p_user uuid, p_by uuid) returns void language sql security definer set search_path = '' as $$
  insert into platform.company_env (tenant_id, environment, reason, set_by, set_at)
  select m.tenant_id, 'test', 'Belonged to an ErpJoy owner', p_by, now() from public.tenant_members m where m.user_id = p_user and platform.env_of(m.tenant_id) = 'test'
  on conflict (tenant_id) do update set environment = 'test', reason = excluded.reason, set_by = excluded.set_by, set_at = excluded.set_at where platform.company_env.set_by is null;
$$;

-- The signed-in person's own open invitations. The address must be confirmed. A company's own sign-in system (SSO) can
-- claim any address, so those accounts never match.
create function sysadmin.my_invites() returns setof sysadmin.admin_invites language sql stable security definer set search_path = '' as $$
  select i.* from sysadmin.admin_invites i join auth.users u on u.id = (select auth.uid()) and lower(u.email) = i.email
   where i.accepted_at is null and i.cancelled_at is null and i.expires_at > now()
     and u.email_confirmed_at is not null and not coalesce(u.is_sso_user, false) and not coalesce(u.is_anonymous, false)
     and exists (select 1 from sysadmin.admins a where a.user_id = i.invited_by and a.role = 'owner');
$$;

-- ------------------------------------------------------------------ Calls from the screens
-- What the signed-in admin may see and change. Empty for everyone else.
create function public.platform_my_role() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('role', a.role, 'areas', coalesce((select jsonb_object_agg(r.area, case when r.can_change then 'change' else 'view' end)
      from sysadmin.admin_role_areas r where r.role = a.role), '{}'::jsonb))
    from sysadmin.admins a where a.user_id = (select auth.uid());
$$;

create function public.platform_team() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_owner();
begin
  return jsonb_build_object(
    'people', (select jsonb_agg(jsonb_build_object('user_id', a.user_id, 'email', u.email, 'role', a.role, 'me', a.user_id = v_me, 'added_at', a.added_at,
        'last_sign_in_at', u.last_sign_in_at, 'two_step', exists (select 1 from auth.mfa_factors f where f.user_id = a.user_id and f.status = 'verified'))
        order by a.added_at, a.user_id) from sysadmin.admins a join auth.users u on u.id = a.user_id),
    'invites', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'email', i.email, 'role', i.role, 'expires_at', i.expires_at,
        'ended', i.expires_at <= now()) order by i.created_at) from sysadmin.admin_invites i where i.accepted_at is null and i.cancelled_at is null), '[]'::jsonb));
end $$;

create function public.platform_team_invite(p_email text, p_role text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_owner(); v_email text := lower(btrim(coalesce(p_email, ''))); v_id uuid; v_sent boolean;
begin
  perform sysadmin.require_new_code();
  if v_email !~ '^[^@\s<>",;]+@[^@\s<>",;]+\.[^@\s<>",;]+$' or char_length(v_email) > 254 then raise exception 'Enter a full email address'; end if;
  if p_role = 'owner' then raise exception 'Invite them with another role first. Once they are in, you can make them an owner.'; end if;
  if p_role is null or p_role not in ('support', 'billing', 'technical', 'viewer') then raise exception 'Choose a role'; end if;
  if exists (select 1 from sysadmin.admins a join auth.users u on u.id = a.user_id where lower(u.email) = v_email) then raise exception 'They are already on the team'; end if;
  lock table sysadmin.admin_invites in share row exclusive mode;
  update sysadmin.admin_invites set cancelled_at = now() where email = v_email and accepted_at is null and cancelled_at is null;
  if (select count(*) from sysadmin.admin_invites where created_at > now() - interval '1 day') >= 20 then raise exception 'That is 20 invitations in a day. Try again tomorrow.'; end if;
  insert into sysadmin.admin_invites (email, role, invited_by) values (v_email, p_role, v_me) returning id into v_id;
  perform sysadmin.log('admin_invited', null, null, jsonb_build_object('email', v_email, 'role', p_role));
  v_sent := docs.share_mail(core.sales_desk(), v_email, 'You are invited to the ErpJoy admin team',
    'You have been invited to help run ErpJoy as: ' || sysadmin.role_name(p_role) || E'.\n\nSign in or sign up with this email address, turn on two-step sign-in, then accept here within 3 days:\n'
    || accounting.app_url() || E'/admin-invite\n\nIf you did not expect this, ignore this email. Nothing happens unless you accept.');
  perform sysadmin.tell_team('Admin team: someone was invited', v_email || ' was invited as ' || sysadmin.role_name(p_role) || '.');
  return jsonb_build_object('id', v_id, 'emailed', coalesce(v_sent, false));
end $$;

create function public.platform_team_invite_cancel(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_email text;
begin
  perform sysadmin.require_owner();
  update sysadmin.admin_invites set cancelled_at = now() where id = p_id and accepted_at is null and cancelled_at is null returning email into v_email;
  if v_email is null then raise exception 'That invitation is no longer open'; end if;
  perform sysadmin.log('admin_invite_cancelled', null, null, jsonb_build_object('email', v_email));
end $$;

create function public.my_admin_invite() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', i.id, 'email', i.email, 'role', i.role, 'expires_at', i.expires_at) from sysadmin.my_invites() i limit 1;
$$;

create function public.accept_admin_invite(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := (select auth.uid()); i sysadmin.admin_invites;
begin
  if v_me is null then raise exception 'Not found'; end if;
  if coalesce((select auth.jwt()) ->> 'aal', 'aal1') <> 'aal2' then raise exception 'Two-factor sign-in needed' using errcode = '42501'; end if;
  lock table sysadmin.admins in share row exclusive mode;
  perform 1 from sysadmin.admin_invites where id = p_id for update;
  select * into i from sysadmin.my_invites() m where m.id = p_id;   -- read again after the locks
  if i.id is null then raise exception 'This invitation is no longer open. Ask for a new one.'; end if;
  if exists (select 1 from sysadmin.admins where user_id = v_me) then raise exception 'You are already on the team'; end if;
  update sysadmin.admin_invites set accepted_at = now() where id = i.id;
  insert into sysadmin.admins (user_id, added_by, role) values (v_me, i.invited_by, i.role);
  perform sysadmin.log('admin_added', v_me, null, jsonb_build_object('role', i.role, 'invited_by', i.invited_by));
  perform sysadmin.tell_team('Admin team: someone joined', i.email || ' accepted and can now sign in to the admin panel as ' || sysadmin.role_name(i.role) || '.');
end $$;

create function public.platform_team_set_role(p_user uuid, p_role text) returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_owner(); v_old text; v_email text; v_company text;
begin
  perform sysadmin.require_new_code();
  if p_role is null or p_role not in ('owner', 'support', 'billing', 'technical', 'viewer') then raise exception 'Choose a role'; end if;
  if p_user = v_me then raise exception 'You can''t change your own role. Ask another owner.'; end if;
  lock table sysadmin.admins in share row exclusive mode;
  perform sysadmin.require_owner();   -- two owners changing each other at once: the second one is no longer an owner
  select a.role, u.email into v_old, v_email from sysadmin.admins a join auth.users u on u.id = a.user_id where a.user_id = p_user;
  if v_old is null then raise exception 'Not found'; end if;
  if v_old = p_role then return; end if;
  if p_role = 'owner' then
    -- A company an owner belongs to counts as our own test company, so it would drop out of the money figures
    select t.name into v_company from public.tenant_members m join public.tenants t on t.id = m.tenant_id where m.user_id = p_user and platform.env_of(m.tenant_id) = 'live'
       and not exists (select 1 from sysadmin.support_sessions s where s.tenant_id = m.tenant_id and s.admin_id = p_user and s.ended_at is null) limit 1;
    if v_company is not null then raise exception 'They belong to a customer company (%). An owner needs an account of their own.', v_company; end if;
  end if;
  if v_old = 'owner' then perform sysadmin.keep_test_companies(p_user, v_me); end if;
  update sysadmin.admins set role = p_role where user_id = p_user;
  if not sysadmin.role_may(p_role, 'platform_support_begin') then perform sysadmin.end_support_of(p_user, 'role_changed'); end if;
  if v_old = 'owner' then update sysadmin.admin_invites set cancelled_at = now() where invited_by = p_user and accepted_at is null and cancelled_at is null; end if;
  perform sysadmin.log('admin_role_changed', p_user, null, jsonb_build_object('from', v_old, 'to', p_role));
  perform sysadmin.tell_team('Admin team: a role changed', v_email || ' went from ' || sysadmin.role_name(v_old) || ' to ' || sysadmin.role_name(p_role) || '.');
end $$;

-- For someone on the team who lost their phone. They sign in with their password and set up a new code.
create function public.platform_team_reset_two_step(p_user uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_owner(); v_email text;
begin
  perform sysadmin.require_new_code();
  if p_user = v_me then raise exception 'Another owner has to reset yours.'; end if;
  select u.email into v_email from sysadmin.admins a join auth.users u on u.id = a.user_id where a.user_id = p_user;
  if v_email is null then raise exception 'Not found'; end if;
  delete from auth.mfa_factors where user_id = p_user;
  delete from auth.sessions where user_id = p_user;
  perform sysadmin.log('admin_two_step_reset', p_user, null);
  perform sysadmin.tell_team('Admin team: two-step sign-in was reset', 'The two-step code of ' || v_email || ' was removed. They set up a new one at their next sign-in.');
end $$;

create or replace function public.platform_remove_admin(p_user uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := sysadmin.require_owner(); v_email text; v_role text;
begin
  perform sysadmin.require_new_code();
  lock table sysadmin.admins in share row exclusive mode;
  perform sysadmin.require_owner();
  select u.email, a.role into v_email, v_role from sysadmin.admins a join auth.users u on u.id = a.user_id where a.user_id = p_user;
  if v_email is null then raise exception 'Not found'; end if;
  if not exists (select 1 from sysadmin.admins where role = 'owner' and user_id <> p_user) then raise exception 'There must be at least one owner'; end if;
  perform sysadmin.end_support_of(p_user, 'admin_removed');
  update sysadmin.admin_invites set cancelled_at = now() where invited_by = p_user and accepted_at is null and cancelled_at is null;
  if v_role = 'owner' then perform sysadmin.keep_test_companies(p_user, v_me); end if;
  delete from sysadmin.admins where user_id = p_user;
  perform sysadmin.log('admin_removed', p_user, null);
  perform sysadmin.tell_team('Admin team: someone was removed', v_email || ' can no longer open the admin panel.');
end $$;

-- The old one-step way in is closed
create or replace function public.platform_add_admin(p_email text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_owner();
  raise exception 'Admins are invited now. Refresh the page and use Invite.';
end $$;

do $$ declare f text; begin
  foreach f in array array['sysadmin.role_may(text, text)', 'sysadmin.require_admin()', 'sysadmin.require_owner()', 'sysadmin.require_new_code()', 'sysadmin.role_name(text)',
      'sysadmin.tell_team(text, text)', 'sysadmin.end_support_of(uuid, text)', 'sysadmin.keep_test_companies(uuid, uuid)', 'sysadmin.my_invites()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['platform_my_role()', 'platform_team()', 'platform_team_invite(text, text)', 'platform_team_invite_cancel(uuid)', 'my_admin_invite()',
      'accept_admin_invite(uuid)', 'platform_team_set_role(uuid, text)', 'platform_team_reset_two_step(uuid)', 'platform_remove_admin(uuid)', 'platform_add_admin(text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ------------------------------------------------------------------ Places that asked "is this an admin?" and mean an owner
-- Puts a few words after the text it finds. Stops if the text is not there exactly once.
create function sysadmin.team_patch(p_fn text, p_find text, p_add text) returns void language plpgsql set search_path = '' as $$
declare v_def text; v_n int;
begin
  if to_regproc(p_fn) is null then raise exception 'Function % is missing', p_fn; end if;
  v_def := pg_get_functiondef(to_regproc(p_fn));
  v_n := regexp_count(v_def, p_find, 1, 'i');
  if v_n <> 1 then raise exception 'Expected one match in %, found % for %', p_fn, v_n, p_find; end if;
  execute regexp_replace(v_def, '(' || p_find || ')', '\1 /*team*/ ' || p_add || ' /*team-end*/', 'i');
end $$;

-- Only an owner's own companies count as test companies, so staff who also use ErpJoy elsewhere don't change the figures
select sysadmin.team_patch('platform.env_of', 'join sysadmin\.admins a on a\.user_id = m\.user_id', 'and a.role = ''owner''');
-- Company API keys and the file scanner reach every company
select sysadmin.team_patch('public.companies_api', 'from sysadmin\.admins where user_id = c\.created_by', 'and role = ''owner''');
select sysadmin.team_patch('public.platform_api_clients', 'from sysadmin\.admins a where a\.user_id = c\.created_by', 'and a.role = ''owner''');
select sysadmin.team_patch('public.platform_file_scan_open', 'FROM sysadmin\.admins WHERE user_id = \(SELECT auth\.uid\(\)\)', 'AND role = ''owner''');
-- "Another admin must approve": only when there is another one who can
select sysadmin.team_patch('public.eng_change_approve', 'from sysadmin\.admins where user_id <> v_me', 'and role = ''owner''');
select sysadmin.team_patch('public.market_publisher_decide', 'from sysadmin\.admins a where a\.user_id <> v_uid', 'and a.role = ''owner''');
select sysadmin.team_patch('public.market_review_save', 'from sysadmin\.admins a where a\.user_id not in \(v_uid\)', 'and a.role = ''owner''');
-- This one had its own check without two-step sign-in
select sysadmin.team_patch('core.books_check_latest', '\mBEGIN\M', 'perform sysadmin.require_admin();');
-- "On the list" alone opened these, with any role and without two steps. am_platform_admin guards the partner network,
-- the tax tables and which server keys are set.
select sysadmin.team_patch('public.am_platform_admin', 'FROM sysadmin\.admins WHERE user_id = auth\.uid\(\)', 'AND role = ''owner'' AND coalesce((SELECT auth.jwt()) ->> ''aal'', ''aal1'') = ''aal2''');
select sysadmin.team_patch('planning.staff_audits_all', '\mBEGIN\M', 'PERFORM sysadmin.require_owner();');
select sysadmin.team_patch('planning.staff_audit_funnel', '\mBEGIN\M', 'PERFORM sysadmin.require_owner();');
select sysadmin.team_patch('public.tenant_plan_status', 'from sysadmin\.admins a where a\.user_id = auth\.uid\(\)', 'and coalesce((select auth.jwt()) ->> ''aal'', ''aal1'') = ''aal2''');
-- Sending every visitor of the app to another page could lead owners to a copy of the sign-in page
select sysadmin.team_patch('grc.shield_add_rules', 'perform security\.shield_scope\(p_tenant\);', 'if p_tenant is null and v_url is not null then perform sysadmin.require_owner(); end if;');
-- What a company pays is only for roles that see money
select sysadmin.team_patch('public.platform_lc_signals', 'to_jsonb\(r\)',
  '- case when sysadmin.role_may((select a.role from sysadmin.admins a where a.user_id = (select auth.uid())), ''platform_contracts'') then '''' else ''monthly_usd'' end');
-- Alerts go to the people who can act on them
select sysadmin.team_patch('platform.tell_admins', 'join auth\.users u on u\.id = s\.user_id',
  'where s.role = ''owner'' or (p_link not like ''%tab=admins%'' and s.role = case when p_link like ''/dashboard/platform/money%'' then ''billing'' else ''technical'' end)');
select sysadmin.team_patch('guard.alert', 'where u\.email is not null', 'and a.role = ''owner''');
select sysadmin.team_patch('planning.staff_audit_notify', 'WHERE u\.email IS NOT NULL', 'AND s.role = ''owner''');
-- A customer company's owner could remove the two-step code of one of our admins who belongs to that company
select sysadmin.team_patch('public.security_reset_member_mfa', 'IF v_target IS NULL THEN RAISE EXCEPTION ''Not found''; END IF;',
  'IF EXISTS (SELECT 1 FROM sysadmin.admins WHERE user_id = p_user) THEN RAISE EXCEPTION ''This person works for ErpJoy. An ErpJoy owner has to reset it.''; END IF;');
drop function sysadmin.team_patch(text, text, text);
