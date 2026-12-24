-- One partner from approval to a customer who pays, and what must not happen on the way.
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
\set owner '''00000000-0000-0000-0000-00000000000d'''
\set bakery '''10000000-0000-0000-0000-000000000001'''
\set salon  '''10000000-0000-0000-0000-000000000002'''
insert into auth.users (id, email) values (:admin, 'admin@test.local'), (:sara, 'sara@test.local'), (:omar, 'omar@test.local'), (:owner, 'owner@test.local');
insert into sysadmin.admins values (:admin);
insert into public.tenants (id, name) values (:bakery, E'Bright Bakery\nBcc: x https://evil.example/pay'), (:salon, 'Quiet Salon');
insert into public.tenant_members values (:bakery, :owner, 'owner'), (:salon, :owner, 'owner');

-- 1. Approval
select pg_temp.act(:admin, 'aal2');
select distribution.admin_save_distributor('{"company_name":"Sara Accounts","contact_name":"Sara","email":"sara@test.local","home_country":"AE","tier":"silver"}') as s \gset
select distribution.admin_save_distributor('{"company_name":"Omar IT","email":"omar@test.local","home_country":"AE"}') as o \gset
select pg_temp.ok('nobody is welcomed before they are approved', (select count(*) = 0 from public.sent));
select distribution.admin_set_status(:'s', 'active'); select distribution.admin_set_status(:'o', 'active');
select pg_temp.ok('an approved partner covers their home country', (select country = 'AE' from distribution.territories where distributor_id = :'s'));
select pg_temp.ok('and gets one welcome with the right rate', pg_temp.mails('sara@test.local', '%Silver reseller%20.00\%%agreement%') = 1);
select distribution.admin_set_status(:'s', 'paused'); select distribution.admin_set_status(:'s', 'active');
select pg_temp.ok('not a second one after a pause', pg_temp.mails('sara@test.local', '%Welcome%') = 1 and (select count(*) = 1 from distribution.territories where distributor_id = :'s'));

-- 2. The agreement
select pg_temp.act(:sara);
select pg_temp.ok('a draft agreement is not shown', distribution.portal_work() -> 'agreement' = 'null');
select pg_temp.refuses('a draft cannot be agreed to', 'select distribution.portal_agree(1, ''Sara Khan'')', '%changed%');
select pg_temp.refuses('no work before the agreement', 'select distribution.portal_register_deal(''X Co'', ''AE'', 1)', '%agreement first%');
select pg_temp.refuses('a partner cannot publish', format('select distribution.admin_agreement_save(%L, true)', repeat('x', 300)), '%not found%');
select pg_temp.act(:admin, 'aal1');
select pg_temp.refuses('publishing needs two-step sign-in', format('select distribution.admin_agreement_save(%L, true)', repeat('x', 300)), '%two-factor%');
select pg_temp.act(:admin, 'aal2');
select pg_temp.refuses('the draft as written cannot be published', format('select distribution.admin_agreement_save(%L, true)', (select body from distribution.agreement_versions)), '%DRAFT%');
insert into distribution.leads (company_name, country, source) values ('Early Lead', 'AE', 'website') returning id as early \gset
select distribution._run_leads();
select pg_temp.ok('no lead goes to a partner who has not agreed', (select status = 'new' from distribution.leads where id = :'early'));
delete from distribution.leads where true;
select distribution.admin_agreement_save(repeat('Fair terms. ', 30), true);
select pg_temp.act(:sara);
select pg_temp.refuses('a name is needed', 'select distribution.portal_agree(1, '' '')', '%full name%');
select distribution.portal_agree(1, 'Sara Khan');
select pg_temp.ok('the name, day and rate are kept', (select signed_name = 'Sara Khan' and commission_pct = 20 and signed_by = :sara from distribution.agreements));
select pg_temp.act(:admin, 'aal2'); select distribution.admin_agreement_save(repeat('Fairer terms. ', 30), true);
select pg_temp.ok('a new version never changes the signed one', (select count(*) = 2 from distribution.agreement_versions) and (select body like 'Fair terms%' from distribution.agreement_versions where id = 1));
select pg_temp.act(:sara);
select pg_temp.ok('she is asked for the new one, and can go on working', distribution.portal_work() #> '{agreement,signed}' = 'null' and (distribution.portal_work() #>> '{start,agreed}')::boolean);
select pg_temp.refuses('an old page cannot sign the old one', 'select distribution.portal_agree(1, ''Sara Khan'')', '%changed%');
select pg_temp.act(:omar); select distribution.portal_agree(2, 'Omar Ali');

-- 3. How to be paid
select pg_temp.act(:sara);
select pg_temp.refuses('an email is needed for Wise', 'select distribution.portal_payout_details(''wise'', ''Sara Khan'', ''12345'')', '%email%');
select distribution.portal_payout_details('bank', 'Sara Khan', 'Test Bank, AE07 0331 2345 6789 0123 456');
select pg_temp.ok('the portal shows only the last four', distribution.portal_work() #>> '{payout,hint}' = 'ends in 3456' and distribution.portal_work()::text not like '%0331%');
select pg_temp.ok('the number is only in the vault', (select count(*) = 1 from vault.secrets where secret like '%0331%') and not exists (select 1 from distribution.payout_details p where p::text like '%0331%') and not exists (select 1 from distribution.autopilot_log l where l::text like '%0331%') and not exists (select 1 from public.sent x where x::text like '%0331%'));
select distribution.portal_payout_details('wise', 'Sara Khan', 'pay@sara.example');
select pg_temp.ok('a change replaces it and she is told each time', (select count(*) = 1 from vault.secrets where name like 'partner_payout_%') and pg_temp.mails('sara@test.local', '%were changed%') = 2);

-- 4. A customer signs up and chooses what to share
update distribution.autopilot_settings set feed_signups = true where true;
select pg_temp.act(:omar);
select pg_temp.refuses('nobody can share for another company', format('select distribution.share_contact(%L, ''X'')', :bakery), '%not a member%');
select pg_temp.act(:owner);
select distribution.share_contact(:bakery, 'Lina');
insert into core.tenant_countries values (:bakery, 'AE', true), (:salon, 'AE', true);
select pg_temp.ok('the email is the one they sign in with', (select email = 'owner@test.local' from distribution.partner_contacts where tenant_id = :bakery));
select id as lead from distribution.leads where tenant_id = :bakery \gset
select id as lead2 from distribution.leads where tenant_id = :salon \gset

-- 5. The lead goes to the higher tier, with an email that carries no tricks
select distribution._run_leads(); select distribution._run_leads();
select pg_temp.ok('the lead goes to one partner', (select distributor_id = :'s' and status = 'routed' from distribution.leads where id = :'lead'));
select pg_temp.ok('who is emailed once', pg_temp.mails('sara@test.local', '%New lead: Bright Bakery%') = 1);
select pg_temp.ok('a company name cannot add lines or links to the email', not exists (select 1 from public.sent where body::text like '%evil.example%' or body ->> 'subject' ~ '[[:cntrl:]]'));
select pg_temp.act(:sara);
select pg_temp.ok('no contact details before she accepts', distribution.portal_work()::text not like '%owner@test%' and distribution.portal_overview()::text not like '%owner@test%');
select pg_temp.act(:omar);
select pg_temp.refuses('another partner cannot take it', format('select distribution.portal_lead(%L, ''accept'')', :'lead'), '%no longer yours%');

-- 6. Ignored for a day, then for two
update distribution.leads set routed_at = now() - interval '25 hours' where id = :'lead';
select distribution._run_leads(); select distribution._run_leads();
select pg_temp.ok('one reminder half way', pg_temp.mails('sara@test.local', '%Still waiting for you: Bright%') = 1);
update distribution.leads set routed_at = now() - interval '49 hours' where id = :'lead';
select distribution._run_leads();
select pg_temp.ok('after two days it goes to the other partner', (select distributor_id = :'o' from distribution.leads where id = :'lead') and pg_temp.mails('omar@test.local', '%New lead: Bright%') = 1);
select pg_temp.act(:omar); select distribution.portal_lead(:'lead', 'return');
select distribution._run_leads();
select pg_temp.ok('when both let it go it waits for an admin, and does not go round again', (select status = 'returned' and distributor_id is null and cardinality(tried) = 2 from distribution.leads where id = :'lead'));
update distribution.leads set tried = '{}' where id = :'lead'; select distribution._run_leads();

-- 7. Accepted
select pg_temp.act(:sara); select distribution.portal_lead(:'lead', 'accept'); select distribution.portal_lead(:'lead2', 'accept');
select id as deal from distribution.deals where lead_id = :'lead' \gset
select id as deal2 from distribution.deals where lead_id = :'lead2' \gset
select distribution.portal_work() as w \gset
select pg_temp.ok('now she sees who to call', (:'w'::jsonb) #>> array['deals', :'deal', 'contact', 'email'] = 'owner@test.local');
select pg_temp.ok('but not for the one who did not share', (:'w'::jsonb) #> array['deals', :'deal2', 'contact'] = 'null');
select pg_temp.act(:omar);
select pg_temp.ok('another partner sees neither', distribution.portal_work()::text not like '%owner@test%');
select distribution.portal_ask_intro(:'deal2');
select pg_temp.ok('nor can he ask about her deal', not exists (select 1 from public.told));
select pg_temp.act(:sara); select distribution.portal_ask_intro(:'deal2'); select distribution.portal_ask_intro(:'deal2');
select pg_temp.ok('she can ask us for an introduction, once', (select count(*) = 1 from public.told where title like '%introduction%'));
select pg_temp.act(:owner);
select pg_temp.ok('the customer can see who has their details', distribution.partner_sharing(:bakery) ->> 'partner' = 'Sara Accounts');
select distribution.set_partner_sharing(:bakery, false);
select pg_temp.act(:sara);
select pg_temp.ok('and can take them back at any time', distribution.portal_work()::text not like '%owner@test%');
select pg_temp.ok('the partner is told they said no', (distribution.portal_work() #>> array['deals', :'deal', 'declined'])::boolean);
select pg_temp.refuses('and cannot be introduced after that', format('select distribution.portal_ask_intro(%L)', :'deal'), '%asked not to be contacted%');
select pg_temp.act(:owner); select distribution.share_contact(:salon, 'Lina');
select pg_temp.act(:sara); select pg_temp.ok('details shared later reach her too', distribution.portal_work() #>> array['deals', :'deal2', 'contact', 'email'] = 'owner@test.local');
select pg_temp.act(:owner); select distribution.set_partner_sharing(:salon, false);
select pg_temp.ok('saying no erases them', not exists (select 1 from distribution.partner_contacts where tenant_id = :salon) and distribution.partner_sharing(:salon) -> 'contact' = 'null');
select pg_temp.act(:sara); select pg_temp.refuses('which is also a no to being introduced', format('select distribution.portal_ask_intro(%L)', :'deal2'), '%asked not to be contacted%');
select distribution.portal_prospect('add', 'J.P. Booking.com'); select distribution.portal_register_deal('J.P. Booking.com', 'AE', 1) as dotted \gset
select pg_temp.ok('a name with dots is kept as typed and ticked off', (select deal_id = :'dotted' from distribution.prospects where business = 'J.P. Booking.com'));
delete from distribution.prospects where deal_id = :'dotted'; delete from distribution.deals where id = :'dotted';
-- A customer from the partner's own link has a deal but never was a lead
insert into public.tenants (id, name) values ('10000000-0000-0000-0000-000000000008', 'Link Customer');
insert into public.tenant_members values ('10000000-0000-0000-0000-000000000008', :owner, 'owner');
insert into distribution.deals (distributor_id, customer_name, country, tenant_id, source) values (:'s', 'Link Customer', 'AE', '10000000-0000-0000-0000-000000000008', 'referral') returning id as linkdeal \gset
select pg_temp.act(:owner); select distribution.share_contact('10000000-0000-0000-0000-000000000008', 'Lina');
select pg_temp.act(:sara); select pg_temp.ok('a customer from her own link can share with her', distribution.portal_work() #>> array['deals', :'linkdeal', 'contact', 'email'] = 'owner@test.local');
select pg_temp.act(:omar); select pg_temp.ok('and only with her', distribution.portal_work()::text not like '%owner@test%');
select pg_temp.ok('a web address in a name is not a link', distribution._line('Pay evil.com/x now ftp://a.b St. John') = 'Pay evil. com/x now  St. John');
select pg_temp.act(:owner);
select pg_temp.refuses('after that they are not shared by accident', format('select distribution.share_contact(%L, ''Lina'')', :bakery), '%chose not%');

-- 8. The first ten
select pg_temp.act(:sara);
select distribution.portal_prospect('add', 'Corner Cafe', 'cafe');
select pg_temp.refuses('not the same one twice', 'select distribution.portal_prospect(''add'', ''corner cafe'')', '%already%');
select pg_temp.refuses('a business, not a person''s email', 'select distribution.portal_prospect(''add'', ''jo@cafe.example'')', '%Only the name%');
select distribution.portal_register_deal('Corner Cafe', 'AE', 500) as cafe \gset
select pg_temp.ok('a deal ticks off the business', (select deal_id = :'cafe' and contacted_at is not null from distribution.prospects));
select pg_temp.refuses('one deal for each customer', 'select distribution.portal_register_deal(''corner cafe'', ''AE'', 1)', '%already have%');
select id as pro from distribution.prospects \gset
select pg_temp.act(:omar); select distribution.portal_prospect('remove', :'pro');
select pg_temp.ok('another partner cannot remove it', exists (select 1 from distribution.prospects));

-- 9. Next steps and reminders
select pg_temp.act(:sara);
select pg_temp.ok('a new deal starts with a next step', (select next_step like 'Contact%' and next_on = current_date + 2 from distribution.deals where id = :'cafe'));
select distribution.portal_deal_stage(:'cafe', 'demo');
select pg_temp.ok('a new stage brings the next one', (select next_step like 'Show%' from distribution.deals where id = :'cafe'));
select distribution.portal_deal_next(:'cafe', 'Send the video', current_date);
select pg_temp.refuses('a day is needed', format('select distribution.portal_deal_next(%L, ''Call'', null)', :'cafe'), '%day%');
update distribution.deals set next_on = current_date where id = :'deal';
select distribution._run_reminders(); select distribution._run_reminders();
select pg_temp.ok('no reminder to contact someone who said no', not exists (select 1 from public.sent where body::text like '%needs you today%Bright Bakery%'));
select pg_temp.ok('one reminder on the day', pg_temp.mails('sara@test.local', '%needs you today%Corner Cafe: Send the video%') = 1);
select pg_temp.ok('the checklist follows the work', distribution.portal_work() -> 'start' @> '{"agreed": true, "payout": true, "trained": false, "listed": 1, "demo": true, "day": 0}');
select distribution.portal_trained();
select pg_temp.ok('training is ticked', (distribution.portal_work() #>> '{start,trained}')::boolean);

-- 10. Lost, with a reason
select pg_temp.refuses('a lost deal says why', format('select distribution.portal_deal_stage(%L, ''lost'')', :'cafe'), '%Say why%');
select distribution.portal_deal_stage(:'cafe', 'lost', 'price', 'Wanted it free');
select pg_temp.ok('the reason is kept and the reminders stop', (select lost_reason = 'price' and next_step is null from distribution.deals where id = :'cafe'));
select pg_temp.act(:omar); select distribution.portal_register_deal('Corner Cafe', 'AE', 100);
select pg_temp.act(:sara);
select pg_temp.refuses('a lost deal cannot be taken back from the next partner', format('select distribution.portal_deal_stage(%L, ''demo'')', :'cafe'), '%another deal%');

-- 11. The customer from the lead pays, and nobody has to link anything
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency) values (:bakery, 'quoted', 10000, 'usd'), (:salon, 'quoted', 10000, 'usd');
select pg_temp.act('');
select integrations.plan_billing_prepare(:bakery, 'in_1', null); select integrations.plan_billing_record(:bakery, 'paid', 'in_1', null, null);
select pg_temp.ok('paid: won, 20.00 earned, next step is getting them started', (select stage = 'won' and next_step like 'Help them%' from distribution.deals where id = :'deal') and (select amount = 20 from distribution.commissions where invoice = 'in_1'));
insert into public.tenants (id, name) values ('10000000-0000-0000-0000-000000000003', 'Omar Client');
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency) values ('10000000-0000-0000-0000-000000000003', 'quoted', 10000, 'usd');
insert into distribution.deals (distributor_id, customer_name, country, tenant_id) values (:'o', 'Omar Client', 'AE', '10000000-0000-0000-0000-000000000003');
select integrations.plan_billing_prepare('10000000-0000-0000-0000-000000000003', 'in_2', null); select integrations.plan_billing_record('10000000-0000-0000-0000-000000000003', 'paid', 'in_2', null, null);
update distribution.commissions set payable_at = now() where true;
select pg_temp.act(:admin, 'aal2');
select distribution.admin_build_payouts() as n \gset
select pg_temp.ok('a payout waits until we know where to send it', :n = 1 and distribution.admin_partner_work() -> 'no_payout' = '["Omar IT"]');
select id as pay from distribution.payouts \gset
select pg_temp.refuses('not before the payout is locked', format('select distribution.admin_payout_details(%L)', :'pay'), '%Start the payment%');
select distribution.admin_lock_payout(:'pay', (select amount from distribution.payouts where id = :'pay'));
select pg_temp.ok('an admin can see how to pay', distribution.admin_payout_details(:'pay') ->> 'details' = 'pay@sara.example');
select pg_temp.ok('and that is written down', exists (select 1 from sysadmin.audit where action = 'partner_payout_details_seen'));
select pg_temp.act(:admin, 'aal1');
select pg_temp.refuses('only with two-step sign-in', format('select distribution.admin_payout_details(%L)', :'pay'), '%two-factor%');
select pg_temp.act(:sara, 'aal2');
select pg_temp.refuses('and never a partner', format('select distribution.admin_payout_details(%L)', :'pay'), '%not found%');

-- 12. Going quiet, no email key, and who may call what
update distribution.distributors set last_activity_at = now() - interval '54 days' where id = :'o';
select distribution._run_reminders(); select distribution._run_reminders();
select pg_temp.ok('a quiet partner is warned once, a week before', pg_temp.mails('omar@test.local', '%still selling%') = 1 and pg_temp.mails('sara@test.local', '%still selling%') = 0);
select pg_temp.act(:admin, 'aal2');
select pg_temp.ok('the admin sees leads and progress', jsonb_array_length(distribution.admin_partner_work() -> 'leads') > 0 and (distribution.admin_partner_work() #>> array['start', :'s', 'payout'])::boolean);
update vault.secrets set secret = '' where name = 'resend_api_key';
insert into distribution.leads (company_name, country) values ('No Email Co', 'AE'); select distribution._run_leads();
select pg_temp.ok('a lead still goes out when email is down', (select status = 'routed' from distribution.leads where company_name = 'No Email Co'));
delete from distribution.payouts where true; delete from distribution.distributors where id = :'s';
select pg_temp.ok('payment details go when the partner is deleted', not exists (select 1 from vault.secrets where name like 'partner_payout_%'));
select pg_temp.ok('visitors can only apply', not exists (select 1 from pg_proc p where p.pronamespace = 'distribution'::regnamespace and p.proname <> 'apply' and has_function_privilege('anon', p.oid, 'execute')));
select pg_temp.ok('nobody signed in can call the inside functions', not exists (select 1 from pg_proc p where p.pronamespace = 'distribution'::regnamespace and (p.proname like '\_%' or p.proname like 'run\_%ly') and has_function_privilege('authenticated', p.oid, 'execute')));
select pg_temp.ok('and nobody can read the tables', not exists (select 1 from pg_class c where c.relnamespace = 'distribution'::regnamespace and c.relkind = 'r' and not c.relrowsecurity));
