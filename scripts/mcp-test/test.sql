-- Tests 9070 to 9072, 9081 and 9082 on a throwaway local copy of the schema (never live). Prints one line per check.
create schema if not exists t; grant usage on schema t to public;
create table if not exists t.results (n serial, ok boolean, name text); create table if not exists t.v (k text primary key, val text);
truncate t.results, t.v; grant all on all tables in schema t to public; grant all on all sequences in schema t to public;
create or replace function t.ok(c boolean, name text) returns void language sql as $$ insert into t.results (ok, name) values (coalesce(c, false), coalesce(name, 'a test with no name')) $$;
create or replace function t.put(k text, v text) returns void language sql as $$ insert into t.v values (k, v) on conflict (k) do update set val = excluded.val $$;
create or replace function t.g(p text) returns text language sql stable as $$ select val from t.v where k = p $$;
create or replace function t.who(p uuid, p_aal text default 'aal1') returns void language sql as $$ select set_config('request.jwt.claims', case when p is null then '' else json_build_object('sub', p, 'role', 'authenticated', 'aal', p_aal, 'email', p || '@test.invalid')::text end, false), set_config('request.jwt.claim.sub', coalesce(p::text, ''), false) $$;
-- The message an expression fails with, or 'no error'
create or replace function t.err(q text) returns text language plpgsql as $$ begin execute q; return 'no error'; exception when others then return sqlerrm; end $$;
create or replace function t.call(tok text, tool text, a jsonb default '{}') returns jsonb language plpgsql as $$ declare v jsonb; begin perform set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true); set local role anon; v := public.mcp_call(tok, tool, a); reset role; return v; end $$;

-- Two companies: A (owner ann, admin adam, accountant ada, viewer vic) and B (owner bob)
do $$ declare r record; begin
  for r in select * from (values ('a0000000-0000-4000-8000-000000000001'), ('a0000000-0000-4000-8000-000000000002'), ('a0000000-0000-4000-8000-000000000003'), ('a0000000-0000-4000-8000-000000000004'), ('b0000000-0000-4000-8000-000000000001')) x(id) loop
    insert into auth.users (id, email, aud, role, instance_id) values (r.id::uuid, r.id || '@test.invalid', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000') on conflict do nothing;
  end loop;
end $$;
delete from public.tenants where id in ('aaaaaaaa-0000-4000-8000-000000000000', 'bbbbbbbb-0000-4000-8000-000000000000');
insert into public.tenants (id, name) values ('aaaaaaaa-0000-4000-8000-000000000000', 'Company A'), ('bbbbbbbb-0000-4000-8000-000000000000', 'Company B');
insert into public.tenant_members (tenant_id, user_id, role) values
 ('aaaaaaaa-0000-4000-8000-000000000000', 'a0000000-0000-4000-8000-000000000001', 'owner'), ('aaaaaaaa-0000-4000-8000-000000000000', 'a0000000-0000-4000-8000-000000000002', 'admin'),
 ('aaaaaaaa-0000-4000-8000-000000000000', 'a0000000-0000-4000-8000-000000000003', 'accountant'), ('aaaaaaaa-0000-4000-8000-000000000000', 'a0000000-0000-4000-8000-000000000004', 'viewer'),
 ('bbbbbbbb-0000-4000-8000-000000000000', 'b0000000-0000-4000-8000-000000000001', 'owner') on conflict do nothing;
insert into access.policy (tenant_id, mfa_enforced) values ('aaaaaaaa-0000-4000-8000-000000000000', false), ('bbbbbbbb-0000-4000-8000-000000000000', false) on conflict (tenant_id) do update set mfa_enforced = false;
select t.put('A', 'aaaaaaaa-0000-4000-8000-000000000000'), t.put('B', 'bbbbbbbb-0000-4000-8000-000000000000'),
  t.put('ann', 'a0000000-0000-4000-8000-000000000001'), t.put('ada', 'a0000000-0000-4000-8000-000000000003'), t.put('vic', 'a0000000-0000-4000-8000-000000000004'), t.put('bob', 'b0000000-0000-4000-8000-000000000001');

-- Records in both companies
select t.who(t.g('bob')::uuid);
insert into crm.leads (id, tenant_id, name, email) values ('b1111111-0000-4000-8000-000000000000', t.g('B')::uuid, 'Secret Bee Lead', 'bee@b.invalid');
select t.who(t.g('ann')::uuid);
insert into crm.leads (tenant_id, name, email, status) values (t.g('A')::uuid, 'Lead 100% Sure', 'one@a.invalid', 'new'), (t.g('A')::uuid, 'Lead Two', 'two@a.invalid', 'working');
insert into accounting.customers (id, tenant_id, name) values ('ac000000-0000-4000-8000-000000000001', t.g('A')::uuid, 'Acme');
alter table accounting.invoices disable trigger user;
insert into accounting.invoices (tenant_id, invoice_number, amount, subtotal, status, customer_id, customer_name, invoice_date, due_date, currency, line_items, amount_paid) values
 (t.g('A')::uuid, 'INV-1', 100, 100, 'sent', 'ac000000-0000-4000-8000-000000000001', 'Acme', current_date - 60, current_date - 30, 'GBP', '[{"description":"x","quantity":1,"unit_price":100}]', 0),
 (t.g('A')::uuid, 'INV-2', 50, 50, 'partial', 'ac000000-0000-4000-8000-000000000001', 'Acme', current_date, current_date + 30, 'GBP', '[{"description":"x","quantity":1,"unit_price":50}]', 20);
alter table accounting.invoices enable trigger user;
insert into inventory.items (tenant_id, sku, name, quantity, reorder_level, price) values (t.g('A')::uuid, 'S1', 'Low thing', 1, 5, 10);

-- 1. Off by default, and only managers may switch it on
set role authenticated;
select t.ok(t.err($$select public.mcp_key_create(t.g('A')::uuid, 'x', 'read', 30)$$) ~ 'switched off', 'off until switched on');
select t.who(t.g('ada')::uuid);
select t.ok(t.err($$select public.mcp_settings_save(t.g('A')::uuid, '{"enabled":true}')$$) ~ 'Only owners and admins', 'an accountant cannot switch it on');
select t.who(t.g('bob')::uuid);
select t.ok(t.err($$select public.mcp_settings_save(t.g('A')::uuid, '{"enabled":true}')$$) ~ 'Not found', 'another company cannot switch it on');
select t.ok(t.err($$select public.mcp_overview(t.g('A')::uuid)$$) ~ 'Not found', 'another company cannot open the screen');
select t.who(t.g('ann')::uuid);
select public.mcp_settings_save(t.g('A')::uuid, '{"enabled":true}');
select t.who(t.g('ada')::uuid);
select t.ok(t.err($$select public.mcp_key_create(t.g('A')::uuid, 'x', 'read', 30)$$) ~ 'Only owners and admins', 'others cannot connect until allowed');
select t.who(t.g('ann')::uuid);
select public.mcp_settings_save(t.g('A')::uuid, '{"who":"everyone"}');
select t.put('annw', public.mcp_key_create(t.g('A')::uuid, 'Ann write', 'write', 30) ->> 'key'), t.put('annr', public.mcp_key_create(t.g('A')::uuid, 'Ann read', 'read', 30) ->> 'key');
select t.who(t.g('vic')::uuid); select t.ok(t.err($$select public.mcp_key_create(t.g('A')::uuid, 'Vic', 'write', 30)$$) ~ 'only view', 'a viewer cannot make a key that changes things');
select t.put('vicw', public.mcp_key_create(t.g('A')::uuid, 'Vic', 'read', 30) ->> 'key'); reset role; update mcp.connections set scope = 'write' where name = 'Vic'; set role authenticated;
select t.who(t.g('ada')::uuid); select t.put('adaw', public.mcp_key_create(t.g('A')::uuid, 'Ada', 'write', 30) ->> 'key');

-- 2. The tables and inner functions can't be reached
select t.ok(t.err('select * from mcp.tokens') ~ 'permission denied', 'staff cannot read tokens');
select t.ok(t.err('select mcp.resolve(''x'')') ~ 'permission denied', 'staff cannot call inner functions');
select t.ok(t.err($$select public.mcp_call('x', 'search', '{}')$$) ~ 'permission denied', 'signed-in people do not use the token door');
reset role; set role anon;
select t.ok(t.err($$select mcp.run_tool(t.g('A')::uuid, 'search', '{}')$$) ~ 'permission denied', 'the public cannot run a tool directly');
select t.ok(t.err($$select public.mcp_decide(t.g('A')::uuid, gen_random_uuid(), true)$$) ~ 'permission denied', 'the public cannot approve');
reset role;
select t.ok((select count(*) from mcp.tokens where encode(token_hash, 'hex') = t.g('annw') or t.g('annw') like '%' || encode(token_hash, 'hex')) = 0, 'keys are kept only as hashes');
select t.ok((select bool_and(not rolbypassrls and not rolsuper) from pg_roles where oid in (select proowner from pg_proc where pronamespace = 'mcp'::regnamespace and proname in ('run_tool', 'describe'))), 'tools run as a role that row rules apply to');

-- 3. Reading
select t.ok(t.call('ejm_key_' || repeat('0', 64), 'search', '{"query":"Lead"}') is null, 'a made-up key gets nothing');
select t.ok(t.call(t.g('annr'), 'company_overview') #>> '{result,sales,open_leads}' = '2', 'overview counts leads');
select t.ok(t.call(t.g('annr'), 'company_overview') #>> '{result,customers_owe_us,0,unpaid}' = '130.00' or (t.call(t.g('annr'), 'company_overview') #>> '{result,customers_owe_us,0,unpaid}')::numeric = 130, 'overview adds up what is owed');
select t.ok(jsonb_array_length(t.call(t.g('annr'), 'list_records', '{"type":"invoices","status":"overdue"}') #> '{result,records}') = 1, 'overdue invoices');
select t.ok(jsonb_array_length(t.call(t.g('annr'), 'list_records', '{"type":"leads","query":"100%"}') #> '{result,records}') = 1, 'percent sign is searched as text');
select t.ok(jsonb_array_length(t.call(t.g('annr'), 'list_records', '{"type":"leads","query":"%"}') #> '{result,records}') = 1, 'percent sign alone is not a wildcard');
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads","query":"x'' or 1=1 --"}') #> '{result,records}' = '[]', 'quote marks cannot change the search');
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads","limit":1}') #>> '{result,next_offset}' = '1', 'pages');
select t.ok(t.call(t.g('annr'), 'search', '{"query":"Acme"}') #>> '{result,found,customers,0,name}' = 'Acme', 'search');
select t.ok(t.call(t.g('annr'), 'search', '{"query":"Secret Bee"}') #> '{result,found}' = '{}', 'search never shows another company');
select t.ok(t.call(t.g('annr'), 'get_record', '{"type":"leads","id":"b1111111-0000-4000-8000-000000000000"}') ->> 'error' ~ 'Not found', 'a record of another company cannot be opened');
select t.ok((t.call(t.g('annr'), 'customer_statement', '{"customer_id":"ac000000-0000-4000-8000-000000000001"}') #>> '{result,balances,0,owed_now}')::numeric = 130, 'statement');
do $$ declare k text; r jsonb; bad text := ''; begin
  foreach k in array array['leads','contacts','companies','deals','activities','quotes','customers','vendors','invoices','bills','items','projects','tasks','tickets','employees','bookings','contracts'] loop
    r := t.call(t.g('annr'), 'list_records', jsonb_strip_nulls(jsonb_build_object('type', k, 'query', 'a', 'status', case when k not in ('contacts', 'companies') then 'x' end))); if r ? 'error' then bad := bad || k || ' ' || (r ->> 'error') || '; '; end if;
    r := t.call(t.g('annr'), 'get_record', jsonb_build_object('type', k, 'id', gen_random_uuid())); if r ->> 'error' !~ '^Not found' then bad := bad || k || ' get ' || r::text || '; '; end if;
  end loop; perform t.ok(bad = '', 'every kind of record lists and opens ' || bad);
end $$;
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads","tenant_id":"x"}') ->> 'error' ~ 'Unknown argument', 'unknown arguments are refused');
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"passwords"}') ->> 'error' ~ 'must be one of', 'unknown kinds are refused');

-- 4. Changes
select t.ok(t.call(t.g('annr'), 'create_lead', '{"name":"N","email":"n@a.invalid"}') ->> 'error' ~ 'only read', 'a read connection cannot change anything');
select t.ok(t.call(t.g('vicw'), 'create_lead', '{"name":"N","email":"n@a.invalid"}') ->> 'error' ~ 'only view', 'a viewer cannot ask for changes');
select t.put('req', t.call(t.g('annw'), 'create_lead', '{"name":"Waiting Lead","email":"w@a.invalid"}') ->> 'waiting');
select t.ok(t.g('req') is not null and not exists (select 1 from crm.leads where name = 'Waiting Lead'), 'a change waits and nothing is saved yet');
select t.ok((select count(*) from crm.notifications where tenant_id = t.g('A')::uuid and dedupe_key like 'mcp-requests:%') = 1, 'the person is told');
select t.ok(t.call(t.g('annw'), 'check_request', jsonb_build_object('request_id', t.g('req'))) #>> '{result,status}' = 'waiting for approval', 'the tool can check');
select t.ok(t.call(t.g('adaw'), 'check_request', jsonb_build_object('request_id', t.g('req'))) ->> 'error' = 'Request not found', 'others cannot see it');
set role authenticated; select t.who(t.g('ada')::uuid);
select t.ok(t.err($$select public.mcp_decide(t.g('A')::uuid, t.g('req')::uuid, true)$$) = 'Request not found', 'another person cannot approve it');
select t.who(t.g('ann')::uuid);
select t.ok(public.mcp_decide(t.g('A')::uuid, t.g('req')::uuid, true) ->> 'status' = 'done', 'approving runs it');
select t.ok(t.err($$select public.mcp_decide(t.g('A')::uuid, t.g('req')::uuid, true)$$) ~ 'already decided', 'it cannot run twice');
reset role;
select t.ok((select owner_id from crm.leads where name = 'Waiting Lead') = t.g('ann')::uuid, 'saved as the person');
select t.ok(t.call(t.g('annw'), 'update_lead', '{"lead_id":"b1111111-0000-4000-8000-000000000000","name":"Hacked"}') ->> 'error' ~ 'Not found', 'a change to another company is refused before it waits');
select t.put('rej', t.call(t.g('annw'), 'create_contact', '{"name":"Rejected Person"}') ->> 'waiting');
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_decide(t.g('A')::uuid, t.g('rej')::uuid, false); reset role;
select t.ok(not exists (select 1 from crm.contacts where name = 'Rejected Person'), 'rejecting saves nothing');

-- A change that could never be saved is refused when it is asked for, and trying it out leaves nothing behind (9082)
create or replace function t.rows() returns text language sql as $$ select concat_ws(' ', (select count(*) from crm.leads), (select count(*) from crm.contacts), (select count(*) from crm.deals),
  (select count(*) from crm.activities), (select count(*) from crm.quotes), (select count(*) from projects.projects), (select count(*) from projects.tasks), (select count(*) from chat.tickets),
  (select count(*) from chat.ticket_notes), (select count(*) from crm.notifications where dedupe_key is null or dedupe_key not like 'mcp-requests:%'), (select count(*) from core.events)) $$;
select t.who(t.g('ann')::uuid); insert into crm.contacts (id, tenant_id, name) values ('ac000000-0000-4000-8000-0000000000c1', t.g('A')::uuid, 'Quote Person');
do $$ declare v jsonb; before text := t.rows(); waiting int := (select count(*) from mcp.requests); refused int := (select count(*) from mcp.calls where outcome = 'error'); r record; begin
  v := t.call(t.g('annw'), 'create_lead', '{"name":"Nobody"}'); perform t.ok(v ->> 'error' = 'A lead needs an email or a phone number', 'a lead with no contact details is refused at once: ' || v::text);
  v := t.call(t.g('annw'), 'log_activity', '{"kind":"call","subject":"About whom"}'); perform t.ok(v ->> 'error' ~ 'Say which lead', 'an activity about nothing is refused at once: ' || v::text);
  v := t.call(t.g('annw'), 'create_quote', '{"lines":[{"description":"Try","quantity":1,"unit_price":5}]}'); perform t.ok(v ->> 'error' = 'Choose a contact or company', 'a quote for nobody is refused at once: ' || v::text);
  perform t.ok((select count(*) from mcp.requests) = waiting, 'a refused change does not wait for approval');
  perform t.ok((select count(*) from mcp.calls where outcome = 'error') = refused + 3, 'the log shows all three were refused');
  for r in select * from (values
      ('create_lead', '{"name":"Try","email":"try@a.invalid"}'::jsonb), ('create_contact', '{"name":"Try"}'),
      ('update_lead', jsonb_build_object('lead_id', (select id from crm.leads where name = 'Lead Two'), 'name', 'Changed')),
      ('create_deal', '{"title":"Try","value":5}'), ('log_activity', '{"kind":"task","subject":"Try"}'), ('create_quote', '{"contact_id":"ac000000-0000-4000-8000-0000000000c1","lines":[{"description":"Try","quantity":1,"unit_price":5}]}'),
      ('create_project', '{"name":"Try"}'), ('create_ticket', '{"subject":"Try"}')) x(tool, a) loop
    v := t.call(t.g('annw'), r.tool, r.a); perform t.ok(v ? 'waiting', r.tool || ' waits: ' || v::text);
  end loop;
  perform t.ok(t.rows() = before, 'nothing is saved while changes wait: ' || before || ' then ' || t.rows());
  perform t.ok(exists (select 1 from crm.leads where name = 'Lead Two'), 'a record is unchanged while its change waits');
  delete from mcp.requests where args ->> 'name' in ('Try', 'Changed') or args ->> 'title' = 'Try' or args ->> 'subject' = 'Try' or tool = 'create_quote';
  delete from crm.contacts where name = 'Quote Person';
end $$;

do $$ declare v uuid; x text; begin
  v := (t.call(t.g('annw'), 'update_lead', jsonb_build_object('lead_id', (select id from crm.leads where name = 'Lead Two'), 'owner_id', t.g('ada'))) ->> 'waiting')::uuid;
  select target into x from mcp.requests where id = v; perform t.ok(x like 'Lead: Lead Two, Person: %@test.invalid', 'approval names the record and the person: ' || coalesce(x, 'none'));
end $$;
-- Straight away
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"write_mode":"direct"}'); reset role;
create or replace function t.run(tool text, a jsonb) returns jsonb language plpgsql as $$ declare v jsonb := t.call(t.g('annw'), tool, a); begin perform t.ok(v #>> '{result,saved}' = 'true', tool || case when v ? 'error' then ': ' || (v ->> 'error') else '' end); return v -> 'result'; end $$;
do $$ declare v jsonb; lead text; c text; d text; act text; p text; k text; tk text; begin
  lead := t.run('create_lead', '{"name":"Direct","phone":"123"}') #>> '{record,id}';
  v := t.run('update_lead', jsonb_build_object('lead_id', lead, 'status', 'working')); perform t.ok(v #>> '{record,status}' = 'working' and v #>> '{record,phone}' = '123', 'only sent fields change');
  c := t.run('create_contact', '{"name":"Con Tact","email":"c@a.invalid"}') #>> '{record,id}';
  perform t.run('update_contact', jsonb_build_object('contact_id', c, 'phone', '555'));
  d := t.run('create_deal', jsonb_build_object('title', 'Big deal', 'value', 500, 'contact_id', c)) #>> '{record,id}';
  v := t.run('update_deal', jsonb_build_object('deal_id', d, 'stage_id', (select id from crm.stages where tenant_id = t.g('A')::uuid and kind = 'won' limit 1))); perform t.ok(v #>> '{record,status}' = 'won', 'deal moves to won');
  act := t.run('log_activity', jsonb_build_object('kind', 'task', 'subject', 'Call back', 'due_on', current_date + 1, 'contact_id', c)) #>> '{record,id}';
  v := t.run('complete_activity', jsonb_build_object('activity_id', act)); perform t.ok(v #>> '{record,done_at}' is not null, 'follow-up is done');
  v := t.run('create_quote', jsonb_build_object('contact_id', c, 'lines', '[{"description":"Work","quantity":2,"unit_price":50}]'::jsonb)); perform t.ok(v #>> '{record,status}' = 'draft' and (v #>> '{record,total}')::numeric = 100, 'quote is a draft with the right total');
  p := t.run('create_project', '{"name":"Proj"}') #>> '{record,id}';
  k := t.run('create_task', jsonb_build_object('project_id', p, 'title', 'Do it', 'checklist', '["one","two"]'::jsonb, 'assignees', jsonb_build_array(t.g('ann')))) #>> '{record,id}';
  perform t.run('update_task', jsonb_build_object('task_id', k, 'priority', 'high'));
  perform t.run('comment_on_task', jsonb_build_object('task_id', k, 'body', 'Hello'));
  v := t.call(t.g('annw'), 'get_record', jsonb_build_object('type', 'tasks', 'id', k)); perform t.ok(v #>> '{result,record,details,comments,0,body}' = 'Hello' and jsonb_array_length(v #> '{result,record,details,checklist}') = 2, 'task opens with comments and checklist');
  v := t.call(t.g('annw'), 'list_records', '{"type":"tasks","mine":true,"status":"open"}'); perform t.ok(jsonb_array_length(v #> '{result,records}') = 1, 'my open tasks');
  tk := t.run('create_ticket', '{"subject":"Broken","description":"It broke","customer_email":"x@a.invalid"}') #>> '{record,id}';
  v := t.run('update_ticket', jsonb_build_object('ticket_id', tk, 'priority', 'urgent', 'status', 'in_progress'));
  perform t.ok(v #>> '{record,status}' = 'in_progress' and v #>> '{record,priority}' = 'urgent' and v #>> '{record,customer_email}' = 'x@a.invalid', 'ticket keeps what was not changed');
  perform t.run('add_ticket_note', jsonb_build_object('ticket_id', tk, 'body', 'Private'));
  v := t.call(t.g('annw'), 'list_choices', jsonb_build_object('kind', 'task_stages', 'project_id', p)); perform t.ok(jsonb_array_length(v #> '{result,choices}') > 0, 'task stages');
  v := t.call(t.g('annw'), 'list_choices', '{"kind":"team"}'); perform t.ok(jsonb_array_length(v #> '{result,choices}') = 4, 'team');
end $$;
select t.ok((select count(*) from mcp.requests where status = 'done' and tenant_id = t.g('A')::uuid) >= 16, 'straight-away changes are still written down');
select t.ok(t.call(t.g('vicw'), 'create_lead', '{"name":"N","email":"n@a.invalid"}') ->> 'error' ~ 'only view', 'a viewer still cannot change anything');

-- Back to waiting: the other kinds of change, now that there are records to change
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"write_mode":"approve"}'); reset role;
create or replace function t.fail_late() returns trigger language plpgsql as $$ begin if new.name = 'Too Late' then raise exception 'Refused after saving'; end if; return new; end $$;
create trigger zz_fail_late after insert on crm.leads for each row execute function t.fail_late();
do $$ declare v jsonb; before text; waiting int; r record; v_role uuid;
  con uuid := (select id from crm.contacts where name = 'Con Tact'); deal uuid := (select id from crm.deals where title = 'Big deal'); act uuid := (select id from crm.activities where subject = 'Call back');
  proj uuid := (select id from projects.projects where name = 'Proj'); task uuid := (select id from projects.tasks where title = 'Do it'); tick uuid := (select id from chat.tickets where subject = 'Broken');
  state text := 'select md5(concat((select c::text from crm.contacts c where id = $1), (select d::text from crm.deals d where id = $2), (select k::text from projects.tasks k where id = $3), (select x::text from chat.tickets x where id = $4)))';
  was text; now_is text; begin
  before := t.rows(); execute state into was using con, deal, task, tick;
  for r in select * from (values
      ('update_contact', jsonb_build_object('contact_id', con, 'phone', '777')), ('update_deal', jsonb_build_object('deal_id', deal, 'value', 9)), ('complete_activity', jsonb_build_object('activity_id', act)),
      ('create_task', jsonb_build_object('project_id', proj, 'title', 'Try', 'assignees', jsonb_build_array(t.g('ada')))), ('update_task', jsonb_build_object('task_id', task, 'priority', 'low')),
      ('comment_on_task', jsonb_build_object('task_id', task, 'body', 'Try')), ('update_ticket', jsonb_build_object('ticket_id', tick, 'priority', 'low')), ('add_ticket_note', jsonb_build_object('ticket_id', tick, 'body', 'Try'))) x(tool, a) loop
    v := t.call(t.g('annw'), r.tool, r.a); perform t.ok(v ? 'waiting', r.tool || ' waits: ' || v::text);
  end loop;
  execute state into now_is using con, deal, task, tick;
  perform t.ok(t.rows() = before and was = now_is, 'and none of them saves or changes anything');
  waiting := (select count(*) from mcp.requests);
  v := t.call(t.g('annw'), 'create_lead', '{"name":"Too Late","email":"late@a.invalid"}');
  perform t.ok(v ->> 'error' = 'Refused after saving' and t.rows() = before and (select count(*) from mcp.requests) = waiting, 'a refusal that comes after the save is undone too: ' || v::text);
  -- Someone who can add tickets but not see contacts can't find out which contacts exist
  insert into access.roles (tenant_id, name) values (t.g('A')::uuid, 'Tickets only') returning id into v_role;
  insert into access.member_roles (tenant_id, user_id, role_id) values (t.g('A')::uuid, t.g('ada')::uuid, v_role);
  insert into access.role_permissions (role_id, perm_key, effect) values (v_role, 'chat.create', 'allow'), (v_role, 'chat.view', 'allow'), (v_role, 'crm.view', 'deny');
  v := t.call(t.g('adaw'), 'create_ticket', '{"subject":"Plain"}'); perform t.ok(v ? 'waiting', 'they can ask for a ticket: ' || v::text);
  v := t.call(t.g('adaw'), 'create_ticket', jsonb_build_object('subject', 'Try', 'contact_id', con));
  perform t.ok(v ->> 'error' ~ 'does not include' and v = t.call(t.g('adaw'), 'create_ticket', jsonb_build_object('subject', 'Try', 'contact_id', gen_random_uuid())), 'and get the same answer for a real contact and a made-up one: ' || v::text);
  delete from access.roles where id = v_role;
  delete from mcp.requests where status = 'pending' and (args::text ~ '"(Try|Plain)"' or tool in ('update_contact', 'update_deal', 'complete_activity', 'update_task', 'update_ticket'));
end $$;
drop trigger zz_fail_late on crm.leads;
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"write_mode":"direct"}'); reset role;

-- 5. Access page rules: a denied module, a hidden field
do $$ declare v_role uuid; begin
  insert into access.roles (tenant_id, name) values (t.g('A')::uuid, 'No money') returning id into v_role;
  insert into access.member_roles (tenant_id, user_id, role_id) values (t.g('A')::uuid, t.g('ada')::uuid, v_role);
  insert into access.role_permissions (role_id, perm_key, effect) values (v_role, 'accounting.view', 'deny'), (v_role, 'crm.create', 'deny');
  insert into access.field_rules (role_id, module, field, mode) values (v_role, 'crm', 'phone', 'hide'), (v_role, 'crm', 'email', 'mask');
exception when others then perform t.ok(false, 'access rule set-up: ' || sqlerrm); end $$;
select t.ok(t.call(t.g('adaw'), 'list_records', '{"type":"invoices"}') ->> 'error' ~ 'does not include', 'a denied area is refused');
select t.ok(t.call(t.g('adaw'), 'company_overview') #>> '{result,no_access_to}' ~ 'money' and not t.call(t.g('adaw'), 'company_overview') -> 'result' ? 'customers_owe_us', 'overview says what is not shown');
select t.ok(not t.call(t.g('adaw'), 'search', '{"query":"Acme"}') #> '{result,found}' ? 'customers', 'search leaves out a denied area');
select t.ok(t.call(t.g('adaw'), 'create_lead', '{"name":"N","email":"n@a.invalid"}') ->> 'error' ~ 'does not include', 'a denied change is refused');
select t.ok(t.call(t.g('adaw'), 'list_records', '{"type":"leads","query":"two@a"}') #> '{result,records}' = '[]' and jsonb_array_length(t.call(t.g('adaw'), 'list_records', '{"type":"leads","query":"Lead Two"}') #> '{result,records}') = 1, 'a hidden field cannot be found by guessing');
select t.ok(not t.call(t.g('adaw'), 'list_records', '{"type":"leads"}') #> '{result,records,0}' ?| array['phone', 'email'] and t.call(t.g('adaw'), 'list_records', '{"type":"leads"}') #> '{result,records,0}' ? 'name', 'hidden and masked fields never leave');

-- Rules on amounts, names and read-only fields reach what is worked out from them
do $$ declare v_role uuid := (select id from access.roles where tenant_id = t.g('A')::uuid and name = 'No money'); v jsonb; begin
  delete from access.role_permissions where role_id = v_role; delete from access.field_rules where role_id = v_role;
  insert into access.field_rules (role_id, module, field, mode) values (v_role, 'accounting', 'amount', 'hide'), (v_role, 'crm', 'value', 'hide'), (v_role, 'crm', 'phone', 'read');
  v := t.call(t.g('adaw'), 'list_records', '{"type":"invoices"}') #> '{result,records,0}';
  perform t.ok(v ? 'invoice_number' and not v ?| array['amount', 'balance_due'], 'a hidden amount also hides the balance');
  v := t.call(t.g('adaw'), 'get_record', jsonb_build_object('type', 'invoices', 'id', v ->> 'id')) #> '{result,record,details}';
  perform t.ok(v is not null and not v ?| array['lines', 'subtotal', 'payments'], 'and the lines');
  v := t.call(t.g('adaw'), 'customer_statement', '{"customer_id":"ac000000-0000-4000-8000-000000000001"}');
  perform t.ok(v #> '{result,balances,0}' ? 'currency' and not v #> '{result,balances,0}' ? 'owed_now', 'and the statement');
  v := t.call(t.g('adaw'), 'company_overview') -> 'result';
  perform t.ok(not v -> 'sales' ? 'open_deals_value' and not v #> '{customers_owe_us,0}' ? 'unpaid', 'and the overview');
  v := t.call(t.g('adaw'), 'update_lead', jsonb_build_object('lead_id', (select id from crm.leads where name = 'Lead Two'), 'phone', '999'));
  perform t.ok(v ->> 'error' ~ 'does not let you change: phone', 'a read-only field cannot be changed');
  insert into access.field_rules (role_id, module, field, mode) values (v_role, 'crm', 'name', 'hide');
  v := t.call(t.g('adaw'), 'update_lead', jsonb_build_object('lead_id', (select id from crm.leads where name = 'Lead Two'), 'job_title', 'Boss'));
  perform t.ok(v ? 'result' and (select target not like '%Lead Two%' from mcp.requests where user_id = t.g('ada')::uuid order by created_at desc limit 1), 'a hidden name is not in the description of a change');
  -- Someone assigned who then leaves must not block other changes to the ticket
  insert into chat.tickets (id, tenant_id, number, subject, status, priority, assigned_to) values ('cc000000-0000-4000-8000-000000000001', t.g('A')::uuid, 9001, 'Old', 'new', 'low', t.g('vic')::uuid);
  v := t.call(t.g('annw'), 'update_ticket', '{"ticket_id":"cc000000-0000-4000-8000-000000000001","priority":"high"}');
  perform t.ok(v #>> '{result,record,priority}' = 'high', 'a ticket with someone who cannot hold it can still be changed ' || coalesce(v ->> 'error', ''));
end $$;

-- 6. Tools and changes switched off, freeze, leaving, disconnecting
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"disabled_tools":["create_lead","not_a_tool"]}'); reset role;
select t.ok(t.call(t.g('annw'), 'create_lead', '{"name":"N","email":"n@a.invalid"}') ->> 'error' ~ 'not available', 'a switched-off tool is refused');
set role anon; select t.ok(not public.mcp_session(t.g('annw')) -> 'tools' @> '[{"name":"create_lead"}]' and public.mcp_session(t.g('annw')) -> 'tools' @> '[{"name":"update_lead"}]', 'and not listed');
select t.ok(not public.mcp_session(t.g('annr')) -> 'tools' @> '[{"kind":"write"}]', 'a read connection lists no changes'); reset role;
delete from public.tenant_members where tenant_id = t.g('A')::uuid and user_id = t.g('ada')::uuid;
select t.ok(t.call(t.g('adaw'), 'company_overview') is null, 'leaving the company ends the connection');
insert into public.tenant_members (tenant_id, user_id, role) values (t.g('A')::uuid, t.g('ada')::uuid, 'accountant');
select t.ok(t.call(t.g('adaw'), 'company_overview') is null, 'and coming back does not bring it to life');
insert into access.policy (tenant_id, frozen) values (t.g('A')::uuid, true) on conflict (tenant_id) do update set frozen = true;
select t.ok(t.call(t.g('annr'), 'company_overview') is null, 'freezing the company stops it');
update access.policy set frozen = false, ip_allow = '{10.0.0.1}' where tenant_id = t.g('A')::uuid;
select t.ok(mcp.blocked(t.g('A')::uuid, t.g('vic')::uuid) ~ 'approved network' and mcp.blocked(t.g('A')::uuid, t.g('ann')::uuid) is null, 'an address rule is explained up front, and owners are exempt as in the app');
update access.policy set ip_allow = '{}', mfa_enforced = true, mfa_everyone = true where tenant_id = t.g('A')::uuid;
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads"}') ->> 'error' ~* 'two-step', 'a connection made without two-step sign-in is refused once it is required');
select t.ok(t.call(t.g('annr'), 'list_choices', '{"kind":"team"}') ->> 'error' ~* 'two-step', 'the team list too');
set role authenticated; select t.who(t.g('ann')::uuid);
select t.ok(t.err($$select public.mcp_key_create(t.g('A')::uuid, 'x', 'read', 30)$$) ~* 'two-step', 'and a new one cannot be made without it');
reset role; update access.policy set mfa_enforced = false where tenant_id = t.g('A')::uuid;
-- Single sign-on switched on after connecting: old connections stop, ones made through SSO carry on
insert into integrations.sso_configs (tenant_id, domains, enforce_sso, provider_id) values (t.g('A')::uuid, '{test.invalid}', true, 'p1');
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads"}') ->> 'error' ~ 'single sign-on', 'turning on single sign-on stops connections made without it');
update mcp.connections set claims = claims || '{"amr":[{"method":"sso/saml"}]}' where name = 'Ann read';
select t.ok(t.call(t.g('annr'), 'list_records', '{"type":"leads"}') ? 'result', 'and one made through it carries on');
delete from integrations.sso_configs where tenant_id = t.g('A')::uuid;
-- A change that takes too long is undone, explained and logged
create function t.slow() returns trigger language plpgsql as 'begin perform pg_sleep(5); return new; end'; create trigger slow before update on crm.leads for each row execute function t.slow();
set statement_timeout = '1500ms';
select t.put('slow', t.call(t.g('annw'), 'update_lead', jsonb_build_object('lead_id', (select id from crm.leads where name = 'Lead Two'), 'job_title', 'Slow'))::text);
reset statement_timeout; drop trigger slow on crm.leads; drop function t.slow();
select t.ok(t.g('slow') ~ 'too long' and not exists (select 1 from crm.leads where job_title = 'Slow'), 'a change that times out is undone and explained ' || coalesce(t.g('slow'), 'null'));
set role authenticated; select t.who(t.g('ann')::uuid);
select public.mcp_disconnect(t.g('A')::uuid, (x ->> 'id')::uuid) from jsonb_array_elements(public.mcp_overview(t.g('A')::uuid) -> 'connections') x where x ->> 'name' = 'Ann read'; reset role;
select t.ok(t.call(t.g('annr'), 'company_overview') is null, 'disconnecting works at once');

-- 7. OAuth
set role anon;
select t.ok(t.err($$select public.mcp_register_client('nope', 'X', array['https://a.invalid/'])$$) <> 'no error', 'only our own web server can register a tool');
select t.ok(t.err($$select public.mcp_register_client('local-other-key-that-is-at-least-32-long', 'X', array['https://a.invalid/'])$$) <> 'no error', 'nor can a key that is not meant for it');
select t.ok(public.mcp_register_client('local-test-key-that-is-at-least-32-long', 'X', array[u]) ->> 'error' = 'invalid_redirect_uri', 'refuses return address ' || u) from unnest(array['javascript:alert(1)', 'javascript://x/%0aalert(1)', 'http://evil.invalid/cb', 'https://good.com@evil.invalid/', 'data://x', 'https://a.invalid/#x', E'https://a.invalid/\n', 'https://a.invalid\@b']) u;
select t.put('client', public.mcp_register_client('local-test-key-that-is-at-least-32-long', 'Claude <b>', array['https://claude.ai/api/mcp/auth_callback', 'http://127.0.0.1:5000/cb', 'cursor://anysphere.cursor/cb']) ->> 'client_id');
reset role; set role authenticated; select t.who(t.g('ann')::uuid);
select t.ok(public.mcp_consent_info(t.g('client'), 'http://127.0.0.1:61234/cb') ->> 'client' = 'Claude b', 'any port on this computer, and the name has no markup');
select t.ok(t.err($$select public.mcp_consent_info(t.g('client'), 'https://evil.invalid/cb')$$) ~ 'not valid', 'another return address is refused');
select t.ok(t.err($$select public.mcp_consent_info(t.g('client'), 'http://127.0.0.1:1/other')$$) ~ 'not valid', 'another path on this computer is refused');
-- verifier 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk' and its challenge are the RFC 7636 example
select t.put('code', public.mcp_consent(t.g('A')::uuid, t.g('client'), 'https://claude.ai/api/mcp/auth_callback', 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', 'read'));
select t.ok(t.err($$select public.mcp_consent(t.g('B')::uuid, t.g('client'), 'https://claude.ai/api/mcp/auth_callback', 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', 'read')$$) ~ 'not in this company', 'cannot connect a company you are not in');
reset role; set role anon;
select t.ok(public.mcp_exchange_code('ejc_' || repeat('0', 32), t.g('code'), 'https://claude.ai/api/mcp/auth_callback', 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk') ->> 'error' = 'invalid_grant', 'a code works only for its own client');
select t.put('tok', public.mcp_exchange_code(t.g('client'), t.g('code'), 'https://claude.ai/api/mcp/auth_callback', 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk')::text);
select t.ok(public.mcp_session(t.g('tok')::jsonb ->> 'access_token') ->> 'company' = 'Company A', 'code turns into a working connection');
select t.ok(public.mcp_session(t.g('tok')::jsonb ->> 'refresh_token') is null, 'a refresh token cannot be used to call tools');
select t.put('tok2', public.mcp_refresh(t.g('client'), t.g('tok')::jsonb ->> 'refresh_token')::text);
select t.ok(public.mcp_session(t.g('tok2')::jsonb ->> 'access_token') is not null, 'refresh gives a new one');
select t.ok(public.mcp_refresh(t.g('client'), t.g('tok')::jsonb ->> 'refresh_token') ->> 'error' = 'invalid_grant' and public.mcp_session(t.g('tok2')::jsonb ->> 'access_token') is not null, 'a double refresh is refused without ending the connection');
reset role; update mcp.tokens set used_at = now() - interval '5 minutes' where used_at is not null; set role anon;
select public.mcp_refresh(t.g('client'), t.g('tok')::jsonb ->> 'refresh_token');
select t.ok(public.mcp_session(t.g('tok2')::jsonb ->> 'access_token') is null, 'an old refresh token coming back ends the connection');
reset role; set role authenticated; select t.who(t.g('ann')::uuid);
select t.put('code2', public.mcp_consent(t.g('A')::uuid, t.g('client'), 'https://claude.ai/api/mcp/auth_callback', 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', 'write'));
select t.put('code3', public.mcp_consent(t.g('A')::uuid, t.g('client'), 'https://claude.ai/api/mcp/auth_callback', 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', 'write'));
reset role; set role anon;
select t.ok(public.mcp_exchange_code(t.g('client'), t.g('code3'), 'https://claude.ai/api/mcp/auth_callback', repeat('x', 43)) ->> 'error' = 'invalid_grant', 'a wrong verifier is refused');
select t.ok(public.mcp_exchange_code(t.g('client'), t.g('code2'), 'https://claude.ai/api/mcp/auth_callback', 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk') ->> 'error' = 'invalid_grant', 'connecting again ends the earlier one');
reset role;

-- 8. Limits
insert into mcp.hits (connection_id) select id from mcp.connections, generate_series(1, 120) where name = 'Ann write';
select t.ok(t.err($$select t.call(t.g('annw'), 'company_overview')$$) ~ 'Too many requests', '120 calls a minute');
select mcp.purge();

-- 9. The same change asked for twice, as an AI tool does when no answer came back (9083). Separate statements, so each has its own time.
delete from mcp.hits; delete from mcp.requests where status = 'pending'; update mcp.settings set disabled_tools = '{}' where tenant_id = t.g('A')::uuid;
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"write_mode":"approve"}'); reset role;
create or replace function t.ask(k text, tool text, a jsonb, who text default 'annw') returns void language plpgsql as $$ begin perform t.put(k, t.call(t.g(who), tool, a)::text); end $$;
create or replace function t.same(x text, y text) returns boolean language sql as $$ select t.g(x)::jsonb ->> 'waiting' = t.g(y)::jsonb ->> 'waiting' $$;
select t.ask('d1', 'create_lead', '{"name":"Twice","email":"twice@a.invalid"}');
select t.ask('d2', 'create_lead', '{"email":"twice@a.invalid","name":"Twice","phone":null}');
select t.ok(t.same('d1', 'd2') and (t.g('d2')::jsonb ->> 'again')::boolean and not t.g('d1')::jsonb ? 'again', 'asking again gives the same request, and says so: ' || t.g('d2'));
select t.ok((select count(*) from mcp.requests where args ->> 'name' = 'Twice') = 1, 'and it waits only once');
select t.ask('d3', 'create_lead', '{"name":"Twice","email":"other@a.invalid"}');
select t.ok(not t.same('d1', 'd3') and t.g('d3')::jsonb ? 'waiting', 'a different change waits by itself');
select t.ask('d4', 'create_contact', '{"name":"Twice","email":"twice@a.invalid"}');
select t.ok(not t.same('d1', 'd4') and t.g('d4')::jsonb ? 'waiting', 'so does another kind of change with the same details');
update mcp.settings set who = 'everyone' where tenant_id = t.g('A')::uuid;
set role authenticated; select t.who('a0000000-0000-4000-8000-000000000002'); select t.put('adam2', public.mcp_key_create(t.g('A')::uuid, 'Adam', 'write', 30) ->> 'key'); reset role;
select t.ask('d5', 'create_lead', '{"name":"Twice","email":"twice@a.invalid"}', 'adam2');
select t.ok(not t.same('d1', 'd5') and t.g('d5')::jsonb ->> 'waiting' is not null, 'another person never gets this person''s request: ' || coalesce(t.g('d5'), 'no answer'));
update mcp.requests set created_at = now() - interval '61 minutes' where id = (t.g('d1')::jsonb ->> 'waiting')::uuid;
select t.ask('d6', 'create_lead', '{"name":"Twice","email":"twice@a.invalid"}');
select t.ok(not t.same('d1', 'd6') and t.g('d6')::jsonb ? 'waiting', 'after an hour it is a new request');
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_decide(t.g('A')::uuid, (t.g('d6')::jsonb ->> 'waiting')::uuid, false); reset role;
select t.ask('d7', 'create_lead', '{"name":"Twice","email":"twice@a.invalid"}');
select t.ok(not t.same('d6', 'd7') and t.g('d7')::jsonb ? 'waiting', 'a rejected change can be asked for again');
-- Approved before the retry arrives
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_decide(t.g('A')::uuid, (t.g('d7')::jsonb ->> 'waiting')::uuid, true); reset role;
select t.ask('d8', 'create_lead', '{"name":"Twice","email":"twice@a.invalid"}');
select t.ok(t.g('d8')::jsonb #>> '{result,message}' ~ 'not saved again' and not t.g('d8')::jsonb ? 'waiting' and (select count(*) from crm.leads where name = 'Twice') = 1, 'a retry after approval does not wait again: ' || t.g('d8'));
-- Working, then new, then working again: the last one must be a new request, or approving them in order ends on "new"
select t.put('two', (select id::text from crm.leads where name = 'Lead Two'));
select t.ask('u1', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'working'));
select t.ask('u2', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'working'));
select t.ok(t.same('u1', 'u2'), 'the same update waits once');
select t.ask('u3', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'new'));
select t.ask('u4', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'working'));
select t.ok(not t.same('u1', 'u4') and t.g('u4')::jsonb ? 'waiting', 'changing something back again is a new request');
-- Straight away
set role authenticated; select t.who(t.g('ann')::uuid); select public.mcp_settings_save(t.g('A')::uuid, '{"write_mode":"direct"}'); reset role;
select t.ask('s1', 'create_lead', '{"name":"Saved Twice","email":"s@a.invalid"}');
select t.ask('s2', 'create_lead', '{"name":"Saved Twice","email":"s@a.invalid"}');
select t.ok((select count(*) from crm.leads where name = 'Saved Twice') = 1 and t.g('s1')::jsonb #>> '{result,record,id}' = t.g('s2')::jsonb #>> '{result,record,id}', 'a retry does not save a second lead');
select t.ok(t.g('s2')::jsonb #>> '{result,message}' ~ 'not saved again' and not (t.g('s1')::jsonb -> 'result') ? 'message', 'and says so: ' || t.g('s2'));
select t.ok((select count(*) from mcp.requests where args ->> 'name' = 'Saved Twice') = 1, 'and is written down once');
update mcp.requests set decided_at = now() - interval '6 minutes' where args ->> 'name' = 'Saved Twice';
select t.ask('s3', 'create_lead', '{"name":"Saved Twice","email":"s@a.invalid"}');
select t.ok((select count(*) from crm.leads where name = 'Saved Twice') = 2, 'after five minutes it is a new change');
select t.ask('g1', 'create_lead', '{"name":"Gone","email":"g@a.invalid"}');
update crm.leads set job_title = 'Edited since' where name = 'Gone'; select t.ask('g2', 'create_lead', '{"name":"Gone","email":"g@a.invalid"}');
select t.ok(t.g('g2')::jsonb #>> '{result,record,job_title}' = 'Edited since', 'a retry shows the record as it is now');
delete from crm.leads where name = 'Gone'; select t.ask('g3', 'create_lead', '{"name":"Gone","email":"g@a.invalid"}');
select t.ok((select count(*) from crm.leads where name = 'Gone') = 1 and not t.g('g3')::jsonb ? 'again', 'a record deleted since can be added again: ' || t.g('g3'));
-- Every other kind that adds something: a retry returns the same thing and adds nothing
do $$ declare r record; x jsonb; y jsonb; before text; con uuid := (select id from crm.contacts where name = 'Con Tact'); proj uuid := (select id from projects.projects where name = 'Proj');
  task uuid := (select id from projects.tasks where title = 'Do it'); tick uuid := (select id from chat.tickets where subject = 'Broken'); begin
  for r in select * from (values ('create_contact', '{"name":"Again"}'::jsonb), ('create_deal', '{"title":"Again","value":5}'), ('log_activity', '{"kind":"task","subject":"Again"}'),
      ('create_quote', jsonb_build_object('contact_id', con, 'lines', '[{"description":"Again","quantity":1,"unit_price":5}]'::jsonb)), ('create_project', '{"name":"Again"}'),
      ('create_task', jsonb_build_object('project_id', proj, 'title', 'Again')), ('comment_on_task', jsonb_build_object('task_id', task, 'body', 'Again')),
      ('create_ticket', '{"subject":"Again"}'), ('add_ticket_note', jsonb_build_object('ticket_id', tick, 'body', 'Again'))) v(tool, a) loop
    x := t.call(t.g('annw'), r.tool, r.a); before := t.rows(); y := t.call(t.g('annw'), r.tool, r.a);
    perform t.ok(x #>> '{result,saved}' = 'true' and (y ->> 'again')::boolean and x #> '{result,record,id}' is not distinct from y #> '{result,record,id}' and x #> '{result,comment}' is not distinct from y #> '{result,comment}' and x #> '{result,note}' is not distinct from y #> '{result,note}' and t.rows() = before, r.tool || ' is not repeated: ' || left(y::text, 200));
  end loop;
end $$;
-- A comment or a private note deleted since can be added again, and one on a deleted task is refused
do $$ declare task uuid := (select id from projects.tasks where title = 'Do it'); tick uuid := (select id from chat.tickets where subject = 'Broken'); x jsonb; begin
  delete from projects.task_comments where body = 'Again'; x := t.call(t.g('annw'), 'comment_on_task', jsonb_build_object('task_id', task, 'body', 'Again'));
  perform t.ok(not x ? 'again' and (select count(*) from projects.task_comments where body = 'Again') = 1, 'a comment deleted since can be added again: ' || x::text);
  delete from chat.ticket_notes where body = 'Again'; x := t.call(t.g('annw'), 'add_ticket_note', jsonb_build_object('ticket_id', tick, 'body', 'Again'));
  perform t.ok(not x ? 'again' and (select count(*) from chat.ticket_notes where body = 'Again') = 1, 'so can a private note: ' || x::text);
  select id into task from projects.tasks where title = 'Again';
  perform t.call(t.g('annw'), 'comment_on_task', jsonb_build_object('task_id', task, 'body', 'Going')); delete from projects.tasks where id = task;
  x := t.call(t.g('annw'), 'comment_on_task', jsonb_build_object('task_id', task, 'body', 'Going'));
  perform t.ok(x ->> 'error' ~ 'Not found', 'a comment on a task deleted since is refused: ' || x::text);
end $$;
-- Still there, but this person can no longer open it (their role shows only their own records): not added again, and nothing about it is shown
select t.ask('h1', 'create_lead', '{"name":"Moved","email":"m@a.invalid"}');
create policy t_hide on crm.leads as restrictive for select to authenticated using (name <> 'Moved');
select t.ask('h2', 'create_lead', '{"name":"Moved","email":"m@a.invalid"}');
drop policy t_hide on crm.leads;
select t.ok((select count(*) from crm.leads where name = 'Moved') = 1 and t.g('h2')::jsonb #>> '{result,message}' ~ 'not saved again' and not (t.g('h2')::jsonb -> 'result') ? 'record', 'a record this person can no longer open is not added again: ' || t.g('h2'));
select t.ask('b1', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'working'));
update crm.leads set status = 'new' where id = t.g('two')::uuid;
select t.ask('b2', 'update_lead', jsonb_build_object('lead_id', t.g('two'), 'status', 'working'));
select t.ok((select status from crm.leads where id = t.g('two')::uuid) = 'working', 'an update is always done, even if a person changed it back in between');
delete from mcp.requests where status = 'pending';

select case when ok then 'ok      ' else 'FAILED: ' end || name from t.results order by n;
select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from t.results;
