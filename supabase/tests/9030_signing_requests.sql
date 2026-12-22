-- Behaviour test for 9030. Run on a local copy only; everything is rolled back.
\set ON_ERROR_STOP on
begin;
set local client_min_messages = warning;
create function pg_temp.ok(p boolean, what text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', what; end if; raise info 'ok  %', what; end $$;
create function pg_temp.fails(q text, pattern text, what text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm ~* pattern then raise info 'ok  %', what; return; end if;
    raise exception 'FAILED: % (got: %)', what, sqlerrm;
  end;
  raise exception 'FAILED: % (nothing was refused)', what;
end $$;
create function pg_temp.act(u uuid) returns void language sql as $$ select set_config('request.jwt.claims', case when u is null then '' else json_build_object('sub', u, 'role', 'authenticated')::text end, true), set_config('request.jwt.claim.sub', coalesce(u::text, ''), true) $$;
create function pg_temp.mails(p text) returns bigint language sql as $$ select count(*) from net.sent where body->>'subject' like p $$;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@a.test'), ('00000000-0000-0000-0000-0000000000a2', 'viewer@a.test'), ('00000000-0000-0000-0000-0000000000b1', 'owner@b.test');
insert into public.tenants (id, name) values ('00000000-0000-0000-0000-00000000000a', 'Shine Co'), ('00000000-0000-0000-0000-00000000000b', 'Other Co');
insert into public.tenant_members (tenant_id, user_id, role) values
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a1', 'owner'),
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000a2', 'viewer'),
  ('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'owner');
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
\set owner '''00000000-0000-0000-0000-0000000000a1'''
set local session_replication_role = replica;
insert into docs.workspaces (id, tenant_id, name, kind, position) values ('00000000-0000-0000-0000-0000000000c1', :A, 'General', 'general', 0);
insert into docs.documents (id, tenant_id, workspace_id, name, mime_type, size_bytes, storage_path, sha256, source) values
  ('00000000-0000-0000-0000-0000000000d1', :A, '00000000-0000-0000-0000-0000000000c1', 'Deal.pdf', 'application/pdf', 10, '00000000-0000-0000-0000-00000000000a/x.pdf', repeat('a', 64), 'upload');
insert into crm.quotes (id, tenant_id, quote_number, status, issue_date, valid_until, line_items, subtotal, tax_amount, total) values
  ('00000000-0000-0000-0000-0000000000e1', :A, 'Q-1', 'sent', current_date, current_date + 9, '[{"description":"Clean","quantity":1,"unit_price":100}]', 100, 5, 105),
  ('00000000-0000-0000-0000-0000000000e2', :A, 'Q-2', 'draft', current_date, current_date + 9, '[]', 0, 0, 0);
set local session_replication_role = origin;

create temp table t (k text primary key, v text);
create function pg_temp.req(extra jsonb) returns jsonb language sql as $$
  select jsonb_build_object('document_id', '00000000-0000-0000-0000-0000000000d1', 'title', 'Deal', 'sequential', true,
    'signers', '[{"name":"Ann","email":"ann@x.test"},{"name":"Bob","email":"bob@x.test"}]'::jsonb,
    'copies', '[{"name":"Cy","email":"cy@x.test"}]'::jsonb,
    'fields', '[{"signer":1,"kind":"signature","page":1,"x":0.1,"y":0.1,"w":0.2,"h":0.05},{"signer":2,"kind":"initials","page":1,"x":0.5,"y":0.1,"w":0.1,"h":0.05}]'::jsonb) || extra $$;
create function pg_temp.sign(p_request uuid, p_pos int) returns void language plpgsql as $$
declare s docs.sign_signers; begin
  select * into s from docs.sign_signers where request_id = p_request and position = p_pos;
  perform docs.sign_submit(s.token, (select jsonb_object_agg(id, s.name) from docs.sign_fields where signer_id = s.id), 'typed', '1.2.3.4', 'test');
end $$;

insert into sysadmin.tenant_plans (tenant_id, plan, reason) values (:A, 'paid', 'Test') on conflict (tenant_id) do update set plan = 'paid';
select pg_temp.act(:owner);
-- Settings
select pg_temp.ok((docs.sign_settings_get(:A)->>'remind_days')::int = 3, 'settings start with sensible defaults');
select pg_temp.fails($$select docs.sign_settings_save('00000000-0000-0000-0000-00000000000a', '{"image_types":["exe"]}')$$, 'PNG', 'file types that are not pictures are refused');
select pg_temp.fails($$select docs.sign_settings_save('00000000-0000-0000-0000-00000000000a', '{"remind_days":99}')$$, 'Reminders', 'an impossible reminder gap is refused');
select pg_temp.fails($$select docs.sign_settings_get('00000000-0000-0000-0000-00000000000b')$$, 'Not found', 'another company''s settings are out of reach');
select pg_temp.act('00000000-0000-0000-0000-0000000000a2');
select pg_temp.fails($$select docs.sign_settings_save('00000000-0000-0000-0000-00000000000a', '{}')$$, 'owners and admins', 'a viewer cannot change settings');
select pg_temp.act(:owner);

select docs.sign_settings_save(:A, '{"wording":{"reminder_subject":"Nudge for {name}","reminder_body":"Hi {name}, about {title}","junk":"x"}}');
select pg_temp.ok(docs.sign_words(:A, 'reminder_subject', '{"name":"{link}","link":"L"}') = 'Nudge for {link}', 'a name cannot smuggle in a placeholder');
select pg_temp.ok(docs.sign_words(:A, 'reminder_body', '{"name":"Ann","title":"100%","link":"L"}') = E'Hi Ann, about 100%\n\nL', 'the link is added when the wording leaves it out');
select pg_temp.ok(not (docs.sign_settings_get(:A)->'wording' ? 'junk'), 'unknown wording is dropped');
update sysadmin.tenant_plans set plan = 'free' where tenant_id = :A;
select pg_temp.ok(docs.sign_words(:A, 'reminder_subject', '{"name":"Ann","title":"Deal","company":"Co"}') not like 'Nudge%' and docs.sign_mail_limit(:A) = 20, 'a free company sends few emails, in the standard wording');
update sysadmin.tenant_plans set plan = 'paid' where tenant_id = :A;
select pg_temp.ok(docs.sign_mail_limit(:A) = 500, 'a paying company sends more');
-- A quote, start to finish
insert into t select 'print', docs.sign_record_get(:A, 'quote', '00000000-0000-0000-0000-0000000000e1')->>'print';
select pg_temp.ok(jsonb_array_length(docs.sign_sources(:A, 'quote', '')) = 1, 'only sent quotes can be chosen');
select pg_temp.fails($$select docs.sign_start('00000000-0000-0000-0000-00000000000a', pg_temp.req('{"record_type":"quote","record_id":"00000000-0000-0000-0000-0000000000e1","record_print":"old"}'))$$, 'changed', 'a stale copy of the quote is refused');
select pg_temp.fails($$select docs.sign_start('00000000-0000-0000-0000-00000000000a', pg_temp.req(jsonb_build_object('record_type','quote','record_id','00000000-0000-0000-0000-0000000000e2','record_print', docs.sign_record_print('00000000-0000-0000-0000-00000000000a','quote','00000000-0000-0000-0000-0000000000e2'))))$$, 'Mark the quote as sent', 'a draft quote cannot go out');
insert into t select 'r1', docs.sign_start(:A, pg_temp.req(jsonb_build_object('record_type', 'quote', 'record_id', '00000000-0000-0000-0000-0000000000e1', 'record_print', (select v from t where k = 'print'), 'remind_days', 2)));
select pg_temp.fails($$select docs.sign_start('00000000-0000-0000-0000-00000000000a', pg_temp.req(jsonb_build_object('record_type','quote','record_id','00000000-0000-0000-0000-0000000000e1','record_print',(select v from t where k='print'))))$$, 'already has an open', 'one open request for each quote');
select docs.sign_send(:A, (select v::uuid from t where k = 'r1')); set constraints all immediate; set constraints all deferred;
select pg_temp.ok(pg_temp.mails('Please sign%') = 1, 'only the first person is emailed when signing in order');
select pg_temp.fails($$select docs.sign_save('00000000-0000-0000-0000-00000000000a', (select v::uuid from t where k='r1'), pg_temp.req('{}'))$$, 'has been sent', 'a sent request cannot change');
select pg_temp.fails($$select pg_temp.sign((select v::uuid from t where k='r1'), 2)$$, 'turn', 'the second person cannot jump the queue');
select pg_temp.sign((select v::uuid from t where k = 'r1'), 1); set constraints all immediate; set constraints all deferred;
select pg_temp.ok(pg_temp.mails('Please sign%') = 2, 'the next person is emailed when it is their turn');
select pg_temp.ok((select status from crm.quotes where quote_number = 'Q-1') = 'sent', 'the quote waits for everyone');
select pg_temp.sign((select v::uuid from t where k = 'r1'), 2);
select pg_temp.ok((select status from crm.quotes where quote_number = 'Q-1') = 'accepted', 'the quote is accepted once everyone signs');
select pg_temp.ok((select count(*) from crm.quote_signatures where signer_name = 'Ann') = 1, 'the signature is kept with the quote');
select pg_temp.ok(docs.sign_download_info((select token from docs.sign_copies limit 1)) is null, 'no download before the signed copy exists');
select docs.sign_finalized((select v::uuid from t where k = 'r1'), '00000000-0000-0000-0000-00000000000a/signed/1.pdf', repeat('b', 64), 99);
select pg_temp.ok(pg_temp.mails('Signed copy%') = 3, 'both signers and the copy person get the signed copy once');
select pg_temp.ok(docs.sign_download_info((select token from docs.sign_copies limit 1))->>'sha256' = repeat('b', 64), 'the copy link opens the signed file');
select docs.sign_download_log((select token from docs.sign_copies limit 1), false, '9.9.9.9', 'x');
select pg_temp.ok(exists (select 1 from docs.sign_events where event = 'blocked'), 'a refused download is recorded');
select pg_temp.ok(docs.sign_download_info(repeat('0', 64)) is null, 'an invented link opens nothing');

-- A quote that changed after sending is not accepted, and the signatures stay
update crm.quotes set status = 'sent', accepted_at = null, invoice_id = null where quote_number = 'Q-1';
insert into t select 'r2', docs.sign_start(:A, pg_temp.req(jsonb_build_object('record_type', 'quote', 'record_id', '00000000-0000-0000-0000-0000000000e1', 'sequential', false, 'record_print', docs.sign_record_print(:A, 'quote', '00000000-0000-0000-0000-0000000000e1'))));
select docs.sign_send(:A, (select v::uuid from t where k = 'r2'));
update crm.quotes set total = 1 where quote_number = 'Q-1';
select pg_temp.sign((select v::uuid from t where k = 'r2'), 1); select pg_temp.sign((select v::uuid from t where k = 'r2'), 2);
select pg_temp.ok((select status from docs.sign_requests where id = (select v::uuid from t where k = 'r2')) = 'completed', 'signatures are kept when the quote cannot be updated');
select pg_temp.ok((select status from crm.quotes where quote_number = 'Q-1') = 'sent', 'a quote changed after sending is not accepted');
select pg_temp.ok(exists (select 1 from docs.sign_events where event = 'record_failed'), 'the sender is told why');

-- A contract, and an invoice linked to a company in the CRM
set local session_replication_role = replica;
insert into revenue.contracts (id, tenant_id, number, title, counterparty, body, status, currency) values ('00000000-0000-0000-0000-0000000000f2', :A, 1, 'Yearly cleaning', 'Lena Ortiz', 'We clean, you pay.', 'approved', 'USD');
insert into accounting.customers (id, tenant_id, name) values ('00000000-0000-0000-0000-0000000000f3', :A, 'Lena Ortiz');
insert into crm.companies (id, tenant_id, name, customer_id) values ('00000000-0000-0000-0000-0000000000f4', :A, 'Lena Ortiz', '00000000-0000-0000-0000-0000000000f3');
insert into accounting.invoices (id, tenant_id, customer_id, invoice_number, status, invoice_date, due_date, currency, amount) values ('00000000-0000-0000-0000-0000000000f5', :A, '00000000-0000-0000-0000-0000000000f3', 'INV-T1', 'sent', current_date, current_date, 'USD', 10);
set local session_replication_role = origin;
insert into t select 'c1', docs.sign_start(:A, pg_temp.req(jsonb_build_object('sequential', false, 'record_type', 'contract', 'record_id', '00000000-0000-0000-0000-0000000000f2', 'record_print', docs.sign_record_print(:A, 'contract', '00000000-0000-0000-0000-0000000000f2'))));
select docs.sign_send(:A, (select v::uuid from t where k = 'c1'));
select pg_temp.ok((select status from revenue.contracts where id = '00000000-0000-0000-0000-0000000000f2') = 'out_for_signature', 'the contract shows it is out for signature');
select pg_temp.sign((select v::uuid from t where k = 'c1'), 1); select pg_temp.sign((select v::uuid from t where k = 'c1'), 2);
select pg_temp.ok((select status = 'active' and signed_at is not null from revenue.contracts where id = '00000000-0000-0000-0000-0000000000f2'), 'the contract is signed and active once everyone signs');
insert into t select 'i1', docs.sign_start(:A, pg_temp.req(jsonb_build_object('sequential', false, 'record_type', 'invoice', 'record_id', '00000000-0000-0000-0000-0000000000f5', 'record_print', docs.sign_record_print(:A, 'invoice', '00000000-0000-0000-0000-0000000000f5'))));
select docs.sign_send(:A, (select v::uuid from t where k = 'i1'));
select pg_temp.sign((select v::uuid from t where k = 'i1'), 1); select pg_temp.sign((select v::uuid from t where k = 'i1'), 2);
select pg_temp.ok((select count(*) from crm.activities where subject = 'Invoice INV-T1 signed by Ann, Bob') = 1, 'a signed invoice is noted on the customer');
select pg_temp.ok((select status from accounting.invoices where invoice_number = 'INV-T1') = 'sent', 'and its payment status is left alone');

-- Reminders, end dates, declines
insert into t select 'r3', docs.sign_start(:A, pg_temp.req('{"sequential":false,"expire_days":0,"remind_days":2}'));
select docs.sign_send(:A, (select v::uuid from t where k = 'r3')); set constraints all immediate; set constraints all deferred;
select pg_temp.ok((select expires_at is null from docs.sign_requests where id = (select v::uuid from t where k = 'r3')), 'no end date when set to 0');
select pg_temp.ok((docs.sign_remind(:A, (select v::uuid from t where k = 'r3'), (select id from docs.sign_signers where request_id = (select v::uuid from t where k = 'r3') and position = 1))->>'emailed')::boolean, 'a reminder is really emailed');
select pg_temp.fails($$select docs.sign_remind('00000000-0000-0000-0000-00000000000a', (select v::uuid from t where k='r3'), (select id from docs.sign_signers where request_id=(select v::uuid from t where k='r3') and position=1))$$, 'few minutes ago', 'reminders cannot be fired repeatedly');
update docs.sign_signers set reminded_at = now() - interval '3 days', invited_at = now() - interval '3 days' where request_id = (select v::uuid from t where k = 'r3');
select pg_temp.ok((docs.sign_tick()->>'reminded')::int = case when extract(hour from now() at time zone 'utc') between 7 and 16 then 2 else 0 end, 'automatic reminders go out in the daytime');
select pg_temp.ok((docs.sign_tick()->>'reminded')::int = 0, 'and not twice');
select pg_temp.fails($$select docs.sign_decline((select token from docs.sign_signers where request_id=(select v::uuid from t where k='r3') and position=1), '', '', '')$$, 'why', 'declining needs a reason');
update docs.sign_requests set expires_at = now() - interval '1 hour' where id = (select v::uuid from t where k = 'r3');
select pg_temp.ok((docs.sign_tick()->>'closed')::int = 1, 'a request past its end date is closed');

-- Switches, access, and the emailed code
select docs.sign_settings_save(:A, '{"allow_quote":false}');
select pg_temp.fails($$select docs.sign_start('00000000-0000-0000-0000-00000000000a', pg_temp.req(jsonb_build_object('record_type','quote','record_id','00000000-0000-0000-0000-0000000000e1','record_print',docs.sign_record_print('00000000-0000-0000-0000-00000000000a','quote','00000000-0000-0000-0000-0000000000e1'))))$$, 'switched off', 'a switched-off kind is refused');
select set_config('t.deny', 'crm.view', true);
select pg_temp.fails($$select docs.sign_record_get('00000000-0000-0000-0000-00000000000a', 'quote', '00000000-0000-0000-0000-0000000000e1')$$, 'does not include', 'someone without access to quotes cannot read one here');
select set_config('t.deny', '', true);
insert into t select 'r4', docs.sign_start(:A, pg_temp.req('{"signers":[{"name":"Ann","email":"ann@x.test","verify":true},{"name":"Bob","email":"bob@x.test"}]}'));
select pg_temp.ok(docs.sign_more(:A, (select v::uuid from t where k = 'r4'))->'verify' = '[1]', 'the emailed code is remembered for that signer');
select docs.sign_send(:A, (select v::uuid from t where k = 'r4'));
select pg_temp.fails($$select pg_temp.sign((select v::uuid from t where k='r4'), 1)$$, 'emailed code', 'signing without the code is refused');
select pg_temp.fails($$select docs.sign_record_signature('00000000-0000-0000-0000-00000000000a', (select v::uuid from t where k='r4'), (select id from docs.sign_signers where request_id=(select v::uuid from t where k='r4') and position=1), 'said yes on the phone', null)$$, 'emailed code', 'staff cannot sign for someone who must confirm a code');
update docs.sign_signers set status = 'signed' where request_id = (select v::uuid from t where k = 'r4') and position = 1;
create temp view r4 as select token from docs.sign_signers where request_id = (select v::uuid from t where k = 'r4') and position = 1;
select pg_temp.ok((docs.sign_verify_state((select token from r4), null)->>'gate')::boolean and (docs.sign_verify_state((select token from r4), null)->>'signed')::boolean, 'the code still guards the link after signing');
update docs.sign_requests set status = 'completed' where id = (select v::uuid from t where k = 'r4');
insert into docs.sign_verifications (signer_id, tenant_id, request_id, method, destination, code_hash, code_salt, code_expires_at)
  select id, tenant_id, request_id, 'email', 'a', docs.sign_sha(repeat('5', 32) || ':123456'), repeat('5', 32), now() + interval '5 minutes' from docs.sign_signers where request_id = (select v::uuid from t where k = 'r4') and position = 1;
insert into t select 'proof', docs.sign_verify_check((select token from r4), '123456', null, null)->>'proof';
select pg_temp.ok((docs.sign_verify_state((select token from r4), null)->>'gate')::boolean and not (docs.sign_verify_state((select token from r4), (select v from t where k = 'proof'))->>'gate')::boolean, 'the signed copy opens with a code, and only with one');
select pg_temp.ok(docs.sign_open((select token from docs.sign_signers where request_id = (select v::uuid from t where k = 'r3') and position = 1), null, null)->>'state' = 'expired', 'a link that ran out says so, and does not blame the company');
-- A signature that staff recorded never accepts a quote
select docs.sign_settings_save(:A, '{"allow_quote":true}');
insert into t select 'r5', docs.sign_start(:A, pg_temp.req(jsonb_build_object('record_type', 'quote', 'record_id', '00000000-0000-0000-0000-0000000000e1', 'sequential', false, 'record_print', docs.sign_record_print(:A, 'quote', '00000000-0000-0000-0000-0000000000e1'))));
select docs.sign_send(:A, (select v::uuid from t where k = 'r5'));
select pg_temp.sign((select v::uuid from t where k = 'r5'), 1);
select docs.sign_record_signature(:A, (select v::uuid from t where k = 'r5'), (select id from docs.sign_signers where request_id = (select v::uuid from t where k = 'r5') and position = 2), 'signed on paper', null);
select pg_temp.ok((select status from docs.sign_requests where id = (select v::uuid from t where k = 'r5')) = 'completed' and (select status from crm.quotes where quote_number = 'Q-1') = 'sent'
  and exists (select 1 from docs.sign_events where request_id = (select v::uuid from t where k = 'r5') and event = 'record_failed'), 'a recorded signature leaves the quote for a person to accept');
-- A new page set for a priced record is private too
set local session_replication_role = replica;
insert into docs.documents (id, tenant_id, workspace_id, name, mime_type, size_bytes, storage_path, sha256, source, created_by) values
  ('00000000-0000-0000-0000-0000000000d2', :A, '00000000-0000-0000-0000-0000000000c1', 'Deal 2.pdf', 'application/pdf', 10, '00000000-0000-0000-0000-00000000000a/y.pdf', repeat('c', 64), 'upload', :owner);
set local session_replication_role = origin;
insert into t select 'r6', docs.sign_start(:A, pg_temp.req(jsonb_build_object('record_type', 'quote', 'record_id', '00000000-0000-0000-0000-0000000000e1', 'record_print', docs.sign_record_print(:A, 'quote', '00000000-0000-0000-0000-0000000000e1'))));
select docs.sign_save(:A, (select v::uuid from t where k = 'r6'), pg_temp.req('{"document_id":"00000000-0000-0000-0000-0000000000d2"}'));
select pg_temp.ok((select roles = '{admin,accountant}' from docs.documents where id = '00000000-0000-0000-0000-0000000000d2'), 'editing a draft does not show its prices to everyone');
select pg_temp.act('00000000-0000-0000-0000-0000000000b1');
select pg_temp.fails($$select docs.sign_final_file('00000000-0000-0000-0000-00000000000a', (select v::uuid from t where k='r1'))$$, 'Not found|not include|Only', 'another company cannot fetch the signed file');
select pg_temp.fails($$select docs.sign_more('00000000-0000-0000-0000-00000000000b', (select v::uuid from t where k='r1'))$$, 'not found', 'nor by naming its own company');

-- Who may call what
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'docs'::regnamespace and p.proname in ('sign_start', 'sign_save', 'sign_tick', 'sign_mail', 'sign_invite', 'sign_download_info', 'sign_final_json', 'sign_apply_record', 'sign_record_signature', 'sign_settings_save')
  and has_function_privilege('anon', p.oid, 'execute')), 'nothing here is open to visitors');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'docs'::regnamespace and p.proname in ('sign_tick', 'sign_mail', 'sign_invite', 'sign_download_info', 'sign_final_json', 'sign_apply_record', 'sign_apply_options', 'sign_tell_owner', 'sign_record_print')
  and has_function_privilege('authenticated', p.oid, 'execute')), 'inner functions are closed to signed-in people');
select pg_temp.ok(not has_table_privilege('authenticated', 'docs.sign_copies', 'select') and not has_table_privilege('authenticated', 'docs.sign_settings', 'update'), 'new tables are closed');
rollback;
