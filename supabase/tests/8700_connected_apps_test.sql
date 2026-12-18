-- Test for 8700_connected_apps.sql. Runs inside BEGIN..ROLLBACK, leaves nothing behind.
-- Local: docker exec -i supabase_db_getly-localtest psql -U postgres -v ON_ERROR_STOP=1 < supabase/tests/8700_connected_apps_test.sql
-- (run from the repo root; stubs security.require_role (3100) and security.threat_alerts (8600) when missing,
--  then applies 8670 and 8700 inside the transaction).
\set ON_ERROR_STOP 1
begin;

create schema if not exists security;
do $stub$
begin
  if to_regprocedure('security.require_role(uuid,text[])') is null then
    execute $f$
      create function security.require_role(p_tenant uuid, p_roles text[] default null) returns text
      language plpgsql stable security definer set search_path to '' as $b$
      declare v_role text;
      begin
        if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
        select tm.role into v_role from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = auth.uid();
        if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
        if p_roles is not null and not (v_role = any (p_roles)) then
          raise exception 'Only % can do that', array_to_string(p_roles, ', ') using errcode = '42501';
        end if;
        return v_role;
      end $b$;$f$;
  end if;
  if to_regclass('security.threat_alerts') is null then
    create table security.threat_alerts (
      id bigint generated always as identity primary key,
      tenant_id uuid not null references public.tenants(id) on delete cascade,
      rule text not null check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                                          'bulk_export', 'mass_delete', 'role_grant')),
      severity text not null check (severity in ('high', 'medium', 'low')),
      user_id uuid, email text, title text not null, what text not null, why text not null,
      evidence jsonb not null default '[]'::jsonb,
      fingerprint text not null check (length(fingerprint) between 3 and 300),
      happened_at timestamptz not null,
      status text not null default 'open' check (status in ('open', 'acknowledged', 'dismissed')),
      status_note text, status_by uuid, status_at timestamptz,
      created_at timestamptz not null default now(),
      unique (tenant_id, fingerprint));
  end if;
end $stub$;

\i supabase/migrations/8670_security_score.sql
\i supabase/migrations/8700_connected_apps.sql

create temp table t_ids (k text primary key, id uuid not null);
grant all on t_ids to authenticated;
insert into t_ids values ('tenant', gen_random_uuid()), ('other', gen_random_uuid()), ('owner', gen_random_uuid()),
  ('admin', gen_random_uuid()), ('viewer', gen_random_uuid()), ('compliance', gen_random_uuid()),
  ('left', gen_random_uuid()), ('demoted', gen_random_uuid()), ('stranger', gen_random_uuid());
create temp table t_res (name text, ok boolean, detail text);
grant all on t_res to authenticated;

insert into auth.users (id, email, instance_id, aud, role)
select id, k || '-8700@test.local', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated'
  from t_ids where k not in ('tenant', 'other');
-- The local copy's role list predates compliance_officer (used by 8600/8670); widen it for this run only.
alter table public.tenant_members drop constraint if exists tenant_members_role_check;
insert into public.tenants (id, name) select id, 'Test 8700 ' || k from t_ids where k in ('tenant', 'other');
insert into public.tenant_members (tenant_id, user_id, role)
select (select id from t_ids where k = 'tenant'), id, case k when 'owner' then 'owner' when 'admin' then 'admin'
  when 'compliance' then 'compliance_officer' else 'viewer' end
  from t_ids where k in ('owner', 'admin', 'viewer', 'compliance', 'demoted');
insert into public.tenant_members (tenant_id, user_id, role)
select (select id from t_ids where k = 'other'), (select id from t_ids where k = 'stranger'), 'owner';

-- API keys
insert into integrations.api_keys (id, tenant_id, name, prefix, key_hash, created_by, created_at, last_used_at, scope, resources)
select gen_random_uuid(), t.id, v.name, 'gk_test', 'HASHSECRET' || v.name, (select id from t_ids where k = v.who),
       now() - v.age, now() - v.used, v.scope, v.res
  from t_ids t, (values
    ('k_broad', 'owner', interval '1 day', interval '1 hour', 'write', null::text[]),
    ('k_stale', 'owner', interval '400 days', interval '100 days', 'read', array['contacts']),
    ('k_left', 'left', interval '1 day', interval '1 hour', 'read', array['contacts']),
    ('k_ok', 'owner', interval '1 day', interval '1 hour', 'read', array['contacts'])) v(name, who, age, used, scope, res)
 where t.k = 'tenant';
insert into integrations.api_keys (id, tenant_id, name, prefix, key_hash, created_by, created_at, scope, revoked_at)
select gen_random_uuid(), id, 'k_revoked', 'gk_test', 'HASHSECRETrev', (select id from t_ids where k = 'owner'), now(), 'read', now()
  from t_ids where k = 'tenant';
insert into integrations.api_keys (id, tenant_id, name, prefix, key_hash, created_by, created_at, scope)
select gen_random_uuid(), id, 'k_other_company', 'gk_test', 'HASHSECRETother', (select id from t_ids where k = 'stranger'), now(), 'write'
  from t_ids where k = 'other';
insert into t_ids select 'other_key', id from integrations.api_keys where name = 'k_other_company';

-- Webhooks. New rows are already refused for http/IP addresses (integrations.url_problem); the rule is for older
-- rows saved before that check, so this run lifts the check to plant one.
alter table integrations.webhooks drop constraint if exists webhooks_url_check;
insert into integrations.webhooks (id, tenant_id, name, url, events, secret_id, secret_hint, enabled, failures_in_row, created_by, created_at, last_success_at)
select gen_random_uuid(), t.id, v.name, v.url, array['invoice.paid'], gen_random_uuid(), 'ab12', true, v.fails, (select id from t_ids where k = v.who),
       now() - v.age, now()
  from t_ids t, (values
    ('w_ip', 'http://1.2.3.4/hook', 0, 'owner', interval '1 day'),
    ('w_ok', 'https://hooks.slack.com/services/T000/SECRETPATH', 0, 'owner', interval '30 days'),
    ('w_new', 'https://new.example.net/x?token=URLSECRET', 0, 'owner', interval '1 day'),
    ('w_fail', 'https://hooks.slack.com/services/T001/B', 5, 'owner', interval '30 days'),
    ('w_demoted', 'https://hooks.slack.com/services/T002/C', 0, 'demoted', interval '30 days')) v(name, url, fails, who, age)
 where t.k = 'tenant';

-- SCIM token (healthy; its role list cannot hold owner/admin) and single sign-on that makes admins
insert into core.scim_tokens (id, tenant_id, name, token_hash, token_hint, default_role, created_by, last_used_at)
select gen_random_uuid(), id, 's_token', encode(extensions.digest('SCIMHASHSECRET', 'sha256'), 'hex'), 'ab12', 'viewer', (select id from t_ids where k = 'owner'), now()
  from t_ids where k = 'tenant';
insert into integrations.sso_configs (tenant_id, protocol, domains, metadata_url, default_role, status, updated_by)
select id, 'saml', array['acme8700.com'], 'https://idp.acme8700.com/metadata', 'admin', 'registered', (select id from t_ids where k = 'owner')
  from t_ids where k = 'tenant';

-- Card gateway with a key left in plain text in its settings
insert into commerce.card_connectors (tenant_id, provider, mode, config, is_active, updated_by, updated_at)
select id, 'stripe', 'test', '{"secret_key":"sk_test_PLAINSECRET123","publishable_key":"pk_test_123456789"}'::jsonb, true,
       (select id from t_ids where k = 'owner'), now()
  from t_ids where k = 'tenant';

-- ---------------------------------------------------------------- as the compliance officer: read only
set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', (select id from t_ids where k = 'compliance'), 'role', 'authenticated')::text, true);
create temp table t_page as select public.connected_apps((select id from t_ids where k = 'tenant')) as v;

insert into t_res
select 'compliance officer can view', (select v ? 'items' from t_page), null
union all select 'compliance officer cannot manage', (select not (v ->> 'can_manage')::boolean from t_page), null;
do $$ begin
  perform public.connected_app_mark_reviewed((select id from t_ids where k = 'tenant'), 'api_key', 'x');
  insert into t_res values ('compliance officer cannot mark reviewed', false, 'allowed');
exception when insufficient_privilege then insert into t_res values ('compliance officer cannot mark reviewed', true, sqlerrm);
end $$;

-- viewer and outsider are refused
select set_config('request.jwt.claims', json_build_object('sub', (select id from t_ids where k = 'viewer'), 'role', 'authenticated')::text, true);
do $$ begin
  perform public.connected_apps((select id from t_ids where k = 'tenant'));
  insert into t_res values ('viewer refused', false, 'allowed');
exception when insufficient_privilege then insert into t_res values ('viewer refused', true, sqlerrm);
end $$;
select set_config('request.jwt.claims', json_build_object('sub', (select id from t_ids where k = 'stranger'), 'role', 'authenticated')::text, true);
do $$ begin
  perform public.connected_apps((select id from t_ids where k = 'tenant'));
  insert into t_res values ('other company owner refused', false, 'allowed');
exception when insufficient_privilege then insert into t_res values ('other company owner refused', true, sqlerrm);
end $$;
do $$ begin
  perform security.capps_assess((select id from t_ids where k = 'tenant'));
  insert into t_res values ('internal assess not callable', false, 'allowed');
exception when insufficient_privilege then insert into t_res values ('internal assess not callable', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- rules (as owner)
select set_config('request.jwt.claims', json_build_object('sub', (select id from t_ids where k = 'owner'), 'role', 'authenticated')::text, true);
truncate t_page;
insert into t_page select public.connected_apps((select id from t_ids where k = 'tenant'));

create temp view t_items as select e from t_page, jsonb_array_elements(v -> 'items') e;
create or replace function pg_temp.codes(p_name text) returns text language sql as
  $$ select e ->> 'risk_codes' from t_items where e ->> 'name' = p_name $$;
create or replace function pg_temp.risk(p_name text) returns text language sql as
  $$ select e ->> 'risk' from t_items where e ->> 'name' = p_name $$;

insert into t_res values
  ('broad write key is high', pg_temp.risk('k_broad') = 'high' and pg_temp.codes('k_broad') = 'broad_access', pg_temp.codes('k_broad')),
  ('stale old key: unused + no expiry', pg_temp.codes('k_stale') = 'old_no_expiry,unused' and pg_temp.risk('k_stale') = 'medium', pg_temp.codes('k_stale')),
  ('key by leaver: maker_left medium', pg_temp.codes('k_left') = 'maker_left' and pg_temp.risk('k_left') = 'medium', pg_temp.codes('k_left')),
  ('healthy key ok', pg_temp.risk('k_ok') = 'ok', pg_temp.codes('k_ok')),
  ('revoked key not listed', pg_temp.risk('k_revoked') is null, null),
  ('other company key not listed', pg_temp.risk('k_other_company') is null, null),
  ('http IP webhook: insecure + ip high', pg_temp.codes('w_ip') = 'insecure_url,ip_url' or pg_temp.codes('w_ip') = 'ip_url,insecure_url', pg_temp.codes('w_ip')),
  ('known-domain webhook ok', pg_temp.risk('w_ok') = 'ok', pg_temp.codes('w_ok')),
  ('new domain webhook medium', pg_temp.codes('w_new') = 'new_domain', pg_temp.codes('w_new')),
  ('failing webhook medium', pg_temp.codes('w_fail') = 'failing', pg_temp.codes('w_fail')),
  ('webhook by demoted user', pg_temp.codes('w_demoted') = 'maker_not_admin', pg_temp.codes('w_demoted')),
  ('SCIM token in use ok', pg_temp.risk('s_token') = 'ok', pg_temp.codes('s_token')),
  ('SSO that makes admins high', (select e ->> 'risk_codes' from t_items where e ->> 'kind' = 'sso') = 'broad_access', null),
  ('plain-text gateway key high', (select e ->> 'risk_codes' from t_items where e ->> 'kind' = 'card_gateway') = 'plain_secret',
     (select e ->> 'risk_codes' from t_items where e ->> 'kind' = 'card_gateway')),
  ('plain-text field named, publishable key ignored',
     (select e -> 'risks' -> 0 ->> 'reason' from t_items where e ->> 'kind' = 'card_gateway') like '%(secret_key)%', null),
  ('sends_to is host only', (select e ->> 'sends_to' from t_items where e ->> 'name' = 'w_ok') = 'hooks.slack.com', null),
  ('added_by shows email', (select e ->> 'added_by' from t_items where e ->> 'name' = 'k_left') = 'left-8700@test.local', null),
  ('summary counts', (select (v -> 'summary' ->> 'high')::int from t_page) = 4, (select v ->> 'summary' from t_page));

-- No secret leaves the database
insert into t_res
select 'no secrets in page output',
       (select v::text !~ '(HASHSECRET|PLAINSECRET|SECRETPATH|URLSECRET|sk_test_|token_hash|key_hash|"config"|"url")' from t_page),
       null;

-- Threat alerts: one per high-risk item, not repeated on the next open
reset role;
insert into t_res
select 'threat alerts raised for high items', count(*) = 4, count(*)::text
  from security.threat_alerts where tenant_id = (select id from t_ids where k = 'tenant') and rule = 'connected_app';
set local role authenticated;
select public.connected_apps((select id from t_ids where k = 'tenant')) is not null;
reset role;
insert into t_res
select 'threat alerts not duplicated', count(*) = 4, count(*)::text
  from security.threat_alerts where tenant_id = (select id from t_ids where k = 'tenant') and rule = 'connected_app';
insert into t_res
select 'alert text has no secret', bool_and(what !~ '(PLAINSECRET|SECRETPATH|URLSECRET)'), null
  from security.threat_alerts where rule = 'connected_app';

-- Security score check uses connected apps
insert into t_res
select 'score api_keys check counts connected apps',
       (select c ->> 'status' = 'fail' and c ->> 'detail' like '% connected app(s)%'
          from jsonb_array_elements(security.score_activity_checks((select id from t_ids where k = 'tenant'))) c
         where c ->> 'key' = 'api_keys'), null;

-- ---------------------------------------------------------------- actions (as admin)
set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', (select id from t_ids where k = 'admin'), 'role', 'authenticated')::text, true);

select public.connected_app_mark_reviewed((select id from t_ids where k = 'tenant'), 'api_key',
  (select e ->> 'ref' from t_items where e ->> 'name' = 'k_stale'), 'Used by the yearly audit export');
select public.connected_app_mark_reviewed((select id from t_ids where k = 'tenant'), 'sso',
  (select e ->> 'ref' from t_items where e ->> 'kind' = 'sso'), null);
select public.connected_app_switch_off((select id from t_ids where k = 'tenant'), 'api_key',
  (select e ->> 'ref' from t_items where e ->> 'name' = 'k_broad'));
select public.connected_app_switch_off((select id from t_ids where k = 'tenant'), 'webhook',
  (select e ->> 'ref' from t_items where e ->> 'name' = 'w_ip'));
do $$ begin
  perform public.connected_app_switch_off((select id from t_ids where k = 'tenant'), 'card_gateway', 'stripe');
  insert into t_res values ('gateway switch-off sends to settings page', false, 'allowed');
exception when invalid_parameter_value then insert into t_res values ('gateway switch-off sends to settings page', true, sqlerrm);
end $$;
do $$ begin
  perform public.connected_app_switch_off((select id from t_ids where k = 'tenant'), 'api_key',
    (select id::text from t_ids where k = 'other_key'));
  insert into t_res values ('cannot switch off another company key', false, 'allowed');
exception when others then insert into t_res values ('cannot switch off another company key', true, sqlerrm);
end $$;

truncate t_page;
insert into t_page select public.connected_apps((select id from t_ids where k = 'tenant'));
reset role;
insert into t_res values
  ('revoked key gone from list', pg_temp.risk('k_broad') is null, null),
  ('revoke used existing function', (select revoked_at is not null from integrations.api_keys where name = 'k_broad'), null),
  ('webhook switched off', (select not enabled from integrations.webhooks where name = 'w_ip')
     and pg_temp.risk('w_ip') is null, null),
  ('other company key untouched', (select revoked_at is null from integrations.api_keys where name = 'k_other_company'), null),
  ('reviewed key no longer open', (select e ->> 'open' = 'false' and e ->> 'reviewed' = 'true' from t_items where e ->> 'name' = 'k_stale'), null),
  ('reviewed SSO alert acknowledged', (select status = 'acknowledged' from security.threat_alerts
     where rule = 'connected_app' and fingerprint like 'connected_app:sso:%'), null),
  ('summary after actions', (select (v -> 'summary' ->> 'high')::int = 1 and (v -> 'summary' ->> 'reviewed')::int = 2 from t_page),
     (select v ->> 'summary' from t_page));

-- A review stops holding when the risks change
update security.connected_app_reviews set risk_codes = 'unused' where kind = 'api_key';
insert into t_res values ('review lapses when risks change',
  (select (e ->> 'open')::boolean from jsonb_array_elements(security.capps_assess((select id from t_ids where k = 'tenant')) -> 'items') e
    where e ->> 'name' = 'k_stale'), null);

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from t_res order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from t_res;
-- Migration runs twice cleanly, and the rollback undoes it
\i supabase/migrations/8700_connected_apps.sql
\i supabase/rollback/8700_connected_apps_down.sql
select 'rollback leaves no 8700 objects' as check,
       to_regclass('security.connected_app_reviews') is null and to_regprocedure('public.connected_apps(uuid)') is null
       and to_regprocedure('security.score_activity_checks(uuid)') is not null as ok;
rollback;
