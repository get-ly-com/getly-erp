-- The smallest set of tables 9480 touches, with the live column names. The discovery functions come from their own migrations.
create schema if not exists auth; create schema discovery; create schema crm; create schema chat; create schema marketing; create schema scheduler; create schema sysadmin; create schema demo;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end $$;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
grant usage on schema auth, discovery to authenticated, anon;
create table public.tenants (id uuid primary key, name text);
create table public.tenant_members (tenant_id uuid references public.tenants(id), user_id uuid, role text);
create function demo.is_demo_tenant(t uuid) returns boolean language sql as $$ select t = '00000000-0000-0000-0000-0000000000dd' $$;
create table sysadmin.module_calls (schema_name text not null, name text not null, kind text not null, modules text[] not null, primary key (schema_name, name, kind));
create table discovery.profiles (tenant_id uuid primary key, ideal_customer text not null, offer text not null default '', min_score int not null default 60, updated_by uuid, updated_at timestamptz not null default now());
create table discovery.prospects (id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants(id), source_id uuid, external_id text not null, company text not null,
  website text, signal text, link text, status text not null default 'new', score int, reason text, lead_id uuid, decided_by uuid, decided_at timestamptz, created_at timestamptz not null default now(),
  contact_email text, contact_phone text, contact_source text, opened_on date);
create table crm.companies (id uuid primary key default gen_random_uuid(), tenant_id uuid, name text, website text);
create table crm.contacts (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, name text not null, email text, company_id uuid);
create table crm.leads (id uuid primary key default gen_random_uuid(), tenant_id uuid, company_name text, email text);
create table crm.sequences (id uuid primary key default gen_random_uuid(), tenant_id uuid, name text, active boolean default true);
create table crm.emails (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, contact_id uuid, to_address text not null, subject text not null, status text not null, sent_at timestamp, replied_at timestamptz, reply_source text);
create table crm.email_events (id uuid primary key default gen_random_uuid(), tenant_id uuid, email_id uuid, kind text, subject text, external_id text, created_at timestamptz default now());
create table crm.sequence_enrollments (id uuid primary key default gen_random_uuid(), tenant_id uuid, sequence_id uuid, contact_id uuid, status text, stop_reason text, next_run_at timestamptz, enrolled_at timestamptz not null default now() - interval '5 days', updated_at timestamptz);
create table chat.email_messages (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, thread_id uuid, kind text, from_address text, subject text, body text, created_at timestamptz not null default now());
create table discovery.contacts (id uuid primary key default gen_random_uuid(), tenant_id uuid, prospect_id uuid references discovery.prospects(id), domain text, company text, name text, email text, crm_contact_id uuid, created_at timestamptz default now());
create table marketing.consents (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, channel text not null, address text not null, status text not null, source text not null, name text, changed_by uuid, created_at timestamptz default now(), updated_at timestamptz default now(), unique (tenant_id, channel, address));
create table scheduler.settings (tenant_id uuid primary key, booking_key text, booking_enabled boolean default true);
create table scheduler.services (id uuid primary key default gen_random_uuid(), tenant_id uuid, is_active boolean);
create function marketing.norm_email(p_value text) returns text language sql immutable as $$ select case when lower(btrim(p_value)) ~ '^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$' then lower(btrim(p_value)) end $$;
create function crm.sequence_suppressed(p_tenant uuid, p_contact uuid) returns boolean language sql stable security definer as $$
  select exists (select 1 from crm.contacts ct join marketing.consents mc on mc.tenant_id = ct.tenant_id and mc.channel = 'email' and lower(btrim(mc.address)) = lower(btrim(ct.email))
    where ct.id = p_contact and ct.tenant_id = p_tenant and mc.status in ('unsubscribed', 'bounced')) $$;
create function discovery.clean_domain(p text) returns text language sql immutable set search_path to '' as $$
  select nullif(regexp_replace(regexp_replace(regexp_replace(lower(btrim(coalesce(p, ''))), '^[a-z]+://', ''), '[/?#:].*$', ''), '^www\.', ''), '') $$;
