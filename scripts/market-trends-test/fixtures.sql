-- The few live tables and functions 9450 reads, in their live shapes. Web calls and the timer are stand-ins.
create schema auth; create schema core; create schema accounting; create schema platform; create schema sysadmin; create schema net; create schema cron;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.user', true), '')::uuid $$;
create table public.tenants (id uuid primary key, name text not null, created_at timestamptz not null default now(), is_active boolean not null default true);
create table accounting.country_packs (country text primary key, name text not null, version int, status text not null, verified_by text, pack jsonb not null, updated_at timestamptz default now());
create table core.country_packs (code text primary key, region text);
create table core.tenant_countries (tenant_id uuid, country text, is_home boolean);
create table platform.company_env (tenant_id uuid primary key, environment text not null);
create function core.sales_desk() returns uuid language sql immutable as $$ select '00000000-0000-0000-0000-0000000000dd'::uuid $$;
create table sysadmin.admins (user_id uuid primary key);
create table sysadmin.audit (admin_id uuid, action text, target_user uuid, target_tenant uuid, detail jsonb);
create function sysadmin.require_admin() returns uuid language plpgsql stable security definer as $$ begin
  if auth.uid() is null or not exists (select 1 from sysadmin.admins where user_id = auth.uid()) then raise exception 'Not found'; end if; return auth.uid(); end $$;
create function sysadmin.log(text, uuid, uuid, jsonb default '{}') returns void language sql security definer as $$ insert into sysadmin.audit values (auth.uid(), $1, $2, $3, $4) $$;
create table platform.told (title text, body text, link text, key text);
create function platform.tell_admins(text, text, text, text, boolean default false) returns void language sql as $$ insert into platform.told values ($1, $2, $3, $4) $$;
create sequence net.ids; create table net.asked (id bigint, url text);
create table net._http_response (id bigint, status_code int, content text, timed_out boolean);
create function net.http_get(url text, params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000) returns bigint language sql as $$ insert into net.asked values (nextval('net.ids'), url) returning id $$;
create table cron.job (jobname text primary key, schedule text, command text);
create function cron.schedule(text, text, text) returns bigint language sql as $$ insert into cron.job values ($1, $2, $3); select 1::bigint $$;
create function cron.unschedule(text) returns boolean language sql as $$ delete from cron.job where jobname = $1; select true $$;
create function platform.env_of(p uuid) returns text language sql stable as $$ select coalesce((select environment from platform.company_env where tenant_id = p), 'live') $$;
