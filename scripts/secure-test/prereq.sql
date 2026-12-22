-- Throwaway local Postgres only: small stand-ins for the live objects 8790 builds on
do $$ begin create role anon; create role authenticated; exception when duplicate_object then null; end $$;
create schema auth; create schema extensions; create schema chat; create schema marketing; create schema accounting; create schema access;
create schema docs; create schema revenue; create schema crm; create schema cron;
create extension pgcrypto schema extensions;
create table auth.users (id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
create table public.tenants (id uuid primary key, name text not null);
create table public.tenant_members (tenant_id uuid, user_id uuid, role text, created_at timestamp default now());
create table crm.contacts (id uuid primary key, tenant_id uuid, name text, email text);
create table chat.tickets (id uuid primary key default gen_random_uuid(), tenant_id uuid, number int, subject text, status text default 'new', assigned_to uuid,
  contact_id uuid, customer_name text, customer_email text, merged_into uuid, updated_at timestamptz default now());
create table chat.ticket_notes (id bigint generated always as identity primary key, ticket_id uuid, tenant_id uuid, author_id uuid, kind text, body text, source text, created_at timestamptz default now());
create table marketing.portal_users (id uuid primary key, tenant_id uuid);
create table marketing.settings (tenant_id uuid, logo_url text);
create table public.t_portal (session text, w_user uuid, w_tenant uuid, w_contact uuid, w_email text, w_name text, w_preview boolean);
create function marketing.portal_who(p_session text) returns setof public.t_portal language plpgsql as $$ begin
  return query select * from public.t_portal where session = p_session; if not found then raise exception 'Please sign in again' using errcode = '28000'; end if; end $$;
create function marketing.sha(p text) returns text language sql immutable set search_path = '' as $$ select encode(extensions.digest(p, 'sha256'), 'hex') $$;
create function marketing.company_name(p uuid) returns text language sql as $$ select name from public.tenants where id = p $$;
create function marketing.norm_email(p_value text) returns text language sql immutable as $$
  select case when lower(btrim(p_value)) ~ '^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$' and length(btrim(p_value)) <= 254 then lower(btrim(p_value)) end $$;
create function chat.is_member(p uuid) returns boolean language sql as $$ select exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid()) $$;
create function access.gate(p uuid, k text) returns text language sql as $$ select case when k = current_setting('t.deny', true) then 'deny' else 'base' end $$;
create function access.deny_message(p uuid, k text) returns text language sql as $$ select 'Your access does not include ' || k $$;
create function accounting.require_member(p uuid) returns void language plpgsql as $$ begin
  if not exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role <> 'viewer') then raise exception 'Not found'; end if; end $$;
create function accounting.require_manager(p uuid) returns text language plpgsql as $$ begin
  if not exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role in ('owner','admin')) then raise exception 'Only owners and admins can do that'; end if; return 'owner'; end $$;
create table public.t_mail (to_addr text, subject text, body text);
create function docs.share_mail(p uuid, a text, b text, c text) returns boolean language plpgsql as $$ begin insert into public.t_mail values (a, b, c); return true; end $$;
create table public.t_alert (uid uuid, title text, body text, link text);
create function revenue.notify(p uuid, u uuid[], a text, b text, l text, d text) returns void language sql as $$ insert into public.t_alert select unnest(u), a, b, l $$;
create function chat.ticket_alert(t chat.tickets, u uuid, a text, b text, k text) returns void language sql as $$ insert into public.t_alert values (u, a, b, k) $$;
create table cron.job (jobname text);
create function cron.schedule(a text, b text, c text) returns bigint language sql as $$ insert into cron.job values (a); select 1::bigint $$;
create function cron.unschedule(a text) returns boolean language sql as $$ delete from cron.job where jobname = a; select true $$;
grant usage on schema chat, marketing, public to anon, authenticated;
