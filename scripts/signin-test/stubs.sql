-- Stand-ins for the parts of the live database that 8765-8767 touch. Throwaway database only.
create role anon; create role authenticated;
create schema auth; create schema access; create schema security; create schema sysadmin; create schema grc; create schema core;
create schema crm; create schema integrations; create schema cron; create schema vault; create schema net; create schema extensions;
create type auth.aal_level as enum ('aal1','aal2','aal3');
create table auth.users (id uuid primary key, email varchar(255));
create table auth.sessions (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id), created_at timestamptz default now(), not_after timestamptz, aal auth.aal_level, oauth_client_id uuid);
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select nullif(auth.jwt() ->> 'sub', '')::uuid $$;
create table public.tenants (id uuid primary key, name text);
create table public.tenant_members (tenant_id uuid references public.tenants(id) on delete cascade, user_id uuid references auth.users(id) on delete cascade,
  role text check (role in ('owner','admin','accountant','viewer')), created_at timestamp default now(), primary key (tenant_id, user_id));
create table access.policy (tenant_id uuid primary key, ip_allow text[], ip_mode text);
create table access.break_glass (tenant_id uuid, user_id uuid, closed_at timestamptz, ends_at timestamptz);
create table access.events (id bigint generated always as identity, tenant_id uuid, user_id uuid, kind text, perm_key text, target_user uuid, detail jsonb);
create function access.log(p_tenant uuid, p_kind text, p_key text default null, p_target uuid default null, p_detail jsonb default '{}') returns void language sql as
  $$ insert into access.events (tenant_id,user_id,kind,perm_key,target_user,detail) values (p_tenant,auth.uid(),p_kind,p_key,p_target,p_detail) $$;
create function access.base_role(p_tenant uuid, p_user uuid) returns text language sql stable as $$ select role from public.tenant_members where tenant_id=p_tenant and user_id=p_user $$;
create function access.request_ip() returns inet language sql stable as $$ select (nullif(current_setting('request.headers', true), '')::json ->> 'cf-connecting-ip')::inet $$;
create function access.country_block(uuid, boolean) returns text language sql stable as 'select null::text';
create function access.ip_in_list(inet, text[]) returns boolean language sql stable as 'select true';
create function access.ip_note(uuid, inet, text) returns void language sql as 'select';
create function access.lifecycle_block(uuid, text) returns text language sql stable as 'select null::text';
create function access.lifecycle_message(uuid, text) returns text language sql stable as 'select null::text';
create function access.is_finance_key(text) returns boolean language sql stable as 'select false';
create function access.ipsso_block(p_tenant uuid) returns text language sql stable as 'select null::text';
create function access.policy_block(p_tenant uuid) returns text language plpgsql stable security definer as $$ begin return access.ipsso_block(p_tenant); end $$;
create function integrations.sso_blocks(uuid) returns boolean language sql stable as 'select false';
create function core.feature_of(text) returns text language sql stable as 'select $1';
create function core.feature_allowed(uuid, text) returns boolean language sql stable as 'select true';
create table core.elevations (tenant_id uuid, user_id uuid, status text, from_role text);
create table sysadmin.econ_features (key text, name text);
create function sysadmin.server_key_check(p text) returns text language sql stable as $$ select case when p = 'k' then 'guard' end $$;
create table security.login_events (id bigint generated always as identity primary key, user_id uuid, email text, success boolean, ip inet, country text, city text,
  latitude double precision, longitude double precision, user_agent text, reason text, created_at timestamptz default clock_timestamp());
create table security.threat_alerts (id bigint generated always as identity, tenant_id uuid, rule text, severity text, user_id uuid, email text, title text, what text, why text,
  evidence jsonb, fingerprint text, happened_at timestamptz, unique (tenant_id, fingerprint));
create function grc.threat_login_record(p_key text, p_email text, p_user uuid, p_success boolean, p_ip text, p_country text, p_city text, p_latitude double precision, p_longitude double precision, p_user_agent text, p_reason text)
  returns void language sql as $$ insert into security.login_events (user_id,email,success,ip,country,city) values (p_user, coalesce(p_email,(select email from auth.users where id=p_user)), p_success, p_ip::inet, p_country, p_city) $$;
create table crm.notifications (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, user_id uuid not null, title text not null, body text, link text, dedupe_key text, category text, created_at timestamp not null default now());
create table cron.job (jobname text primary key, schedule text, command text);
create function cron.schedule(a text, b text, c text) returns bigint language sql as $$ insert into cron.job values (a,b,c) on conflict (jobname) do update set schedule=b, command=c returning 1::bigint $$;
create function cron.unschedule(a text) returns boolean language sql as $$ delete from cron.job where jobname = a returning true $$;
create table vault.decrypted_secrets (name text, decrypted_secret text);
insert into vault.decrypted_secrets values ('resend_api_key', 'test');
create table net.sent (body jsonb);
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000) returns bigint language sql as $$ insert into net.sent values (body) returning 1::bigint $$;
grant usage on schema public, access, auth to authenticated, anon;
