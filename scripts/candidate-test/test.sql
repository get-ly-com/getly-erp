create table t.r (n serial, ok boolean, what text);
create function t.ok(p boolean, w text) returns void language sql as $$ insert into t.r (ok, what) values (coalesce(p, false), w) $$;
create function t.fails(q text, want text, w text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then insert into t.r (ok, what) values (sqlerrm ~* want, w || case when sqlerrm ~* want then '' else ' got: ' || sqlerrm end); return; end;
  insert into t.r (ok, what) values (false, w || ' (no error)'); end $$;
create function t.be(p text) returns void language sql as $$ select set_config('t.uid', case p when 'owner' then '00000000-0000-0000-0000-00000000000a' when 'manager' then '00000000-0000-0000-0000-00000000000b'
  when 'staff' then '00000000-0000-0000-0000-00000000000c' when 'other' then '00000000-0000-0000-0000-00000000000d' else '' end, false) $$;
create function t.co() returns uuid language sql immutable as $$ select '10000000-0000-0000-0000-000000000001'::uuid $$;
create function t.job() returns uuid language sql immutable as $$ select '20000000-0000-0000-0000-000000000001'::uuid $$;
create function t.mails(k text) returns bigint language sql as $$ select count(*) from t.mail where subject ~* k $$;
create function t.apply(p_name text, p_email text) returns uuid language sql as $$ select (workforce.careers_apply('acme', t.job(), jsonb_build_object('full_name', p_name, 'email', p_email))->>'applicant')::uuid $$;
create function t.open_offer() returns text language plpgsql as $$ declare a uuid; o uuid; begin
  perform t.be(''); a := t.apply('Race Person', 'race@x.com'); perform t.be('owner');
  o := (hr.make_offer(t.co(), a, '{"pay_amount":"100","start_date":"2027-02-01"}')->>'id')::uuid; perform hr.set_offer_status(t.co(), o, 'sent');
  return hr.candidate_link(t.co(), a); end $$;

insert into public.tenants (id, name) values (t.co(), 'Acme'), ('10000000-0000-0000-0000-000000000002', 'Other Co');
insert into public.tenant_members values (t.co(), '00000000-0000-0000-0000-00000000000a', 'owner'), (t.co(), '00000000-0000-0000-0000-00000000000b', 'member'),
  (t.co(), '00000000-0000-0000-0000-00000000000c', 'member'), ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-00000000000d', 'owner');
insert into hr.careers (tenant_id, slug) values (t.co(), 'acme');
insert into hr.jobs (id, tenant_id, job_number, title, status, hiring_manager_id) values (t.job(), t.co(), 1, 'Baker', 'open', '00000000-0000-0000-0000-00000000000b');

-- Off by default
select t.be('');
select t.apply('Quiet Person', 'quiet@x.com');
select t.ok((select count(*) = 0 from t.mail), 'nothing is emailed until switched on');
select t.be('staff');
select t.fails($$select hr.candidate_settings_save(t.co(), true, false)$$, 'owner|admin', 'staff cannot switch emails on');
select t.be('other');
select t.fails($$select hr.candidate_settings_get(t.co())$$, 'Not found', 'another company cannot read the settings');
select t.be('owner');
select t.ok((hr.candidate_settings_save(t.co(), true, false)->>'emails_on')::boolean, 'owner switches emails on');

-- Applying
select t.be('');
create table t.a as select t.apply('Ann Lee', 'ann@x.com') id;
select t.ok((select count(*) = 1 and bool_and(to_addr = 'ann@x.com' and subject = 'We have your application: Baker' and body like 'Hello Ann Lee,%/candidate/%') from t.mail), 'applying sends one email with the link');
select t.apply('Win a prize at http://bad.example now', 'victim@x.com');
select t.ok((select body like 'Hello,%' and body not like '%bad.example%' from t.mail where to_addr = 'victim@x.com'), 'a link typed as a name is left out');
select t.apply('Go to bad.example', 'victim2@x.com');
select t.ok((select body like 'Hello,%' from t.mail where to_addr = 'victim2@x.com'), 'a bare web address typed as a name is left out');

-- Links
select t.be('manager');
select t.fails($$select hr.candidate_link(t.co(), (select id from t.a))$$, 'owner|admin', 'the hiring manager cannot take the candidate link');
select t.be('other');
select t.fails($$select hr.candidate_link(t.co(), (select id from t.a))$$, 'not found', 'another company cannot take the link');
select t.be('owner');
create table t.k as select hr.candidate_link(t.co(), (select id from t.a)) k;
select t.ok((select body like '%' || (select k from t.k) || '%' from t.mail where to_addr = 'ann@x.com'), 'the copied link is the emailed one');
select t.be('');
select t.fails($$select public.candidate_status('nope')$$, 'does not work', 'a wrong link is refused');
select t.fails($$select public.candidate_status(repeat('a', 64))$$, 'does not work', 'a made-up link is refused');
select t.fails($$select public.candidate_status(null)$$, 'does not work', 'an empty link is refused');
select t.ok((select s->>'stage' = 'applied' and s->>'company' = 'Acme' and s->>'job' = 'Baker' and s->'offer' = 'null'::jsonb from public.candidate_status((select k from t.k)) s), 'the page shows the stage');

-- Stages
select t.be('owner');
select hr.move_applicant(t.co(), (select id from t.a), 'screening', null);
select hr.move_applicant(t.co(), (select id from t.a), 'applied', null);
select hr.move_applicant(t.co(), (select id from t.a), 'screening', null);
select t.ok(t.mails('being reviewed') = 1, 'moving back and forth emails once');

-- Interview
select t.be('manager');
create table t.i as select (hr.schedule_interview(t.co(), (select id from t.a), jsonb_build_object('date', (current_date + 5)::text, 'time', '10:00', 'kind', 'video', 'location', 'Ask about the gap in 2024'))->>'id')::uuid id;
select t.ok((select count(*) = 1 and bool_and(body like '%10:00 (Europe/London time)%' and body like '%https://meet.jit.si/%' and body not like '%gap in 2024%') from t.mail where subject like 'Your interview%'), 'interview email has time and video link, not the team note');
select t.be('');
select t.ok((select s->'interviews'->0->>'place' like 'https://meet.jit.si/%' and s::text not like '%gap in 2024%' from public.candidate_status((select k from t.k)) s), 'the page hides the team note');
select t.be('owner');
select hr.set_interview_status(t.co(), (select id from t.i), 'cancelled');
select t.ok(t.mails('Interview cancelled') = 1, 'cancelling an interview emails');
insert into hr.interviews (tenant_id, applicant_id, starts_at, created_at) values (t.co(), (select id from t.a), now() + interval '3 days', now() - interval '2 days');
select t.ok(t.mails('Your interview') = 1, 'a row put back from a backup does not email');

-- Offer
create table t.o as select (hr.make_offer(t.co(), (select id from t.a), '{"pay_amount":"54321","start_date":"2027-01-15"}')->>'id')::uuid id;
select t.be('');
select t.ok((select s->>'stage' = 'interview' and s->'offer' = 'null'::jsonb and s::text not like '%54%321%' from public.candidate_status((select k from t.k)) s), 'a draft offer is not shown');
select t.fails($$select public.candidate_answer_offer((select k from t.k), (select id from t.o), true, 'Ann Lee')$$, 'no longer open', 'a draft offer cannot be accepted');
select t.be('owner');
select hr.set_offer_status(t.co(), (select id from t.o), 'sent');
select t.ok((select count(*) = 1 and bool_and(body !~ '54,?321') from t.mail where subject = 'Your job offer from Acme'), 'offer email leaves out the pay');
select t.be('');
select t.ok((select s->'offer'->>'letter' like '%54,321%' from public.candidate_status((select k from t.k)) s), 'the page shows the letter');
select t.fails($$select public.candidate_answer_offer((select k from t.k), (select id from t.o), true, ' ')$$, 'full name', 'accepting needs a name');
create table t.k2 as select t.open_offer() k;
select t.be('');
select t.fails($$select public.candidate_answer_offer((select k from t.k2), (select id from t.o), true, 'Mallory')$$, 'no longer open', 'one candidate cannot answer another''s offer');
select t.ok((select s->'offer'->>'status' = 'accepted' from public.candidate_answer_offer((select k from t.k), (select id from t.o), true, 'Ann Lee') s), 'accepting works');
select t.fails($$select public.candidate_answer_offer((select k from t.k), (select id from t.o), false, null)$$, 'already answered', 'an answer cannot be changed');
select t.ok((select count(*) = 2 from crm.notifications where title = 'Ann Lee accepted your offer'), 'owner and hiring manager are told');
select t.ok(exists (select 1 from hr.applicant_notes where body like '%accepted by the candidate%"Ann Lee"%'), 'the typed name is in the history');
delete from hr.applicants where email = 'race@x.com';

-- Turned down
select t.be(''); create table t.b as select t.apply('Bob Ray', 'bob@x.com') id;
select t.be('owner'); create table t.kb as select hr.candidate_link(t.co(), (select id from t.b)) k;
select hr.move_applicant(t.co(), (select id from t.b), 'rejected', 'Too junior');
select t.ok(t.mails('^Your application for') = 0, 'no rejection email unless chosen');
create table t.bi as select (hr.schedule_interview(t.co(), (select id from t.b), jsonb_build_object('date', (current_date + 4)::text, 'time', '09:00', 'kind', 'phone', 'location', '+44 1'))->>'id')::uuid id;
select t.ok((select jsonb_array_length(s->'interviews') = 1 from public.candidate_status((select k from t.kb)) s), 'a booked interview stays on the page after someone is turned down');
select hr.set_interview_status(t.co(), (select id from t.bi), 'cancelled');
select t.ok(exists (select 1 from t.mail where to_addr = 'bob@x.com' and subject like 'Interview cancelled%'), 'they are still told it is cancelled');
select t.ok((select s->>'stage' = 'no_update' and s::text not like '%junior%' from public.candidate_status((select k from t.kb)) s), 'the page does not break the news or show the reason');
select hr.candidate_settings_save(t.co(), true, true);
select hr.move_applicant(t.co(), (select id from t.b), 'applied', null);
select hr.move_applicant(t.co(), (select id from t.b), 'rejected', 'Too junior');
select t.ok((select count(*) = 1 and bool_and(body not like '%junior%') from t.mail where to_addr = 'bob@x.com' and subject ~ '^Your application for'), 'rejection email when chosen, without the reason');
update hr.applicants set stage_changed_at = now() - interval '91 days' where id = (select id from t.b);
select t.fails($$select public.candidate_status((select k from t.kb))$$, 'does not work', 'the link ends 90 days after a decision');

-- New link
select hr.candidate_link(t.co(), (select id from t.a), true);
select t.fails($$select public.candidate_status((select k from t.k))$$, 'does not work', 'a replaced link stops working');

-- Mail trouble never stops the hiring step
update t.flags set mail_ok = false; select t.be('');
create table t.c as select t.apply('Cat Doe', 'cat@x.com') id;
select t.ok(exists (select 1 from hr.applicant_notes where applicant_id = (select id from t.c) and body like '%not emailed%not set up%'), 'a failed email is written down');
update t.flags set mail_ok = null;
select t.ok(t.apply('Dan Fox', 'dan@x.com') is not null, 'an application survives a mail crash');
update t.flags set mail_ok = true;

-- One inbox cannot be flooded through the public form
select t.apply('Vic', 'vic+' || i || '@x.com') from generate_series(1, 6) i;
select t.ok((select count(*) = 3 from t.mail where to_addr like 'vic+%'), 'one inbox gets at most 3 application emails a day');

-- An offer sent when they are not at the Offer stage, and a decline that stands
select t.be('owner');
create table t.e as select hr.require_applicant(t.co(), (select id from hr.applicants where email = 'dan@x.com')) p;
create table t.eo as select (hr.make_offer(t.co(), (select (p).id from t.e), '{"pay_amount":"9","start_date":"2027-01-15"}')->>'id')::uuid id;
select hr.move_applicant(t.co(), (select (p).id from t.e), 'interview', null);
select hr.set_offer_status(t.co(), (select id from t.eo), 'sent');
select t.ok(exists (select 1 from hr.applicant_notes where applicant_id = (select (p).id from t.e) and body like '%not at the Offer stage%'), 'the history says why no offer email went out');
select hr.move_applicant(t.co(), (select (p).id from t.e), 'offer', null);
select public.candidate_answer_offer(hr.candidate_link(t.co(), (select (p).id from t.e)), (select id from t.eo), false, null);
select t.fails($$update hr.offers set status = 'accepted' where id = (select id from t.eo)$$, 'declined already', 'a decline cannot be turned into a yes');

-- A failed email can go out later
select t.ok((select hr.candidate_mail(a, 'applied', a.id, 'We have your application: Baker', 'x') from hr.applicants a where a.email = 'cat@x.com'), 'an email that failed can be sent again');
select t.ok(not (select hr.candidate_mail(a, 'applied', a.id, 'We have your application: Baker', 'x') from hr.applicants a where a.email = 'cat@x.com'), 'one that went out is not');

-- Limits
update public.tenants set plan = 'free' where id = t.co(); delete from hr.candidate_sends; delete from t.mail;
update hr.applicants set created_at = now() - interval '2 hours';
do $$ begin for i in 1..15 loop perform t.apply('Person', 'p' || i || '@x.com'); end loop; end $$;
select t.ok((select count(*) = 10 from t.mail), 'the public form can use only half of a free company''s 20 a day');
select t.be('owner');
select hr.schedule_interview(t.co(), (select id from hr.applicants where email = 'p15@x.com'), jsonb_build_object('date', (current_date + 5)::text, 'time', '10:00', 'kind', 'phone', 'location', '+44 1'));
select t.ok(t.mails('Your interview') = 1, 'interview emails still go out after that');

-- Permissions
select t.ok(not has_function_privilege('anon', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute') = (proname in ('candidate_settings_get', 'candidate_settings_save', 'candidate_link')), 'rights on ' || proname)
  from pg_proc p where pronamespace = 'hr'::regnamespace and proname ~ '^candidate_';
select t.ok(not has_table_privilege(r, 'hr.' || c, 'select'), r || ' cannot read ' || c) from unnest(array['anon', 'authenticated']) r, unnest(array['candidate_tokens', 'candidate_sends', 'candidate_settings']) c;
select t.ok(has_function_privilege('anon', 'public.candidate_status(text)', 'execute'), 'visitors can open the page');

select 'FAIL ' || what from t.r where not ok;
select count(*) filter (where ok) || ' of ' || count(*) || ' passed' from t.r;
