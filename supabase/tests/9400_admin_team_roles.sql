-- Behaviour test for 9400. Run on a local copy only; everything is rolled back.
\set ON_ERROR_STOP on
begin;
set local client_min_messages = warning;
create function pg_temp.ok(p boolean, what text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', what; end if; raise info 'ok  %', what; end $$;
create function pg_temp.fails(q text, pattern text, what text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm ~* pattern then raise info 'ok  %', what; return; end if;
    raise exception 'FAILED: % (got: %)', what, sqlerrm;
  end;
  raise exception 'FAILED: % (nothing was refused)', what;
end $$;
create function pg_temp.u(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.t(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000001' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.s(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000002' || lpad(n::text, 2, '0'))::uuid $$;
-- Signed in as person n, calling one action. The code is this many minutes old; null means no two-step sign-in.
create function pg_temp.act(n int, path text default null, code_age int default 1) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'session_id', pg_temp.s(n), 'role', 'authenticated', 'aal', case when code_age is null then 'aal1' else 'aal2' end,
      'amr', case when code_age is null then '[{"method":"password","timestamp":1}]'::json
        else json_build_array(json_build_object('method', 'password', 'timestamp', extract(epoch from now())::bigint), json_build_object('method', 'totp', 'timestamp', extract(epoch from now() - make_interval(mins => code_age))::bigint)) end)::text, true),
    set_config('request.jwt.claim.sub', pg_temp.u(n)::text, true), set_config('request.path', coalesce('/rpc/' || path, ''), true) $$;
create function pg_temp.role_of(n int) returns text language sql as $$ select role from sysadmin.admins where user_id = pg_temp.u(n) $$;
create function pg_temp.may(n int, path text) returns boolean language plpgsql as $$
begin
  perform pg_temp.act(n, path); perform sysadmin.require_admin(); return true;
exception when sqlstate 'PT403' then return false; end $$;

set local session_replication_role = replica;
insert into auth.users (id, email, email_confirmed_at) select pg_temp.u(n), 'u' || n || '@e.test', now() from generate_series(1, 12) n;
update auth.users set email_confirmed_at = null where id = pg_temp.u(10);
update auth.users set is_sso_user = true where id = pg_temp.u(11);
insert into sysadmin.admins (user_id, role) values (pg_temp.u(9), 'owner'), (pg_temp.u(1), 'support'), (pg_temp.u(2), 'billing'), (pg_temp.u(3), 'technical'), (pg_temp.u(4), 'viewer');
insert into public.tenants (id, name) select pg_temp.t(n), 'Co ' || n from generate_series(1, 4) n;
insert into public.tenant_members (tenant_id, user_id, role) values (pg_temp.t(1), pg_temp.u(9), 'owner'), (pg_temp.t(2), pg_temp.u(1), 'viewer'), (pg_temp.t(3), pg_temp.u(5), 'owner'), (pg_temp.t(3), pg_temp.u(3), 'viewer');
insert into auth.mfa_factors (id, user_id, status, factor_type, created_at) select pg_temp.t(50 + n), pg_temp.u(n), 'verified', 'totp', now() - interval '3 days' from generate_series(1, 12) n;
insert into auth.sessions (id, user_id, aal, factor_id) select pg_temp.s(n), pg_temp.u(n), 'aal2', pg_temp.t(50 + n) from generate_series(1, 12) n;
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it

-- Who may do what
select pg_temp.ok(pg_temp.may(9, x), 'an owner may: ' || x) from unnest(array['platform_overview', 'platform_set_member_role', 'something_new']) x;
select pg_temp.act(9); select pg_temp.ok(sysadmin.require_admin() = pg_temp.u(9), 'an owner also passes with no action name');
select pg_temp.ok(pg_temp.may(n, action) = yes, format('%s %s %s', role, case when yes then 'may' else 'may not' end, action)) from (values
  (1, 'support', 'platform_users', true), (1, 'support', 'platform_support_begin', true), (1, 'support', 'platform_help_save', true), (1, 'support', 'platform_app_errors', true),
  (1, 'support', 'platform_app_error_set', false), (1, 'support', 'platform_contracts', false), (1, 'support', 'platform_set_tenant_plan', false),
  (2, 'billing', 'platform_set_tenant_plan', true), (2, 'billing', 'platform_founder', true), (2, 'billing', 'platform_companies', true), (2, 'billing', 'platform_support_begin', false), (2, 'billing', 'platform_app_errors', false),
  (3, 'technical', 'platform_flag_save', true), (3, 'technical', 'shield_add_rules', true), (3, 'technical', 'books_check_latest', true), (3, 'technical', 'platform_contracts', false), (3, 'technical', 'platform_robot_setup', false), (3, 'technical', 'platform_file_scan_start', false),
  (4, 'read only', 'platform_contracts', true), (4, 'read only', 'platform_audit', true), (4, 'read only', 'platform_billing_agree', false), (4, 'read only', 'platform_help_save', false)) v(n, role, action, yes);
select pg_temp.ok(not exists (select 1 from generate_series(1, 4) n, unnest(array['platform_set_member_role', 'platform_api_client_create', 'platform_op_approve', 'platform_op_preview', 'omni_approval_decide', 'omni_agent_run',
  'platform_lifecycle_erase', 'platform_lifecycle_set', 'platform_team', 'platform_team_invite', 'platform_team_set_role', 'platform_add_admin', 'platform_remove_admin', 'platform_ask_run', 'platform_billing_key_register',
  'platform_ipsso_sso_mark', 'platform_temp_access_request', 'platform_set_user_suspended', 'shield_save_settings', 'shield_new_key', 'something_new']) a where pg_temp.may(n, a)), 'the dangerous actions, and new ones, are for owners only');
select pg_temp.act(4), set_config('request.path', p, true), pg_temp.fails('select sysadmin.require_admin()', 'role doesn', 'refuses the path "' || p || '"')
  from unnest(array['', '/rpc/platform_users/', '/rpc/platform%5Fusers', '/rpc/x?/rpc/platform_users', '/platform_users', '/rpc/PLATFORM_USERS', E'/rpc/platform_users\n']) p;
select pg_temp.act(1, 'platform_users', null); select pg_temp.fails('select sysadmin.require_admin()', 'Two-factor', 'still needs two-step sign-in');
select pg_temp.act(5, 'platform_users'); select pg_temp.fails('select sysadmin.require_admin()', '^Not found$', 'a stranger learns nothing');

-- What the screens are told
select pg_temp.act(1); select pg_temp.ok(x ->> 'role' = 'support' and x #>> '{areas,companies}' = 'change' and x #>> '{areas,technical}' = 'view' and not x -> 'areas' ? 'money', 'support sees its own areas') from public.platform_my_role() x;
select pg_temp.act(5); select pg_temp.ok(public.platform_my_role() is null, 'a stranger has no role');

-- Inviting
select pg_temp.act(1, 'platform_team_invite'); select pg_temp.fails('select public.platform_team_invite(''u6@e.test'', ''viewer'')', 'role doesn', 'only an owner invites');
select pg_temp.act(9, 'platform_team_invite', 11); select pg_temp.fails('select public.platform_team_invite(''u6@e.test'', ''viewer'')', 'new two-step code', 'an 11 minute old code is too old');
select pg_temp.act(9, 'platform_team_invite');
select pg_temp.fails('select public.platform_team_invite(''u6@e.test'', ''owner'')', 'another role first', 'nobody is invited straight in as an owner');
select pg_temp.fails('select public.platform_team_invite(''u6@e.test'', ''boss'')', 'Choose a role', 'refuses a made-up role'), pg_temp.fails('select public.platform_team_invite(''u6'', ''viewer'')', 'full email', 'refuses a bad address'),
  pg_temp.fails('select public.platform_team_invite('' U1@e.test '', ''viewer'')', 'already on', 'refuses someone on the team');
select public.platform_team_invite(' U6@E.test', 'support') ->> 'id' as first \gset
select public.platform_team_invite('u6@e.test', 'support') ->> 'id' as inv \gset
select pg_temp.ok((select count(*) = 1 from sysadmin.admin_invites where cancelled_at is null) and :'first' <> :'inv', 'inviting again replaces the first one');
select public.platform_team_invite('u10@e.test', 'viewer') ->> 'id' as unconfirmed \gset
select public.platform_team_invite('u11@e.test', 'viewer') ->> 'id' as sso \gset

-- Accepting
select pg_temp.act(7, 'my_admin_invite'); select pg_temp.ok(public.my_admin_invite() is null, 'someone else sees no invitation');
select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'inv'), 'no longer open', 'and can''t use it');
select pg_temp.act(10, 'x'); select pg_temp.ok(public.my_admin_invite() is null, 'an unconfirmed address doesn''t count'), pg_temp.fails(format('select public.accept_admin_invite(%L)', :'unconfirmed'), 'no longer open', 'nor can it accept');
select pg_temp.act(11, 'x'); select pg_temp.ok(public.my_admin_invite() is null, 'an account from a company''s own sign-in system doesn''t count'), pg_temp.fails(format('select public.accept_admin_invite(%L)', :'sso'), 'no longer open', 'nor can it accept');
select pg_temp.act(6, 'my_admin_invite', null); select pg_temp.ok(public.my_admin_invite() ->> 'role' = 'support', 'the invited person sees it before two-step sign-in');
select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'inv'), 'Two-factor', 'but needs two steps to accept');
select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'first'), 'Two-factor|no longer', 'a replaced invitation is dead');
select pg_temp.act(6, 'accept_admin_invite'); select public.accept_admin_invite(:'inv');
select pg_temp.ok(pg_temp.role_of(6) = 'support', 'accepting gives the invited role');
select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'inv'), 'no longer open', 'it works once');
select pg_temp.ok(exists (select 1 from sysadmin.audit where action = 'admin_added' and target_user = pg_temp.u(6)) and exists (select 1 from crm.notifications where title like '%someone joined%'), 'it is written down and the owner is told');
select pg_temp.act(9, 'platform_team_invite'); select public.platform_team_invite('u7@e.test', 'viewer') ->> 'id' as late \gset
update sysadmin.admin_invites set expires_at = now() - interval '1 minute' where id = :'late';
select pg_temp.act(7, 'x'); select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'late'), 'no longer open', 'it ends after its time');
select pg_temp.act(9, 'platform_team'); select pg_temp.ok(jsonb_array_length(x -> 'people') = 6 and x::text like '%"ended": true%' and (x #>> '{people,0,email}') is not null, 'the team list shows people and invitations') from public.platform_team() x;
select public.platform_team_invite_cancel(:'late'); select pg_temp.fails(format('select public.platform_team_invite_cancel(%L)', :'late'), 'no longer open', 'cancelled once');
select pg_temp.act(1, 'platform_team'); select pg_temp.fails('select public.platform_team()', 'role doesn', 'only owners see the team list');

-- Changing a role
insert into sysadmin.support_requests (admin_id, tenant_id, status) values (pg_temp.u(6), pg_temp.t(4), 'approved');
insert into sysadmin.support_sessions (id, admin_id, tenant_id, ends_at) values (pg_temp.t(90), pg_temp.u(6), pg_temp.t(4), now() + interval '20 minutes');
insert into public.tenant_members (tenant_id, user_id, role) values (pg_temp.t(4), pg_temp.u(6), 'viewer');
select pg_temp.act(9, 'platform_team_set_role', 30); select pg_temp.fails(format('select public.platform_team_set_role(%L, ''viewer'')', pg_temp.u(6)), 'new two-step code', 'a role change needs a new code');
select pg_temp.act(9, 'platform_team_set_role'); select pg_temp.fails(format('select public.platform_team_set_role(%L, ''viewer'')', pg_temp.u(9)), 'your own role', 'nobody changes their own role');
select public.platform_team_set_role(pg_temp.u(6), 'technical');
select pg_temp.ok(pg_temp.role_of(6) = 'technical' and not exists (select 1 from public.tenant_members where user_id = pg_temp.u(6)) and not exists (select 1 from sysadmin.support_requests where status = 'approved'), 'losing support ends the open look inside a company');
select pg_temp.fails(format('select public.platform_team_set_role(%L, ''owner'')', pg_temp.u(1)), 'customer company \(Co 2\)', 'a member of a customer company can''t become an owner');
select public.platform_team_set_role(pg_temp.u(6), 'owner'); select pg_temp.ok(pg_temp.role_of(6) = 'owner', 'a team member can become an owner');

-- Figures and rules that asked "any admin?"
select pg_temp.ok(platform.env_of(pg_temp.t(1)) = 'test' and platform.env_of(pg_temp.t(2)) = 'live', 'only an owner''s company counts as a test company');
select pg_temp.act(9, 'eng_change_approve'); select pg_temp.fails('select public.eng_change_approve(null, ''mine'')', 'Another', 'with two owners, the other one approves');
select pg_temp.act(6, 'platform_team_set_role'); select public.platform_team_set_role(pg_temp.u(9), 'viewer');
select pg_temp.ok(platform.env_of(pg_temp.t(1)) = 'test' and platform.env_of(pg_temp.t(2)) = 'live', 'a former owner''s companies stay test companies');
select pg_temp.act(9, 'platform_team'); select pg_temp.fails('select public.platform_team()', 'role doesn', 'a former owner is out at once');
select pg_temp.act(6, 'eng_change_approve'); select pg_temp.ok(public.eng_change_approve(null, 'mine') = '{}', 'with one owner, a read-only admin doesn''t block approving');
select pg_temp.act(6, 'platform_team_set_role'); select public.platform_team_set_role(pg_temp.u(9), 'owner');
select pg_temp.ok(public.platform_file_scan_open(), 'the file scanner is for owners'); select pg_temp.act(3); select pg_temp.ok(not public.platform_file_scan_open(), 'and nobody else');
select pg_temp.act(4, 'books_check_latest', null); select pg_temp.fails('select core.books_check_latest()', 'Two-factor', 'the books check now needs two-step sign-in');
select pg_temp.act(5, 'security_reset_member_mfa'); select pg_temp.fails(format('select public.security_reset_member_mfa(%L, %L)', pg_temp.t(3), pg_temp.u(3)), 'works for ErpJoy', 'a customer can''t remove our staff''s two-step code');

-- A thief with an owner's open sign-in adds an authenticator of their own
insert into auth.mfa_factors (id, user_id, status, factor_type, created_at) values (pg_temp.t(80), pg_temp.u(9), 'verified', 'totp', now() - interval '1 hour');
update auth.sessions set factor_id = pg_temp.t(80) where id = pg_temp.s(9);
select pg_temp.act(9, 'platform_team_invite'); select pg_temp.fails('select public.platform_team_invite(''thief@e.test'', ''support'')', 'less than 24 hours', 'a code from a newly added authenticator changes nothing');
select pg_temp.fails(format('select public.platform_remove_admin(%L)', pg_temp.u(6)), 'less than 24 hours', 'nor removes another owner');
update auth.sessions set factor_id = pg_temp.t(59) where id = pg_temp.s(9);

-- What "on the list" alone used to open
select pg_temp.act(4, 'admin_save_distributor'); select pg_temp.fails('select distribution._guard()', 'admins only', 'a read-only admin can''t run the partner network');
select pg_temp.fails('select planning.staff_audits_all()', 'role doesn', 'nor read every company''s audits'), pg_temp.fails('select planning.staff_audit_funnel()', 'role doesn', 'nor the audit totals');
select pg_temp.act(9, 'admin_save_distributor', null); select pg_temp.fails('select distribution._guard()', 'admins only', 'an owner needs two steps for it');
select pg_temp.act(9, 'admin_save_distributor'); select distribution._guard(); select pg_temp.ok(public.am_platform_admin() and planning.staff_audits_all() = '[]', 'an owner still can');
select pg_temp.act(4, 'tenant_plan_status', null); select pg_temp.ok(public.tenant_plan_status(pg_temp.t(4)) is null, 'no company plans without two steps');
select pg_temp.act(3, 'shield_add_rules'); select pg_temp.ok(grc.shield_add_rules(null, 'ip', array['203.0.113.9']) = 1, 'technical may block an address');
select pg_temp.fails('select grc.shield_add_rules(null, ''country'', array[''GB''], ''https://copy.example'')', 'role doesn|Only an owner', 'but not send visitors to another page');
select pg_temp.act(9, 'shield_add_rules'); select pg_temp.ok(grc.shield_add_rules(null, 'country', array['GB'], 'https://ok.example') = 1, 'an owner may');
select pg_temp.act(3, 'shield_add_rules'); select pg_temp.ok(grc.shield_add_rules(pg_temp.t(3), 'ip', array['203.0.113.9'], 'https://ok.example') = 1, 'a company''s own rules work as before');
select pg_temp.act(1, 'platform_lc_signals'); select pg_temp.ok(not public.platform_lc_signals() -> 'renewals' -> 0 ? 'monthly_usd', 'support doesn''t see what a company pays');
select pg_temp.act(2, 'platform_lc_signals'); select pg_temp.ok((public.platform_lc_signals() #>> '{renewals,0,monthly_usd}')::numeric = 99.5, 'billing does');
select pg_temp.ok(not pg_temp.may(1, 'platform_upgrade_requests') and not pg_temp.may(3, 'platform_upgrade_requests') and pg_temp.may(2, 'platform_upgrade_requests'), 'prices and card endings are for billing');

-- Who is told
delete from crm.notifications where true;
insert into public.tenant_members (tenant_id, user_id, role) select core.sales_desk(), pg_temp.u(n), 'viewer' from unnest(array[1, 2, 3, 4, 6, 9]) n on conflict do nothing;
create function pg_temp.told(p text) returns text language plpgsql as $$ declare v text; begin
  perform platform.tell_admins('t', 'b', p, 'k' || coalesce(p, ''), false);
  select string_agg(right(user_id::text, 1), ',' order by user_id) into v from crm.notifications where dedupe_key = 'k' || coalesce(p, ''); return v; end $$;
select pg_temp.ok(pg_temp.told('/dashboard/platform/problems') = '3,6,9', 'problems go to owners and technical'), pg_temp.ok(pg_temp.told('/dashboard/platform/money?tab=billing-check') = '2,6,9', 'money goes to owners and billing'),
  pg_temp.ok(pg_temp.told('/dashboard/platform?tab=admins') = '6,9', 'team changes go to owners'), pg_temp.ok(pg_temp.told(null) = '6,9', 'no link: owners');

-- Reset and removal
select pg_temp.act(9, 'platform_team_reset_two_step'); select pg_temp.fails(format('select public.platform_team_reset_two_step(%L)', pg_temp.u(9)), 'Another owner', 'not your own code');
select pg_temp.fails(format('select public.platform_team_reset_two_step(%L)', pg_temp.u(5)), 'Not found', 'only for people on the team');
select public.platform_team_reset_two_step(pg_temp.u(3)); select pg_temp.ok(not exists (select 1 from auth.mfa_factors where user_id = pg_temp.u(3)) and not exists (select 1 from auth.sessions where user_id = pg_temp.u(3)), 'a reset removes the code and signs them out');
select pg_temp.act(3, 'platform_app_errors'); select pg_temp.fails('select sysadmin.require_admin()', 'signed out', 'and a token from before the reset stops at once');
select pg_temp.act(9, 'platform_remove_admin', 30); select pg_temp.fails(format('select public.platform_remove_admin(%L)', pg_temp.u(6)), 'new two-step code', 'removing needs a new code');
select pg_temp.act(6, 'platform_team_invite'); select public.platform_team_invite('u12@e.test', 'viewer') ->> 'id' as orphan \gset
select pg_temp.act(9, 'platform_remove_admin'); select public.platform_remove_admin(pg_temp.u(6));
select pg_temp.ok(pg_temp.role_of(6) is null, 'removed'); select pg_temp.act(12, 'x'); select pg_temp.fails(format('select public.accept_admin_invite(%L)', :'orphan'), 'no longer open', 'an invitation dies with the owner who sent it');
select pg_temp.act(9, 'platform_remove_admin'); select pg_temp.fails(format('select public.platform_remove_admin(%L)', pg_temp.u(9)), 'at least one owner', 'the last owner stays');
select pg_temp.fails('select public.platform_add_admin(''u7@e.test'')', 'invited now', 'the old one-step way in is closed');
select pg_temp.ok(not has_function_privilege('anon', 'public.' || f, 'execute') and has_function_privilege('authenticated', 'public.' || f, 'execute'), 'signed-in people only: ' || f)
  from unnest(array['platform_my_role()', 'platform_team()', 'platform_team_invite(text,text)', 'accept_admin_invite(uuid)', 'my_admin_invite()', 'platform_remove_admin(uuid)']) f;
select pg_temp.ok(not has_function_privilege('authenticated', 'sysadmin.role_may(text,text)', 'execute') and not has_table_privilege('authenticated', 'sysadmin.admin_invites', 'select'), 'the inside parts are closed');
rollback;
