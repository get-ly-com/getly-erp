begin;
set local statement_timeout = '50s';
create schema t9280;
create table t9280.r (n serial, ok boolean, what text);
create table t9280.before as select p.oid::regprocedure::text fn, md5(pg_get_functiondef(p.oid)) h, p.proacl::text acl from pg_proc p where p.pronamespace = 'planning'::regnamespace and p.proname like 'morning%';
create function t9280.ok(p boolean, w text) returns void language sql as $$ insert into t9280.r (ok, what) values (coalesce(p, false), w) $$;
create function t9280.fails(q text, want text, w text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then perform t9280.ok(sqlerrm ~* want, w || case when sqlerrm ~* want then '' else ' got: ' || sqlerrm end); return; end;
  perform t9280.ok(false, w || ' (no error)'); end $$;
create function t9280.be(p uuid) returns void language sql as $$ select planning.morning_act_as(p) $$;
create function t9280.u(n int) returns uuid language sql immutable as $$ select ('92800000-0000-4000-8000-00000000000' || n)::uuid $$;
create or replace function einvoice.get_secret(p_name text) returns text language sql stable set search_path = '' as $$ select 'test-key'::text $$;
-- An existing local company with an owner; people 1 (viewer, has a shift), 2 (accountant), 3 (outsider) are added to it
create table t9280.co as select m.tenant_id as id, m.user_id as owner from public.tenant_members m where m.role = 'owner' order by m.tenant_id limit 1;
create function t9280.co() returns uuid language sql stable as $$ select id from t9280.co $$;
insert into auth.users (id, email, raw_user_meta_data) values
  (t9280.u(1), 'staff9280@example.test', '{"full_name":"Sam Staff"}'), (t9280.u(2), 'books9280@example.test', '{}'), (t9280.u(3), 'out9280@example.test', '{}');
insert into public.tenant_members (tenant_id, user_id, role) values (t9280.co(), t9280.u(1), 'viewer'), (t9280.co(), t9280.u(2), 'accountant');
-- The local copy is older than 8760: the live access.signin_ok, without its cache and break-glass
create or replace function access.signin_ok(p_tenant uuid) returns boolean language sql stable security definer set search_path = '' as $$ select access.policy_block(p_tenant) is null $$;
delete from access.policy where tenant_id = t9280.co();
-- Nobody else is due while the test runs
update planning.morning_prefs set enabled = false where enabled;
select t9280.be(t9280.u(1));
select t9280.ok((planning.morning_get_prefs(t9280.co())->>'allowed')::boolean = false, 'before 9280 staff are refused');
