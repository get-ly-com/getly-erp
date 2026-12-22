\set ON_ERROR_STOP 1
create table t_result (name text, ok boolean);
create function ok(n text, v boolean) returns void language sql as $$ insert into t_result values (n, coalesce(v, false)) $$;
create function fails(n text, q text, want text) returns void language plpgsql as $$ declare msg text; begin
  begin execute q; exception when others then msg := sqlerrm; end; perform ok(n, msg like want);
  if msg is null or msg not like want then raise notice '%: got %', n, msg; end if; end $$;
create function who(u text) returns void language sql as $$ select set_config('t.uid', u, false) $$;
\set A '''aaaaaaaa-0000-0000-0000-000000000001'''
\set B '''bbbbbbbb-0000-0000-0000-000000000001'''
insert into tenants values (:A, 'Acme'), (:B, 'Other');
insert into auth.users values ('10000000-0000-0000-0000-000000000001','owner@acme.test','{"full_name":"Olive Owner"}'),('10000000-0000-0000-0000-000000000002','sam@acme.test','{"full_name":"Sam {link}"}'),
 ('10000000-0000-0000-0000-000000000003','view@acme.test','{}'),('20000000-0000-0000-0000-000000000001','x@other.test','{}');
insert into tenant_members values (:A,'10000000-0000-0000-0000-000000000001','owner'),(:A,'10000000-0000-0000-0000-000000000002','accountant'),(:A,'10000000-0000-0000-0000-000000000003','viewer'),(:B,'20000000-0000-0000-0000-000000000001','owner');
insert into chat.tickets (id, tenant_id, number, subject, assigned_to, customer_name, customer_email) values
 ('30000000-0000-0000-0000-000000000001',:A,1,'Login help','10000000-0000-0000-0000-000000000002','Cara','Cara@client.test'),
 ('30000000-0000-0000-0000-000000000002',:A,2,'Not hers',null,'Dan','dan@client.test'),
 ('30000000-0000-0000-0000-000000000003',:A,3,'No email',null,'Eve',null),
 ('30000000-0000-0000-0000-000000000004',:A,4,'Unassigned',null,'Cara','cara@client.test');
insert into marketing.portal_users values ('40000000-0000-0000-0000-000000000001',:A);
insert into t_portal values ('cara','40000000-0000-0000-0000-000000000001',:A,null,'cara@client.test','Cara',false),('prev','40000000-0000-0000-0000-000000000001',:A,null,'cara@client.test','Cara',true);
-- a stand-in for what the browser sends
create function pay(extra jsonb default '{}') returns jsonb language sql as $$ select jsonb_build_object('ciphertext', repeat('c',400),'iv',repeat('i',16),'salt',repeat('s',22),'proof',repeat('p',43),'password_proof',repeat('w',43)) || extra $$;
create function take(t text, p text, w text default null, r text default repeat('r',22)) returns jsonb language sql as $$ select marketing.secure_message_take(t, p, w, r) $$;
create function good() returns text language sql as $$ select repeat('p',43) $$;

select who('10000000-0000-0000-0000-000000000002');
select chat.create_secure_message(:A, pay('{"recipient_email":"Bob@x.test","recipient_name":"Bob","reference":"Hosting","days":"3"}')) as r \gset m_
select ok('makes a 32-character token', (:'m_r'::jsonb->>'token') ~ '^[0-9a-f]{32}$');
select ok('token is not stored', not exists (select 1 from chat.secure_messages where to_jsonb(secure_messages)::text like '%'||(:'m_r'::jsonb->>'token')||'%'));
select ok('normal email holds no link', (select body not like '%http%' and to_addr = 'bob@x.test' and body like '%not in this email%' from t_mail));
select ok('typed names cannot bring in a merge field', (select body like '%Sam {link} sent you%' from t_mail));
select ok('look changes nothing', (select marketing.secure_message_look(:'m_r'::jsonb->>'token')->>'state' = 'active' and views = 0 from chat.secure_messages));
select ok('look never gives the text or the reference', not marketing.secure_message_look(:'m_r'::jsonb->>'token')::text ~ 'cccc|Hosting|bob@');
select take(:'m_r'::jsonb->>'token', repeat('x',43)) from generate_series(1,9);
select ok('without the key: refused, never locks, keeps the message', (take(:'m_r'::jsonb->>'token', repeat('x',43)))->>'state' = 'badkey' and (take(:'m_r'::jsonb->>'token', null))->>'state' = 'badkey'
  and (select tries = 0 and locked_until is null and claimed_at is null and ciphertext is not null from chat.secure_messages));
select ok('right proof gives the text', (take(:'m_r'::jsonb->>'token', good()))->>'ciphertext' = repeat('c',400));
select ok('another browser is refused at once', (take(:'m_r'::jsonb->>'token', good(), null, repeat('z',22)))->>'state' = 'read' and (marketing.secure_message_look(:'m_r'::jsonb->>'token'))->>'state' = 'read');
select ok('same browser can ask again after a dropped answer, counted once', (take(:'m_r'::jsonb->>'token', good()))->>'ok' = 'true' and (select views = 1 from chat.secure_messages));
select marketing.secure_message_done(:'m_r'::jsonb->>'token', repeat('z',22));
select ok('another browser cannot say it arrived', (select ciphertext is not null from chat.secure_messages));
select marketing.secure_message_done(:'m_r'::jsonb->>'token', repeat('r',22));
select ok('read-once text is gone', (select ciphertext is null and iv is null and salt is null and proof_hash is null and claimed_by is null and ended_why = 'read' from chat.secure_messages));
select ok('second read refused', (take(:'m_r'::jsonb->>'token', good()))->>'state' = 'read');
select ok('sender told once', (select count(*) = 1 from t_alert where title like '%was read'));
-- password, and the two-minute window
select chat.create_secure_message(:A, pay('{"has_password":true}')) as r \gset w_
select ok('wrong password counts', (take(:'w_r'::jsonb->>'token', good(), repeat('x',43)))->>'tries_left' = '4' and (take(:'w_r'::jsonb->>'token', good()))->>'tries_left' = '3');
select take(:'w_r'::jsonb->>'token', good(), 'x'), take(:'w_r'::jsonb->>'token', good(), 'x');
select ok('fifth wrong password locks, even for the right one', (take(:'w_r'::jsonb->>'token', good(), 'x'))->>'state' = 'locked' and (take(:'w_r'::jsonb->>'token', good(), repeat('w',43)))->>'state' = 'locked');
update chat.secure_messages set locked_until = now() - interval '1 second' where has_password;
select ok('right password opens', (take(:'w_r'::jsonb->>'token', good(), repeat('w',43)))->>'ok' = 'true');
update chat.secure_messages set claimed_at = now() - interval '3 minutes' where has_password;
select ok('window closes after two minutes', (take(:'w_r'::jsonb->>'token', good(), repeat('w',43)))->>'state' = 'read');
select chat.secure_messages_purge();
select ok('timer removes text nobody confirmed', (select ciphertext is null and ended_why = 'read' from chat.secure_messages where has_password));
delete from chat.secure_messages where has_password;
select fails('password without its proof', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay('{"has_password":true,"password_proof":""}'))$$, 'The message could not be encrypted%');

select chat.create_secure_message(:A, pay('{"burn":false,"days":"never"}')) as r \gset n_
select take(:'n_r'::jsonb->>'token', good());
select ok('read-many can be read again', (take(:'n_r'::jsonb->>'token', good()))->>'ok' = 'true');
select ok('never has no end date', (select expires_at is null and views = 2 from chat.secure_messages where not burn));
update chat.secure_messages set expires_at = now() - interval '1 second' where not burn;
select ok('expired look', (marketing.secure_message_look(:'n_r'::jsonb->>'token'))->>'state' = 'expired');
select chat.secure_messages_purge();
select ok('timer removes expired text', (select ciphertext is null and ended_why = 'expired' from chat.secure_messages where not burn));
select ok('unknown token', (take(repeat('0',32), good()))->>'state' = 'none');
select fails('bad days', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay('{"days":"5"}'))$$, 'Choose how long%');
select fails('plain text is refused', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay('{"ciphertext":"my password is x!"}'))$$, 'The message could not be encrypted%');
select chat.create_secure_message(:A, pay(jsonb_build_object('link_key', repeat('k',43), 'recipient_email', 'late@x.test'))) as r \gset k_
select ok('setting off: sent without the link', (:'k_r'::jsonb->>'link_in_email') = 'false' and (select body not like '%http%' from t_mail where to_addr = 'late@x.test'));
select fails('bad address', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay('{"recipient_email":"a@b.c, d@e.f"}'))$$, 'Enter a valid%');
-- tickets, staff
select chat.create_secure_message(:A, pay('{"ticket":"30000000-0000-0000-0000-000000000001","recipient_email":"evil@x.test"}')) as r \gset t_
select ok('ticket message goes to the ticket customer only', (:'t_r'::jsonb->>'to') = 'Cara' and exists (select 1 from t_mail where to_addr='cara@client.test') and not exists (select 1 from t_mail where to_addr='evil@x.test'));
select ok('ticket gets the line', (select body = 'Sam {link} sent a secure message to Cara.' and kind='change' from chat.ticket_notes));
select fails('ticket without email', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay('{"ticket":"30000000-0000-0000-0000-000000000003"}'))$$, 'Add the customer%');
-- people
select who('10000000-0000-0000-0000-000000000003');
select fails('viewer cannot send', $$select chat.create_secure_message('aaaaaaaa-0000-0000-0000-000000000001', pay())$$, 'Not found');
select ok('viewer sees the list, no delete', (select l->>'can_create'='false' and not (l->'messages')::text like '%"can_delete": true%' from chat.list_secure_messages(:A) l));
select ok('list never gives text or proof', not (chat.list_secure_messages(:A))::text ~ 'cccc|proof|salt|token');
select set_config('t.deny','chat.view',false);
select fails('role without chat.view', $$select chat.list_secure_messages('aaaaaaaa-0000-0000-0000-000000000001')$$, '%does not include chat.view');
select set_config('t.deny','',false);
select who('20000000-0000-0000-0000-000000000001');
select fails('other company cannot list', $$select chat.list_secure_messages('aaaaaaaa-0000-0000-0000-000000000001')$$, 'Not found');
select fails('other company cannot use our ticket', $$select chat.create_secure_message('bbbbbbbb-0000-0000-0000-000000000001', pay('{"ticket":"30000000-0000-0000-0000-000000000001"}'))$$, 'Ticket not found');
select fails('other company cannot delete', $$select chat.delete_secure_message('bbbbbbbb-0000-0000-0000-000000000001', (select id from chat.secure_messages where ticket_id is not null))$$, 'Message not found');
-- settings
select who('10000000-0000-0000-0000-000000000002');
select fails('settings need a manager', $$select chat.save_secure_settings('aaaaaaaa-0000-0000-0000-000000000001','{}')$$, 'Only owners%');
select who('10000000-0000-0000-0000-000000000001');
select chat.create_secure_message(:A, pay()) as r \gset o_
select who('10000000-0000-0000-0000-000000000002');
select fails('staff cannot delete a message by someone else', format($$select chat.delete_secure_message('aaaaaaaa-0000-0000-0000-000000000001', %L)$$, :'o_r'::jsonb->>'id'), 'Only the sender%');
select who('10000000-0000-0000-0000-000000000001');
select chat.delete_secure_message(:A, (:'t_r'::jsonb->>'id')::uuid);
select ok('owner deletes', (take(:'t_r'::jsonb->>'token', good()))->>'state' = 'deleted');
select fails('page needs someone on the list', $$select chat.save_secure_settings('aaaaaaaa-0000-0000-0000-000000000001','{"portal_page":true}')$$, 'Add at least one%');
select fails('no double addresses', $$select chat.save_secure_settings('aaaaaaaa-0000-0000-0000-000000000001','{"recipients":[{"email":"a@b.co"},{"email":"A@b.co"}]}')$$, '%twice');
select fails('unknown rule', $$select chat.save_secure_settings('aaaaaaaa-0000-0000-0000-000000000001','{"page_burn":"maybe"}')$$, '%check constraint%');
-- portal, switched off
select fails('portal page off', $$select marketing.portal_secure_send('cara', pay('{"recipient":"x"}'))$$, '%not switched on%');
select fails('portal tickets off', $$select marketing.portal_secure_send('cara', pay('{"ticket":"1"}'))$$, '%not switched on%');
select ok('settings saved', (chat.save_secure_settings(:A, '{"portal_page":true,"portal_tickets":true,"email_full_link":true,"page_expiry":"silent","page_password":"required","default_days":1,"recipients":[{"name":"Help desk","email":"help@acme.test"}],"email_subject":"From {sender} until {expires}","email_body":"Hi, from {sender}"}'))->'recipients'->0->>'email' = 'help@acme.test');
select (chat.get_secure_settings(:A))->'recipients'->0->>'id' as rid \gset
select fails('portal needs sign-in', $$select marketing.portal_secure('nope')$$, 'Please sign in%');
select fails('preview sends nothing', format($$select marketing.portal_secure_send('prev', pay('{"recipient":%s}'))$$, to_json(:'rid'::text)), '%preview%');
select fails('unlisted recipient', $$select marketing.portal_secure_send('cara', pay('{"recipient":"evil@x.test","has_password":true}'))$$, 'Choose who%');
select fails('required password', format($$select marketing.portal_secure_send('cara', pay('{"recipient":%s}'))$$, to_json(:'rid'::text)), 'Add a password%');
select marketing.portal_secure_send('cara', pay(jsonb_build_object('recipient', :'rid', 'has_password', true, 'days', 'never', 'link_key', repeat('k',43)))) as r \gset p_
select ok('customer cannot get round our expiry', (:'p_r'::jsonb->>'expires_at')::timestamptz < now() + interval '25 hours');
select ok('full link emailed when switched on, custom text keeps the link', (select body like 'Hi, from Cara%/secure/'||(:'p_r'::jsonb->>'token')||'#'||repeat('k',43) from t_mail where to_addr='help@acme.test'));
select ok('subject fields are filled in', (select subject like 'From Cara until % UTC' from t_mail where to_addr='help@acme.test'));
select ok('key is not stored in our table', not exists (select 1 from chat.secure_messages x where to_jsonb(x)::text like '%kkkk%'));
select fails('cannot use a request of someone else', $$select marketing.portal_secure_send('cara', pay('{"ticket":"2"}'))$$, 'Request not found');
select marketing.portal_secure_send('cara', pay('{"ticket":"1"}'));
select ok('goes to the person looking after it', exists (select 1 from t_mail where to_addr='sam@acme.test') and exists (select 1 from t_alert where uid='10000000-0000-0000-0000-000000000002' and title='Secure message on ticket #1'));
select marketing.portal_secure_send('cara', pay('{"ticket":"4"}'));
select ok('unassigned falls back to the list', (select count(*) = 2 from t_mail where to_addr='help@acme.test'));
select ok('portal log shows only their own', (select jsonb_array_length(l->'log') = 4 and not (l->'log')::text ~ 'Hosting|token|"ticket": 2' from marketing.portal_secure('cara') l));
insert into chat.secure_messages (tenant_id, token_hash, origin, portal_user, sender_name, ciphertext) select :A, marketing.sha(g::text), 'portal', '40000000-0000-0000-0000-000000000001', 'Cara', 'x' from generate_series(1,17) g;
select fails('daily limit', $$select marketing.portal_secure_send('cara', pay('{"ticket":"1"}'))$$, 'You have sent 20%');
-- grants
select ok('members cannot read the tables', not has_table_privilege('authenticated','chat.secure_messages','select') and not has_table_privilege('anon','chat.secure_settings','select'));
select ok('helpers are closed', not exists (select 1 from pg_proc p where p.proname in ('secure_settings_row','secure_message_end','secure_message_mail','secure_message_save','secure_view_check','secure_messages_purge','portal_secure_ticket','secure_until','secure_state')
  and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))));
select ok('anon cannot call staff functions', not exists (select 1 from pg_proc p where p.proname in ('create_secure_message','list_secure_messages','delete_secure_message','get_secure_settings','save_secure_settings') and has_function_privilege('anon', p.oid, 'execute')));
select ok('anon can open a link', has_function_privilege('anon','marketing.secure_message_take(text,text,text,text)','execute'));
\echo FAILED:
select name from t_result where not ok;
select count(*) filter (where ok) as passed, count(*) as total from t_result;
