-- The few live tables and functions the plan billing and distribution migrations read, in their live shapes.
create schema auth; create schema core; create schema accounting; create schema sysadmin; create schema integrations;
create schema vault; create schema net; create schema extensions; create extension pgcrypto schema extensions;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.user', true), '')::uuid $$;
create function auth.jwt() returns jsonb language sql stable as $$ select jsonb_build_object('aal', coalesce(nullif(current_setting('test.aal', true), ''), 'aal1')) $$;
create table auth.users (id uuid primary key, email text, email_confirmed_at timestamptz default now());
create table public.tenants (id uuid primary key default gen_random_uuid(), name text not null, created_at timestamptz not null default now(), is_active boolean not null default true);
create table public.tenant_members (tenant_id uuid, user_id uuid, role text, created_at timestamptz default now());
create table core.tenant_countries (tenant_id uuid, country text, is_home boolean);
create table core.tenant_industry (tenant_id uuid, code text);
create table sysadmin.admins (user_id uuid primary key);
create table sysadmin.audit (admin_id uuid not null, action text, target_user uuid, target_tenant uuid, detail jsonb);
create table sysadmin.tenant_plans (tenant_id uuid primary key, plan text not null, reason text, set_by uuid, set_at timestamptz);
create function sysadmin.tenant_plan(p uuid) returns text language sql stable as $$ select coalesce((select plan from sysadmin.tenant_plans where tenant_id = p), 'free') $$;
create function sysadmin.require_admin() returns uuid language plpgsql stable security definer as $$ begin
  if auth.uid() is null or not exists (select 1 from sysadmin.admins where user_id = auth.uid()) then raise exception 'Not found'; end if;
  if coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2' then raise exception 'Two-factor sign-in needed' using errcode = '42501'; end if;
  return auth.uid(); end $$;
create function sysadmin.log(p_action text, p_user uuid, p_tenant uuid, p_detail jsonb default '{}') returns void language sql security definer as $$
  insert into sysadmin.audit values (auth.uid(), p_action, p_user, p_tenant, p_detail) $$;
create function public.am_platform_admin() returns boolean language sql stable security definer as $$ select exists (select 1 from sysadmin.admins where user_id = auth.uid()) $$;
create function accounting.require_manager(uuid) returns void language sql as $$ select $$;
-- 9500 lists its functions and tells people things
create schema crm; create schema platform; create schema docs;
create table sysadmin.admin_actions (action text primary key, area text, changes boolean);
create table sysadmin.server_key_functions (service text, fn text);
create table crm.notifications (tenant_id uuid, user_id uuid, title text, body text, link text, dedupe_key text, category text);
create unique index on crm.notifications (tenant_id, user_id, dedupe_key) where dedupe_key is not null;
create function sysadmin.require_new_code() returns void language sql as $$ select $$;
create function platform.cc_check_env(text) returns void language sql as $$ select $$;
create function platform.env_of(uuid) returns text language sql as $$ select 'live' $$;
create table public.told (title text, body text, link text, key text unique);
create function platform.tell_admins(p_title text, p_body text, p_link text, p_key text, p_email boolean default false) returns void language sql security definer set search_path = '' as $$
  insert into public.told values (p_title, p_body, p_link, p_key) on conflict do nothing $$;
-- The secret store, without the encryption, and the outbox
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, secret text, description text);
insert into vault.secrets (name, secret) values ('resend_api_key', 'test');
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(new_secret text, new_name text default null, new_description text default '') returns uuid language sql as $$
  insert into vault.secrets (name, secret, description) values (new_name, new_secret, new_description) returning id $$;
create function vault.update_secret(secret_id uuid, new_secret text) returns void language sql as $$ update vault.secrets set secret = new_secret where id = secret_id $$;
create table public.sent (n bigint generated always as identity, body jsonb);
create function net.http_post(url text, body jsonb, headers jsonb, timeout_milliseconds int) returns bigint language sql as $$ insert into public.sent (body) values (body) returning n $$;
-- What came back for each request
create table net._http_response (id bigint, status_code int, error_msg text, content text);
