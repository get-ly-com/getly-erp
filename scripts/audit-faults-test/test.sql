load 'safeupdate';
create function pg_temp.ok(c boolean, what text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', what; end if; raise notice 'ok  %', what; end $$;
create function pg_temp.fails(q text, want text, what text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm !~ want then raise exception 'FAILED: % (got: %)', what, sqlerrm; end if; raise notice 'ok  %', what; return; end;
  raise exception 'FAILED, was allowed: %', what;
end $$;
create function pg_temp.be(p text) returns void language sql as $$ select set_config('request.jwt.claim.sub', p, false) $$;
grant execute on all functions in schema pg_temp to anon, authenticated;
\set a '''00000000-0000-4000-8000-0000000000a1'''
\set b '''00000000-0000-4000-8000-0000000000b1'''
\set p '''00000000-0000-4000-8000-0000000000f1'''
\set dig '''00000000-0000-4000-8000-000000000101'''
\set pour '''00000000-0000-4000-8000-000000000102'''
\set mix '''00000000-0000-4000-8000-000000000103'''
set role authenticated;

-- OKRs
select pg_temp.be('00000000-0000-4000-8000-00000000000a');
select hr.okr_objective_save(:a, '{"title":"Grow","level":"company","period_start":"2026-10-01","period_end":"2026-12-31"}') as o \gset
select hr.okr_key_result_save(:a, jsonb_build_object('objective_id', :'o', 'title', 'Sales', 'start_value', 0, 'target_value', 100, 'current_value', 50)) as k1 \gset
select hr.okr_key_result_save(:a, jsonb_build_object('objective_id', :'o', 'title', 'Complaints', 'start_value', 10, 'target_value', 2, 'current_value', 6)) as k2 \gset
select pg_temp.ok((hr.okr_overview(:a)->'objectives'->0->>'score')::numeric = 50, 'goal shows half way, up and down targets together');
select hr.okr_key_result_save(:a, jsonb_build_object('id', :'k2', 'title', 'Praise', 'start_value', 0, 'target_value', 8)) \g /dev/null
select pg_temp.ok(true, 'a falling target can be turned into a rising one');
select hr.okr_objective_save(:a, jsonb_build_object('id', :'o', 'title', 'Grow', 'level', 'company', 'period_start', '2026-10-01', 'period_end', '2026-12-31', 'closed', true)) \g /dev/null
select pg_temp.ok((hr.okr_overview(:a)->'objectives'->0->>'closed')::boolean, 'goal can be closed');
select pg_temp.be('00000000-0000-4000-8000-00000000000c');
select hr.okr_objective_save(:a, '{"title":"Mine","period_start":"2026-10-01","period_end":"2026-12-31"}') as mine \gset
select pg_temp.ok(:'mine' is not null, 'a member sets a goal for themself');
select pg_temp.fails(format('select hr.okr_objective_delete(%L, %L)', :a, :'o'), 'cannot delete', 'a member can not delete a company goal');
select pg_temp.fails(format('select hr.okr_objective_save(%L, %L)', :a, '{"title":"X","owner_employee_id":"00000000-0000-4000-8000-0000000000e2","period_start":"2026-10-01","period_end":"2026-12-31"}'), 'yourself and the people', 'a member can not set a goal for a colleague');
select pg_temp.be('00000000-0000-4000-8000-00000000000b');
select pg_temp.fails(format('select hr.okr_overview(%L)', :a), 'not a member', 'another company can not read the goals');
select pg_temp.fails(format('select hr.okr_key_result_delete(%L, %L)', :b, :'k1'), 'not found', 'another company can not delete a key result');
select pg_temp.be('00000000-0000-4000-8000-00000000000a');
select hr.okr_key_result_delete(:a, :'k1'), hr.okr_objective_delete(:a, :'o') \g /dev/null
select pg_temp.ok(jsonb_array_length(hr.okr_overview(:a)->'objectives') = 1, 'goal and its results deleted');

select hr.okr_objective_save(:a, '{"title":"Weighted","level":"company","owner_employee_id":"00000000-0000-4000-8000-0000000000e1","period_start":"2026-10-01","period_end":"2026-12-31"}') as w \gset
reset role;
insert into hr.okr_key_results (tenant_id, objective_id, title, start_value, target_value, current_value, weight) values (:a, :'w', 'Same', 5, 5, 4, 3), (:a, :'w', 'Done', 0, 1, 1, 1);
insert into public.tenant_members (tenant_id, user_id, role) values (:a, '00000000-0000-4000-8000-0000000000aa', 'viewer');
set role authenticated;
select pg_temp.ok((select (x->>'score')::numeric = 25 from jsonb_array_elements(hr.okr_overview(:a)->'objectives') x where x->>'id' = :'w'), 'score follows the weights, and a target equal to the start is not shown as done');
select pg_temp.be('00000000-0000-4000-8000-00000000000c');
select pg_temp.fails(format('select hr.okr_objective_delete(%L, %L)', :a, :'w'), 'cannot delete', 'naming a member as owner of a company goal does not let them delete it');
select pg_temp.be('00000000-0000-4000-8000-0000000000aa');
select pg_temp.fails(format('select hr.okr_objective_save(%L, %L)', :a, '{"title":"X","owner_employee_id":"00000000-0000-4000-8000-0000000000e2","period_start":"2026-10-01","period_end":"2026-12-31"}'), 'yourself and the people', 'someone without an employee record can not set goals for others');
select pg_temp.be('00000000-0000-4000-8000-00000000000a');

-- Projects
select pg_temp.ok((select x->>'parent_id' from jsonb_array_elements(projects.wbs_tree(:a, :p)->'rows') x where x->>'id' = :mix) = :pour, 'a subtask shows under its task');
select projects.wbs_set_parent(:a, :pour, :dig) \g /dev/null
select pg_temp.ok((select max((x->>'depth')::int) - min((x->>'depth')::int) from jsonb_array_elements(projects.wbs_tree(:a, :p)->'rows') x) = 2, 'work breakdown goes three levels deep');
select pg_temp.fails(format('select projects.wbs_set_parent(%L, %L, %L)', :a, :dig, :mix), 'own sub-tasks', 'no loops');
select pg_temp.fails(format('select projects.wbs_set_parent(%L, %L, null)', :a, :mix), 'is a subtask', 'a subtask stays with its task');
select pg_temp.ok((select (x->>'critical')::boolean from jsonb_array_elements(projects.critical_path(:a, :p)->'rows') x where x->>'id' = :pour), 'schedule finds the critical task');
select projects.task_estimate_save(:a, :pour, 2, 4, 9) \g /dev/null
select pg_temp.ok((projects.critical_path(:a, :p)->>'finish_chance')::int between 0 and 100, 'three-point estimate gives a finish chance');
select projects.baseline_save(:a, :p, 'Start') ->> 'id' as bl \gset
select projects.baseline_set_primary(:a, :'bl') \g /dev/null
select pg_temp.ok(projects.baseline_compare(:a, :p) is not null, 'baseline saved and compared');
select pg_temp.ok(jsonb_array_length(projects.health_board(:a)->'rows') = 1, 'project health opens');
select pg_temp.be('00000000-0000-4000-8000-00000000000d');
select pg_temp.fails(format('select projects.wbs_set_parent(%L, %L, null)', :a, :pour), 'only view', 'a viewer can not move tasks');
select pg_temp.fails(format('select projects.task_estimate_save(%L, %L, 1, 2, 3)', :a, :pour), 'only view', 'a viewer can not change estimates');
select pg_temp.fails(format('select projects.baseline_delete(%L, %L)', :a, :'bl'), 'Only managers', 'a viewer can not delete a baseline');
select pg_temp.be('00000000-0000-4000-8000-00000000000b');
select pg_temp.fails(format('select projects.critical_path(%L, %L)', :a, :p), 'Not found', 'another company can not read the schedule');
select pg_temp.fails(format('select projects.critical_path(%L, %L)', :b, :p), 'not found', 'nor by naming its own company');
select pg_temp.fails('select * from projects.baselines', 'permission denied', 'baselines are closed to direct reading');

-- Saves
select pg_temp.be('00000000-0000-4000-8000-00000000000a');
select pg_temp.ok((core.clone_company(:a, 'Copy', null, null, '{departments}')->'copied'->>'departments')::int = 1, 'company copied');
select distribution.admin_save_settings('{"enabled": true}') \g /dev/null

-- Limited key. The key check looks at the outermost function, so refusals run from a plain block, as calls from the app do.
\set refused 'do $x$ declare w text := current_setting(\'t.what\'); begin begin execute current_setting(\'t.q\'); exception when others then if sqlerrm !~ current_setting(\'t.want\') then raise exception \'FAILED: % (got: %)\', w, sqlerrm; end if; raise notice \'ok  %\', w; return; end; raise exception \'FAILED, was allowed: %\', w; end $x$;'
reset role; set role anon; select pg_temp.be('');
select pg_temp.ok(planning.sheet_feed_srv_serve(repeat('a', 40), 'h', '1.1.1.1')->>'status' = 'ok', 'sheet feed answers to its key');
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values ('select planning.sheet_feed_srv_serve(repeat(''p'', 40), ''h'')', 'set up', 'another service''s key is refused')) v(q, w, n) \g /dev/null
:refused
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values ('select planning.sheet_feed_srv_serve(null, ''h'')', 'set up', 'no key is refused')) v(q, w, n) \g /dev/null
:refused
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values ('select accounting.sheet_feed_serve(''h'', null)', 'permission denied', 'the inner function stays closed')) v(q, w, n) \g /dev/null
:refused
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values (format('select planning.bill_inbox_srv_slot(repeat(''x'', 40), %L, ''a'', repeat(''1'', 64))', :a), 'set up', 'a made-up key gets no upload place')) v(q, w, n) \g /dev/null
:refused
select pg_temp.ok(planning.bill_inbox_srv_find(repeat('a', 40), 'inboxtoken1234') = :a, 'inbox found by email code');
select pg_temp.ok(planning.bill_inbox_srv_find(repeat('a', 40), null, '+971 50 000 0001') = :a, 'inbox found by phone');
select pg_temp.ok(planning.bill_inbox_srv_find(repeat('a', 40), 'nobody') is null, 'unknown code finds nobody');
select planning.bill_inbox_srv_slot(repeat('a', 40), :a, '../../b/evil name.pdf', repeat('1', 64)) as path \gset
select pg_temp.ok(split_part(:'path', '/', 1) = :a and :'path' !~ '/.*/', 'upload place stays inside the company folder');
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values (format('insert into storage.objects (bucket_id, name) values (''bill-inbox'', %L)', '00000000-0000-4000-8000-0000000000a1/own.pdf'), 'row-level security', 'no upload anywhere else')) v(q, w, n) \g /dev/null
:refused
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values (format('insert into storage.objects (bucket_id, name) values (''other'', %L)', :'path'), 'row-level security', 'no upload to another bucket')) v(q, w, n) \g /dev/null
:refused
insert into storage.objects (bucket_id, name, metadata) values ('bill-inbox', :'path', '{"mimetype":"application/pdf","size":100}');
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values (format('insert into storage.objects (bucket_id, name) values (''bill-inbox'', %L)', :'path'), 'row-level security|duplicate', 'an upload place works once')) v(q, w, n) \g /dev/null
:refused
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values (format('select planning.bill_inbox_srv_add(repeat(''a'', 40), %L, %L, ''a'', ''email'', null)', :b, :'path'), 'upload place', 'the file can not be added to another company')) v(q, w, n) \g /dev/null
:refused
select planning.bill_inbox_srv_add(repeat('a', 40), :a, :'path', 'Bill.pdf', 'email', 'x@example.com') as cap \gset
select pg_temp.ok(planning.bill_inbox_srv_slot(repeat('a', 40), :a, 'a.pdf', repeat('1', 64)) is null, 'the same message sent again gets no second place');
select planning.bill_inbox_srv_slot(repeat('a', 40), :a, 'b.pdf', repeat('2', 64)) as p1 \gset
select planning.bill_inbox_srv_slot(repeat('a', 40), :a, 'b.pdf', repeat('2', 64)) as p2 \gset
select pg_temp.ok(:'p1' <> :'p2' and not planning.bill_inbox_slot_open(:'p1') and planning.bill_inbox_slot_open(:'p2'), 'a failed upload can be tried again at a new place');
select planning.bill_inbox_srv_save(repeat('a', 40), :a, :'cap', '{"total": 5}', '{}', null, 'expense') \g /dev/null
select set_config('t.q', q, false), set_config('t.want', w, false), set_config('t.what', n, false) from (values ('select * from accounting.bill_inbox_slots', 'permission denied', 'upload places can not be listed')) v(q, w, n) \g /dev/null
:refused
reset role;
select pg_temp.ok((select kind = 'expense' and fields->>'total' = '5' from accounting.bill_captures where id = :'cap'), 'emailed receipt is in the inbox as an expense');
select pg_temp.ok((select enabled from distribution.autopilot_settings), 'autopilot settings saved');
select pg_temp.ok((select count(*) = 14 from sysadmin.module_calls), 'plan locks registered');
select pg_temp.ok((select cardinality(scopes) = 3 from sysadmin.server_keys where name = 'automations'), 'key scopes added once');
