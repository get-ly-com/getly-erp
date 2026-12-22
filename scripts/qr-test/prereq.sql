-- Throwaway local Postgres only: small stand-ins for the live objects 8920 builds on
create role anon; create role authenticated;
create schema auth; create schema extensions; create schema accounting; create schema access; create schema hr; create schema cron; create schema realtime;
create extension pgcrypto schema extensions;
grant usage on schema hr to authenticated;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
create table public.tenants (id uuid primary key, name text not null);
create table public.tenant_members (tenant_id uuid, user_id uuid, role text);
create function access.request_ip() returns inet language sql stable as $$ select nullif(current_setting('t.ip', true), '')::inet $$;
create function accounting.require_member(p uuid) returns void language plpgsql security definer as $$ begin
  if not exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role <> 'viewer') then raise exception 'Your role can only view this company'; end if; end $$;
create function accounting.require_manager(p uuid) returns text language plpgsql security definer as $$ begin
  if not exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role in ('owner','admin')) then raise exception 'Only owners and admins can do that'; end if; return 'owner'; end $$;
create table public.t_audit (tbl text, op text);
create function accounting.audit_row() returns trigger language plpgsql security definer as $$ begin insert into public.t_audit values (tg_table_name, tg_op); return null; end $$;
create table hr.departments (id uuid primary key default gen_random_uuid(), tenant_id uuid, name text);
create table hr.employees (id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_number int not null, first_name text not null, last_name text not null default '',
  department_id uuid, manager_id uuid, user_id uuid, employment_type text not null default 'full_time', start_date date not null, end_date date);
create table hr.holidays (tenant_id uuid, holiday_date date, name text);
create table hr.leave_requests (tenant_id uuid, employee_id uuid, start_date date, end_date date, half_day boolean default false, status text);
create table hr.rota_rules (tenant_id uuid, time_zone text);
create table hr.rota_shifts (tenant_id uuid, employee_id uuid, shift_date date, start_time time, end_time time, break_minutes int not null default 0, published boolean default true,
  starts_at timestamp generated always as (shift_date + start_time) stored,
  ends_at timestamp generated always as (shift_date + end_time + case when end_time <= start_time then interval '1 day' else interval '0' end) stored,
  hours numeric generated always as (round((extract(epoch from (shift_date + end_time + case when end_time <= start_time then interval '1 day' else interval '0' end) - (shift_date + start_time)) / 3600 - break_minutes / 60.0)::numeric, 2)) stored);
create function hr.is_member(p uuid) returns boolean language sql stable security definer as $$ select exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid()) $$;
create function hr.is_manager(p uuid) returns boolean language sql stable security definer as $$ select exists (select 1 from public.tenant_members where tenant_id = p and user_id = auth.uid() and role in ('owner','admin')) $$;
create function hr.can_see_employee(p uuid, e uuid) returns boolean language sql stable security definer as $$
  select hr.is_manager(p) or (hr.is_member(p) and exists (select 1 from hr.employees x left join hr.employees m on m.id = x.manager_id where x.id = e and x.tenant_id = p and (x.user_id = auth.uid() or m.user_id = auth.uid()))) $$;
create table public.t_nudge (topic text);
create function realtime.send(a jsonb, b text, c text, d boolean) returns void language sql as $$ insert into public.t_nudge values (c) $$;
create table cron.job (jobname text);
create function cron.schedule(a text, b text, c text) returns bigint language sql as $$ insert into cron.job values (a); select 1::bigint $$;
create function cron.unschedule(a text) returns boolean language sql as $$ delete from cron.job where jobname = a; select true $$;
