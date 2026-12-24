-- Behaviour test for 9500. Run on a local copy only; everything is rolled back.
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
create function pg_temp.u(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.t(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000001' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.s(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000002' || lpad(n::text, 2, '0'))::uuid $$;
-- Signed in as person n, calling one action. The code is this many minutes old; null means no two-step sign-in.
create function pg_temp.act(n int, path text default null, code_age int default 1) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'session_id', pg_temp.s(n), 'role', 'authenticated', 'aal', case when code_age is null then 'aal1' else 'aal2' end,
      'amr', case when code_age is null then '[{"method":"password","timestamp":1}]'::json
        else json_build_array(json_build_object('method', 'password', 'timestamp', extract(epoch from now())::bigint), json_build_object('method', 'totp', 'timestamp', extract(epoch from now() - make_interval(mins => code_age))::bigint)) end)::text, true),
    set_config('request.jwt.claim.sub', pg_temp.u(n)::text, true), set_config('request.path', coalesce('/rpc/' || path, ''), true) $$;
create function pg_temp.role_of(n int) returns text language sql as $$ select role from sysadmin.admins where user_id = pg_temp.u(n) $$;
create function pg_temp.may(n int, path text) returns boolean language plpgsql as $$
begin
  perform pg_temp.act(n, path); perform sysadmin.require_admin(); return true;
exception when sqlstate 'PT403' then return false; end $$;

set local session_replication_role = replica;
insert into auth.users (id, email, email_confirmed_at) select pg_temp.u(n), 'u' || n || '@e.test', now() from generate_series(1, 12) n;
insert into sysadmin.admins (user_id, role) values (pg_temp.u(9), 'owner'), (pg_temp.u(1), 'support'), (pg_temp.u(2), 'billing'), (pg_temp.u(3), 'technical'), (pg_temp.u(4), 'viewer');
insert into public.tenants (id, name) select pg_temp.t(n), 'Co ' || n from generate_series(1, 4) n;
insert into public.tenant_members (tenant_id, user_id, role) values (pg_temp.t(1), pg_temp.u(9), 'owner'), (pg_temp.t(2), pg_temp.u(1), 'viewer'), (pg_temp.t(3), pg_temp.u(5), 'owner'), (pg_temp.t(3), pg_temp.u(3), 'viewer');
insert into auth.mfa_factors (id, user_id, status, factor_type, created_at) select pg_temp.t(50 + n), pg_temp.u(n), 'verified', 'totp', now() - interval '3 days' from generate_series(1, 12) n;
insert into auth.sessions (id, user_id, aal, factor_id) select pg_temp.s(n), pg_temp.u(n), 'aal2', pg_temp.t(50 + n) from generate_series(1, 12) n;
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it


insert into public.tenants (id, name) values (pg_temp.t(5), 'Co 5') on conflict do nothing;
insert into public.tenant_members (tenant_id, user_id, role) values (pg_temp.t(4), pg_temp.u(6), 'owner'), (pg_temp.t(4), pg_temp.u(7), 'viewer');
insert into sysadmin.server_key_functions select 'x', 'x' where false;
insert into platform.company_env (tenant_id, environment, reason, set_by) values (pg_temp.t(3), 'live', 'x', pg_temp.u(9)), (pg_temp.t(4), 'live', 'x', pg_temp.u(9));
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency, quoted_at, stripe_customer, card_last4)
  values (pg_temp.t(3), 'quoted', 10000, 'usd', now(), 'cus_3', '4242'), (pg_temp.t(4), 'quoted', 4900, 'aed', now(), 'cus_4', '4242');
create function pg_temp.next(n int) returns text language plpgsql volatile as $$ begin return (select x ->> 'price_cents' || '-' || (x ->> 'discount_cents') || '-' || (x ->> 'credit_cents') || '=' || (x ->> 'total_cents') from sysadmin.plan_next(pg_temp.t(n), sysadmin.plan_open_invoice(pg_temp.t(n))) x); end $$;
create function pg_temp.credit(n int, cur text default 'usd') returns int language plpgsql volatile as $$ begin return sysadmin.plan_credit_left(pg_temp.t(n), cur); end $$;
create function pg_temp.pay(n int, inv text) returns void language sql as $$ select integrations.plan_billing_prepare(pg_temp.t(n), inv, null); select integrations.plan_billing_record(pg_temp.t(n), 'paid', inv, 'https://r/' || inv, null); $$;
create function pg_temp.due(n int) returns void language sql as $$ update sysadmin.plan_subscriptions set paid_through = now() - interval '1 minute' where tenant_id = pg_temp.t(n) $$;
create function pg_temp.code(j jsonb) returns uuid language sql as $$ select public.platform_plan_code_save(null, j) $$;

-- Who may do what
select pg_temp.ok(pg_temp.may(2, a) and pg_temp.may(9, a) and not pg_temp.may(1, a) and not pg_temp.may(3, a) and not pg_temp.may(4, a), 'owners and billing only: ' || a) from unnest(array['platform_plan_refund', 'platform_plan_credit', 'platform_plan_code_save', 'platform_plan_discount_end']) a;
select pg_temp.ok(pg_temp.may(4, a) and pg_temp.may(2, a) and not pg_temp.may(1, a), 'read only may look, support may not: ' || a) from unnest(array['platform_plan_payments', 'platform_plan_codes']) a;
select pg_temp.ok(not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'), 'not for the app: ' || f) from unnest(array['integrations.plan_billing_prepare(uuid,text,text)', 'integrations.plan_billing_void(uuid,text)',
  'integrations.plan_billing_record(uuid,text,text,text,text)', 'integrations.plan_billing_info(uuid)', 'integrations.plan_refund_record(uuid,text,text,text)', 'integrations.plan_refunds_due()', 'integrations.plan_billing_to_void()', 'integrations.plan_billing_unsure()', 'sysadmin.plan_next(uuid,text)']) f;
select pg_temp.ok(not has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute'), 'signed in only: ' || f) from unnest(array['public.plan_code_use(uuid,text)', 'public.my_upgrade(uuid)', 'public.platform_plan_refund(text,int,text,boolean,uuid)']) f;
select pg_temp.ok(not has_table_privilege('authenticated', 'sysadmin.' || t, 'select'), 'closed table: ' || t) from unnest(array['plan_codes', 'plan_code_uses', 'plan_credits', 'plan_refunds']) t;

-- Making codes
select pg_temp.act(2, 'platform_plan_code_save');
select pg_temp.fails('select pg_temp.code(' || quote_literal(j) || ')', want, 'refuses: ' || want) from (values ('{"code":"ab","percent":10}', '4 to 30'), ('{"code":"GOOD1"}', 'percentage or an amount'), ('{"code":"GOOD1","percent":10,"amount_cents":500,"currency":"usd"}', 'percentage or an amount'),
  ('{"code":"GOOD1","percent":101}', '1 to 100'), ('{"code":"GOOD1","percent":100}', 'how many payments are free'), ('{"code":"GOOD1","amount_cents":500}', 'its currency'), ('{"code":"GOOD1","percent":10,"payments":0}', '1 to 36'), ('{"code":"GOOD1","percent":10,"last_day":"2020-01-01"}', 'has not passed'), ('{"code":"GOOD1","percent":10,"max_companies":0}', 'from 1 to')) v(j, want);
select pg_temp.code('{"code":" save20 ","percent":20,"payments":2,"max_companies":1}') as save20 \gset
select pg_temp.code('{"code":"FREE1","percent":100,"payments":1}'); select pg_temp.code('{"code":"FIVE-USD","amount_cents":500,"currency":"USD"}'); select pg_temp.code('{"code":"OLDCODE","percent":5}') as oldcode \gset
select pg_temp.code(jsonb_build_object('code', 'ONLY4', 'percent', 50, 'only_tenant', pg_temp.t(4))); select pg_temp.code('{"code":"ALMOST","percent":99}');
select public.platform_plan_code_save(:'oldcode', '{"active":false,"percent":90}');
select pg_temp.ok((select not active and percent = 5 from sysadmin.plan_codes where code = 'OLDCODE'), 'a code can be stopped, but not made worth more');
select pg_temp.fails('select pg_temp.code(''{"code":"SAVE20","percent":5}'')', 'already is a code', 'no two codes the same');

-- Using codes
select pg_temp.act(7); select pg_temp.fails('select public.plan_code_use(pg_temp.t(4), ''SAVE20'')', 'owner|manager|admin|access', 'a viewer can''t use a code');
select pg_temp.act(6); select pg_temp.fails('select public.plan_code_use(pg_temp.t(3), ''SAVE20'')', 'owner|manager|admin|access|member', 'nor someone from another company');
select pg_temp.act(5);
select pg_temp.ok(public.plan_code_use(pg_temp.t(3), c) ->> 'problem' like 'That code doesn%', 'refuses ' || c) from unnest(array['NOPE', 'oldcode', 'ONLY4']) c;
select pg_temp.ok(public.plan_code_use(pg_temp.t(3), ' save20') ->> 'problem' is null and pg_temp.next(3) = '10000-2000-0=8000', '20% off');
select pg_temp.ok(public.plan_code_use(pg_temp.t(3), 'FIVE-USD') ->> 'problem' like 'You already have%', 'one discount at a time');
select pg_temp.ok(public.my_upgrade(pg_temp.t(3)) #>> '{discount,payments_left}' = '2' and public.my_upgrade(pg_temp.t(3)) #>> '{next,total_cents}' = '8000' and not public.my_upgrade(pg_temp.t(3)) -> 'next' ? 'code_use', 'the company sees its discount and next payment');
select pg_temp.act(6);
select pg_temp.ok(public.plan_code_use(pg_temp.t(4), 'SAVE20') ->> 'problem' like 'That code doesn%', 'a full code is refused'), pg_temp.ok(public.plan_code_use(pg_temp.t(4), 'FIVE-USD') ->> 'problem' like '%USD%', 'refuses a code in another currency');
select public.plan_code_use(pg_temp.t(4), 'GUESS' || n) from generate_series(1, 9) n;
select pg_temp.ok(public.plan_code_use(pg_temp.t(4), 'ONLY4') ->> 'problem' like 'Too many%', 'guessing stops after 10 wrong codes');
delete from sysadmin.plan_code_tries where true;
select pg_temp.ok(public.plan_code_use(pg_temp.t(4), 'ALMOST') ->> 'problem' is null and pg_temp.next(4) = '4900-4700-0=200', 'a code without an end is never free');
update sysadmin.plan_code_uses set payments_left = 2 where tenant_id = pg_temp.t(4); select pg_temp.ok(pg_temp.next(4) = '4900-4900-0=0', 'a code that ends may make a small rest free'); update sysadmin.plan_code_uses set payments_left = null where tenant_id = pg_temp.t(4);
select pg_temp.act(2, 'platform_plan_discount_end'); select public.platform_plan_discount_end(pg_temp.t(4));
select pg_temp.ok(pg_temp.next(4) = '4900-0-0=4900', 'an admin can end a discount'); select pg_temp.fails('select public.platform_plan_discount_end(pg_temp.t(4))', 'no discount', 'nothing left to end');

-- Credit
select pg_temp.act(2, 'platform_plan_credit');
select pg_temp.fails('select public.platform_plan_credit(pg_temp.t(3), 0, ''why not'', gen_random_uuid())', 'amount', 'no empty credit'), pg_temp.fails('select public.platform_plan_credit(pg_temp.t(3), 500, '' '', gen_random_uuid())', 'Say why', 'needs a reason'),
  pg_temp.fails('select public.platform_plan_credit(pg_temp.t(3), 120001, ''typo'', gen_random_uuid())', '12 months', 'not more than 12 months'), pg_temp.fails('select public.platform_plan_credit(pg_temp.t(3), 2147483647, ''typo'', gen_random_uuid())', '12 months', 'a huge number is refused too'),
  pg_temp.fails('select public.platform_plan_credit(pg_temp.t(3), -1, ''typo'', gen_random_uuid())', 'only 0.00', 'can''t take back what is not there'), pg_temp.fails('select public.platform_plan_credit(pg_temp.t(5), 100, ''typo'', gen_random_uuid())', 'price first', 'needs a price');
select pg_temp.ok(public.platform_plan_credit(pg_temp.t(3), 3000, 'Sorry for the outage', gen_random_uuid()) = 3000 and pg_temp.next(3) = '10000-2000-3000=5000', 'credit comes off after the discount');
select pg_temp.ok(exists (select 1 from crm.notifications where tenant_id = pg_temp.t(3) and title like 'You got 30.00 USD%' and body not like '%outage%'), 'the company is told, without our reason');
select pg_temp.ok(public.platform_plan_credit(pg_temp.t(3), 4950, 'More', gen_random_uuid()) = 7950 and pg_temp.next(3) = '10000-2000-7900=100', 'leaves enough for Stripe to charge');

-- A payment
select pg_temp.ok(x ->> 'total_cents' = '100' and pg_temp.credit(3) = 50, 'the credit is reserved when the invoice is made') from integrations.plan_billing_prepare(pg_temp.t(3), 'in_1', 'https://r/1') x;
select pg_temp.ok(integrations.plan_billing_prepare(pg_temp.t(3), 'in_1', null) ->> 'total_cents' = '100' and pg_temp.credit(3) = 50, 'asking again changes nothing');
select pg_temp.fails('select integrations.plan_billing_prepare(pg_temp.t(3), ''in_2'', null)', 'still open', 'no second invoice beside an open one'), pg_temp.fails('select integrations.plan_billing_prepare(pg_temp.t(4), ''in_1'', null)', 'another company', 'no invoice of another company');
select pg_temp.ok((integrations.plan_billing_info(pg_temp.t(3)) ->> 'last_invoice_current')::boolean and pg_temp.next(3) = '10000-2000-7900=100', 'the open invoice still fits');
select integrations.plan_billing_record(pg_temp.t(3), 'failed', 'in_1', null, 'Card declined');
select pg_temp.ok((integrations.plan_billing_info(pg_temp.t(3)) ->> 'last_invoice_current')::boolean and pg_temp.credit(3) = 50, 'a declined card keeps the invoice and the credit');
select public.platform_plan_credit(pg_temp.t(3), -50, 'Correction', gen_random_uuid());
select pg_temp.ok((integrations.plan_billing_info(pg_temp.t(3)) ->> 'last_invoice_current')::boolean and pg_temp.next(3) = '10000-2000-7900=100' and pg_temp.credit(3) = 0, 'credit left over does not matter to the open invoice');
select public.platform_set_quote(pg_temp.t(3), 12000, 'usd', null) from (select pg_temp.act(2, 'platform_set_quote')) z;
select pg_temp.ok(not (integrations.plan_billing_info(pg_temp.t(3)) ->> 'last_invoice_current')::boolean, 'a new price means a new invoice');
select integrations.plan_billing_void(pg_temp.t(3), 'in_1'), integrations.plan_billing_void(pg_temp.t(3), 'in_1');
select pg_temp.ok(pg_temp.credit(3) = 7900 and (integrations.plan_billing_info(pg_temp.t(3)) ->> 'last_invoice_void')::boolean, 'a cancelled invoice gives the credit back, once');
select integrations.plan_billing_record(pg_temp.t(3), 'failed', 'in_1', null, 'late'); select pg_temp.ok((select status = 'void' from sysadmin.plan_charges where invoice = 'in_1'), 'and stays cancelled');
select pg_temp.fails('select integrations.plan_billing_prepare(pg_temp.t(3), ''in_1'', null)', 'already used', 'a cancelled invoice is not used again');
select pg_temp.pay(3, 'in_2');
select pg_temp.ok(pg_temp.credit(3) = 0 and s.status = 'active' and s.paid_through > now() + interval '27 days' and sysadmin.tenant_plan(pg_temp.t(3)) = 'paid', 'paid: a month, and the credit is used') from sysadmin.plan_subscriptions s where tenant_id = pg_temp.t(3);
select pg_temp.ok(total_cents = 12000 - 2400 - 7900 and paid_at is not null, 'the payment keeps its amounts') from sysadmin.plan_charges where invoice = 'in_2';
select integrations.plan_billing_record(pg_temp.t(3), 'paid', 'in_2', null, null);
select pg_temp.ok((select payments_left = 1 from sysadmin.plan_code_uses where tenant_id = pg_temp.t(3)), 'one discounted payment left, also after a repeat');
select pg_temp.fails('select integrations.plan_billing_prepare(pg_temp.t(3), ''in_3'', null)', 'No payment is due', 'nothing to pay before the month is over');
select pg_temp.due(3); select pg_temp.pay(3, 'in_3'); select pg_temp.due(3); select pg_temp.pay(3, 'in_4');
select pg_temp.ok((select string_agg(discount_cents::text, ',' order by invoice) from sysadmin.plan_charges where invoice in ('in_3', 'in_4')) = '2400,0', 'the discount ends after its payments');
select pg_temp.act(5); select pg_temp.ok(public.plan_code_use(pg_temp.t(3), 'SAVE20') ->> 'problem' is not null, 'a code works once per company');
-- Paid after it was cancelled here
select pg_temp.act(2, 'platform_plan_credit'); select public.platform_plan_credit(pg_temp.t(3), 1000, 'Test', gen_random_uuid()); select pg_temp.due(3);
select integrations.plan_billing_prepare(pg_temp.t(3), 'in_5', null); select integrations.plan_billing_void(pg_temp.t(3), 'in_5'); select integrations.plan_billing_record(pg_temp.t(3), 'paid', 'in_5', null, null);
select pg_temp.ok(pg_temp.credit(3) = 0, 'a cancelled invoice that was paid after all uses its credit');
-- The service from before 9500
select pg_temp.due(4); update sysadmin.plan_subscriptions set status = 'active' where tenant_id = pg_temp.t(4);
select integrations.plan_billing_record(pg_temp.t(4), 'pending', 'in_old', null, null), integrations.plan_billing_record(pg_temp.t(4), 'paid', 'in_old', null, null);
select pg_temp.ok((select status = 'paid' and total_cents is null from sysadmin.plan_charges where invoice = 'in_old'), 'the older service still works');

-- Refunds
select pg_temp.act(2, 'platform_plan_refund', 11); select pg_temp.fails('select public.platform_plan_refund(''in_3'', 100, ''Asked for it'', false, gen_random_uuid())', 'new two-step code', 'needs a new code');
select pg_temp.act(2, 'platform_plan_refund');
select pg_temp.fails('select public.platform_plan_refund(''in_3'', 9601, ''Asked for it'', false, gen_random_uuid())', 'up to 96.00 USD', 'not more than was paid'), pg_temp.fails('select public.platform_plan_refund(''in_3'', 0, ''Asked for it'', false, gen_random_uuid())', 'up to', 'not nothing'),
  pg_temp.fails('select public.platform_plan_refund(''in_3'', -5, ''Asked for it'', false, gen_random_uuid())', 'up to', 'not less than nothing'), pg_temp.fails('select public.platform_plan_refund(''in_3'', 5, '''', false, gen_random_uuid())', 'Say why', 'needs a reason'),
  pg_temp.fails('select public.platform_plan_refund(''in_1'', 5, ''Asked'', false, gen_random_uuid())', 'Only a paid', 'not on a cancelled invoice'), pg_temp.fails('select public.platform_plan_refund(''in_x'', 5, ''Asked'', false, gen_random_uuid())', 'not found', 'not on an unknown one'),
  pg_temp.fails('select public.platform_plan_refund(''in_old'', 5, ''Asked'', false, gen_random_uuid())', 'nothing left', 'not without a known amount');
select public.platform_plan_refund('in_3', 6000, 'Asked for it', false, gen_random_uuid()) as r1 \gset
select pg_temp.fails('select public.platform_plan_refund(''in_3'', 3601, ''Again'', false, gen_random_uuid())', 'up to 36.00', 'waiting refunds count');
select pg_temp.ok(jsonb_array_length(integrations.plan_refunds_due()) = 1, 'the service sees it');
select integrations.plan_refund_record(:'r1', 'waiting', null, 'No answer');
select pg_temp.ok((select status = 'waiting' and error = 'No answer' from sysadmin.plan_refunds where id = :'r1') and jsonb_array_length(integrations.plan_refunds_due()) = 1, 'a try that did not work says why and is tried again');
select integrations.plan_refund_record(:'r1', 'sent', 're_1', null); select pg_temp.ok(jsonb_array_length(integrations.plan_refunds_due()) = 0, 'a sent refund is asked about once an hour');
select integrations.plan_refund_record(:'r1', 'done', 're_1', null), integrations.plan_refund_record(:'r1', 'sent', 're_1', null), integrations.plan_refund_record(:'r1', 'waiting', null, 'no answer');
select pg_temp.ok((select status = 'done' and error is null from sysadmin.plan_refunds where id = :'r1') and (select count(*) = 1 from crm.notifications where tenant_id = pg_temp.t(3) and title = 'Refund of 60.00 USD'), 'done stays done, and the company is told once');
select public.platform_plan_refund('in_3', 3600, 'The rest', true, gen_random_uuid()) as r2 \gset
select pg_temp.ok(status = 'cancelled' and sysadmin.tenant_plan(pg_temp.t(3)) = 'free', 'a refund can stop the plan') from sysadmin.plan_subscriptions where tenant_id = pg_temp.t(3);
select integrations.plan_refund_record(:'r2', 'failed', null, 'No such charge');
select pg_temp.ok(p #>> '{charges,0,company}' is not null and (select x ->> 'refundable_cents' from jsonb_array_elements(p -> 'charges') x where x ->> 'invoice' = 'in_3') = '3600', 'a failed refund can be tried again') from (select pg_temp.act(4, 'platform_plan_payments')) z, public.platform_plan_payments('live') p;
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(public.platform_plan_payments('live') -> 'charges') x where x ->> 'status' = 'void'), 'cancelled invoices are left out');
-- Asked twice after a lost answer
select pg_temp.act(2, 'platform_plan_refund');
select public.platform_plan_refund('in_4', 1000, 'Twice', false, pg_temp.t(90)), public.platform_plan_refund('in_4', 1000, 'Twice', false, pg_temp.t(90));
select pg_temp.ok((select count(*) = 1 from sysadmin.plan_refunds where invoice = 'in_4'), 'the same refund sent twice counts once');
select pg_temp.fails('select public.platform_plan_refund(''in_4'', 2000, ''Twice'', false, pg_temp.t(90))', 'already started', 'and can''t change its amount');
select pg_temp.fails('select public.platform_plan_refund(''in_4'', 2000, ''Twice'', false, null)', 'again', 'needs a request');
delete from sysadmin.plan_refunds where invoice = 'in_4';
-- The bank turns a finished refund down
update sysadmin.plan_refunds set checked_at = now() - interval '2 days' where id = :'r1';
select pg_temp.ok(integrations.plan_refunds_due() @> jsonb_build_array(jsonb_build_object('id', :'r1')), 'a finished refund is looked at again');
update sysadmin.plan_refunds set done_at = now() - interval '31 days' where id = :'r1'; select pg_temp.ok(jsonb_array_length(integrations.plan_refunds_due()) = 0, 'for 30 days');
select integrations.plan_refund_record(:'r1', 'failed', 're_1', 'account closed');
select pg_temp.ok((select status = 'failed' from sysadmin.plan_refunds where id = :'r1') and exists (select 1 from crm.notifications where tenant_id = pg_temp.t(3) and title like '%did not arrive'), 'a refund the bank turned down has failed, and the company hears it');
select integrations.plan_refund_record(:'r1', 'waiting', null, 'x'); select pg_temp.ok((select status = 'failed' from sysadmin.plan_refunds where id = :'r1'), 'failed is final');
select integrations.plan_refund_record(:'r1', 'done', 're_1', null); select pg_temp.ok((select status = 'done' and error is null from sysadmin.plan_refunds where id = :'r1'), 'unless Stripe has it after all');
-- A stopped plan
select pg_temp.ok(paid_through <= now(), 'stopping a plan ends its paid time') from sysadmin.plan_subscriptions where tenant_id = pg_temp.t(3);
insert into sysadmin.plan_charges (invoice, tenant_id, status, total_cents, currency) values ('in_late', pg_temp.t(3), 'pending', 5000, 'usd'); select integrations.plan_billing_record(pg_temp.t(3), 'paid', 'in_late', null, null);
select pg_temp.ok((select status = 'cancelled' from sysadmin.plan_subscriptions where tenant_id = pg_temp.t(3)) and sysadmin.tenant_plan(pg_temp.t(3)) = 'free' and (select status = 'paid' from sysadmin.plan_charges where invoice = 'in_late'), 'a late payment is kept, but does not start the plan again');
select pg_temp.act(2, 'platform_plan_refund'); select pg_temp.ok(public.platform_plan_refund('in_late', 5000, 'Late payment', false, pg_temp.t(91)) = pg_temp.t(91), 'and can be refunded');
delete from sysadmin.plan_refunds where invoice = 'in_late';
select pg_temp.act(5); select pg_temp.ok(jsonb_array_length(public.my_upgrade(pg_temp.t(3)) -> 'refunds') = 1 and public.my_upgrade(pg_temp.t(3))::text not like '%Asked for it%', 'the company sees its refund, not our reason');
-- An open invoice of a stopped plan
select pg_temp.act(2, 'platform_plan_credit'); select pg_temp.due(4); select public.platform_plan_credit(pg_temp.t(4), 1000, 'Test', gen_random_uuid()); select integrations.plan_billing_prepare(pg_temp.t(4), 'in_9', null);
update sysadmin.plan_subscriptions set status = 'cancelled' where tenant_id = pg_temp.t(4);
select pg_temp.ok(integrations.plan_billing_to_void() #>> '{0,invoice}' = 'in_9', 'the open invoice of a stopped plan is to be cancelled');
select integrations.plan_billing_void(pg_temp.t(4), 'in_9'); select pg_temp.ok(jsonb_array_length(integrations.plan_billing_to_void()) = 0 and pg_temp.credit(4, 'aed') = 1000, 'then it is done, and the credit is back');
-- Credit asked twice, and another currency
select pg_temp.act(2, 'platform_plan_credit');
select public.platform_plan_credit(pg_temp.t(4), 500, 'Twice', pg_temp.t(92)); select pg_temp.ok(public.platform_plan_credit(pg_temp.t(4), 500, 'Twice', pg_temp.t(92)) = 1500 and pg_temp.credit(4, 'aed') = 1500, 'the same credit sent twice counts once');
select pg_temp.fails('select public.platform_plan_credit(pg_temp.t(4), 600, ''Twice'', pg_temp.t(92))', 'already saved', 'and can''t change its amount');
select pg_temp.act(2, 'platform_set_quote'); select pg_temp.fails('select public.platform_set_quote(pg_temp.t(4), 2000, ''usd'', null)', '15.00 AED credit', 'no other currency while there is credit');
select pg_temp.act(2, 'platform_plan_credit'); select public.platform_plan_credit(pg_temp.t(4), -1500, 'Other currency', gen_random_uuid());
insert into sysadmin.plan_codes (code, amount_cents, currency) values ('AED-ONLY', 300, 'aed'); insert into sysadmin.plan_code_uses (code_id, tenant_id) select id, pg_temp.t(4) from sysadmin.plan_codes where code = 'AED-ONLY';
select pg_temp.act(2, 'platform_set_quote'); select public.platform_set_quote(pg_temp.t(4), 2000, 'usd', null);
select pg_temp.ok(pg_temp.next(4) = '2000-0-0=2000' and (select ended_at is not null from sysadmin.plan_code_uses u join sysadmin.plan_codes k on k.id = u.code_id where k.code = 'AED-ONLY'), 'then it can, and a fixed discount in the old one ends');
-- A first payment that was cut off
select integrations.plan_billing_prepare(pg_temp.t(4), 'in_cut', null); select pg_temp.ok(jsonb_array_length(integrations.plan_billing_unsure()) = 0, 'a payment just started is left alone');
update sysadmin.plan_charges set created_at = now() - interval '1 hour' where invoice = 'in_cut'; select pg_temp.ok(integrations.plan_billing_unsure() #>> '{0,invoice}' = 'in_cut', 'one that was cut off is checked');
select pg_temp.ok((select count(*) from sysadmin.audit where action like 'plan_%') >= 8, 'everything is in the audit log');
rollback;
