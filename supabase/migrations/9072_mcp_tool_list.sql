-- 9072: ErpJoy MCP server, part 3: the list of tools, with what each takes. Needs 9071. Safe to run again.
-- To add a tool: add a branch in mcp.run_tool and a row here. gate is the Access permission checked first.
-- NOT APPLIED. Undo: supabase/rollback/9070_mcp_server_down.sql

create function mcp.f(p_note text, p_max int default 300) returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', 'string', 'maxLength', p_max, 'description', p_note) $$;
create function mcp.f_id(p_note text) returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', 'string', 'format', 'uuid', 'description', p_note) $$;
create function mcp.f_day(p_note text) returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', 'string', 'format', 'date', 'description', p_note) $$;
create function mcp.f_num(p_note text, p_min numeric, p_max numeric, p_type text default 'number') returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', p_type, 'minimum', p_min, 'maximum', p_max, 'description', p_note) $$;
create function mcp.f_one(p_note text, variadic p_values text[]) returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', 'string', 'enum', to_jsonb(p_values), 'description', p_note) $$;
create function mcp.takes(p_required text[], p_fields jsonb) returns jsonb language sql immutable set search_path = '' as $$ select jsonb_build_object('type', 'object', 'properties', p_fields, 'required', to_jsonb(p_required), 'additionalProperties', false) $$;

insert into mcp.tools (position, name, title, area, kind, gate, description, input) values
(10, 'company_overview', 'Company overview', 'General', 'read', null,
 'The company at a glance today: open leads and deals, unpaid and overdue invoices and bills per currency, open tickets, your own tasks and low stock. Start here for a daily briefing. no_access_to lists areas this person cannot see.', mcp.takes('{}', '{}')),
(20, 'search', 'Search everything', 'General', 'read', null,
 'Finds records by name, email, phone or number across customers, companies, contacts, leads, deals, quotes, invoices, bills, suppliers, stock items, projects, tasks, tickets and contracts. Up to 5 of each kind.',
 mcp.takes('{query}', jsonb_build_object('query', mcp.f('What to look for', 100)))),
(30, 'list_records', 'List records', 'General', 'read', null,
 'Lists one kind of record, newest first, with filters. status takes the record''s own status, and also: leads, deals, tickets, tasks, activities: open, overdue (not leads). invoices, bills: unpaid, overdue. items: low. bookings: upcoming. customers, vendors, employees: active.',
 mcp.takes('{type}', jsonb_build_object(
   'type', mcp.f_one('What to list', 'leads', 'contacts', 'companies', 'deals', 'activities', 'quotes', 'customers', 'vendors', 'invoices', 'bills', 'items', 'projects', 'tasks', 'tickets', 'employees', 'bookings', 'contracts'),
   'query', mcp.f('Only records matching this text', 100), 'status', mcp.f('Only records with this status', 30),
   'mine', jsonb_build_object('type', 'boolean', 'description', 'Only records owned by or assigned to the person connected'),
   'limit', mcp.f_num('How many, 20 if left out', 1, 50, 'integer'), 'offset', mcp.f_num('Skip this many; use next_offset from the last page', 0, 100000, 'integer')))),
(40, 'get_record', 'Open a record', 'General', 'read', null,
 'One record in full by id, with its details: invoice and quote lines and payments, notes and activities on leads, contacts and deals, task comments and checklist, ticket messages, stock by location, project stages.',
 mcp.takes('{type,id}', jsonb_build_object(
   'type', mcp.f_one('What kind of record', 'leads', 'contacts', 'companies', 'deals', 'activities', 'quotes', 'customers', 'vendors', 'invoices', 'bills', 'items', 'projects', 'tasks', 'tickets', 'employees', 'bookings', 'contracts'),
   'id', mcp.f_id('The record''s id, from search or list_records')))),
(50, 'list_choices', 'List choices', 'General', 'read', null,
 'The ids other tools need: team (people, for owners and assignees), deal_stages, task_stages (needs project_id) or tax_rates.',
 mcp.takes('{kind}', jsonb_build_object('kind', mcp.f_one('Which list', 'team', 'deal_stages', 'task_stages', 'tax_rates'), 'project_id', mcp.f_id('For task_stages')))),
(60, 'customer_statement', 'Customer statement', 'Money', 'read', 'accounting.view',
 'What a customer owes now and what is overdue, per currency, with their invoices, payments and credit notes. Covers the last year unless from is given.',
 mcp.takes('{customer_id}', jsonb_build_object('customer_id', mcp.f_id('The customer'), 'from', mcp.f_day('First day, like 2026-01-01')))),
(70, 'check_request', 'Check a waiting change', 'General', 'read', null,
 'Says whether a change that was waiting for approval has been approved, rejected or failed, with the result.',
 mcp.takes('{request_id}', jsonb_build_object('request_id', mcp.f_id('The request_id you were given')))),

(100, 'create_lead', 'Add a lead', 'Sales', 'write', 'crm.create', 'Adds a sales lead. Needs an email or a phone number. Search first so you do not add someone twice.',
 mcp.takes('{name}', jsonb_build_object('name', mcp.f('Full name', 200), 'email', mcp.f('Email', 254), 'phone', mcp.f('Phone', 40), 'company_name', mcp.f('Their company', 200), 'job_title', mcp.f('Job title', 200), 'source', mcp.f('Where they came from', 100), 'notes', mcp.f('Notes', 4000)))),
(110, 'update_lead', 'Change a lead', 'Sales', 'write', 'crm.edit', 'Changes a lead. Only the fields you send change. notes replaces the existing notes; use log_activity to add one.',
 mcp.takes('{lead_id}', jsonb_build_object('lead_id', mcp.f_id('The lead'), 'name', mcp.f('Full name', 200), 'email', mcp.f('Email', 254), 'phone', mcp.f('Phone', 40), 'company_name', mcp.f('Their company', 200), 'job_title', mcp.f('Job title', 200),
   'status', mcp.f_one('New status', 'new', 'working', 'disqualified'), 'disqualified_reason', mcp.f('Why, when disqualified'), 'owner_id', mcp.f_id('user_id of the new owner, from list_choices team'), 'notes', mcp.f('Notes', 4000)))),
(120, 'create_contact', 'Add a contact', 'Sales', 'write', 'crm.create', 'Adds a contact. Search first so you do not add someone twice.',
 mcp.takes('{name}', jsonb_build_object('name', mcp.f('Full name', 200), 'email', mcp.f('Email', 254), 'phone', mcp.f('Phone', 40), 'job_title', mcp.f('Job title', 200), 'company_id', mcp.f_id('Their company in the CRM'), 'notes', mcp.f('Notes', 4000)))),
(130, 'update_contact', 'Change a contact', 'Sales', 'write', 'crm.edit', 'Changes a contact. Only the fields you send change. notes replaces the existing notes; use log_activity to add one.',
 mcp.takes('{contact_id}', jsonb_build_object('contact_id', mcp.f_id('The contact'), 'name', mcp.f('Full name', 200), 'email', mcp.f('Email', 254), 'phone', mcp.f('Phone', 40), 'job_title', mcp.f('Job title', 200), 'company_id', mcp.f_id('Their company in the CRM'), 'notes', mcp.f('Notes', 4000)))),
(140, 'create_deal', 'Add a deal', 'Sales', 'write', 'crm.create', 'Adds a deal to the pipeline, in the first stage unless stage_id is given.',
 mcp.takes('{title}', jsonb_build_object('title', mcp.f('What the deal is', 200), 'value', mcp.f_num('Worth, in the company currency', 0, 1000000000), 'contact_id', mcp.f_id('Contact'), 'company_id', mcp.f_id('Company'), 'stage_id', mcp.f_id('Stage, from list_choices deal_stages'), 'expected_close', mcp.f_day('Expected close date')))),
(150, 'update_deal', 'Change a deal', 'Sales', 'write', 'crm.edit', 'Changes a deal or moves it to another stage. Moving it to a won or lost stage closes it and starts any automation the company has set up for that.',
 mcp.takes('{deal_id}', jsonb_build_object('deal_id', mcp.f_id('The deal'), 'title', mcp.f('Title', 200), 'value', mcp.f_num('Worth, in the company currency', 0, 1000000000), 'stage_id', mcp.f_id('New stage, from list_choices deal_stages'), 'expected_close', mcp.f_day('Expected close date'), 'lost_reason', mcp.f('Why it was lost'), 'owner_id', mcp.f_id('user_id of the new owner')))),
(160, 'log_activity', 'Add a note, call or follow-up', 'Sales', 'write', 'crm.create', 'Adds a note, a call, email or meeting record, or a follow-up task with a due date to a lead, contact, company or deal. This only records it: nobody is called or emailed.',
 mcp.takes('{kind,subject}', jsonb_build_object('kind', mcp.f_one('What it is', 'note', 'call', 'email', 'meeting', 'task'), 'subject', mcp.f('Short title', 200), 'body', mcp.f('Details', 4000), 'due_on', mcp.f_day('When to do it, for a task'), 'lead_id', mcp.f_id('Lead'), 'contact_id', mcp.f_id('Contact'), 'company_id', mcp.f_id('Company'), 'deal_id', mcp.f_id('Deal')))),
(170, 'complete_activity', 'Finish a follow-up', 'Sales', 'write', 'crm.edit', 'Marks a sales follow-up as done.', mcp.takes('{activity_id}', jsonb_build_object('activity_id', mcp.f_id('The activity')))),
(180, 'create_quote', 'Draft a quote', 'Sales', 'write', 'crm.create', 'Makes a draft quote for a contact, company or deal. It is not sent: a person checks and sends it in ErpJoy. Never guess a price; use the item''s own price or ask.',
 mcp.takes('{lines}', jsonb_build_object('deal_id', mcp.f_id('Deal'), 'contact_id', mcp.f_id('Contact'), 'company_id', mcp.f_id('Company'), 'valid_until', mcp.f_day('Valid until, 30 days if left out'), 'notes', mcp.f('Note to the customer', 2000),
   'lines', jsonb_build_object('type', 'array', 'maxItems', 50, 'description', 'What is quoted', 'items', jsonb_build_object('type', 'object', 'required', '["description","quantity","unit_price"]'::jsonb, 'properties', jsonb_build_object('description', mcp.f('What it is'), 'quantity', mcp.f_num('How many', 0, 1000000), 'unit_price', mcp.f_num('Price for one, before tax', 0, 1000000000), 'discount', mcp.f_num('Discount in %', 0, 100), 'item_id', mcp.f_id('Stock item'), 'tax_rate_id', mcp.f_id('Tax rate, from list_choices tax_rates'))))))),

(200, 'create_project', 'Start a project', 'Projects', 'write', 'projects.create', 'Makes a new project, managed by the person connected.',
 mcp.takes('{name}', jsonb_build_object('name', mcp.f('Project name', 200), 'description', mcp.f('What it is about', 5000), 'customer_id', mcp.f_id('Customer'), 'deal_id', mcp.f_id('Deal it came from'), 'start_date', mcp.f_day('Start'), 'end_date', mcp.f_day('End')))),
(210, 'create_task', 'Add a task', 'Projects', 'write', 'projects.create', 'Adds a task to a project. People it is assigned to are told in ErpJoy.',
 mcp.takes('{project_id,title}', jsonb_build_object('project_id', mcp.f_id('The project'), 'title', mcp.f('What to do', 300), 'description', mcp.f('Details', 10000), 'stage_id', mcp.f_id('Stage, from list_choices task_stages'), 'priority', mcp.f_one('Priority', 'low', 'normal', 'high', 'urgent'), 'start_date', mcp.f_day('Start'), 'due_date', mcp.f_day('Due'),
   'assignees', '{"type":"array","maxItems":20,"items":{"type":"string"},"description":"user_ids from list_choices team"}'::jsonb, 'tags', '{"type":"array","maxItems":10,"items":{"type":"string"},"description":"Tags"}'::jsonb, 'checklist', '{"type":"array","maxItems":50,"items":{"type":"string"},"description":"Checklist steps"}'::jsonb, 'estimated_hours', mcp.f_num('Estimated hours', 0, 100000)))),
(220, 'update_task', 'Change a task', 'Projects', 'write', 'projects.edit', 'Changes a task or moves it to another stage. Only the fields you send change. assignees and tags replace the whole list.',
 mcp.takes('{task_id}', jsonb_build_object('task_id', mcp.f_id('The task'), 'title', mcp.f('What to do', 300), 'description', mcp.f('Details', 10000), 'stage_id', mcp.f_id('New stage, from list_choices task_stages'), 'priority', mcp.f_one('Priority', 'low', 'normal', 'high', 'urgent'), 'start_date', mcp.f_day('Start'), 'due_date', mcp.f_day('Due'),
   'assignees', '{"type":"array","maxItems":20,"items":{"type":"string"},"description":"user_ids from list_choices team"}'::jsonb, 'tags', '{"type":"array","maxItems":10,"items":{"type":"string"},"description":"Tags"}'::jsonb, 'estimated_hours', mcp.f_num('Estimated hours', 0, 100000)))),
(230, 'comment_on_task', 'Comment on a task', 'Projects', 'write', 'projects.create', 'Adds a comment to a task, seen by the team.', mcp.takes('{task_id,body}', jsonb_build_object('task_id', mcp.f_id('The task'), 'body', mcp.f('The comment', 5000)))),

(300, 'create_ticket', 'Open a support ticket', 'Support', 'write', 'chat.create', 'Opens a support ticket. The company''s own support rules run as usual, which can include telling the customer.',
 mcp.takes('{subject}', jsonb_build_object('subject', mcp.f('Short summary', 200), 'description', mcp.f('What happened', 4000), 'priority', mcp.f_one('Priority', 'low', 'normal', 'high', 'urgent'), 'customer_name', mcp.f('Customer name', 100), 'customer_email', mcp.f('Customer email', 254), 'contact_id', mcp.f_id('Contact in the CRM'), 'assigned_to', mcp.f_id('user_id, from list_choices team')))),
(310, 'update_ticket', 'Change a ticket', 'Support', 'write', 'chat.edit', 'Changes a ticket''s subject, priority, person or status. The company''s own support rules run as usual, which can include telling the customer.',
 mcp.takes('{ticket_id}', jsonb_build_object('ticket_id', mcp.f_id('The ticket'), 'subject', mcp.f('Short summary', 200), 'priority', mcp.f_one('Priority', 'low', 'normal', 'high', 'urgent'), 'assigned_to', mcp.f_id('user_id, from list_choices team'), 'status', mcp.f_one('New status', 'new', 'in_progress', 'waiting', 'solved')))),
(320, 'add_ticket_note', 'Add a private note to a ticket', 'Support', 'write', 'chat.create', 'Adds an internal note to a ticket. The customer does not see it. There is no tool to reply to the customer: draft the reply in the note and a person sends it.',
 mcp.takes('{ticket_id,body}', jsonb_build_object('ticket_id', mcp.f_id('The ticket'), 'body', mcp.f('The note', 8000))))
on conflict (name) do update set position = excluded.position, title = excluded.title, area = excluded.area, kind = excluded.kind, gate = excluded.gate, description = excluded.description, input = excluded.input;

drop function mcp.f(text, int), mcp.f_id(text), mcp.f_day(text), mcp.f_num(text, numeric, numeric, text), mcp.f_one(text, text[]), mcp.takes(text[], jsonb);
