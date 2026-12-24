create function pg_temp.ok(p boolean, m text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', m; end if; raise notice 'ok  %', m; end $$;
create function pg_temp.fails(q text, pattern text, m text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm !~* pattern then raise exception 'FAILED: % gave "%"', m, sqlerrm; end if; raise notice 'ok  %', m; return; end;
  raise exception 'FAILED: % was allowed', m;
end $$;
\set t '''11111111-1111-1111-1111-111111111111'''
\set t2 '''22222222-2222-2222-2222-222222222222'''
insert into public.tenants values (:t, 'Us'), (:t2, 'Them'), ('00000000-0000-0000-0000-0000000000dd', 'Demo');
insert into public.tenant_members values (:t, 'aaaaaaaa-0000-0000-0000-000000000001', 'owner'), (:t, 'aaaaaaaa-0000-0000-0000-000000000002', 'viewer'),
  (:t2, 'bbbbbbbb-0000-0000-0000-000000000001', 'owner'), ('00000000-0000-0000-0000-0000000000dd', 'aaaaaaaa-0000-0000-0000-000000000001', 'owner');
set test.uid = 'aaaaaaaa-0000-0000-0000-000000000001';

-- sorting
select pg_temp.ok(discovery.sort_reply(s, b) is not distinct from k, 'sorts: ' || left(coalesce(nullif(b, ''), s), 60)) from (values
  ('Re: hi', 'Sounds good, can you send me more info?', 'interested'), ('Re: hi', 'We’re interested. What does it cost?', 'interested'),
  ('Re: hi', 'Does it work in Arabic?', 'question'), ('Re: hi', 'No thanks, we already have a system.', 'not_interested'),
  ('Re: hi', 'We aren’t interested', 'not_interested'), ('Re: hi', 'Not interested right now, try next year', 'not_interested'),
  ('Re: hi', 'Not right now. Get back to me next quarter', 'later'), ('Re: hi', 'Please remove me from your list', 'unsubscribe'), ('Re: hi', 'STOP', 'unsubscribe'),
  ('Re: hi', 'She no longer works here', 'wrong_person'), ('Automatic reply: hi', 'I am away until Monday. Call me if urgent', 'out_of_office'),
  ('Re: hi', 'I am out of the office until 3 January', 'out_of_office'), ('Re: hi', 'Received.', 'other'), ('Re: hi', '', null), ('Automatic reply: hi', null, 'out_of_office'),
  ('Re: hi', E'Ok\r\n\r\nOn Mon, 1 Dec 2026 at 10:00, Us <hi@us.test> wrote:\r\n> Are you interested? Unsubscribe here', 'other'),
  ('Re: hi', E'Yes please\n\n-----Original Message-----\nFrom: Us\nTo unsubscribe reply STOP', 'interested')) v(s, b, k);

-- searches
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'ask', '  ') $q$, 'who you are looking for', 'an empty request');
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'drop', 'x') $q$, 'Unknown kind', 'an unknown kind of run');
select pg_temp.fails($q$ select discovery.find_start('22222222-2222-2222-2222-222222222222', 'ask', 'x') $q$, 'Not found', 'searching for another company');
select pg_temp.fails($q$ select discovery.finder('22222222-2222-2222-2222-222222222222') $q$, 'Not found', 'reading another company');
select pg_temp.ok((discovery.find_start('00000000-0000-0000-0000-0000000000dd', 'ask', 'x')->>'skipped')::boolean, 'the demo company never searches');
select discovery.save_segment(:t, null, '{"name":"Clinics","who":"Dental clinics in Dubai","fit":80}') as seg \gset
select pg_temp.fails($q$ select discovery.save_segment('11111111-1111-1111-1111-111111111111', null, '{"name":"clinics ","who":"x"}') $q$, 'already have', 'two segments with one name');
select discovery.find_start(:t, 'ask', '', :'seg') as ctx \gset
select pg_temp.ok(:'ctx'::jsonb->>'ask' = 'Dental clinics in Dubai' and (:'ctx'::jsonb->>'max_searches')::int = 5, 'a segment searches for its own description, without an ideal customer saved');
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'ask', 'x') $q$, 'already running', 'two runs at once');
insert into discovery.prospects (tenant_id, external_id, company, website, domain) values (:t, 'old', 'Old Clinic', 'https://old.test', 'old.test');
select discovery.find_finish(:t, (:'ctx'::jsonb->>'run')::uuid, 3, 4, 0.5, '["q"]', '[
  {"name":"New Clinic","domain":"new.test","score":70,"evidence":[{"claim":"Two branches","url":"https://new.test/about"}]},
  {"name":"Old Clinic","domain":"old.test","score":60,"evidence":[{"claim":"In Dubai","url":"https://old.test/"}]},
  {"name":"No source","domain":"nosource.test","evidence":[]}]', null) as done \gset
select pg_temp.ok((:'done'::jsonb->>'hits')::int = 2 and (:'done'::jsonb->>'added')::int = 1 and (:'done'::jsonb->>'dropped')::int = 1, 'a search lists new and known companies, and drops one without a source');
select pg_temp.ok((select count(*) = 2 from discovery.prospects where segment_id = :'seg'), 'found companies join the segment');
select pg_temp.ok(jsonb_array_length(discovery.finder(:t)->'last_search'->'rows') = 2 and :'ctx'::jsonb->>'segment' = '', 'the last search brings its own rows');
select discovery.find_start(:t, 'ask', 'only in Sharjah', :'seg') as ctx \gset
select pg_temp.ok(:'ctx'::jsonb->>'segment' = 'Dental clinics in Dubai', 'words typed with a segment narrow it, not replace it');
update discovery.prospects set status = 'dismissed' where domain = 'old.test';
select discovery.find_finish(:t, (:'ctx'::jsonb->>'run')::uuid, 1, 1, 0, '[]', '[{"name":"Old Clinic","domain":"old.test","evidence":[{"claim":"In Dubai","url":"https://old.test/x"}]}]', null) as done \gset
select pg_temp.ok((:'done'::jsonb->>'hits')::int = 0, 'a dismissed company is not counted as found');
update discovery.prospects set status = 'scored' where domain = 'old.test';

-- checks
select discovery.save_checks(:t, array['Do they have two branches?', ' ', 'Do they sell online?', 'do they sell online?']);
select pg_temp.ok((select count(*) = 2 from discovery.checks), 'blank and repeated questions are left out');
select pg_temp.fails($q$ select discovery.save_checks('11111111-1111-1111-1111-111111111111', array['question 1','question 2','question 3','question 4','question 5','question 6']) $q$, 'up to 5', 'six questions');
select discovery.find_start(:t, 'check') as ctx \gset
select pg_temp.ok(jsonb_array_length(:'ctx'::jsonb->'todo') = 2 and jsonb_array_length(:'ctx'::jsonb->'checks') = 2, 'the next unchecked companies are picked');
select discovery.check_finish(:t, (:'ctx'::jsonb->>'run')::uuid, 4, 0.01, (select jsonb_agg(jsonb_build_object('prospect', p.id, 'check', c.id, 'answer', 'yes', 'note', 'n',
  'url', case when p.domain = 'new.test' then 'https://www.new.test/about' else 'https://fakeold.test/' end)) from discovery.prospects p, discovery.checks c), null);
select pg_temp.ok((select count(*) filter (where a.answer = 'yes' and p.domain = 'new.test') = 2 and count(*) filter (where a.answer = 'unknown' and a.source_url is null and p.domain = 'old.test') = 2
  from discovery.check_answers a join discovery.prospects p on p.id = a.prospect_id), 'a yes from another website is saved as unknown');
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'check') $q$, 'checked already', 'checking again with nothing left');
select id as keepq from discovery.checks where question ~ 'online' \gset
select discovery.save_checks(:t, array['Do they have three branches?', 'Do they sell online?']);
select pg_temp.ok((select count(*) = 2 and bool_and(check_id = :'keepq') from discovery.check_answers), 'a reworded question loses its answers, the other keeps them');

-- budget
insert into discovery.settings (tenant_id, daily_search_cap) values (:t, 4) on conflict (tenant_id) do update set daily_search_cap = 4;
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'setup', 'us.test') $q$, 'budget is used up', 'a run past the daily limit');
update discovery.settings set daily_search_cap = 50, monthly_spend_cap = 0.5 where tenant_id = :t;
select pg_temp.fails($q$ select discovery.find_start('11111111-1111-1111-1111-111111111111', 'check', null, null, null) $q$, 'budget is used up', 'a run past the monthly spend');

-- replies: Sara is interested, Omar is away
insert into crm.contacts (id, tenant_id, name, email) values ('cccccccc-0000-0000-0000-000000000001', :t, 'Sara', 'sara@new.test'), ('cccccccc-0000-0000-0000-000000000002', :t, 'Omar', 'omar@old.test');
insert into discovery.contacts (tenant_id, prospect_id, domain, company, email, crm_contact_id)
  select :t, id, domain, company, 'x@' || domain, case domain when 'new.test' then 'cccccccc-0000-0000-0000-000000000001' else 'cccccccc-0000-0000-0000-000000000002' end::uuid from discovery.prospects;
insert into crm.emails (id, tenant_id, contact_id, to_address, subject, status, sent_at, replied_at, reply_source) values
  ('eeeeeeee-0000-0000-0000-000000000001', :t, 'cccccccc-0000-0000-0000-000000000001', 'sara@new.test', 'Hello', 'sent', (now() at time zone 'UTC') - interval '2 days', now(), 'inbox'),
  ('eeeeeeee-0000-0000-0000-000000000002', :t, 'cccccccc-0000-0000-0000-000000000002', 'omar@old.test', 'Hello', 'sent', (now() at time zone 'UTC') - interval '2 days', now(), 'inbox');
insert into chat.email_messages (tenant_id, kind, from_address, subject, body, created_at) values
  (:t, 'inbound', 'Sara@new.test', 'Re: Hello', 'Sounds good, call me', now() - interval '1 day'), (:t, 'inbound', 'omar@old.test', 'Automatic reply: Hello', 'Away until Monday', now() - interval '1 day'),
  (:t2, 'inbound', 'sara@new.test', 'Private', 'Another company’s message', now());
insert into crm.sequence_enrollments (tenant_id, contact_id, status, stop_reason) values (:t, 'cccccccc-0000-0000-0000-000000000001', 'replied', 'Replied by email'), (:t, 'cccccccc-0000-0000-0000-000000000002', 'replied', 'Replied by email');
create function pg_temp.kind(p text) returns text language sql as $$ select x->>'kind' from jsonb_array_elements(discovery.replies('11111111-1111-1111-1111-111111111111')->'replies') x where x->>'person' = p $$;
select pg_temp.ok(pg_temp.kind('Sara') = 'interested' and pg_temp.kind('Omar') = 'out_of_office', 'replies are sorted, and another company’s message is never read');
select g as g from jsonb_array_elements(discovery.finder(:t)->'segments') g where g->>'name' = 'Clinics' \gset
select pg_temp.ok((:'g'::jsonb->>'found')::int = 2 and (:'g'::jsonb->>'emailed')::int = 2 and (:'g'::jsonb->>'replied')::int = 1 and (:'g'::jsonb->>'hot')::int = 1 and (:'g'::jsonb->>'spent')::numeric = 0.5,
  'segment results count people, not automatic answers');
select pg_temp.fails($q$ select discovery.reply_action('11111111-1111-1111-1111-111111111111', 'eeeeeeee-0000-0000-0000-000000000001', 'carry_on') $q$, 'out-of-office', 'carrying on after a real answer');
-- Omar's second automatic answer marked an older email too; then he writes something real, then only automatic ones remain
insert into crm.emails (id, tenant_id, contact_id, to_address, subject, status, sent_at, replied_at, reply_source) values
  ('eeeeeeee-0000-0000-0000-000000000003', :t, 'cccccccc-0000-0000-0000-000000000002', 'omar@old.test', 'First', 'sent', (now() at time zone 'UTC') - interval '4 days', now(), 'inbox');
insert into chat.email_messages (id, tenant_id, kind, from_address, subject, body, created_at) values
  ('dddddddd-0000-0000-0000-000000000001', :t, 'inbound', 'omar@old.test', 'Re: Hello', 'Please unsubscribe me', now() - interval '30 hours');
select pg_temp.ok(pg_temp.kind('Omar') = 'unsubscribe', 'an automatic answer never hides a request to stop');
select pg_temp.fails($q$ select discovery.reply_action('11111111-1111-1111-1111-111111111111', 'eeeeeeee-0000-0000-0000-000000000002', 'carry_on') $q$, 'out-of-office', 'carrying on past a request to stop');
update chat.email_messages set body = 'Yes, call me' where id = 'dddddddd-0000-0000-0000-000000000001';
select pg_temp.ok(pg_temp.kind('Omar') = 'interested', 'an automatic answer never hides interest');
delete from chat.email_messages where id = 'dddddddd-0000-0000-0000-000000000001';
select discovery.reply_action(:t, 'eeeeeeee-0000-0000-0000-000000000002', 'carry_on');
select pg_temp.ok((select status = 'active' and next_run_at > now() + interval '2 days' from crm.sequence_enrollments where contact_id = 'cccccccc-0000-0000-0000-000000000002')
  and (select bool_and(replied_at is null) from crm.emails where contact_id = 'cccccccc-0000-0000-0000-000000000002') and pg_temp.kind('Omar') is null, 'the sequence goes on after an out-of-office answer');
select discovery.reply_action(:t, 'eeeeeeee-0000-0000-0000-000000000001', 'sort', 'later');
select pg_temp.ok(pg_temp.kind('Sara') = 'later', 'a person can correct the kind');
insert into chat.email_messages (tenant_id, kind, from_address, subject, body) values (:t, 'inbound', 'sara@new.test', 'Re: Hello', 'Please unsubscribe me');
select pg_temp.ok(pg_temp.kind('Sara') = 'unsubscribe', 'a newer message is sorted afresh');
select discovery.reply_action(:t, 'eeeeeeee-0000-0000-0000-000000000001', 'opt_out');
select pg_temp.ok(crm.sequence_suppressed(:t, 'cccccccc-0000-0000-0000-000000000001') and (select status = 'unsubscribed' from crm.sequence_enrollments where contact_id = 'cccccccc-0000-0000-0000-000000000001'), 'opting out blocks the address and ends its sequences');

insert into chat.email_messages (tenant_id, kind, from_address, subject, body, created_at) values (:t, 'inbound', 'sara@new.test', 'Re: Hello', 'Actually, how much is it?', now() + interval '1 second');
select pg_temp.ok(pg_temp.kind('Sara') = 'interested', 'once a request to stop is dealt with, a newer message shows');
update discovery.contacts set prospect_id = null;
select g as g from jsonb_array_elements(discovery.finder(:t)->'segments') g where g->>'name' = 'Clinics' \gset
select pg_temp.ok((:'g'::jsonb->>'emailed')::int = 2 and (:'g'::jsonb->>'with_email')::int = 2, 'people known only by their company’s domain are counted');

-- booking link
select pg_temp.fails($q$ select discovery.save_booking_link('11111111-1111-1111-1111-111111111111', 'javascript:alert(1)') $q$, 'https', 'a link that isn’t https');
insert into scheduler.settings values (:t, 'abc', true);
select pg_temp.ok(discovery.replies(:t)->>'booking_path' is null, 'no booking page without a service');
insert into scheduler.services (tenant_id, is_active) values (:t, true);
select pg_temp.ok(discovery.replies(:t)->>'booking_path' = '/book/abc', 'the company’s own booking page is offered');

-- access
set test.uid = 'aaaaaaaa-0000-0000-0000-000000000002';
select pg_temp.ok(discovery.finder(:t) is not null, 'a viewer can look');
select pg_temp.fails($q$ select discovery.save_checks('11111111-1111-1111-1111-111111111111', '{}') $q$, 'Viewers', 'a viewer changing questions');
select pg_temp.fails($q$ select discovery.reply_action('11111111-1111-1111-1111-111111111111', 'eeeeeeee-0000-0000-0000-000000000001', 'done') $q$, 'Viewers', 'a viewer closing a reply');
set test.uid = 'bbbbbbbb-0000-0000-0000-000000000001';
select pg_temp.fails($q$ select discovery.reply_action('22222222-2222-2222-2222-222222222222', 'eeeeeeee-0000-0000-0000-000000000001', 'done') $q$, 'Reply not found', 'another company touching the reply');
select pg_temp.fails(format($q$ select discovery.remove_segment('22222222-2222-2222-2222-222222222222', %L) $q$, :'seg'), 'Segment not found', 'another company removing the segment');
select pg_temp.ok(not has_function_privilege('anon', p.oid, 'execute'), 'signed-out people can’t call ' || p.proname) from pg_proc p where p.pronamespace = 'discovery'::regnamespace
  and p.proname in (select name from sysadmin.module_calls);
select pg_temp.ok(not has_function_privilege('authenticated', 'discovery.reply_rows(uuid)', 'execute') and not has_table_privilege('authenticated', 'discovery.reply_marks', 'select'), 'the inner function and tables are closed');
