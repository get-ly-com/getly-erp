select t9290.be(t9290.u(1));
select t9290.ok(t9290.kinds() = 'leave,overtime,rota_claim', 'a line manager sees leave, overtime and shift claims, not expenses: ' || t9290.kinds());
select t9290.ok(not exists (select 1 from json_array_elements(core.approvals_inbox(t9290.co())->'items') i where i->>'title' not like 'Tom Team %'), 'only their own team, never themselves or others');
select t9290.ok((core.approvals_inbox(t9290.co())->'skipped')::text = '[]', 'nothing reported as unchecked: ' || (core.approvals_inbox(t9290.co())->'skipped')::text);
select t9290.ok(planning.morning_get_prefs(t9290.co())->>'approves' = 'true', 'their morning email settings mention approvals');
select t9290.ok(jsonb_array_length(planning.morning_preview_data(t9290.co())->'approvals') = 3, 'their morning email lists the same three');

select t9290.ok(exists (select 1 from json_array_elements(core.approvals_inbox(t9290.co())->'items') i where i->>'link' = '/saas/hr/rota?week=' || (current_date + 3)), 'a shift claim opens the week it is in');

select t9290.be(t9290.u(3));
select t9290.ok(t9290.kinds() = '', 'staff with no team still see nothing');
select t9290.ok(planning.morning_get_prefs(t9290.co())->>'approves' = 'false', 'and are not promised approvals');
select t9290.fails('select hr.decide_leave(t9290.co(), t9290.leave_of(2), ''approved'', null)', 'only view', 'and cannot decide leave');

select t9290.be(owner) from t9290.co;
select t9290.ok(regexp_replace(core.approvals_inbox(t9290.co())::text, '\?week=[0-9-]+', '', 'g') = (select t from t9290.owner_before), 'the owner''s list is unchanged, apart from the rota week in the link');
select t9290.be(t9290.u(5));
select t9290.ok(core.approvals_inbox(t9290.co())::text = (select t from t9290.books_before), 'the accountant''s list is unchanged');
select t9290.fails('select hr.decide_leave(t9290.co(), t9290.leave_of(2), ''approved'', null)', 'Only this person', 'an accountant still cannot decide leave for others');

-- Deciding
select t9290.be(t9290.u(1));
select t9290.fails('select hr.decide_leave(t9290.co(), t9290.leave_of(4), ''approved'', null)', 'Only this person', 'a line manager cannot decide leave outside their team');
select t9290.fails('select hr.decide_leave(t9290.co(), t9290.leave_of(1), ''approved'', null)', 'your own leave', 'or their own');
select t9290.fails($q$select hr.decide_expense(t9290.co(), (select id from hr.expense_claims where claim_number = 929000 and tenant_id = t9290.co()), 'approved', null)$q$, 'only view', 'or an expense claim');
select t9290.fails('select hr.decide_leave(gen_random_uuid(), t9290.leave_of(2), ''approved'', null)', 'Not found', 'or anything in another company');
-- Company sign-in rules still apply
insert into access.policy (tenant_id, mfa_enforced, mfa_everyone) values (t9290.co(), true, true);
-- Called directly, as the app does: the permission gate reads the outermost function, so a test helper would hide it
do $$ declare v text := 'no error'; begin
  begin perform hr.decide_leave(t9290.co(), t9290.leave_of(2), 'approved', null); exception when others then v := sqlstate || ' ' || sqlerrm; end;
  insert into t9290.r (ok, what) values (v like '42501%', 'the two-step rule still blocks a decision: ' || v);
end $$;
delete from access.policy where tenant_id = t9290.co();
select t9290.ok(hr.decide_leave(t9290.co(), t9290.leave_of(2), 'approved', null)->>'status' = 'approved', 'they can approve their own team''s leave');
select t9290.ok((hr.overtime_decide(t9290.co(), (select array_agg(id) from hr.overtime_requests where tenant_id = t9290.co() and employee_id in (t9290.u(2), t9290.u(4))), true)->>'decided')::int = 1, 'and their own team''s overtime only');
select t9290.ok(hr.rota_claim_approve(t9290.co(), (select id from hr.rota_claims where tenant_id = t9290.co() and employee_id = t9290.u(2)), true)->>'status' = 'approved', 'and a shift claim');
select t9290.ok(t9290.kinds() = '', 'decided requests leave the list: ' || t9290.kinds());
-- A line manager removed from the company still has a staff record with their login and a team
delete from public.tenant_members where tenant_id = t9290.co() and user_id = t9290.u(1);
select t9290.ok(not hr.leads_team(t9290.co()), 'someone removed from the company no longer leads a team there');
do $$ declare v text := 'no error'; begin
  begin perform hr.decide_leave(t9290.co(), t9290.leave_of(4), 'approved', null); exception when others then v := sqlstate || ' ' || sqlerrm; end;
  insert into t9290.r (ok, what) values (v like '% %' and v <> 'no error', 'and cannot decide leave there: ' || v);
end $$;
insert into public.tenant_members (tenant_id, user_id, role) values (t9290.co(), t9290.u(1), 'viewer');
-- A manager whose only report has left
update hr.employees set end_date = current_date - 1 where id = t9290.u(2);
select t9290.ok(not hr.leads_team(t9290.co()), 'someone whose whole team has left is no longer a line manager');
select t9290.ok(not has_function_privilege('authenticated', 'hr.leads_team(uuid)', 'execute') and not has_function_privilege('anon', 'hr.leads_team(uuid)', 'execute'), 'the helper is not callable from outside');
