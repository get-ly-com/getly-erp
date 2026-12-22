-- Stand-ins for the parts of ErpJoy that 9210 leans on. The recruitment tables and functions themselves are the real ones.
do $$ declare r text; begin foreach r in array array['anon', 'authenticated', 'service_role'] loop if to_regrole(r) is null then execute 'create role ' || r; end if; end loop; end $$;
create schema auth; create schema hr; create schema crm; create schema docs; create schema demo; create schema sysadmin; create schema scheduler; create schema accounting; create schema workforce; create schema t;
grant usage on schema hr, workforce, public, t to anon, authenticated;
create table public.tenants (id uuid primary key default gen_random_uuid(), name text, is_active boolean default true, plan text default 'pro');
create table public.tenant_members (tenant_id uuid, user_id uuid, role text);
create table crm.notifications (tenant_id uuid, user_id uuid, title text, body text, link text, dedupe_key text);
create unique index on crm.notifications (tenant_id, user_id, dedupe_key) where dedupe_key is not null;
create table accounting.settings (tenant_id uuid, base_currency text);
create table hr.departments (id uuid primary key default gen_random_uuid(), name text);
create table hr.employees (id uuid primary key default gen_random_uuid());
create table scheduler.meetings (id uuid primary key default gen_random_uuid(), tenant_id uuid, room_url text, status text default 'scheduled');
create table t.mail (n serial, tenant uuid, to_addr text, subject text, body text);
create table t.flags (mail_ok boolean default true); insert into t.flags default values;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
create function demo.is_demo_tenant(p uuid) returns boolean language sql stable as $$ select false $$;
create function sysadmin.tenant_plan(p uuid) returns text language sql stable as $$ select plan from public.tenants where id = p $$;
create function scheduler.tz(p uuid) returns text language sql stable as $$ select 'Europe/London'::text $$;
create function scheduler.create_meeting(p uuid, d jsonb) returns json language plpgsql as $$ declare i uuid; begin
  insert into scheduler.meetings (tenant_id, room_url) values (p, 'https://meet.jit.si/room-' || gen_random_uuid()) returning id into i; return json_build_object('id', i); end $$;
create function docs.new_token() returns text language sql volatile as $$ select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') $$;
create function docs.share_mail(p_tenant uuid, p_to text, p_subject text, p_text text) returns boolean language plpgsql as $$ begin
  if (select mail_ok from t.flags) is null then raise exception 'mail server exploded'; end if;
  if not (select mail_ok from t.flags) then return false; end if;
  insert into t.mail (tenant, to_addr, subject, body) values (p_tenant, p_to, p_subject, p_text); return true; end $$;
create function hr.is_member(p uuid) returns boolean language sql stable as $$ select exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid()) $$;
create function hr.is_manager(p uuid) returns boolean language sql stable as $$ select exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role in ('owner', 'admin')) $$;
create function hr.member_name(p uuid) returns text language sql stable as $$ select 'Member'::text $$;
