create table t.r (n serial, what text, ok boolean);
create function t.id(a text) returns uuid language sql immutable as $$ select md5(a)::uuid $$;
create function t.co() returns uuid language sql immutable as $$ select t.id('co') $$;
create function t.as_user(a text) returns void language sql as $$ select set_config('t.uid', t.id(a)::text, false) $$;
create function t.ok(w text, b boolean) returns void language sql as $$ insert into t.r (what, ok) values (w, coalesce(b, false)) $$;
create function t.err(w text, q text, like_ text) returns void language plpgsql as $$ begin
  begin execute q; perform t.ok(w || ' (no error)', false); return; exception when others then perform t.ok(w || ' -> ' || sqlerrm, sqlerrm ilike '%' || like_ || '%'); end; end $$;
-- titles sent since the last look, oldest first
create table t.seen (id bigint); insert into t.seen values (0);
create function t.got() returns text language plpgsql as $$ declare s text; begin
  select string_agg(title, ' | ' order by l.id) into s from core.pushover_log l where l.id > (select max(id) from t.seen);
  insert into t.seen select coalesce(max(id), 0) from core.pushover_log; return coalesce(s, ''); end $$;
create function t.is(w text, want text) returns void language plpgsql as $$ declare g text := t.got(); begin perform t.ok(w || ': got "' || g || '"', g = want); end $$;
create function t.clear() returns void language sql as $$ delete from core.pushover_log where source = 'summary'; update core.pushover_log set created_at = now() - interval '1 hour', status = 'sent' $$;
create function t.opts(extra jsonb default '{}') returns jsonb language sql as $$ select '{"enabled":true,"include_details":true,"time_zone":"UTC","work_from":9,"work_to":17,"work_days":[1,2,3,4,5]}'::jsonb || extra $$;
create function t.alerts(on_ boolean, when_ text default 'always') returns jsonb language sql as $$ select jsonb_agg(jsonb_build_object('key', key, 'enabled', on_, 'priority', 0, 'send_when', when_)) from core.pushover_catalog() $$;

insert into public.tenants values (t.co(), 'Co'), (t.id('co2'), 'Other');
insert into auth.users values (t.id('own'), 'own@x.test'), (t.id('ann'), 'ann@x.test'), (t.id('out'), 'out@x.test');
insert into public.tenant_members values (t.co(), t.id('own'), 'owner'), (t.co(), t.id('ann'), 'member'), (t.id('co2'), t.id('out'), 'owner');
insert into crm.stages values (t.id('s1'), t.co(), 'New', 'open'), (t.id('s2'), t.co(), 'Offer', 'open'), (t.id('sw'), t.co(), 'Won', 'won'), (t.id('sl'), t.co(), 'Lost', 'lost');

-- Who may do what
select t.as_user('ann');
select t.err('staff cannot look', 'select core.pushover_get(t.co())', 'owner or admin');
select t.err('staff cannot connect', $$select core.pushover_connect(t.co(), repeat('a',30), repeat('b',30))$$, 'owner or admin');
select t.err('staff cannot test', 'select core.pushover_test(t.co())', 'owner or admin');
select t.as_user('out');
select t.err('another company cannot look', 'select core.pushover_get(t.co())', 'Not found');
select t.err('another company cannot save', $$select core.pushover_save(t.co(), t.opts(), '[]')$$, 'Not found');
select t.err('another company cannot disconnect', 'select core.pushover_disconnect(t.co())', 'Not found');
select t.ok('signed-in people reach only the 5 screen functions', (select count(*) = 5 from pg_proc where proname ~ 'pushover' and has_function_privilege('authenticated', oid, 'execute')));
select t.ok('visitors reach only claim and finish', (select array_agg(proname::text order by proname) = '{pushover_claim,pushover_finish}' from pg_proc where proname ~ 'pushover' and has_function_privilege('anon', oid, 'execute')));
select t.ok('no direct table access', not has_table_privilege('authenticated', 'core.pushover', 'select') and not has_table_privilege('anon', 'core.pushover_log', 'select'));
select t.err('claim needs the secret', $$select marketing.pushover_claim(repeat('x', 40))$$, 'Not allowed');
select t.err('finish needs the secret', $$select marketing.pushover_finish(repeat('x', 40), '[]')$$, 'Not allowed');

-- Connecting
select t.as_user('own');
select t.ok('24 alerts, all off', (select count(*) = 24 and bool_and(not (a->>'enabled')::boolean) from jsonb_array_elements(core.pushover_get(t.co())->'alerts') a));
select t.err('bad token', $$select core.pushover_connect(t.co(), 'abc', repeat('b',30))$$, '30 letters');
select t.err('same code twice', $$select core.pushover_connect(t.co(), repeat('b',30), repeat('b',30))$$, 'different');
select t.err('save before connecting', $$select core.pushover_save(t.co(), t.opts(), '[]')$$, 'Connect Pushover first');
select core.pushover_connect(t.co(), ' ' || repeat('a',30), repeat('b',30), 'Asia/Dubai');
select t.ok('time zone from the browser', (select time_zone = 'Asia/Dubai' from core.pushover));
select t.ok('keys never come back', core.pushover_get(t.co())::text !~ '(aaaaa|bbbbb)');
insert into chat.tickets (tenant_id, number, subject) values (t.co(), 1, 'Quiet');
select t.is('connected but nothing switched on', '');
select t.ok('no change events written while nothing listens', not exists (select 1 from core.events where event_type like 'ticket%'));
select t.err('bad hours', $$select core.pushover_save(t.co(), t.opts('{"work_from":18}'), '[]')$$, 'start before');
select t.err('bad zone', $$select core.pushover_save(t.co(), t.opts('{"time_zone":"Mars"}'), '[]')$$, 'time zone');
select t.err('emergency level refused', $$select core.pushover_save(t.co(), t.opts(), '[{"key":"lead_new","enabled":true,"priority":2}]')$$, 'how loud');
select core.pushover_save(t.co(), t.opts(), t.alerts(true) || '[{"key":"made_up","enabled":true}]');
select t.ok('unknown alerts ignored', (select count(*) = 24 from core.pushover_alerts));

-- Each of the 24
insert into chat.tickets (id, tenant_id, number, subject, customer_name) values (t.id('t'), t.co(), 7, 'Cannot log in', 'Jane');
select t.is('ticket_new', 'New ticket #7');
update chat.tickets set priority = 'urgent' where id = t.id('t'); select t.is('ticket_urgent', 'Ticket #7 is urgent');
update chat.tickets set subject = 'Cannot log in at all' where id = t.id('t'); select t.is('still urgent, not said again', '');
update chat.tickets set assigned_to = t.id('ann') where id = t.id('t'); select t.is('ticket_assigned', 'Ticket #7 was assigned to ann@x.test');
update chat.tickets set assigned_to = null where id = t.id('t'); select t.is('unassigning says nothing', '');
update chat.tickets set status = 'solved' where id = t.id('t'); select t.is('solving says nothing', '');
update chat.tickets set status = 'in_progress' where id = t.id('t'); select t.is('ticket_reopened', 'Ticket #7 was opened again');
update chat.tickets set csat_rating = 5 where id = t.id('t'); select t.is('good rating says nothing', '');
update chat.tickets set csat_rating = 1, csat_comment = 'Slow' where id = t.id('t'); select t.is('ticket_bad_score', 'Ticket #7 got a rating of 1 out of 5');
insert into chat.tickets (tenant_id, number, priority) values (t.co(), 8, 'urgent'); select t.is('new and urgent', 'New ticket #8 | Ticket #8 is urgent');
insert into crm.leads (id, tenant_id, name) values (t.id('l'), t.co(), 'Bob'); select t.is('lead_new', 'New lead: Bob');
update crm.leads set owner_id = t.id('ann') where id = t.id('l'); select t.is('lead_assigned', 'Lead assigned to ann@x.test: Bob');
update crm.leads set status = 'converted' where id = t.id('l'); select t.is('lead_converted', 'Lead became a customer: Bob');
insert into crm.deals (id, tenant_id, title, value, stage_id) values (t.id('d'), t.co(), 'Fit-out', 1234.5, t.id('s1')); select t.is('deal_new', 'New deal: Fit-out');
update crm.deals set stage_id = t.id('s2') where id = t.id('d'); select t.is('deal_stage', 'Deal moved to Offer: Fit-out');
update crm.deals set stage_id = t.id('sw') where id = t.id('d'); select t.is('deal_won', 'Deal won: Fit-out');
update crm.deals set stage_id = t.id('sl'), lost_reason = 'Price' where id = t.id('d'); select t.is('deal_lost', 'Deal lost: Fit-out');
select t.ok('body and link', (select body = 'Worth 1,234.50 · Price' and link = 'https://app.example.test/dashboard/crm/deal/' || t.id('d') from core.pushover_log order by id desc limit 1));
insert into crm.quotes (id, tenant_id, quote_number, status, total) values (t.id('q'), t.co(), 'Q-1', 'draft', 10); select t.is('draft quote says nothing', '');
update crm.quotes set status = 'sent' where id = t.id('q'); select t.is('quote_sent', 'Quote Q-1 was sent');
update crm.quotes set status = 'accepted' where id = t.id('q'); select t.is('quote_accepted', 'Quote Q-1 was accepted');
update crm.quotes set status = 'declined' where id = t.id('q'); select t.is('quote_declined', 'Quote Q-1 was declined');
select t.clear();
insert into accounting.invoices (id, tenant_id, invoice_number, amount, currency, status) values (t.id('i'), t.co(), 'INV-1', 500, 'AED', 'sent'); select t.is('new invoice says nothing', '');
insert into accounting.payments (tenant_id, amount, invoice_id) values (t.co(), 500, t.id('i')); select t.is('payment_in', 'Payment of AED 500.00 received');
insert into accounting.payments (tenant_id, amount, bill_id) values (t.co(), 9, t.id('b')); select t.is('paying a supplier says nothing', '');
update accounting.invoices set status = 'paid' where id = t.id('i'); select t.is('invoice_paid', 'Invoice INV-1 is paid in full');
update accounting.invoices set status = 'void' where id = t.id('i'); select t.is('invoice_void', 'Invoice INV-1 was voided');
insert into projects.projects (id, tenant_id, number, name) values (t.id('p'), t.co(), 'P-1', 'Villa'); select t.is('project_new', 'New project: Villa');
insert into projects.tasks (id, tenant_id, project_id, title, due_date) values (t.id('k'), t.co(), t.id('p'), 'Paint', '2027-01-05'); select t.is('task_new', 'New task: Paint');
update projects.tasks set assignees = array[t.id('ann')] where id = t.id('k'); select t.is('task_assigned', 'Task assigned to ann@x.test: Paint');
update projects.tasks set assignees = '{}' where id = t.id('k'); select t.is('taking someone off says nothing', '');
update projects.tasks set done_at = now() where id = t.id('k'); select t.is('task_done', 'Task finished: Paint');
update projects.projects set status = 'on_hold' where id = t.id('p'); select t.is('project_hold', 'Project on hold: Villa');
update projects.projects set status = 'done' where id = t.id('p'); select t.is('project_done', 'Project finished: Villa');
select t.ok('every one of the 24 was seen', (select count(distinct label) = 24 from core.pushover_log where source = 'alert'));

select t.ok('very large records still match', (select array_agg(key) = '{deal_won}' from core.pushover_matches(t.co(), 'deal.updated', t.id('d'), jsonb_build_object('trimmed', true, 'changed', '["stage_id"]'::jsonb, 'record', jsonb_build_object('stage_id', t.id('sw'))), true)));
-- Only what an alert needs is logged
select t.clear(); select core.pushover_save(t.co(), t.opts(), '[{"key":"lead_new","enabled":true}]'::jsonb || (select jsonb_agg(a) from jsonb_array_elements(t.alerts(false)) a where a->>'key' <> 'lead_new'));
delete from core.events; insert into crm.leads (id, tenant_id, name) values (t.id('n'), t.co(), 'Nia'); update crm.leads set source = 'web' where id = t.id('n'); delete from crm.leads where id = t.id('n');
select t.ok('edits and deletions are not logged for a new-lead alert', (select array_agg(event_type) = '{lead.created}' from core.events)); select t.got();
insert into core.event_subscriptions values (t.co(), true, '{lead.created}'); delete from core.events;
insert into crm.leads (tenant_id, name) select t.co(), 'M' || g from generate_series(1, 60) g;
select t.ok('connected systems still get every event', (select count(*) = 60 from core.events)); delete from core.event_subscriptions;

-- Without details
select t.clear(); select core.pushover_save(t.co(), t.opts('{"include_details":false}'), t.alerts(true));
insert into crm.leads (tenant_id, name, company_name) values (t.co(), 'Secret Person', 'Secret Ltd');
insert into chat.tickets (tenant_id, number, subject, customer_name) values (t.co(), 9, 'Secret', 'Secret');
insert into crm.deals (tenant_id, title, value) values (t.co(), 'Secret', 5);
insert into accounting.payments (tenant_id, amount, invoice_id) values (t.co(), 77, t.id('i'));
insert into projects.tasks (tenant_id, title, due_date) values (t.co(), 'Secret', '2027-01-01');
select t.ok('no names or amounts', (select count(*) = 5 and bool_and(title || body !~ '(Secret|77|2027)') from core.pushover_log where status = 'queued'));

-- Another company stays separate
insert into crm.leads (tenant_id, name) values (t.id('co2'), 'Other'); select t.got();
select t.ok('nothing for a company without alerts', not exists (select 1 from core.pushover_log where tenant_id = t.id('co2')) and not exists (select 1 from core.events where tenant_id = t.id('co2')));

-- Working hours: open all week round the clock except the current hour's opposite
select t.clear(); select core.pushover_save(t.co(), t.opts('{"work_from":0,"work_to":24,"work_days":[1,2,3,4,5,6,7]}'), t.alerts(true, 'outside_hours'));
insert into crm.leads (tenant_id, name) values (t.co(), 'Day');
select t.ok('held inside working hours, with the reason', (select status = 'held' and reason like 'It is inside%' from core.pushover_log order by id desc limit 1));
select core.pushover_save(t.co(), t.opts('{"work_days":[]}'), t.alerts(true, 'outside_hours'));
insert into crm.leads (tenant_id, name) values (t.co(), 'Night');
select t.ok('sent outside working hours', (select status = 'queued' from core.pushover_log order by id desc limit 1));
select t.ok('hours follow the time zone', core.pushover_in_hours(c, '2026-12-22 06:30+00') and not core.pushover_in_hours(c, '2026-12-22 14:30+00') and not core.pushover_in_hours(c, '2026-12-26 06:30+00'))
  from (select (jsonb_populate_record(p, '{"time_zone":"Asia/Dubai","work_from":9,"work_to":17,"work_days":[1,2,3,4,5]}')).* from core.pushover p) c;

-- A big import does not flood anyone
select t.clear(); select core.pushover_save(t.co(), t.opts(), t.alerts(true)); select t.got();
delete from core.events; insert into crm.leads (tenant_id, name) select t.co(), 'L' || g from generate_series(1, 200) g;
select t.ok('a big import writes 50 events, not 200', (select count(*) = 50 from core.events));
select t.ok('200 leads: 30 alerts and one summary', (select count(*) = 31 and count(*) filter (where source = 'summary') = 1 from core.pushover_log where created_at > now() - interval '10 minutes'));
select t.ok('all 200 leads were saved', (select count(*) = 200 from crm.leads where name ~ '^L[0-9]'));

-- Sending
select t.clear(); update core.pushover_log set created_at = now() - interval '40 days' where id = 1;
insert into crm.leads (tenant_id, name) select t.co(), 'S' || g from generate_series(1, 4) g;
create temp table batch as select marketing.pushover_claim(repeat('s', 40)) as j;
select t.ok('claims the four with their keys', (select jsonb_array_length(j) = 4 and j->0->>'token' = repeat('a',30) and j->0->>'user' = repeat('b',30) and j->0->>'message' <> '' from batch));
select t.ok('a second claim gets nothing', marketing.pushover_claim(repeat('s', 40)) = '[]');
select t.ok('old history is cleared', not exists (select 1 from core.pushover_log where id = 1));
select marketing.pushover_finish(repeat('s', 40), jsonb_build_array(
  jsonb_build_object('id', j->0->'id', 'result', 'ok', 'quota_left', 9000, 'quota_limit', 10000), jsonb_build_object('id', j->1->'id', 'result', 'retry', 'error', 'busy'),
  jsonb_build_object('id', j->2->'id', 'result', 'refused', 'error', 'bad'), jsonb_build_object('id', j->3->'id', 'result', 'later'))) from batch;
select t.ok('each result is recorded', (select array_agg(status order by id) = '{sent,queued,failed,queued}' from core.pushover_log where created_at > now() - interval '10 minutes'));
select t.ok('one not tried does not count as a try', (select attempts = 0 from core.pushover_log order by id desc limit 1));
select t.ok('messages left are kept', (select quota_left = 9000 from core.pushover));
update core.pushover_log set status = 'sending', claimed_at = now() - interval '6 minutes', attempts = 3 where id = (select max(id) from core.pushover_log);
select marketing.pushover_claim(repeat('s', 40));
select t.ok('gives up after three tries', (select status = 'failed' from core.pushover_log order by id desc limit 1));

-- Refused keys stop everything for that company, once, until new keys are saved
select t.clear(); update core.pushover set key_version = 1; insert into crm.leads (tenant_id, name) values (t.co(), 'K1'); update batch set j = marketing.pushover_claim(repeat('s', 40));
insert into crm.leads (tenant_id, name) values (t.co(), 'K2');
select marketing.pushover_finish(repeat('s', 40), jsonb_build_array(jsonb_build_object('id', j->0->'id', 'result', 'bad_keys', 'version', j->0->'version'))) from batch;
select t.ok('waiting ones are dropped', (select bool_and(status = 'failed') from core.pushover_log where created_at > now() - interval '10 minutes'));
select t.ok('owners are told in the app, staff are not', (select count(*) = 1 and bool_and(user_id = t.id('own')) from crm.notifications where title like 'Pushover%'));
select t.got(); insert into crm.leads (tenant_id, name) values (t.co(), 'K3'); select t.is('nothing more is queued', '');
select t.err('no test with refused keys', 'select core.pushover_test(t.co())', 'accept your keys');
select core.pushover_connect(t.co(), repeat('c',30), repeat('d',30));
insert into crm.leads (tenant_id, name) values (t.co(), 'V1'); update batch set j = marketing.pushover_claim(repeat('s', 40));
select core.pushover_connect(t.co(), repeat('c',30), repeat('d',30));
select marketing.pushover_finish(repeat('s', 40), jsonb_build_array(jsonb_build_object('id', j->0->'id', 'result', 'bad_keys', 'version', j->0->'version'))) from batch;
select t.ok('a late refusal of the old keys does not stop the new ones', (select problem is null from core.pushover) and (select status = 'queued' from core.pushover_log order by id desc limit 1));
select t.clear();
select t.ok('new keys replace the old ones', (select count(*) = 2 from vault.secrets where name ~ 'pushover') and (select problem is null from core.pushover));

-- Quota used up: pause until it resets, then carry on
insert into crm.leads (tenant_id, name) values (t.co(), 'Q1'); update batch set j = marketing.pushover_claim(repeat('s', 40));
select marketing.pushover_finish(repeat('s', 40), jsonb_build_array(jsonb_build_object('id', j->0->'id', 'result', 'quota', 'version', j->0->'version', 'reset', extract(epoch from now() + interval '3 days')::bigint))) from batch;
select t.ok('paused until the reset', (select paused_until between now() + interval '2 days' and now() + interval '4 days' from core.pushover));
update core.pushover set paused_until = now() - interval '1 minute'; select t.got();
insert into crm.leads (tenant_id, name) values (t.co(), 'Q2'); select t.is('carries on after the reset', 'New lead: Q2');

-- Test button
select t.clear(); delete from net.calls;
select core.pushover_test(t.co());
select t.ok('a test goes straight away', (select count(*) = 1 and min(url) = 'https://app.example.test/api/push/pushover' from net.calls));
select core.pushover_test(t.co()) from generate_series(1, 4);
select t.err('five tests in ten minutes', 'select core.pushover_test(t.co())', 'five tests');

-- Workflows
select t.clear(); select core.pushover_save(t.co(), t.opts(), t.alerts(false)); select t.got();
select t.err('needs a title', $$select core.workflow_save(t.co(), null, '{"name":"W","event_type":"ticket.created","conditions":[],"actions":[{"type":"pushover","title":" "}]}')$$, 'title');
select t.err('needs a real level', $$select core.workflow_save(t.co(), null, '{"name":"W","event_type":"ticket.created","conditions":[],"actions":[{"type":"pushover","title":"x","priority":2}]}')$$, 'how loud');
select core.workflow_save(t.co(), null, '{"name":"Urgent","event_type":"ticket.created","conditions":[{"field":"record.priority","op":"equals","value":"high"}],
  "actions":[{"type":"pushover","title":"Help: {{record.subject}}","body":"","priority":1,"when":"always"},{"type":"notify","roles":["owner"],"title":"Help"}]}');
insert into chat.tickets (tenant_id, number, subject, priority) values (t.co(), 20, 'Fire', 'high'), (t.co(), 21, 'Tea', 'low');
select t.is('only the matching ticket', 'Help: Fire');
select t.ok('the run history says so, and the next action still ran', (select outcome = 'done' and detail->'actions'->0->>'result' = 'queued' and detail->'actions'->1->>'people' = '1' from core.workflow_runs order by created_at desc limit 1));
select t.ok('test run shows it without sending', (select r->'results'->0->'actions'->0->>'type' = 'pushover' from (select core.workflow_test_run(t.co(), (select id from core.workflows)) r) x) and t.got() = '');

-- Test copies never send, and removing one leaves the real keys alone
insert into t.copies values (t.co()); insert into chat.tickets (tenant_id, number, subject, priority) values (t.co(), 22, 'Copy', 'high'); select t.is('a test copy sends nothing', '');
select t.err('a test copy cannot change the real keys', $$select core.pushover_connect(t.co(), repeat('e',30), repeat('f',30))$$, 'test copy');
delete from t.copies;
insert into core.pushover (tenant_id, token_secret_id, user_secret_id, key_hint) select t.id('co2'), token_secret_id, user_secret_id, key_hint from core.pushover;
delete from core.pushover where tenant_id = t.id('co2');
select t.ok('real keys survive', (select count(*) = 2 from vault.secrets where name ~ 'pushover'));

-- Alerts that break never stop the work
alter table core.pushover_log rename to pushover_log_gone; select core.pushover_save(t.co(), t.opts(), t.alerts(true)) from (select 1) x where false;
update core.pushover_alerts set enabled = true; insert into crm.leads (tenant_id, name) values (t.co(), 'Still saved');
alter table core.pushover_log_gone rename to pushover_log;
select t.ok('the lead is saved even if alerts break', exists (select 1 from crm.leads where name = 'Still saved'));

select core.pushover_disconnect(t.co());
select t.ok('disconnecting deletes the keys', (select count(*) = 0 from vault.secrets where name ~ 'pushover') and core.pushover_get(t.co())->>'connection' is null);
insert into crm.leads (tenant_id, name) values (t.co(), 'After'); select t.is('and stops alerts', '');
select core.pushover_connect(t.co(), repeat('a',30), repeat('b',30)); -- leaves something for the rollback to remove

select case when ok then null else 'FAIL ' || what end from t.r where not ok order by n;
select count(*) filter (where ok) || ' of ' || count(*) || ' checks passed' from t.r;
