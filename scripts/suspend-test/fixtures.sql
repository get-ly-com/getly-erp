-- Just enough of the live tables for the suspend functions. live-functions.sql holds exact copies of the live functions (2026-12-23).
do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role service_role; exception when duplicate_object then null; end $$;
create schema if not exists auth; create schema platform; create schema sysadmin; create schema access; create schema docs;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid $$;
create or replace function auth.jwt() returns jsonb language sql stable as $$ select nullif(current_setting('request.jwt.claims', true), '')::jsonb $$;
create table public.tenants (id uuid primary key, name text not null, is_active boolean default true, created_at timestamptz default now());
create table public.tenant_members (tenant_id uuid, user_id uuid, role text);
create table public.tenant_invites (tenant_id uuid, role text, accepted_at timestamptz);
create table sysadmin.admins (user_id uuid primary key);
create table sysadmin.audit (id bigint generated always as identity, admin_id uuid, action text, target_user uuid, target_tenant uuid, detail jsonb, at timestamptz default now());
create table sysadmin.plan_limits (plan text); create table sysadmin.tenant_plans (tenant_id uuid primary key, plan text, reason text, set_by uuid, set_at timestamptz);
create table sysadmin.storage_limits (tenant_id uuid primary key, gb numeric, reason text, set_by uuid, set_at timestamptz);
create table platform.lifecycle_policy (id boolean primary key default true, trial_days int default 14, past_due_days int default 14, suspended_days int default 30, export_window_days int default 30, erase_after_days int default 30);
insert into platform.lifecycle_policy default values;
create table platform.company_lifecycle (tenant_id uuid primary key references public.tenants, state text not null check (state in ('trial', 'active', 'past_due', 'suspended', 'export_window', 'deleted')),
  state_since timestamptz not null default now(), next_step_at timestamptz, reason text not null default '', set_by uuid, actor_type text not null default 'human' check (actor_type in ('human', 'system')),
  deletion_requested_at timestamptz, deletion_requested_by uuid, deletion_due_at timestamptz, deletion_reason text, erased_at timestamptz, updated_at timestamptz not null default now());
create table platform.company_lifecycle_events (id bigint generated always as identity, tenant_id uuid, company_name text, from_state text, to_state text, reason text, actor_type text, actor_id uuid, at timestamptz default now());
create table platform.api_clients (id uuid, name text, scopes text[], created_by uuid);
create table platform.api_companies (tenant_id uuid primary key, client_id uuid, external_id text, owner_email text, created_at timestamptz default now(), suspended_by_key boolean not null default false);
create function platform.emit(text, uuid, text, text, jsonb, text, text) returns void language sql as 'select';
create function platform.api_owner_invite(uuid, text, uuid) returns void language sql as 'select';
create function platform.api_company_json(t uuid) returns jsonb language sql as $$ select jsonb_build_object('status', case when is_active is false then 'suspended' else 'active' end) from public.tenants where id = t $$;
