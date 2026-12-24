-- Behaviour test for 9390. Run on a local copy only; everything is rolled back.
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
create function pg_temp.act(n int) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), 'role', 'authenticated')::text, true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), true) $$;
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
\set K 'repeat(''k'', 40)'
create function pg_temp.t(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000001' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.has(n int) returns text language sql as $$ select coalesce(string_agg(problem, ',' order by problem), '') from platform.billing_truth() where tenant_id = pg_temp.t(n) $$;
set local session_replication_role = replica;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000009', 'u9@e.test'), ('00000000-0000-0000-0000-000000000001', 'u1@e.test');
insert into sysadmin.admins (user_id, role) values ('00000000-0000-0000-0000-000000000009', 'owner');
insert into public.tenants (id, name) select pg_temp.t(n), 'Co ' || lpad(n::text, 2, '0') from generate_series(1, 12) n;
insert into public.tenant_members (tenant_id, user_id, role) values (pg_temp.t(1), '00000000-0000-0000-0000-000000000009', 'owner');
insert into platform.company_env (tenant_id, environment, reason, set_by) select pg_temp.t(n), case n when 12 then 'test' else 'live' end, 't', '00000000-0000-0000-0000-000000000009' from generate_series(1, 12) n;
insert into sysadmin.tenant_plans (tenant_id, plan, reason) select pg_temp.t(n), 'paid', case n when 5 then 'grandfathered: x' else 'card subscription' end from unnest(array[2,4,5,6,7,8,9,10,11,12]) n;
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency, card_last4, paid_through, last_error) values
  (pg_temp.t(2), 'active', 4900, 'usd', '4242', now() + interval '9 days', null), (pg_temp.t(3), 'active', 4900, 'usd', '4242', now() + interval '9 days', null),
  (pg_temp.t(4), 'past_due', 4900, 'usd', '4242', now() - interval '3 days', 'Card declined'), (pg_temp.t(6), 'active', 4900, 'usd', null, now() + interval '9 days', null),
  (pg_temp.t(7), 'active', 4900, 'usd', '4242', now() + interval '9 days', null), (pg_temp.t(9), 'active', 4900, 'usd', '4242', now() + interval '9 days', null), (pg_temp.t(12), 'cancelled', 4900, 'usd', '4242', now() - interval '9 days', null);
update public.tenants set is_active = false where id = pg_temp.t(7);
insert into platform.contracts (tenant_id, plan_name, monthly, usd_rate, currency, status, starts_on) values (pg_temp.t(8), 'Pro', 100, 1, 'USD', 'active', current_date - 60), (pg_temp.t(9), 'Pro', 60, 1, 'USD', 'active', current_date - 60), (pg_temp.t(10), 'Pro', 60, 1, 'USD', 'active', current_date - 60);
insert into platform.invoices (tenant_id, environment, status, paid_at) values (pg_temp.t(10), 'live', 'paid', now() - interval '10 days');
insert into sysadmin.plan_charges (invoice, tenant_id, status, updated_at) values ('i1', pg_temp.t(1), 'pending', now() - interval '2 days'), ('i2', pg_temp.t(2), 'pending', now());
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it

select pg_temp.ok(pg_temp.has(n) = p, what || ' [' || pg_temp.has(n) || ']') from (values
  (1, 'charge_stuck', 'a charge that never finished'), (2, '', 'paying and on the paid plan is fine'), (3, 'pays_but_free', 'pays but is on the free plan'), (4, 'payment_late', 'payment late'),
  (5, 'paid_plan_no_payment', 'here before the free plan'), (6, 'no_card', 'no card kept'), (7, 'charged_while_closed', 'charged while suspended'), (8, 'contract_unpaid', 'contract with no payment'),
  (9, 'price_differs', 'contract and card price differ'), (10, '', 'contract with a paid bill is fine'), (11, 'paid_plan_no_payment', 'paid plan and nothing behind it'), (12, 'paid_plan_no_payment', 'a cancelled subscription left on the paid plan')) v(n, p, what);
select pg_temp.ok((select detail like '%Card declined%' from platform.billing_truth() where problem = 'payment_late'), 'shows the card error');

select pg_temp.act(1);
select pg_temp.fails('select public.platform_billing_truth()', '.', 'only platform admins read it');
select pg_temp.fails(format('select public.platform_billing_agree(%L, ''Friend'')', pg_temp.t(11)), '.', 'only platform admins agree');
select set_config('request.jwt.claims', '{"sub": "00000000-0000-0000-0000-000000000009", "role": "authenticated", "aal": "aal2"}', true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', true);
select pg_temp.ok((x->>'checked')::int = 11 and x->'problems'->0->>'serious' = 'true' and x::text not like '%Co 12%', 'live only, serious first') from public.platform_billing_truth() x;
select public.platform_billing_agree(pg_temp.t(11), 'Founding partner', current_date + 30);
select pg_temp.ok(pg_temp.has(11) = '', 'an agreement settles it');
select pg_temp.fails(format('select public.platform_billing_agree(%L, ''Friend'', current_date - 1)', pg_temp.t(11)), 'not passed', 'refuses a past day'), pg_temp.fails(format('select public.platform_billing_agree(%L, ''x'')', pg_temp.t(11)), 'Say why', 'needs a reason');
update platform.billing_agreements set until = current_date - 1 where true;
select pg_temp.ok((select detail like 'The agreement to be free ended%' from platform.billing_truth() where tenant_id = pg_temp.t(11)), 'until it ends');
select public.platform_billing_agree(pg_temp.t(11), '');
select pg_temp.ok(not exists (select 1 from platform.billing_agreements) and exists (select 1 from sysadmin.audit where action = 'billing_agreement'), 'can be removed, and is written down');

select platform.billing_truth_daily() as r \gset
select pg_temp.ok(:'r' = '4' and (select count(*) = 1 from crm.notifications), 'the morning check sends one alert for the serious ones');
select platform.billing_truth_daily() as r \gset
select pg_temp.ok(:'r' = '0' and (select count(*) = 1 from crm.notifications), 'and does not repeat it');
update sysadmin.tenant_plans set plan = 'paid' where false; insert into sysadmin.tenant_plans (tenant_id, plan) values (pg_temp.t(3), 'paid'); select platform.billing_truth_daily(); delete from sysadmin.tenant_plans where tenant_id = pg_temp.t(3);
select pg_temp.ok(platform.billing_truth_daily() = 1, 'a problem that was solved and returns is new again');
rollback;
