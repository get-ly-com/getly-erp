-- The few live tables and functions the plan billing and distribution migrations read, in their live shapes.
create schema auth; create schema core; create schema accounting; create schema sysadmin; create schema integrations;
create schema vault; create schema net;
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
create view vault.decrypted_secrets as select null::text as name, null::text as decrypted_secret where false;
