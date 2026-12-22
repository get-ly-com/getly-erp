begin;
set local statement_timeout = '50s';
create schema t9290;
create table t9290.r (n serial, ok boolean, what text);
create function t9290.ok(p boolean, w text) returns void language sql as $$ insert into t9290.r (ok, what) values (coalesce(p, false), w) $$;
create function t9290.fails(q text, want text, w text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then perform t9290.ok(sqlerrm ~* want, w || case when sqlerrm ~* want then '' else ' got: ' || sqlerrm end); return; end;
  perform t9290.ok(false, w || ' (no error)'); end $$;
create function t9290.be(p uuid) returns void language sql as $$ select planning.morning_act_as(p) $$;
create function t9290.u(n int) returns uuid language sql immutable as $$ select ('92900000-0000-4000-8000-00000000000' || n)::uuid $$;
create or replace function access.signin_ok(p_tenant uuid) returns boolean language sql stable security definer set search_path = '' as $$ select access.policy_block(p_tenant) is null $$;
-- u1 leads u2; u3 is staff with no team; u4 is an employee u1 does not lead; u5 is an accountant
create table t9290.co as select m.tenant_id as id, m.user_id as owner from public.tenant_members m where m.role = 'owner' order by m.tenant_id limit 1;
create function t9290.co() returns uuid language sql stable as $$ select id from t9290.co $$;
delete from access.policy where tenant_id = t9290.co();
insert into auth.users (id, email) select t9290.u(n), 'p' || n || '9290@example.test' from generate_series(1, 5) n;
insert into public.tenant_members (tenant_id, user_id, role) select t9290.co(), t9290.u(n), case n when 5 then 'accountant' else 'viewer' end from generate_series(1, 5) n;
insert into hr.employees (id, tenant_id, user_id, first_name, last_name, employee_number, start_date, manager_id) values
  (t9290.u(1), t9290.co(), t9290.u(1), 'Lena', 'Lead', 92901, '2026-01-01', null),
  (t9290.u(2), t9290.co(), t9290.u(2), 'Tom', 'Team', 92902, '2026-01-01', t9290.u(1)),
  (t9290.u(3), t9290.co(), t9290.u(3), 'Sue', 'Solo', 92903, '2026-01-01', null),
  (t9290.u(4), t9290.co(), t9290.u(4), 'Other', 'Person', 92904, '2026-01-01', null);
create table t9290.lt as select gen_random_uuid() id;
