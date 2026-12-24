-- Behaviour test for 9501. Run on a local copy only; everything is rolled back.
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
insert into platform.company_env (tenant_id, environment, reason, set_by) values (pg_temp.t(3), 'live', 'x', pg_temp.u(9)), (pg_temp.t(4), 'live', 'x', pg_temp.u(9));
insert into sysadmin.plan_subscriptions (tenant_id, status, amount_cents, currency, quoted_at, stripe_customer, card_last4)
  values (pg_temp.t(3), 'quoted', 10000, 'usd', now(), 'cus_3', '4242'), (pg_temp.t(4), 'quoted', 4900, 'aed', now(), 'cus_4', '4242');
create function pg_temp.pay(n int, inv text) returns void language sql as $$ select integrations.plan_billing_prepare(pg_temp.t(n), inv, null); select integrations.plan_billing_record(pg_temp.t(n), 'paid', inv, 'https://r/' || inv, null); $$;

-- Who may call it
select pg_temp.ok(not has_function_privilege('anon', 'integrations.plan_refund_approval(uuid,text,text)', 'execute') and not has_function_privilege('authenticated', 'integrations.plan_refund_approval(uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'integrations.plan_refunds_due()', 'execute'), 'only the service follows approvals');
select pg_temp.ok(not has_function_privilege('anon', 'public.platform_plan_payments(text)', 'execute') and has_function_privilege('authenticated', 'public.platform_plan_payments(text)', 'execute'), 'the payments list keeps its rights');
select pg_temp.ok((select count(*) = 1 from sysadmin.server_key_functions where service = 'billing' and fn = 'integrations.plan_refund_approval'), 'the service key may call it');

-- A held refund
select pg_temp.pay(3, 'in_1'); select pg_temp.act(2, 'platform_plan_refund');
select public.platform_plan_refund('in_1', 4000, 'Asked for it', false, pg_temp.t(90)) as r \gset
create function pg_temp.view() returns jsonb language plpgsql volatile as $$ begin perform pg_temp.act(4, 'platform_plan_payments');
  return public.platform_plan_payments('live') #> '{charges,0}'; end $$;
select integrations.plan_refund_record(:'r', 'waiting', null, 'No answer');
select integrations.plan_refund_approval(:'r', 'apreq_test_1', null);
select pg_temp.ok(integrations.plan_refunds_due() #>> '{0,approval}' = 'apreq_test_1' and pg_temp.view() #>> '{refunds,0,error}' is null, 'the request is remembered and an older error goes away');
select integrations.plan_refund_approval(:'r', 'apreq_test_1', 'https://dashboard.stripe.com/a/1');
select pg_temp.ok(pg_temp.view() #>> '{refunds,0,approval_url}' = 'https://dashboard.stripe.com/a/1' and pg_temp.view() ->> 'refundable_cents' = '6000', 'the admin sees where to approve it, and the money stays set aside');
select integrations.plan_refund_approval(:'r', 'apreq_test_1', null); select pg_temp.ok(pg_temp.view() #>> '{refunds,0,approval_url}' like '%/a/1', 'a look without a page keeps the page');
select integrations.plan_refund_approval(:'r', 'apreq_test_1', u) from unnest(array['javascript:alert(1)', 'https://dashboard.stripe.com.bad.test/', 'http://dashboard.stripe.com/x']) u;
select pg_temp.ok(pg_temp.view() #>> '{refunds,0,approval_url}' like '%/a/1', 'only pages of Stripe itself');
select pg_temp.fails(format('select integrations.plan_refund_approval(%L, ''x y'', null)', :'r'), 'check constraint', 'only a real request id');
select integrations.plan_refund_approval(:'r', 'apreq_test_2', null); select pg_temp.ok(pg_temp.view() #>> '{refunds,0,approval_url}' is null, 'another request never keeps the old page');
-- Turned down: the money can be refunded again
select integrations.plan_refund_record(:'r', 'failed', null, 'It was turned down in Stripe.');
select pg_temp.ok(pg_temp.view() #>> '{refunds,0,status}' = 'failed' and pg_temp.view() #>> '{refunds,0,error}' = 'It was turned down in Stripe.' and pg_temp.view() ->> 'refundable_cents' = '10000', 'a refund turned down in Stripe has failed and can be started again');
select integrations.plan_refund_approval(:'r', 'apreq_test_3', null); select pg_temp.ok((select approval = 'apreq_test_2' and status = 'failed' from sysadmin.plan_refunds where id = :'r'), 'an ended refund is left alone');
select pg_temp.ok(jsonb_array_length(integrations.plan_refunds_due()) = 0, 'and is not asked about any more');
-- The company never sees any of it
select pg_temp.act(2, 'platform_plan_refund'); select public.platform_plan_refund('in_1', 1000, 'Again', false, pg_temp.t(91)) as r2 \gset
select integrations.plan_refund_approval(:'r2', 'apreq_test_4', 'https://dashboard.stripe.com/a/4');
select pg_temp.act(5); select pg_temp.ok(public.my_upgrade(pg_temp.t(3))::text not like '%apreq%' and public.my_upgrade(pg_temp.t(3))::text not like '%dashboard.stripe%', 'the company does not see the approval');
rollback;
