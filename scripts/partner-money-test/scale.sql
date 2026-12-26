-- Many partners at once: approval by rules, fair leads, the email queue, checks, batches and staff.
create function pg_temp.ok(p_name text, p_true boolean) returns void language plpgsql as $$ begin
  if p_true is not true then raise exception 'FAILED: %', p_name; end if; raise notice 'ok  %', p_name; end $$;
create function pg_temp.refuses(p_name text, p_sql text, p_like text) returns void language plpgsql as $$ begin
  begin execute p_sql; exception when others then
    if sqlerrm ilike p_like then raise notice 'ok  %', p_name; return; end if;
    raise exception 'FAILED: % (said: %)', p_name, sqlerrm; end;
  raise exception 'FAILED: % (was allowed)', p_name; end $$;
create function pg_temp.act(p_user text, p_aal text default 'aal1') returns void language sql as $$
  select set_config('test.user', p_user, false), set_config('test.aal', p_aal, false) $$;
-- How many emails about something went to someone
create function pg_temp.mails(p_to text, p_like text) returns int language sql as $$
  select count(*)::int from public.sent where body #>> '{to,0}' = p_to and (body ->> 'subject') || (body ->> 'text') ilike p_like $$;


\set admin '''00000000-0000-0000-0000-00000000000a'''
\set sara  '''00000000-0000-0000-0000-00000000000b'''
\set omar  '''00000000-0000-0000-0000-00000000000c'''
\set lina  '''00000000-0000-0000-0000-00000000000d'''
\set owner '''00000000-0000-0000-0000-00000000000e'''
insert into auth.users (id, email) values (:admin, 'admin@test.local'), (:sara, 'sara@saraaccounts.example'), (:omar, 'omar@omarit.example'), (:lina, 'lina@saraaccounts.example'), (:owner, 'owner@bakery.example');
insert into sysadmin.admins values (:admin);
create function pg_temp.apply_from(p_ip text, p jsonb) returns text language sql as $$
  select set_config('request.headers', jsonb_build_object('x-forwarded-for', p_ip)::text, false); select distribution.apply(p) ->> 'status' $$;
-- Every email still waiting is sent, and Resend answers p_code
create function pg_temp.mail_round(p_code int default 200, p_said text default null) returns int language plpgsql as $$ declare n int; begin
  n := distribution._send_emails();
  insert into net._http_response select distinct request_id, p_code, null, p_said from distribution.emails where status = 'sending' and not exists (select 1 from net._http_response r where r.id = request_id);
  return n; end $$;

-- 1. Applications
select pg_temp.act('');
select pg_temp.ok('a normal application is approved at once', pg_temp.apply_from('1.1.1.1', '{"company_name":"Sara Accounts","contact_name":"Sara","email":"sara@saraaccounts.example","country":"GB","kind":"accountant","website":"https://www.saraaccounts.example/about","phone":"+44 20 7946 0001"}') = 'approved');
select pg_temp.ok('so is the second one in the same country', pg_temp.apply_from('1.1.1.2', '{"company_name":"Omar IT","email":"omar@omarit.example","country":"GB"}') = 'approved');
select pg_temp.ok('the kind and country are kept', (select kind = 'accountant' and status = 'active' from distribution.distributors where company_name = 'Sara Accounts') and (select count(*) = 2 from distribution.territories where country = 'GB'));
select pg_temp.ok('the same website waits for a person', pg_temp.apply_from('1.1.1.3', '{"company_name":"Copy","email":"copy@x.example","country":"FR","website":"http://saraaccounts.example"}') = 'in_review');
select pg_temp.ok('so does the same phone', pg_temp.apply_from('1.1.1.4', '{"company_name":"Copy 2","email":"copy2@x.example","country":"FR","phone":"0044 (0)20"}') = 'approved' and pg_temp.apply_from('1.1.1.5', '{"company_name":"Copy 3","email":"copy3@x.example","country":"FR","phone":"442079460001"}') = 'in_review');
select pg_temp.ok('and the same name in the same country', pg_temp.apply_from('1.1.1.6', '{"company_name":"omar it","email":"copy4@x.example","country":"GB"}') = 'in_review');
select pg_temp.apply_from('2.2.2.2', '{"company_name":"One A","email":"a1@x.example","country":"DE"}'), pg_temp.apply_from('2.2.2.2', '{"company_name":"One B","email":"a2@x.example","country":"DE"}');
select pg_temp.ok('a third from one connection waits', pg_temp.apply_from('2.2.2.2', '{"company_name":"One C","email":"a3@x.example","country":"DE"}') = 'in_review');
select pg_temp.ok('with the reason', (select review_reasons = '{same_connection}' from distribution.distributors where company_name = 'One C'));
select pg_temp.ok('the same email is not taken twice', pg_temp.apply_from('3.3.3.3', '{"company_name":"Again","email":"SARA@saraaccounts.example","country":"GB"}') = 'already_applied');
update distribution.autopilot_settings set auto_approve_daily = 5 where true;
select pg_temp.ok('past the daily limit the next one waits', pg_temp.apply_from('4.4.4.4', '{"company_name":"Late","email":"late@x.example","country":"GB"}') = 'in_review');
select pg_temp.ok('and says so', (select review_reasons = '{daily_limit}' from distribution.distributors where company_name = 'Late'));
update distribution.autopilot_settings set auto_approve = false, auto_approve_daily = 200 where true;
select pg_temp.ok('and everyone does when approval by rules is off', pg_temp.apply_from('4.4.4.5', '{"company_name":"Hand","email":"hand@x.example","country":"GB"}') = 'in_review');
update distribution.autopilot_settings set auto_approve = true where true;
select id as s from distribution.distributors where company_name = 'Sara Accounts' \gset
select id as o from distribution.distributors where company_name = 'Omar IT' \gset

-- 2. The email queue
select pg_temp.ok('nothing is sent while the work is done', (select count(*) = 0 from public.sent) and (select count(*) = 5 from distribution.emails where status = 'queued'));
select pg_temp.mail_round(422, 'Invalid `to` field');
select pg_temp.ok('five welcomes go out in one request', (select count(*) = 1 from public.sent) and (select jsonb_array_length(body) = 5 from public.sent));
select pg_temp.mail_round(422, 'Invalid `to` field');
select pg_temp.ok('a refused batch is sent again in tens', (select min(split) = 1 and max(split) = 1 from distribution.emails));
select distribution._send_emails();
select pg_temp.ok('then one by one', (select count(distinct batch_id) = 4 from distribution.emails where status = 'sending'));
insert into net._http_response select request_id, case when to_email = 'omar@omarit.example' then 422 else 200 end, null, 'bad address' from distribution.emails where status = 'sending';
select pg_temp.mail_round(200); select pg_temp.mail_round(200); select pg_temp.mail_round(200);
select pg_temp.ok('and only the bad one fails', (select count(*) = 1 and min(to_email) = 'omar@omarit.example' from distribution.emails where status = 'failed') and (select count(*) = 4 from distribution.emails where status = 'sent'));
select pg_temp.ok('the text of a sent email is removed', not exists (select 1 from distribution.emails where status = 'sent' and body is not null));
select distribution._email(:'s', 'try', 'Hello', 'Body');
select pg_temp.mail_round(500, 'down'); select batch_id as b from distribution.emails where key = 'try' \gset
select distribution._send_emails();
select pg_temp.ok('when Resend is down it waits and keeps its key, so it can never arrive twice', (select status = 'queued' and attempts = 1 and next_try_at > now() and batch_id = :'b' from distribution.emails where key = 'try'));
update distribution.emails set next_try_at = now() where key = 'try';
select pg_temp.mail_round(200); select distribution._send_emails();
select pg_temp.ok('and goes out later', (select status = 'sent' and batch_id = :'b' from distribution.emails where key = 'try'));
select pg_temp.act(:admin, 'aal2');
select pg_temp.ok('an admin sees the failed one and can try it again', (distribution.admin_inbox() #>> '{emails,failed}')::int = 1 and distribution.admin_retry_emails() = 1);
select pg_temp.mail_round(200); select distribution._send_emails();
select pg_temp.ok('nothing is left waiting', not exists (select 1 from distribution.emails where status <> 'sent'));

-- 3. Agreement, training, and staff
select distribution.admin_agreement_save(repeat('Fair terms. ', 30), true);
select pg_temp.act(:lina);
select pg_temp.refuses('a stranger has no way in', 'select distribution.portal_team()', '%not a distributor%');
select pg_temp.act(:sara); select distribution.portal_overview() is not null;
update distribution.distributors set leads_ok = true where company_name in ('Sara Accounts', 'Omar IT');
select pg_temp.refuses('no staff before the agreement', 'select distribution.portal_team_change(''add'', ''lina@saraaccounts.example'')', '%agreement first%');
select distribution.portal_agree(1, 'Sara Khan'); select distribution.portal_trained();
select distribution.portal_team_change('add', 'Lina@SaraAccounts.example');
select pg_temp.refuses('nobody is added twice', 'select distribution.portal_team_change(''leave'', '''')', '%owner cannot leave%');
select distribution.portal_team_change('add', 'omar@omarit.example'); select distribution.portal_team_change('add', 'late2@x.example');
select pg_temp.act(:lina);
select pg_temp.refuses('nobody joins without saying yes', 'select distribution.portal_overview()', '%not a distributor%');
select pg_temp.refuses('or with someone else''s invitation', format('select distribution.portal_join(%L)', (select id from distribution.staff where email = 'omar@omarit.example')), '%has ended%');
select distribution.portal_join((distribution.portal_invites() #>> '{0,id}')::uuid);
select pg_temp.ok('staff see the same account', distribution.portal_overview() #>> '{me,company_name}' = 'Sara Accounts' and not (distribution.portal_team() ->> 'owner')::boolean);
select pg_temp.refuses('staff cannot change where the money goes', 'select distribution.portal_payout_details(''wise'', ''Lina'', ''lina@evil.example'')', '%only the owner%');
select pg_temp.refuses('or sign', 'select distribution.portal_agree(1, ''Lina'')', '%only the owner%');
select pg_temp.refuses('or add people', 'select distribution.portal_team_change(''add'', ''z@x.example'')', '%only the owner%');
select pg_temp.act(:omar);
select pg_temp.ok('a partner invited by another one still opens their own account', distribution.portal_overview() #>> '{me,company_name}' = 'Omar IT');
select pg_temp.refuses('and cannot be in two', format('select distribution.portal_join(%L)', (select id from distribution.staff where email = 'omar@omarit.example')), '%already have%');
select pg_temp.ok('an invitation does not stop an application', pg_temp.apply_from('7.7.7.7', '{"company_name":"Late Two","email":"late2@x.example","country":"IE"}') = 'approved');
select distribution.portal_agree(1, 'Omar Ali');
select pg_temp.refuses('nobody removes someone else''s staff', format('select distribution.portal_team_change(''remove'', %L)', (select id from distribution.staff where user_id = '00000000-0000-0000-0000-00000000000d')), '%no longer%');

-- 4. Leads are shared out
update distribution.distributors set leads_ok = false where id = :'s';
insert into distribution.leads (company_name, country) values ('L0', 'GB'); select distribution._run_leads();
select pg_temp.ok('no lead for someone who only signed up', (select status = 'new' from distribution.leads where company_name = 'L0'));
update distribution.distributors set leads_ok = true where id = :'s';
select distribution._run_leads();
select pg_temp.ok('no lead before the training', (select distributor_id = :'s' from distribution.leads where company_name = 'L0'));
select distribution.portal_trained();
select pg_temp.act(:admin, 'aal2'); select distribution.admin_set_tier(:'s', 'gold');
insert into distribution.leads (company_name, country) select 'L' || i, 'GB' from generate_series(1, 11) i;
select distribution._run_leads();
select pg_temp.ok('the higher level gets three times as many, not all', (select count(*) filter (where distributor_id = :'s') = 9 and count(*) filter (where distributor_id = :'o') = 3 from distribution.leads));
select pg_temp.act('');   -- as the hourly job
insert into distribution.leads (company_name, country, created_at) select 'Far ' || i, 'NZ', now() - interval '9 days' from generate_series(1, 600) i;
select distribution._run_leads();
insert into distribution.leads (company_name, country) values ('Not blocked', 'GB');
select distribution._run_leads(); select distribution._run_leads();
select pg_temp.ok('600 leads nobody can take do not block the rest', (select status = 'routed' from distribution.leads where company_name = 'Not blocked'));
select pg_temp.act(:admin, 'aal2');
delete from distribution.leads where country = 'NZ';
update distribution.leads set routed_at = now() - interval '3 days' where status = 'routed' and distributor_id = :'o';
update distribution.autopilot_settings set route_leads = false where true;
select distribution._run_leads();
update distribution.autopilot_settings set route_leads = true where true;
select pg_temp.ok('ignored leads are taken back', (select missed_leads >= 3 from distribution.distributors where id = :'o') and not exists (select 1 from distribution.leads where distributor_id = :'o'));
insert into distribution.leads (company_name, country) select 'M' || i, 'GB' from generate_series(1, 5) i;
select distribution._run_leads();
select pg_temp.ok('someone who ignores them gets no more', not exists (select 1 from distribution.leads where distributor_id = :'o'));
select pg_temp.act(:omar); select distribution.portal_overview() is not null;
insert into distribution.leads (company_name, country) select 'N' || i, 'GB' from generate_series(1, 5) i;
select distribution._run_leads();
select pg_temp.ok('until they come back', exists (select 1 from distribution.leads where distributor_id = :'o'));

-- 5. Money: checks, minimum and batches
select distribution.portal_payout_details('wise', 'Omar Ali', 'pay@omarit.example');
select pg_temp.act(:sara); select distribution.portal_payout_details('wise', 'Sara Khan', 'pay@saraaccounts.example');
create function pg_temp.earn(p_partner uuid, p_owner uuid, p_cents int, p_n int) returns void language plpgsql as $$ declare t uuid := gen_random_uuid(); d uuid; begin
  insert into public.tenants (id, name) values (t, 'Customer ' || p_n); insert into public.tenant_members values (t, p_owner, 'owner');
  insert into distribution.deals (distributor_id, customer_name, country, tenant_id, stage, closed_at) values (p_partner, 'Customer ' || p_n, 'GB', t, 'won', now()) returning id into d;
  insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, invoice, currency, paid_amount, rate_pct, payable_at) values (p_partner, d, 'first_year', current_date, p_cents / 100.0, 'in_' || p_n, 'USD', p_cents / 10.0, 10, now() - interval '1 day');
  insert into sysadmin.plan_charges (invoice, tenant_id, status, total_cents, currency, paid_at) values ('in_' || p_n, t, 'paid', p_cents * 10, 'usd', now()); end $$;
select pg_temp.earn(:'s', :owner, 10000, 1), pg_temp.earn(:'o', :owner, 1000, 2);
select pg_temp.act(:admin, 'aal1');
select pg_temp.refuses('payouts need two-step sign-in', 'select distribution.admin_build_payouts()', '%');
select pg_temp.act(:admin, 'aal2');
select pg_temp.ok('10 dollars waits, 100 dollars is paid out', distribution.admin_build_payouts() = 1);
select pg_temp.ok('and the page says one is too small', (distribution.admin_batches() #>> '{waiting,small}')::int = 1);
select pg_temp.ok('details changed today wait too', distribution.admin_batches() -> 'ready' = '[]' and (distribution.admin_batches() #>> '{waiting,changed}')::int = 1);
select pg_temp.refuses('and paying one by hand is no way around it', format('select distribution.admin_lock_payout(%L, 100)', (select id from distribution.payouts where status = 'draft')), '%changed their payout details%');
update distribution.payout_details set changed_at = now() - interval '5 days' where true;
select pg_temp.earn(:'o', :owner, 9000, 3); select distribution.admin_build_payouts();
select pg_temp.ok('the small one is added to the next', (select amount = 100 from distribution.payouts where distributor_id = :'o'));
select pg_temp.ok('one batch for two partners', distribution.admin_batches() #>> '{ready,0,payouts}' = '2' and (distribution.admin_batches() #>> '{ready,0,total}')::numeric = 200);
select pg_temp.ok('a total that changed is not locked', distribution.admin_batch_start('USD', 'wise', 2, 150) is null and not exists (select 1 from distribution.payouts where status = 'approved'));
select distribution.admin_batch_start('USD', 'wise', 2, 200) as batch \gset
begin;
select pg_temp.ok('a batch nobody took the file of pays nobody', distribution.admin_batch_finish(:'batch') = 0);
select pg_temp.ok('no payout is marked as paid', not exists (select 1 from distribution.payouts where status = 'paid'));
select pg_temp.ok('and the commission waits', (select count(*) = 3 from distribution.commissions where status = 'accrued'));
rollback;
begin;
update distribution.payout_details set fingerprint = 'other' where distributor_id = :'s';
select distribution.admin_batch_file(:'batch');
select pg_temp.ok('only the one in the file is paid', distribution.admin_batch_finish(:'batch') = 1);
select pg_temp.ok('an account changed before the first file is not marked as paid', (select status = 'cancelled' from distribution.payouts where distributor_id = :'s'));
rollback;
select pg_temp.ok('the file has both accounts', (select count(*) = 2 and bool_and(x ->> 'details' like 'pay@%') from jsonb_array_elements(distribution.admin_batch_file(:'batch')) x));
select pg_temp.act(:sara); select distribution.portal_payout_details('wise', 'Sara Khan', 'new@thief.example'); select pg_temp.act(:admin, 'aal2');
select pg_temp.ok('an account changed after the start is left out', (select count(*) = 1 from jsonb_array_elements(distribution.admin_batch_file(:'batch')) x where (x ->> 'changed')::boolean and x ->> 'details' is null) and distribution.admin_batch_file(:'batch')::text not like '%thief%');
select pg_temp.ok('the page knows it was in the first file, so it may have been paid', (select bool_and((x ->> 'shown')::boolean) from jsonb_array_elements(distribution.admin_batch_rows(:'batch')) x) and distribution.admin_batch_rows(:'batch')::text not like '%@%');
select pg_temp.refuses('nor shown on its own', format('select distribution.admin_payout_details(%L)', (select id from distribution.payouts where distributor_id = :'s' and status = 'approved')), '%changed after%');
select pg_temp.refuses('a reference that is not in the batch changes nothing', format('select distribution.admin_batch_finish(%L, ''{EJ-XXXX}'')', :'batch'), '%not in this batch%');
select distribution._payout_ref(id) as ref from distribution.payouts where distributor_id = :'s' \gset
select pg_temp.ok('one is paid, one was not sent', distribution.admin_batch_finish(:'batch', array[lower(:'ref')]) = 1);
select pg_temp.ok('the one not sent waits for next time', (select status = 'accrued' and payout_id is null from distribution.commissions where invoice = 'in_1') and (select bool_and(status = 'paid') from distribution.commissions where distributor_id = :'o'));
select pg_temp.ok('and only the paid one is told', (select count(*) = 1 from distribution.emails where key like 'paid:%' and distributor_id = :'o') and not exists (select 1 from distribution.emails where key like 'paid:%' and distributor_id = :'s'));
select pg_temp.refuses('a finished batch stays finished', format('select distribution.admin_batch_finish(%L)', :'batch'), '%finished%');
-- Two partners, one account
select pg_temp.act(:sara); select distribution.portal_payout_details('wise', 'Sara Khan', 'PAY@omarit.example'); update distribution.payout_details set changed_at = now() - interval '5 days' where true;
select pg_temp.act(:admin, 'aal2');
update distribution.payout_details set changed_at = now() - interval '9 days' where distributor_id = :'o';
select pg_temp.ok('a partner who gives another one''s account is not paid', distribution.admin_build_payouts() = 0);
select pg_temp.ok('and only they are held', (select count(*) = 1 and bool_and(distributor_id = :'s') from distribution.flags where cleared_at is null));
insert into distribution.leads (company_name, country, tried) values ('Held', 'GB', array[:'o']::uuid[]); select distribution._run_leads();
select pg_temp.ok('and get no leads', (select status = 'new' from distribution.leads where company_name = 'Held'));
select pg_temp.refuses('a check is closed with a reason', format('select distribution.admin_clear_flag(%L, '' '')', (select id from distribution.flags limit 1)), '%why%');
select distribution.admin_clear_flag(id, 'Sister companies') from distribution.flags;
select pg_temp.ok('after that they are paid', distribution.admin_build_payouts() = 1);
select pg_temp.ok('and it does not come back', (distribution.admin_inbox() ->> 'flag_count')::int = 0);
-- Selling to yourself
select pg_temp.earn(:'o', :omar, 5000, 4), pg_temp.earn(:'s', :lina, 5000, 5);
select distribution._run_checks();
select pg_temp.ok('a partner''s own company is noticed, through staff too', (select count(*) = 2 from distribution.flags where kind = 'own_company' and cleared_at is null));
select pg_temp.refuses('and a draft for them cannot be paid by hand', format('select distribution.admin_lock_payout(%L, 100)', (select id from distribution.payouts where status = 'draft')), '%held%');
update distribution.commissions set refund_cancelled = true, status = 'clawed_back' where invoice in ('in_2', 'in_3');
select distribution._run_checks();
select pg_temp.ok('so are many refunds', (select detail like '2 of 3%' from distribution.flags where kind = 'many_refunds'));

-- 6. The admin's lists, reminders and rights
select pg_temp.ok('search and filters', (distribution.admin_partners('{"search":"SARA"}') ->> 'total')::int = 1 and (distribution.admin_partners('{"kind":"accountant","country":"gb"}') ->> 'total')::int = 1 and (distribution.admin_partners('{"page":9}') #>> '{partners}') = '[]');
select pg_temp.ok('many are approved at once', distribution.admin_bulk_status((select array_agg(id) from distribution.distributors where status = 'vetting'), 'active') = 6);
select pg_temp.ok('each with their country', not exists (select 1 from distribution.distributors d where status = 'active' and not exists (select 1 from distribution.territories where distributor_id = d.id)));
select pg_temp.ok('a working partner cannot be turned down', distribution.admin_bulk_status(array[:'s']::uuid[], 'rejected') = 0);
update distribution.distributors set welcomed_at = now() - interval '4 days' where true;
select pg_temp.ok('stuck partners get one reminder', distribution._run_nudges() > 0 and distribution._run_nudges() = 0);
select pg_temp.ok('about signing in first', (select body like '%no password%' from distribution.emails where key like 'nudge:3:%' and to_email = 'late@x.example'));
select pg_temp.ok('and an email to an unknown address has no typed name in it', not exists (select 1 from distribution.emails where to_email = 'late@x.example' and body like '%Late%'));
select pg_temp.ok('names in emails lose phone numbers', distribution._short('Your account is locked, call +44 20 7946 0000 now') not like '%7946%');
update distribution.autopilot_settings set enabled = true where true; update distribution.flags set cleared_at = now() where true;
update distribution.distributors set leads_ok = false where true;
select distribution.run_scale_daily();
select pg_temp.ok('a paying customer of their own opens the leads, and nothing else does', (select array_agg(company_name order by company_name) = '{Omar IT,Sara Accounts}' from distribution.distributors where leads_ok));
select pg_temp.act(:sara);
select pg_temp.refuses('a partner cannot see the admin list', 'select distribution.admin_partners()', '%');
select pg_temp.refuses('or a bank file', format('select distribution.admin_batch_file(%L)', :'batch'), '%');
select distribution.portal_team_change('remove', (select id::text from distribution.staff where user_id = '00000000-0000-0000-0000-00000000000d')); select pg_temp.act(:lina);
select pg_temp.refuses('removed staff are out at once', 'select distribution.portal_overview()', '%not a distributor%');
select pg_temp.ok('nobody signed out can call anything but apply', (select array_agg(p.proname::text) = '{apply}' from pg_proc p where pronamespace = 'distribution'::regnamespace and has_function_privilege('anon', p.oid, 'execute')));
select pg_temp.ok('nobody signed in can call the inside functions', not exists (select 1 from pg_proc p where pronamespace = 'distribution'::regnamespace and (proname like '\_%' or proname in ('run_emails', 'run_scale_daily')) and has_function_privilege('authenticated', p.oid, 'execute')));
