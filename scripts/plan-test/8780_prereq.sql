-- Local flowtest DB only: the live objects 8780 builds on that the local copy is missing (rolled back with the test)
create table if not exists sysadmin.plan_limits (plan text primary key, max_users int, max_trades int, max_modules int, max_countries int);
insert into sysadmin.plan_limits values ('free',1,1,1,1),('paid',null,null,null,null) on conflict do nothing;
create table if not exists sysadmin.tenant_plans (tenant_id uuid primary key, plan text not null, reason text, set_by uuid, set_at timestamptz not null default now());
create table if not exists sysadmin.tenant_trials (tenant_id uuid primary key, started_at timestamptz not null default now(), ends_at timestamptz not null, started_by uuid, kept text[] not null);
create or replace function sysadmin.tenant_plan(p_tenant uuid) returns text language sql stable security definer set search_path='' as $$ select coalesce((select plan from sysadmin.tenant_plans where tenant_id = p_tenant), 'free') $$;
create or replace function core.base_modules() returns text[] language sql immutable set search_path='' as $$ select array['access','analytics','assistant','brain','countries','discuss','docs','import','industries','integrations','mobile','morning','security','setup','team','templates','today'] $$;
create or replace function core.sales_desk() returns uuid language sql immutable set search_path='' as $$ select '00000000-0000-4000-8000-00000000de5c'::uuid $$;
create or replace function integrations.sso_public_mail(p_domain text) returns boolean language sql immutable set search_path='' as $$ select lower(coalesce(p_domain,'')) = any (array['gmail.com','googlemail.com','outlook.com','hotmail.com','erpjoy.com']) $$;
create or replace function discovery.is_personal_mailbox(p_email text) returns boolean language sql immutable set search_path='' as $$ select lower(split_part(coalesce(p_email,''),'@',2)) = any (array['gmail.com','btinternet.com']) $$;
create schema if not exists sandbox;
create table if not exists sandbox.test_companies (test_tenant_id uuid primary key, source_tenant_id uuid);
create or replace function core.module_alias(p_key text) returns text language sql immutable set search_path='' as $$ select case p_key when 'procurement' then 'spend' when 'supply_chain' then 'spend' when 'pos' then 'shop' when 'ecommerce' then 'shop' when 'compliance' then 'governance' when 'tax' then 'accounting' else p_key end $$;
create or replace function core.locked_modules() returns text[] language sql immutable set search_path='' as $$ select array['access','security','setup','team','today'] $$;
create or replace function core.pack_modules(p_pack text) returns text[] language sql stable security definer set search_path='' as $$ select array(select distinct core.module_alias(x) from accounting.industry_packs p, jsonb_array_elements_text(coalesce(p.pack->'modules','[]')) x where p.code = p_pack) $$;
