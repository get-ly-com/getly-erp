-- Who may use it
select t9280.be(t9280.u(1));
select t9280.ok(p->>'allowed' = 'true' and p->>'full' = 'false' and p->>'enabled' = 'false', 'staff may switch it on, off until they do') from planning.morning_get_prefs(t9280.co()) p;
select t9280.be(t9280.u(3));
select t9280.ok(planning.morning_get_prefs(t9280.co())->>'allowed' = 'false', 'an outsider is refused settings');
select t9280.fails('select planning.morning_save_prefs(t9280.co(), true, ''07:00'', ''UTC'', false, null)', 'Only people in this company', 'an outsider cannot switch it on');
select t9280.fails('select planning.morning_preview_data(t9280.co())', 'Not found', 'an outsider cannot preview');

select t9280.be(t9280.u(1));
select t9280.ok(planning.morning_get_prefs(t9280.co())->>'approves' = 'false', 'staff are not promised approvals');
select t9280.ok(d->'failed' = '[]' and d->'approvals' = '[]', 'the real approvals and tasks work for staff: ' || (d->>'failed')) from planning.morning_preview_data(t9280.co()) d;
select t9280.be(t9280.u(2));
select t9280.ok(planning.morning_get_prefs(t9280.co())->>'approves' = 'true', 'an accountant is told about approvals');
select t9280.ok(d->'failed' = '[]', 'the real approvals work for an accountant: ' || (d->>'failed')) from planning.morning_preview_data(t9280.co()) d;

-- A person's own part
insert into hr.employees (id, tenant_id, user_id, first_name, last_name, employee_number, start_date) values (t9280.u(8), t9280.co(), t9280.u(1), 'Sam', 'Staff', 92800, '2026-01-01');
insert into hr.rota_shifts (tenant_id, employee_id, shift_date, start_time, end_time, location, published) values
  (t9280.co(), t9280.u(8), (now() at time zone 'UTC')::date, '09:00', '17:00', 'Main shop', true),
  (t9280.co(), t9280.u(8), (now() at time zone 'UTC')::date, '18:00', '20:00', 'Draft', false),
  (t9280.co(), t9280.u(8), (now() at time zone 'UTC')::date + 1, '07:00', '08:00', 'Tomorrow', true);
create or replace function core.approvals_inbox(p_tenant uuid) returns json language sql security definer set search_path = '' as $$
  select json_build_object('items', json_build_array(
    json_build_object('key', 'leave:1', 'title', 'Ann wants 2 days off', 'detail', 'Holiday', 'link', '/saas/hr/leave', 'since', now()),
    json_build_object('key', 'leave:2', 'title', 'Snoozed one', 'detail', '', 'link', '/saas/hr/leave', 'since', now())), 'skipped', '[]'::json) $$;
insert into core.today_snoozes (tenant_id, user_id, item_key, snoozed_until) values (t9280.co(), t9280.u(1), 'leave:2', now() + interval '1 day');
select t9280.be(t9280.u(1));
create table t9280.staff as select planning.morning_preview_data(t9280.co()) d;
select t9280.ok(d->>'scope' = 'personal' and d->>'name' = 'Sam Staff', 'staff get the personal email') from t9280.staff;
select t9280.ok(d->'shifts' = '[{"start":"09:00","end":"17:00","role":null,"location":"Main shop"}]', 'only today''s published shift: ' || (d->>'shifts')) from t9280.staff;
select t9280.ok(jsonb_array_length(d->'approvals') = 1 and d->'approvals'->0->>'title' = 'Ann wants 2 days off', 'approvals without snoozed ones') from t9280.staff;
select t9280.ok(d->'cash' = '[]' and d->'owed' = '[]' and d->'owed_total' = '0' and d->'proposals' = '[]', 'staff get no company money or agent decisions') from t9280.staff;
select t9280.fails('select planning.morning_yesterday(t9280.co())', 'Only owners', 'staff still cannot read yesterday''s figures');
select t9280.be(t9280.u(2));
select t9280.ok(d->>'scope' = 'personal' and d->'shifts' = '[]', 'accountant gets a personal email, not someone else''s shift') from planning.morning_preview_data(t9280.co()) d;

-- Owners keep what they had, plus their own part
select t9280.be(owner) from t9280.co;
select t9280.ok(d->>'scope' = 'company' and d ? 'cash' and d ? 'expiring_count' and jsonb_array_length(d->'approvals') = 2, 'owner gets the company email plus approvals') from planning.morning_preview_data(t9280.co()) d;
select t9280.ok(planning.morning_get_prefs(t9280.co())->>'full' = 'true', 'owner is told it is the full email');

-- Company sign-in rules are kept: nothing personal in a scheduled email, and the reason is recorded
insert into access.policy (tenant_id, mfa_enforced, mfa_everyone) values (t9280.co(), true, true);
select t9280.be(t9280.u(1));
select t9280.ok(d->>'blocked' ~ 'two-step' and not d ? 'shifts' and not d ? 'tasks' and not d ? 'approvals', 'two-step rule: no staff details') from planning.morning_srv_data('test-key', t9280.co(), t9280.u(1)) d;
select t9280.ok(not d ? 'blocked' and d ? 'cash' and d->'failed' = '["approvals"]' and not d ? 'shifts', 'two-step rule: owner gets what they had, and is told approvals were not checked') from t9280.co, planning.morning_srv_data('test-key', id, owner) d;
delete from access.policy where tenant_id = t9280.co();

-- A part that breaks is named, never shown as empty
create or replace function core.approvals_inbox(p_tenant uuid) returns json language plpgsql security definer set search_path = '' as $$ begin raise exception 'boom'; end $$;
select t9280.be(t9280.u(1));
select t9280.ok(d->'failed' = '["approvals"]' and jsonb_array_length(d->'shifts') = 1, 'a broken part is named and the rest still works') from planning.morning_preview_data(t9280.co()) d;

-- Sending
select planning.morning_save_prefs(t9280.co(), true, '00:00', 'UTC', false, null);
select t9280.fails('select planning.morning_srv_due(''wrong'', 5)', 'Not allowed', 'claiming needs the server key');
create table t9280.due as select planning.morning_srv_due('test-key', 5) d;
select t9280.ok(jsonb_array_length(d) = 1 and d->0->>'user' = t9280.u(1)::text, 'staff who switched it on are due') from t9280.due;
select t9280.ok(planning.morning_srv_due('test-key', 5) = '[]', 'once a day only');
select t9280.fails('select planning.morning_srv_skip(''wrong'', gen_random_uuid())', 'Not allowed', 'skipping needs the server key');
select planning.morning_srv_skip('test-key', (d->0->>'run')::uuid, 'why') from t9280.due;
select t9280.ok((select status || error from planning.morning_runs where id = (d->0->>'run')::uuid) = 'skippedwhy', 'a day without an email is recorded with the reason') from t9280.due;
delete from public.tenant_members where user_id = t9280.u(1); update planning.morning_prefs set last_sent_on = null where user_id = t9280.u(1);
select t9280.ok(planning.morning_srv_due('test-key', 5) = '[]', 'someone who left the company is not emailed');
select t9280.ok(not (select enabled from planning.morning_prefs where user_id = t9280.u(1)), 'and it is switched off for them');

-- Nobody signed in can reach the inner functions directly
select t9280.ok(not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'), f || ' is not callable from outside')
  from unnest(array['planning.morning_mine(uuid)', 'planning.morning_blocked(uuid)', 'planning.morning_member(uuid,uuid)', 'planning.morning_build(uuid)', 'planning.morning_build_company(uuid)']) f;
