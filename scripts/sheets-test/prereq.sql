-- Throwaway local Postgres only: small stand-ins for the live objects 8980 builds on
create role anon; create role authenticated;
create schema auth; create schema extensions; create schema accounting; create schema access; create schema docs; create schema marketing; create schema revenue; create schema crm; create schema field; create schema projects;
create extension pgcrypto schema extensions;
grant usage on schema docs, marketing to anon, authenticated;
create table auth.users (id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
create table public.tenants (id uuid primary key, name text not null);
create table public.tenant_members (tenant_id uuid references public.tenants(id), user_id uuid, role text, primary key (tenant_id, user_id));
create table public.t_deny (user_id uuid, key text);   -- Access layer says no
create table public.t_own (user_id uuid, key text);    -- Access layer says "own records only"
create function access.signin_ok(p uuid) returns boolean language sql stable as $$ select coalesce(current_setting('t.signin', true), '') <> 'off' $$;
create function access.gate(p uuid, k text) returns text language sql stable security definer as $$ select case when exists (select 1 from public.t_deny d where d.user_id = auth.uid() and d.key = k) then 'deny' else 'base' end $$;
create function access.restricted_tenants(k text) returns table (t uuid, s text) language sql stable security definer as $$ select m.tenant_id, 'own' from public.tenant_members m join public.t_own o on o.user_id = m.user_id and o.key = k where m.user_id = auth.uid() $$;
create function access.visible_owners(k text) returns table (t uuid, u uuid) language sql stable as $$ select null::uuid, null::uuid where false $$;
create function docs.role_in(p uuid) returns text language sql stable security definer as $$ select role from public.tenant_members where tenant_id = p and user_id = auth.uid() $$;
create function docs.require_member(p uuid) returns text language plpgsql stable security definer as $$ begin if docs.role_in(p) is null then raise exception 'Not found'; end if; return docs.role_in(p); end $$;
create table accounting.customers (id uuid primary key default gen_random_uuid(), tenant_id uuid, name text, is_active boolean default true);
create table accounting.invoices (id uuid primary key default gen_random_uuid(), tenant_id uuid, invoice_number text, customer_name text, created_at timestamp default now());
create table accounting.expenses (id uuid primary key default gen_random_uuid(), tenant_id uuid, amount numeric, category text, description text, expense_date date, created_at timestamp default now());
create table revenue.contracts (id uuid primary key default gen_random_uuid(), tenant_id uuid, number int, title text, counterparty text, owner_id uuid, created_at timestamptz default now());
create table crm.leads (id uuid primary key default gen_random_uuid(), tenant_id uuid, name text, company_name text, owner_id uuid, created_at timestamp default now());
create table crm.quotes (id uuid primary key default gen_random_uuid(), tenant_id uuid, quote_number text, created_at timestamp default now());
create table field.estimates (id uuid primary key default gen_random_uuid(), tenant_id uuid, number int, title text, customer_name text, created_at timestamptz default now());
create table projects.projects (id uuid primary key default gen_random_uuid(), tenant_id uuid, number text, name text, created_at timestamp default now());
create table public.t_alerts (users uuid[], title text, body text, link text);
create function revenue.notify(a uuid, b uuid[], c text, d text, e text, f text) returns void language sql security definer as $$ insert into public.t_alerts values (b, c, d, e) $$;
create table marketing.sends (tenant_id uuid, kind text, channel text, address text, name text, subject text, text_body text, html text, created_by uuid);
create function marketing.esc(p text) returns text language sql immutable as $$ select replace(replace(replace(coalesce(p, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;') $$;
create table marketing.portal_users (id uuid default gen_random_uuid(), tenant_id uuid, kind text, customer_id uuid, status text, tok text);
create function marketing.portal_who(p_session text) returns table (w_user uuid, w_tenant uuid, w_kind text, w_customer uuid) language plpgsql security definer as $$ begin
  return query select u.id, u.tenant_id, u.kind, u.customer_id from marketing.portal_users u where u.tok = p_session and u.status = 'active';
  if not found then raise exception 'Please sign in again' using errcode = '28000'; end if; end $$;
