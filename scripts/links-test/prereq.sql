-- Throwaway local Postgres only: small stand-ins for the live objects 8280 and 8990 build on
create role anon; create role authenticated;
create schema auth; create schema accounting; create schema access; create schema marketing; create schema revenue; create schema crm; create schema core; create schema t;
grant usage on schema t, crm, marketing, core to anon, authenticated;
create table auth.users (id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
create table public.tenants (id uuid primary key, name text);
create table public.tenant_members (tenant_id uuid, user_id uuid, role text, primary key (tenant_id, user_id));
create function access.signin_ok(p uuid) returns boolean language sql stable as $$ select coalesce(current_setting('t.signin', true), '') <> 'off' $$;
create table access.roles (id uuid primary key, tenant_id uuid, name text);
create table access.member_roles (tenant_id uuid, user_id uuid, role_id uuid, valid_until timestamptz);
create table revenue.customer_groups (id uuid primary key, tenant_id uuid, name text);
create table revenue.customer_group_members (customer_id uuid, tenant_id uuid, group_id uuid);
create table accounting.customers (id uuid primary key, tenant_id uuid, name text, created_at timestamp default now());
create table accounting.invoices (tenant_id uuid, customer_id uuid, amount numeric, amount_paid numeric default 0, amount_credited numeric default 0, status text);
create table public.t_audit (op text, who text);
create function accounting.audit_row() returns trigger language plpgsql security definer as $$ begin insert into public.t_audit values (tg_op, tg_argv[0]); return null; end $$;
create table marketing.portal_settings (tenant_id uuid primary key, enabled boolean default true, welcome text, updated_at timestamptz);
create function marketing.portal_settings_row(p uuid) returns marketing.portal_settings language plpgsql security definer as $$ declare r marketing.portal_settings; begin
  insert into marketing.portal_settings (tenant_id) values (p) on conflict do nothing; select * into r from marketing.portal_settings where tenant_id = p; return r; end $$;
create table marketing.portal_users (tok text, tenant_id uuid, kind text, customer_id uuid);
create function marketing.portal_who(p_session text) returns table (w_tenant uuid, w_kind text, w_customer uuid) language plpgsql security definer as $$ begin
  return query select u.tenant_id, u.kind, u.customer_id from marketing.portal_users u where u.tok = p_session;
  if not found then raise exception 'Please sign in again' using errcode = '28000'; end if; end $$;
-- Supabase gives every new public function to anon by default; the migration must take it back
alter default privileges in schema public grant execute on functions to anon, authenticated;
