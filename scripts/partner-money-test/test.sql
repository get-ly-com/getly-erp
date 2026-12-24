-- One pretend customer from partner link to payment to commission, then every way the money could go wrong.
create function pg_temp.ok(p_name text, p_true boolean) returns void language plpgsql as $$ begin
  if p_true is not true then raise exception 'FAILED: %', p_name; end if; raise notice 'ok  %', p_name; end $$;
create function pg_temp.refuses(p_name text, p_sql text, p_like text) returns void language plpgsql as $$ begin
  begin execute p_sql; exception when others then
    if sqlerrm ilike p_like then raise notice 'ok  %', p_name; return; end if;
    raise exception 'FAILED: % (said: %)', p_name, sqlerrm; end;
  raise exception 'FAILED: % (was allowed)', p_name; end $$;
create function pg_temp.act(p_user text, p_aal text default 'aal2') returns void language sql as $$
  select set_config('test.user', p_user, false), set_config('test.aal', p_aal, false) $$;
-- What the billing service does for one charge. No signed-in user.
create function pg_temp.pay(p_tenant uuid, p_invoice text) returns void language plpgsql as $$ begin
  perform pg_temp.act('');
  update sysadmin.plan_subscriptions set paid_through = now() - interval '1 minute' where tenant_id = p_tenant;   -- a month has passed
  if not exists (select 1 from sysadmin.plan_charges where invoice = p_invoice) then perform integrations.plan_billing_prepare(p_tenant, p_invoice, null); end if;
  perform integrations.plan_billing_record(p_tenant, 'paid', p_invoice, null, null); end $$;

\set admin   '''00000000-0000-0000-0000-00000000000a'''
\set partner '''00000000-0000-0000-0000-00000000000b'''
\set owner   '''00000000-0000-0000-0000-00000000000c'''
\set cust    '''10000000-0000-0000-0000-000000000001'''
\set offline '''10000000-0000-0000-0000-000000000002'''
\set gift    '''10000000-0000-0000-0000-000000000003'''
\set euro    '''10000000-0000-0000-0000-000000000004'''
\set own     '''10000000-0000-0000-0000-000000000005'''
insert into auth.users (id, email) values (:admin, 'admin@test.local'), (:partner, 'partner@test.local'), (:owner, 'owner@test.local');
insert into sysadmin.admins values (:admin);
insert into public.tenants (id, name) values (:cust, 'Bright Bakery'), (:offline, 'Harbour Foods'), (:gift, 'Gift Co'), (:euro, 'Euro Tools'), (:own, 'Partner Own Co');
insert into public.tenant_members values (:cust, :owner, 'owner'), (:gift, :owner, 'owner'), (:euro, :owner, 'owner'), (:own, :partner, 'owner');

-- The partner: added by hand as Silver, which was agreed
select pg_temp.act(:admin);
select distribution.admin_save_distributor('{"company_name":"Sara Accounts","email":"Partner@test.local","home_country":"AE","tier":"silver","status":"active"}') as p \gset
select ref_code as code from distribution.distributors where id = :'p' \gset

-- 1. Partner link to sign-up
select pg_temp.act(:partner, 'aal1');
select pg_temp.ok('a partner cannot refer their own company, even before their first portal visit', not distribution.claim_referral(:own, :'code'));
update distribution.distributors set status = 'dormant' where id = :'p';
select pg_temp.act(:owner, 'aal1');
select pg_temp.ok('a sign-up through the link is credited, even to a quiet partner', distribution.claim_referral(:cust, :'code'));
select pg_temp.ok('the quiet partner is active again', (select status = 'active' from distribution.distributors where id = :'p'));
select id as deal from distribution.deals where tenant_id = :cust \gset

-- 2. A partner cannot make their own win
select pg_temp.act(:partner, 'aal1');
select pg_temp.refuses('a partner cannot mark a deal won', format('select distribution.portal_deal_stage(%L, ''won'')', :'deal'), '%when the customer pays%');
select distribution.portal_deal_stage(:'deal', 'demo');
select distribution.portal_register_deal('Harbour Foods', 'AE', 9000000) as typed \gset
select pg_temp.act('');
select distribution.run_autopilot(true);
select pg_temp.ok('no payment, no commission', not exists (select 1 from distribution.commissions));

-- 3. A company given the paid plan by hand is not a sale
select pg_temp.act(:owner, 'aal1'); select distribution.claim_referral(:gift, :'code');
insert into sysadmin.tenant_plans values (:gift, 'paid', 'gift', :admin, now());
select pg_temp.ok('a free gift of the paid plan is not a win', (select stage <> 'won' from distribution.deals where tenant_id = :gift));

-- 4. The customer pays 100.00 a month
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency) values (:cust, 'quoted', 10000, 'usd'), (:offline, 'quoted', 20000, 'usd'), (:euro, 'quoted', 30000, 'eur');
select pg_temp.act('');
select integrations.plan_billing_prepare(:cust, 'in_1', null);
select integrations.plan_billing_record(:cust, 'failed', 'in_1', null, 'declined');
select pg_temp.ok('a declined card is not a win', (select stage = 'demo' from distribution.deals where id = :'deal') and not exists (select 1 from distribution.commissions));
select pg_temp.pay(:cust, 'in_1');
select pg_temp.ok('the payment marks the deal won', (select stage = 'won' and annual_value = 1200 and currency = 'USD' from distribution.deals where id = :'deal'));
select pg_temp.ok('commission is 20% of the 100.00 paid', (select amount = 20 and paid_amount = 100 and currency = 'USD' and kind = 'first_year' and status = 'accrued' from distribution.commissions where invoice = 'in_1'));
select pg_temp.ok('it is held for 30 days', (select payable_at between now() + interval '29 days 23 hours' and now() + interval '30 days 1 hour' from distribution.commissions where invoice = 'in_1'));
select pg_temp.pay(:cust, 'in_1'); select distribution.run_autopilot(true);
select pg_temp.ok('the same payment never pays twice', (select count(*) = 1 from distribution.commissions));

-- 5. Held money cannot be paid out
select pg_temp.act(:admin, 'aal1');
select pg_temp.refuses('payouts need two-step sign-in', 'select distribution.admin_build_payouts()', '%two-factor%');
select pg_temp.act(:owner);
select pg_temp.refuses('payouts need a platform admin', 'select distribution.admin_build_payouts()', '%not found%');
select pg_temp.act(:admin);
select pg_temp.ok('nothing to pay out before 30 days', distribution.admin_build_payouts() = 0);
update distribution.commissions set payable_at = now() - interval '1 minute' where invoice = 'in_1';
select distribution.admin_build_payouts() as n \gset
select pg_temp.ok('paid out after 30 days', :n = 1 and (select amount = 20 and currency = 'USD' and status = 'draft' from distribution.payouts));
select pg_temp.ok('never paid out twice', distribution.admin_build_payouts() = 0);

insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, payable_at) values (:'p', :'deal', 'first_year', '2026-01-01', 200000, now());
select pg_temp.ok('an old line with no customer payment behind it is never paid out', distribution.admin_build_payouts() = 0);
delete from distribution.commissions where invoice is null;

-- 6. Stops when the customer stops, changes with the price and the year
select pg_temp.act(''); select distribution.run_autopilot(true);
select pg_temp.ok('no new payment, no new commission', (select count(*) = 1 from distribution.commissions));
update sysadmin.plan_subscriptions set amount_cents = 15000 where tenant_id = :cust;
select pg_temp.pay(:cust, 'in_2');
select pg_temp.ok('a new price changes the next commission only', (select amount = 30 from distribution.commissions where invoice = 'in_2') and (select amount = 20 from distribution.commissions where invoice = 'in_1'));
update distribution.deals set closed_at = now() - interval '13 months' where id = :'deal';
select pg_temp.pay(:cust, 'in_3');
select pg_temp.ok('second year uses the yearly-after rate', (select amount = 15 and kind = 'recurring' from distribution.commissions where invoice = 'in_3'));
update distribution.deals set closed_at = now() where id = :'deal';

-- 7. Refunds
select pg_temp.act(:admin);
select id as c1 from distribution.commissions where invoice = 'in_1' \gset
select id as c2 from distribution.commissions where invoice = 'in_2' \gset
select pg_temp.refuses('a cancelled commission needs a reason', format('select distribution.admin_cancel_commission(%L, '' '')', :'c2'), '%reason%');
select distribution.admin_cancel_commission(:'c2', 'Customer refunded');
select distribution.admin_cancel_commission(:'c1', 'Customer refunded');
select pg_temp.ok('a refund cancels commission and the draft payout', (select count(*) = 2 from distribution.commissions where status = 'clawed_back') and (select status = 'cancelled' and amount = 0 from distribution.payouts));
select pg_temp.act(''); select distribution.run_autopilot(true);
select pg_temp.ok('a cancelled commission does not come back', (select count(*) = 3 from distribution.commissions));
update distribution.payouts set status = 'paid' where true;
update distribution.commissions set status = 'paid', payout_id = (select id from distribution.payouts limit 1) where invoice = 'in_3';
select pg_temp.act(:admin);
select pg_temp.refuses('money already sent cannot be quietly cancelled', format('select distribution.admin_cancel_commission(%L, ''late'')', (select id from distribution.commissions where invoice = 'in_3')), '%already%');

-- 8. A deal typed in by a partner counts only once an admin links it to the real company
select pg_temp.pay(:offline, 'in_10');
select pg_temp.ok('an unlinked deal earns nothing', not exists (select 1 from distribution.commissions where invoice = 'in_10'));
select pg_temp.act(:partner, 'aal2');
select pg_temp.refuses('a partner cannot link a deal', format('select distribution.admin_link_deal(%L, %L)', :'typed', :offline), '%not found%');
select pg_temp.act(:admin);
select pg_temp.refuses('a company already credited cannot be linked again', format('select distribution.admin_link_deal(%L, %L)', :'typed', :cust), '%already%');
select distribution.admin_link_deal(:'typed', :offline);
select pg_temp.ok('linking credits payments since the deal was registered', (select amount = 40 from distribution.commissions where invoice = 'in_10') and (select stage = 'won' and annual_value = 2400 from distribution.deals where id = :'typed'));
select pg_temp.refuses('a won deal cannot be moved to another company', format('select distribution.admin_link_deal(%L, %L)', :'typed', :gift), '%won%');

insert into public.tenants (id, name) values ('10000000-0000-0000-0000-000000000006', 'Old Win Co');
insert into distribution.deals (distributor_id, customer_name, country, stage, annual_value, closed_at) values (:'p', 'Old Win Co', 'AE', 'won', 9999, now() - interval '2 years') returning id as oldwin \gset
select distribution.admin_link_deal(:'oldwin', '10000000-0000-0000-0000-000000000006');
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency) values ('10000000-0000-0000-0000-000000000006', 'quoted', 5000, 'usd');
select pg_temp.pay('10000000-0000-0000-0000-000000000006', 'in_15');
select pg_temp.ok('a deal a partner once marked won can be linked, and starts from the real payment', (select amount = 10 and kind = 'first_year' from distribution.commissions where invoice = 'in_15') and (select annual_value = 600 from distribution.deals where id = :'oldwin'));
update distribution.commissions set status = 'paid' where invoice = 'in_15';

-- 9. Payments made before the partner registered the deal are not theirs
select pg_temp.pay(:euro, 'in_20');
update sysadmin.plan_charges set paid_at = now() - interval '2 days' where invoice = 'in_20';
select pg_temp.act(:partner, 'aal1'); select distribution.portal_register_deal('Euro Tools', 'DE', 1) as late \gset
select pg_temp.act(:admin); select distribution.admin_link_deal(:'late', :euro);
select pg_temp.ok('older payments are not credited', not exists (select 1 from distribution.commissions where invoice = 'in_20'));
select pg_temp.pay(:euro, 'in_21');
select pg_temp.ok('commission is in the currency the customer paid', (select amount = 60 and currency = 'EUR' from distribution.commissions where invoice = 'in_21'));
update distribution.commissions set payable_at = now() where status = 'accrued';
select pg_temp.act(:admin);
select distribution.admin_build_payouts() as n \gset
select pg_temp.ok('one payout for each currency', :n = 2 and (select count(*) = 2 from distribution.payouts where status = 'draft' and (currency, amount) in (('USD', 40), ('EUR', 60))));

select id as draft from distribution.payouts where currency = 'EUR' \gset
select pg_temp.refuses('a payout is locked before it is sent', format('select distribution.admin_mark_payout_paid(%L)', :'draft'), '%Start the payment%');
select pg_temp.refuses('only at the amount the admin saw', format('select distribution.admin_lock_payout(%L, 61)', :'draft'), '%changed to 60%');
select distribution.admin_lock_payout(:'draft', 60);
select pg_temp.refuses('and only once', format('select distribution.admin_lock_payout(%L, 60)', :'draft'), '%being sent%');
select distribution.admin_mark_payout_paid(:'draft');
select pg_temp.ok('a sent payout is written down with its commission', (select status = 'paid' and paid_at is not null from distribution.payouts where id = :'draft') and (select status = 'paid' from distribution.commissions where invoice = 'in_21'));
select pg_temp.refuses('a payout is never marked paid twice', format('select distribution.admin_mark_payout_paid(%L)', :'draft'), '%already paid%');
select pg_temp.refuses('nor its commission cancelled after', format('select distribution.admin_cancel_commission(%L, ''late'')', (select id from distribution.commissions where invoice = 'in_21')), '%already%');

-- 10. Agreed tiers
select pg_temp.act(:admin, 'aal1');
select pg_temp.refuses('a tier cannot be given without two-step sign-in', $q$select distribution.admin_save_distributor('{"company_name":"X Co","email":"x@test.local","home_country":"AE","tier":"master"}')$q$, '%two-factor%');
select pg_temp.act(''); select distribution.run_autopilot(true);
select pg_temp.ok('an agreed tier survives the nightly run', (select tier = 'silver' from distribution.distributors where id = :'p'));
select pg_temp.act(:admin); select distribution.admin_set_tier(:'p', null);
update distribution.commissions set currency = 'USD' where currency = 'EUR';
select distribution.run_autopilot(true);
select pg_temp.ok('an automatic tier follows money really received', (select tier = 'referral' from distribution.distributors where id = :'p'));
insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, invoice, currency, paid_amount, rate_pct, payable_at)
  select :'p', id, 'first_year', current_date, 0, 'big_' || id, 'USD', 20000, 0, now() from distribution.deals where distributor_id = :'p';
select distribution.run_autopilot(true);
select pg_temp.ok('it moves up on real payments', (select tier = 'silver' from distribution.distributors where id = :'p'));
update distribution.commissions set currency = 'EUR' where invoice like 'big_%';
select distribution.run_autopilot(true);
select pg_temp.ok('payments in other currencies never move a tier down', (select tier = 'silver' from distribution.distributors where id = :'p'));
select distribution.admin_set_tier(:'p', 'gold');
select pg_temp.ok('a tier set by hand is kept and written down', (select tier = 'gold' and tier_locked from distribution.distributors where id = :'p') and exists (select 1 from sysadmin.audit where action = 'partner_tier_set'));

-- 10b. Discounts, credit and refunds (9500)
\set disc '''10000000-0000-0000-0000-000000000007'''
insert into public.tenants (id, name) values (:disc, 'Discount Deli'); insert into public.tenant_members values (:disc, :owner, 'owner');
select pg_temp.act(:owner, 'aal1'); select distribution.claim_referral(:disc, :'code');
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency) values (:disc, 'quoted', 10000, 'usd');
insert into sysadmin.plan_codes (id, code, percent, payments) values ('20000000-0000-0000-0000-000000000001', 'FREE1', 100, 1), ('20000000-0000-0000-0000-000000000002', 'HALF', 50, 1);
insert into sysadmin.plan_code_uses (code_id, tenant_id, payments_left) values ('20000000-0000-0000-0000-000000000001', :disc, 1);
select pg_temp.pay(:disc, 'in_40');
select pg_temp.ok('a free first month is not a sale', (select total_cents = 0 and status = 'paid' from sysadmin.plan_charges where invoice = 'in_40') and (select stage <> 'won' from distribution.deals where tenant_id = :disc));
insert into sysadmin.plan_code_uses (code_id, tenant_id, payments_left) values ('20000000-0000-0000-0000-000000000002', :disc, 1);
select pg_temp.pay(:disc, 'in_41');
select pg_temp.ok('commission is on what was paid after the discount', (select paid_amount = 50 and amount = 15 from distribution.commissions where invoice = 'in_41') and (select stage = 'won' and annual_value = 1200 from distribution.deals where tenant_id = :disc));
select pg_temp.pay(:disc, 'in_42');
select pg_temp.act(:admin);
select platform_plan_refund('in_42', 4000, 'Part refund', false, '30000000-0000-0000-0000-000000000001');
select pg_temp.ok('a part refund lowers commission by its share', (select amount = 18 and paid_amount = 60 and status = 'accrued' from distribution.commissions where invoice = 'in_42'));
select platform_plan_refund('in_42', 6000, 'The rest', false, '30000000-0000-0000-0000-000000000002');
select pg_temp.ok('a full refund cancels it', (select amount = 0 and status = 'clawed_back' from distribution.commissions where invoice = 'in_42'));
select integrations.plan_refund_record('30000000-0000-0000-0000-000000000002', 'failed', null, 'Bank said no');
select pg_temp.ok('a refund the bank turned down gives it back', (select amount = 18 and status = 'accrued' from distribution.commissions where invoice = 'in_42'));
update distribution.commissions set payable_at = now() where invoice in ('in_41', 'in_42');
select distribution.admin_build_payouts();
select payout_id as rp from distribution.commissions where invoice = 'in_42' \gset
select amount as before from distribution.payouts where id = :'rp' \gset
select platform_plan_refund('in_42', 6000, 'The rest again', false, '30000000-0000-0000-0000-000000000003');
select pg_temp.ok('a refund comes off a draft payout too', (select amount = :before - 18 from distribution.payouts where id = :'rp'));
select distribution.admin_lock_payout(:'rp', :before - 18); select distribution.admin_mark_payout_paid(:'rp');
select platform_plan_refund('in_41', 5000, 'Late', false, '30000000-0000-0000-0000-000000000004');
select id as l41 from distribution.commissions where invoice = 'in_41' \gset
select pg_temp.ok('a refund after the partner was paid waits as minus 15, and the paid line stays', (select status = 'paid' and amount = 15 from distribution.commissions where id = :'l41') and (select amount = -15 and paid_amount = -50 and status = 'accrued' and currency = 'USD' from distribution.commissions where adjusts = :'l41'));
select pg_temp.act(:admin); select pg_temp.refuses('that line cannot be cancelled by hand', format('select distribution.admin_cancel_commission(%L, ''x'')', (select id from distribution.commissions where adjusts = :'l41')), '%follows%');
select distribution.run_autopilot(true); select distribution.run_autopilot(true);
select pg_temp.ok('the nightly run does not take it twice', (select count(*) = 1 and sum(amount) = -15 from distribution.commissions where adjusts = :'l41'));
select pg_temp.act(:admin);
create temp table owed as select coalesce(sum(amount), 0) as n from distribution.commissions where status = 'accrued' and currency = 'USD' and payable_at <= now();
select pg_temp.ok('no payout is made while the partner owes more', (select n <= 0 from owed) and distribution.admin_build_payouts() = 0);
select pg_temp.pay(:disc, 'in_50'); update distribution.commissions set payable_at = now() where invoice = 'in_50'; select pg_temp.act(:admin);
select distribution.admin_build_payouts();
select payout_id as np from distribution.commissions where invoice = 'in_50' \gset
select pg_temp.ok('it comes off the next payout', (select amount = 30 + (select n from owed) from distribution.payouts where id = :'np') and (select payout_id = :'np' from distribution.commissions where adjusts = :'l41'));
-- The refund turned down while that payout is a draft, then a refund while the next one is on its way
select integrations.plan_refund_record('30000000-0000-0000-0000-000000000004', 'failed', null, 'Bank said no');
select pg_temp.ok('a refund turned down after that is owed again', (select sum(amount) = 0 and count(*) = 2 from distribution.commissions where adjusts = :'l41') and exists (select 1 from distribution.commissions where adjusts = :'l41' and amount = 15 and status = 'accrued'));
select pg_temp.ok('no draft payout differs from its lines', not exists (select 1 from distribution.payouts p where p.status in ('draft', 'approved') and p.amount <> (select sum(amount) from distribution.commissions where payout_id = p.id and status = 'approved')));
select amount as npa from distribution.payouts where id = :'np' \gset
select distribution.admin_lock_payout(:'np', :npa);
select platform_plan_refund('in_50', 10000, 'On its way', false, '30000000-0000-0000-0000-000000000006');
select pg_temp.ok('a refund while the money is on its way does not change that payout', (select amount = :npa and status = 'approved' from distribution.payouts where id = :'np') and (select amount = 30 and status = 'approved' from distribution.commissions where invoice = 'in_50') and exists (select 1 from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_50' and a.amount = -30));
select distribution.admin_mark_payout_paid(:'np');
select pg_temp.ok('and it is still recorded as sent in full', (select amount = :npa and status = 'paid' from distribution.payouts where id = :'np'));
select pg_temp.act(:partner, 'aal1');
select (distribution.portal_overview() #>> '{me,customers_12m}')::int as custs \gset
select pg_temp.act(:admin);
insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, currency, paid_amount, payable_at, adjusts, status) select distributor_id, deal_id, kind, period, -amount, currency, -1000000, now(), id, 'paid' from distribution.commissions where invoice = 'in_10' returning id as gone \gset
select pg_temp.act(:partner, 'aal1');
select pg_temp.ok('a customer refunded in full is not counted as one', (distribution.portal_overview() #>> '{me,customers_12m}')::int = :custs - 1);
delete from distribution.commissions where id = :'gone'; select pg_temp.act(:admin);
-- Part refunded, paid out, then the rest refunded
select pg_temp.pay(:disc, 'in_51'); select pg_temp.act(:admin);
select platform_plan_refund('in_51', 1000, 'Part', false, '30000000-0000-0000-0000-000000000007');
update distribution.commissions set status = 'paid' where invoice = 'in_51';
select platform_plan_refund('in_51', 9000, 'Rest', false, '30000000-0000-0000-0000-000000000008');
select pg_temp.ok('a second refund after payout is not missed', (select a.amount = -27 from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_51'));
select integrations.plan_refund_record('30000000-0000-0000-0000-000000000007', 'failed', null, 'No');
select pg_temp.ok('nor one that then fails', (select a.amount = -24 from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_51'));
select integrations.plan_refund_record('30000000-0000-0000-0000-000000000008', 'failed', null, 'No');
select pg_temp.ok('all refunds turned down leaves three dollars owed', (select a.amount = 3 and a.status = 'accrued' from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_51'));
-- One paid line, two corrections, and a draft payout that comes to nothing
update distribution.commissions set status = 'paid' where status = 'accrued';
select pg_temp.pay(:disc, 'in_60'); select pg_temp.pay(:disc, 'in_61'); select pg_temp.act(:admin);
update distribution.commissions set status = 'paid' where invoice = 'in_60'; update distribution.commissions set payable_at = now() where invoice = 'in_61';
select platform_plan_refund('in_60', 5000, 'Test a', false, '30000000-0000-0000-0000-000000000011');
select distribution.admin_build_payouts();
select platform_plan_refund('in_60', 1000, 'Test b', false, '30000000-0000-0000-0000-000000000012');
select platform_plan_refund('in_61', 9000, 'Test c', false, '30000000-0000-0000-0000-000000000013');
select pg_temp.ok('two corrections of one line can wait together', (select amount = 3 and status = 'accrued' from distribution.commissions where invoice = 'in_61') and (select sum(a.amount) = -18 from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_60' and a.status = 'accrued') and not exists (select 1 from distribution.autopilot_log where action = 'commission_error' and detail ->> 'invoice' = 'in_61'));
-- The bank turns a payout down after a refund, and after the correction was already used in the next payout
update distribution.commissions set status = 'paid' where status = 'accrued';
select pg_temp.pay(:disc, 'in_62'); select pg_temp.act(:admin); update distribution.commissions set payable_at = now() where invoice = 'in_62';
select distribution.admin_build_payouts(); select payout_id as u1 from distribution.commissions where invoice = 'in_62' \gset
select pg_temp.refuses('a draft was never sent, so it cannot be taken back', format('select distribution.admin_unlock_payout(%L)', :'u1'), '%being sent%');
select distribution.admin_lock_payout(:'u1', 30);
select platform_plan_refund('in_62', 5000, 'Test d', false, '30000000-0000-0000-0000-000000000014');
select distribution.admin_unlock_payout(:'u1');
select pg_temp.ok('a payout not sent gives its lines back, less the refund', (select amount = 15 and status = 'accrued' and payout_id is null from distribution.commissions where invoice = 'in_62') and not exists (select 1 from distribution.commissions a join distribution.commissions c on c.id = a.adjusts where c.invoice = 'in_62') and (select status = 'cancelled' from distribution.payouts where id = :'u1'));
select distribution.admin_build_payouts(); select payout_id as u2 from distribution.commissions where invoice = 'in_62' \gset
select distribution.admin_lock_payout(:'u2', 15);
select platform_plan_refund('in_62', 5000, 'Test e', false, '30000000-0000-0000-0000-000000000015');
select pg_temp.pay(:disc, 'in_63'); select pg_temp.act(:admin); update distribution.commissions set payable_at = now() where invoice = 'in_63';
select distribution.admin_build_payouts(); select payout_id as u3 from distribution.commissions where invoice = 'in_63' \gset
select distribution.admin_lock_payout(:'u3', 15); select distribution.admin_mark_payout_paid(:'u3');
select distribution.admin_unlock_payout(:'u2'); select distribution.run_autopilot(true);
select pg_temp.ok('a correction already used is not taken twice', (select sum(amount) = 0 from distribution.commissions where invoice = 'in_62' or adjusts = (select id from distribution.commissions where invoice = 'in_62')));
select pg_temp.refuses('and that line cannot be cancelled too', format('select distribution.admin_cancel_commission(%L, ''x'')', (select id from distribution.commissions where invoice = 'in_62')), '%already taken off%');
-- An almost full refund leaves commission of 0.00 in a draft payout
update distribution.commissions set status = 'paid' where status = 'accrued';
select pg_temp.pay(:disc, 'in_52'); update distribution.commissions set payable_at = now() where invoice = 'in_52'; select pg_temp.act(:admin);
select distribution.admin_build_payouts();
select platform_plan_refund('in_52', 9999, 'Nearly all', false, '30000000-0000-0000-0000-000000000009');
select pg_temp.ok('an empty payout lets go of its lines', (select status = 'accrued' and payout_id is null and amount = 0 from distribution.commissions where invoice = 'in_52'));
select integrations.plan_refund_record('30000000-0000-0000-0000-000000000009', 'failed', null, 'No');
select pg_temp.ok('so they can be paid when the refund fails', distribution.admin_build_payouts() = 1 and (select amount = 30 from distribution.commissions where invoice = 'in_52'));
alter table distribution.commissions add constraint broken check (status <> 'clawed_back' or invoice <> 'in_43') not valid;
select pg_temp.pay(:disc, 'in_43'); select pg_temp.act(:admin);
select platform_plan_refund('in_43', 10000, 'Trouble', false, '30000000-0000-0000-0000-000000000005');
select pg_temp.ok('a refund is saved even when commission fails', exists (select 1 from sysadmin.plan_refunds where invoice = 'in_43') and (select status = 'accrued' from distribution.commissions where invoice = 'in_43'));
alter table distribution.commissions drop constraint broken;
select distribution.run_autopilot(true);
select pg_temp.ok('and the nightly run catches it up', (select status = 'clawed_back' from distribution.commissions where invoice = 'in_43'));

-- 10c. Four hundred random steps: refunds, refunds turned down, payouts built, started, sent, not sent. The sums must always hold.
update distribution.commissions set status = 'paid' where status in ('accrued', 'approved'); update distribution.payouts set status = 'paid' where status in ('draft', 'approved');
select pg_temp.pay(:disc, 'rnd_' || n) from generate_series(1, 5) n; select pg_temp.act(:admin);
update distribution.commissions set payable_at = now() where invoice like 'rnd_%';
create function pg_temp.random_steps(p_steps int) returns text language plpgsql as $$
declare v_inv text; v_left int; v_id uuid; v_amt numeric; k int; bad text; begin
  for i in 1..p_steps loop
    k := floor(random() * 6);
    if k <= 1 then
      v_inv := 'rnd_' || (1 + floor(random() * 5))::int;
      select 10000 - coalesce(sum(amount_cents) filter (where status <> 'failed'), 0) into v_left from sysadmin.plan_refunds where invoice = v_inv;
      if v_left > 0 then perform public.platform_plan_refund(v_inv, greatest(1, ceil(random() * v_left)::int), 'Random', false, gen_random_uuid()); end if;
    elsif k = 2 then
      select id into v_id from sysadmin.plan_refunds where invoice like 'rnd_%' and status = 'waiting' order by random() limit 1;
      if v_id is not null then perform integrations.plan_refund_record(v_id, 'failed', null, 'No'); end if;
    elsif k = 3 then perform distribution.admin_build_payouts();
    elsif k = 4 then
      select id, amount into v_id, v_amt from distribution.payouts where status = 'draft' order by random() limit 1;
      if v_id is not null then perform distribution.admin_lock_payout(v_id, v_amt); end if;
    else
      select id into v_id from distribution.payouts where status = 'approved' order by random() limit 1;
      if v_id is not null then if random() < 0.5 then perform distribution.admin_mark_payout_paid(v_id); else perform distribution.admin_unlock_payout(v_id); end if; end if;
    end if;
    select string_agg(c.invoice, ',') into bad from distribution.commissions c where c.invoice like 'rnd_%'
      and (select sum(x.amount) from distribution.commissions x where (x.id = c.id or x.adjusts = c.id) and x.status <> 'clawed_back')
        is distinct from nullif(round((10000 - coalesce((select sum(amount_cents) from sysadmin.plan_refunds r where r.invoice = c.invoice and r.status <> 'failed'), 0)) / 100.0 * c.rate_pct / 100, 2), case when c.status = 'clawed_back' then 0 end);
    if bad is not null then return 'step ' || i || ' kind ' || k || ': wrong commission on ' || bad; end if;
    if exists (select 1 from distribution.payouts p where p.status in ('draft', 'approved') and p.amount is distinct from (select sum(amount) from distribution.commissions where payout_id = p.id and status = 'approved')) then
      return 'step ' || i || ' kind ' || k || ': a payout differs from its lines'; end if;
  end loop; return 'fine'; end $$;
select count(*) as errs from distribution.autopilot_log where action = 'commission_error' \gset
select pg_temp.random_steps(400) as rnd \gset
select count(*) filter (where status = 'failed') || ' turned down of ' || count(*) as cover from sysadmin.plan_refunds where invoice like 'rnd_%' \gset
select count(*) as undone from sysadmin.audit where action = 'partner_payout_not_sent' \gset
\echo random steps: :rnd, :cover, :undone not sent
select pg_temp.ok('the sums hold after 400 random steps', :'rnd' = 'fine' and (select count(*) = :errs from distribution.autopilot_log where action = 'commission_error'));

-- 11. A failure here must never stop a customer's payment from being recorded
alter table distribution.commissions add constraint broken check (invoice <> 'in_30') not valid;
select pg_temp.pay(:cust, 'in_30');
select distribution.run_autopilot(true) as ran \gset
select pg_temp.ok('one bad charge does not stop the nightly run', (:'ran'::jsonb) ? 'routed');
select pg_temp.ok('the payment is safe when commission fails', (select status = 'paid' from sysadmin.plan_charges where invoice = 'in_30') and exists (select 1 from distribution.autopilot_log where action = 'commission_error'));
alter table distribution.commissions drop constraint broken;
select distribution.run_autopilot(true);
select pg_temp.ok('the nightly run catches up', exists (select 1 from distribution.commissions where invoice = 'in_30'));

-- The live billing service gets 3 seconds in all. Here someone else is holding the deal while the customer pays
create extension if not exists dblink;
select dblink_connect('other', format('host=127.0.0.1 user=supabase_admin dbname=%s', current_database()));
select dblink_exec('other', 'begin'); select dblink_exec('other', format('update distribution.deals set stage = stage where id = %L', :'deal'));
set statement_timeout = '3s';
select pg_temp.pay(:cust, 'in_32');
reset statement_timeout;
select pg_temp.ok('the payment is safe when the deal is busy', (select status = 'paid' from sysadmin.plan_charges where invoice = 'in_32') and not exists (select 1 from distribution.commissions where invoice = 'in_32'));
select dblink_exec('other', 'rollback'); select dblink_disconnect('other');
select distribution.run_autopilot(true);
select pg_temp.ok('and its commission is caught up that night', exists (select 1 from distribution.commissions where invoice = 'in_32'));

-- 12. A removed partner earns nothing more, and nothing back-dated later
update distribution.distributors set status = 'terminated' where id = :'p';
select pg_temp.pay(:cust, 'in_31');
update distribution.distributors set status = 'active' where id = :'p'; select distribution.run_autopilot(true);
select pg_temp.ok('no commission while removed', (select amount = 0 from distribution.commissions where invoice = 'in_31'));

-- 13. What each side sees, and who may call what
select pg_temp.act(:partner, 'aal1');
select distribution.portal_overview() as portal \gset
select pg_temp.ok('the partner sees money by currency and each payment', jsonb_array_length((:'portal'::jsonb) -> 'money') > 0 and jsonb_array_length((:'portal'::jsonb) -> 'payments') > 0);
select pg_temp.act(:admin);
select distribution.admin_overview() as adm \gset
select pg_temp.ok('the admin sees deals, commissions and money by currency', jsonb_array_length((:'adm'::jsonb) -> 'deals') > 0 and jsonb_array_length((:'adm'::jsonb) -> 'commissions') > 0 and jsonb_array_length((:'adm'::jsonb) -> 'money') > 0);
select pg_temp.ok('visitors cannot call any money function', not exists (select 1 from pg_proc p where p.pronamespace = 'distribution'::regnamespace and p.proname <> 'apply' and has_function_privilege('anon', p.oid, 'execute')));
select pg_temp.ok('nobody signed in can call the inside functions', not exists (select 1 from pg_proc p where p.pronamespace = 'distribution'::regnamespace and p.proname like '\_%' and has_function_privilege('authenticated', p.oid, 'execute')));
