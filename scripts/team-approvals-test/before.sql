create table t9290.before as select p.oid::regprocedure::text fn, md5(pg_get_functiondef(p.oid)) h, p.proacl::text acl from pg_proc p
  where p.oid in ('core.approvals_inbox(uuid)'::regprocedure, 'hr.decide_leave(uuid,uuid,text,text)'::regprocedure, 'planning.morning_get_prefs(uuid)'::regprocedure);
-- One waiting request of each kind for the team member (u2) and for someone outside the team (u4)
insert into hr.leave_types (id, tenant_id, name, days_per_year, paid) select id, t9290.co(), 'Test leave 9290', 30, true from t9290.lt;
insert into hr.leave_requests (id, tenant_id, employee_id, leave_type_id, start_date, end_date, days, status)
  select ('92900000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid, t9290.co(), t9290.u(n), id, current_date + 20, current_date + 20, 1, 'pending' from t9290.lt, unnest(array[1, 2, 4]) n;
insert into hr.overtime_requests (tenant_id, employee_id, work_date, hours, reason, status, submitted_at)
  select t9290.co(), t9290.u(n), current_date - 1, 2, 'Test', 'submitted', now() from unnest(array[1, 2, 4]) n;
insert into hr.rota_shifts (id, tenant_id, shift_date, start_time, end_time, published) values (t9290.u(9), t9290.co(), current_date + 3, '09:00', '12:00', true);
insert into hr.rota_claims (tenant_id, shift_id, employee_id, status) select t9290.co(), t9290.u(9), t9290.u(n), 'pending' from unnest(array[1, 2, 4]) n;
insert into hr.expense_categories (tenant_id, name) values (t9290.co(), 'Test 9290');
insert into hr.expense_claims (tenant_id, claim_number, employee_id, expense_date, category_id, description, amount, status)
  select t9290.co(), 929000, t9290.u(2), current_date, id, 'Test', 10, 'submitted' from hr.expense_categories where tenant_id = t9290.co() and name = 'Test 9290';
create function t9290.leave_of(n int) returns uuid language sql immutable as $$ select ('92900000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid $$;
create function t9290.kinds() returns text language sql as $$ select coalesce(string_agg(i->>'kind', ',' order by i->>'kind'), '') from json_array_elements(core.approvals_inbox(t9290.co())->'items') i $$;
select t9290.be(t9290.u(1));
select t9290.ok(t9290.kinds() = '', 'before 9290 a line manager sees nothing');
select t9290.fails('select hr.decide_leave(t9290.co(), t9290.leave_of(2), ''approved'', null)', 'only view', 'before 9290 they cannot decide leave');
-- What the owner sees must not change
select t9290.be(owner) from t9290.co;
create table t9290.owner_before as select core.approvals_inbox(t9290.co())::text t;
select t9290.be(t9290.u(5));
create table t9290.books_before as select core.approvals_inbox(t9290.co())::text t;
