-- Behaviour test for 9040. Run on a local copy only; everything is rolled back.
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
create function pg_temp.act(u uuid) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true), set_config('request.jwt.claim.sub', u::text, true) $$;
create function pg_temp.co(n text) returns jsonb language sql as $$ select c from jsonb_array_elements(public.platform_company_profit('live')->'companies') c where c->>'name' = n $$;
\set admin '''00000000-0000-0000-0000-0000000000a9'''
\set owner '''00000000-0000-0000-0000-0000000000a1'''
\set L '''00000000-0000-0000-0000-00000000000a'''
\set M '''00000000-0000-0000-0000-00000000000b'''
\set S '''00000000-0000-0000-0000-00000000000c'''
\set T '''00000000-0000-0000-0000-00000000000d'''
insert into auth.users (id, email) values (:admin, 'admin@e.test'), (:owner, 'owner@a.test');
insert into sysadmin.admins (user_id, role) values (:admin, 'owner');
set local session_replication_role = replica;
insert into public.tenants (id, name) values (:L, 'Live A'), (:M, 'Live B'), (:S, 'Template'), (:T, 'Test T');
insert into public.tenant_members (tenant_id, user_id, role) values (:L, :owner, 'owner');
set local session_replication_role = origin;
insert into platform.company_env values (:S, 'test'), (:T, 'test');

-- Who may ask
select pg_temp.act(:owner);
select pg_temp.fails($$select public.platform_company_profit()$$, 'Not found', 'only platform admins see profit');
select pg_temp.fails($$select public.platform_setup_copy('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000a', '{roles}')$$, 'Not found', 'only platform admins copy setups');
select pg_temp.act(:admin);

-- Profit
insert into platform.contracts (tenant_id, monthly, usd_rate, status) values (:L, 200, 0.5, 'active'), (:L, 999, 1, 'ended');
insert into core.ai_usage (tenant_id, provider_cost_usd, charge_usd, created_at) values (:L, 4, 10, now()), (:L, 50, 50, now() - interval '40 days');
insert into core.msg_outbox (tenant_id, channel, simulated, sent_at) values (:L, 'email', false, now()), (:L, 'email', true, now()), (:L, 'email', false, null), (:L, 'sms', false, now());
insert into marketing.sms_messages (tenant_id, segments, sent_at) values (:L, 3, now());
insert into storage.objects (bucket_id, name, metadata) values ('docs-files', '00000000-0000-0000-0000-00000000000a/f', '{"size":2147483648}'), ('docs-files', 'notacompany/f', '{"size":1}');
insert into platform.usage_daily (tenant_id, feature_key, day, actions) values (:L, 'x', current_date, 30), (:M, 'x', current_date, 10);
select pg_temp.ok((pg_temp.co('Live A')->>'revenue')::numeric = 110, 'income is the active contract in dollars plus AI charged in 30 days');
select pg_temp.ok(pg_temp.co('Live A')->'shared_cost' = 'null', 'fees nobody entered are unknown, not free');
select pg_temp.ok(pg_temp.co('Live A')->'profit' = 'null' and pg_temp.co('Live A')->'messages_cost' = 'null', 'a cost nobody entered leaves the profit unknown');
select pg_temp.ok((pg_temp.co('Live A')->>'texts')::int = 4 and (pg_temp.co('Live A')->>'emails')::int = 1, 'only messages really sent are counted, long texts by their parts');
select public.platform_unit_cost_save('email', 0.001), public.platform_unit_cost_save('sms', 0.05), public.platform_unit_cost_save('storage_gb', 0.02);
insert into platform.cost_months values (date_trunc('month', current_date)::date, 'hosting', 40), (date_trunc('month', current_date)::date, 'payment_fees', 2);
select pg_temp.ok((pg_temp.co('Live A')->>'shared_cost')::numeric between 30 and 32.5, 'common costs are shared by use of the app');
select pg_temp.ok((pg_temp.co('Live A')->>'profit')::numeric = round(110 - 4 - 0.201 - 0.04 - (pg_temp.co('Live A')->>'shared_cost')::numeric, 2), 'profit is income less every cost');
select pg_temp.ok((pg_temp.co('Live B')->>'profit')::numeric = -10, 'a free company shows what it costs us');
insert into core.ai_usage (tenant_id, provider_cost_usd, charge_usd, created_at) values (:M, 0, 330, now());
select pg_temp.ok((pg_temp.co('Live A')->>'shared_cost')::numeric = 30.5 and (pg_temp.co('Live B')->>'shared_cost')::numeric = 11.5, 'card fees are split by what each company pays, and add up to the real fee');
select pg_temp.fails($$select public.platform_unit_cost_save('email', -1)$$, 'amount', 'a negative cost is refused');
select pg_temp.ok((select count(*) from sysadmin.audit where action = 'unit_cost') = 3, 'changes to costs are recorded');

-- File space
select pg_temp.ok(docs.space_limit(:L) = 5368709120, 'everyone starts at 5 GB, as before');
select pg_temp.act(:owner);
select pg_temp.ok((docs.upload_start(:L, 'a.pdf', 1000)->>'path') is not null, 'an upload inside the limit works');
select pg_temp.act(:admin);
select public.platform_storage_company_save(:L, 1.5, 'Small trial');
select pg_temp.act(:owner);
select pg_temp.fails($$select docs.upload_start('00000000-0000-0000-0000-00000000000a', 'a.pdf', 1000)$$, 'used its 1.5 GB', 'one company can have its own limit');
select pg_temp.ok((docs.space_status(:L)->>'limit')::bigint = 1610612736, 'the company can see its limit');
select pg_temp.fails($$select docs.space_status('00000000-0000-0000-0000-00000000000b')$$, 'Not found', 'but not another company''s');
select pg_temp.act(:admin);
select public.platform_storage_company_save(:L, null, null), public.platform_storage_plan_save('free', 10);
select pg_temp.ok(docs.space_limit(:L) = 10737418240, 'without its own limit a company follows its plan');
select pg_temp.fails($$select public.platform_storage_company_save('00000000-0000-0000-0000-00000000000a', 9, '')$$, 'why', 'a special limit needs a reason');
select pg_temp.fails($$select public.platform_storage_plan_save('gold', 9)$$, 'Unknown plan', 'an unknown plan is refused');

-- Copying a setup
insert into accounting.accounts (tenant_id, code, name, type) values (:S, '1000', 'Bank', 'asset'), (:S, '4000', 'Sales', 'revenue'), (:T, '1000', 'My bank', 'asset');
insert into hr.departments (tenant_id, name) values (:S, 'Sales'), (:S, 'Field'), (:T, 'SALES');
insert into inventory.categories (id, tenant_id, name) values ('00000000-0000-0000-0000-0000000000c5', :S, 'Soap');
insert into inventory.items (tenant_id, sku, name, quantity, price, category_id, barcode) values (:S, 'S1', 'Soap bar', 50, 3, '00000000-0000-0000-0000-0000000000c5', '111'), (:T, 'T1', 'Other', 5, 1, null, '111');
insert into field.pb_services (tenant_id, code, name, family, tier) values (:S, 'P1', 'Clean', 'Cleaning', 'good'), (:T, 'P9', 'Old clean', 'cleaning', 'good');
insert into access.roles (id, tenant_id, name, tier, inherits_from) values ('00000000-0000-0000-0000-0000000000e5', :S, 'Lead', 'manager', null), ('00000000-0000-0000-0000-0000000000e6', :S, 'Helper', 'staff', '00000000-0000-0000-0000-0000000000e5');
select pg_temp.ok(public.platform_setup_copy(:S, :T, '{accounts,departments,items,roles,price_book,nonsense}')->>'status' = 'done', 'a test company is filled at once');
select pg_temp.ok((select name from accounting.accounts where tenant_id = :T and code = '1000') = 'My bank' and (select count(*) from accounting.accounts where tenant_id = :T) = 2, 'only what is missing is added');
select pg_temp.ok((select count(*) from hr.departments where tenant_id = :T) = 2, 'the same name in capitals counts as the same');
select pg_temp.ok((select i.quantity = 0 and i.barcode is null and c.tenant_id = :T from inventory.items i join inventory.categories c on c.id = i.category_id where i.tenant_id = :T and i.sku = 'S1'), 'items arrive with no stock, in the right company''s category, with no clashing barcode');
select pg_temp.ok((select p.name from access.roles r join access.roles p on p.id = r.inherits_from where r.tenant_id = :T and r.name = 'Helper' and p.tenant_id = :T) = 'Lead', 'copied roles follow each other, not the source company');
select pg_temp.ok(public.platform_setup_copy(:S, :T, '{accounts,items,roles,price_book}')->'copied' = '{"accounts":0,"items":0,"roles":0,"price_book":0}', 'copying twice adds nothing');
select pg_temp.fails($$select public.platform_setup_copy('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000a', '{items}')$$, 'never given to another', 'one customer''s setup cannot go to another');
insert into platform.company_env values (:M, 'test'); insert into public.tenant_members (tenant_id, user_id, role) values (:M, :owner, 'owner');
select pg_temp.fails($$select public.platform_setup_copy('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000d', '{items}')$$, 'never given to another', 'marking a customer''s company as test does not open its setup');
insert into sandbox.test_companies (test_tenant_id, source_tenant_id) values (:T, :L);
select pg_temp.ok(not core.setup_source_ok(:T, :M) and core.setup_source_ok(:S, :M), 'nor does a practice copy of a customer');
select pg_temp.fails($$select public.platform_setup_copy('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000c', '{items}')$$, 'two different', 'a company is not copied into itself');
select pg_temp.ok(public.platform_setup_copy(:S, :L, '{accounts,items}', 'For your start')->>'status' = 'waiting', 'a live company is asked first');
select pg_temp.ok(not exists (select 1 from inventory.items where tenant_id = :L) and (select count(*) from sysadmin.told where tenant_id = :L) = 1, 'nothing is added until its owner agrees, and they are told');
select pg_temp.fails($$select public.platform_setup_copy('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000a', '{items}')$$, 'already waiting', 'one offer at a time');
select pg_temp.ok(core.setup_offers(:L) = '[]'::jsonb, 'an admin cannot answer for the owner');
select pg_temp.fails($$select core.setup_offer_decide('00000000-0000-0000-0000-00000000000a', (select id from sysadmin.setup_copies where status = 'waiting'), true)$$, 'Only an owner', 'nor decide');
select pg_temp.act(:owner);
select pg_temp.ok((core.setup_offers(:L)->0->'parts'->>'items')::int = 1, 'the owner sees what is offered');
select core.setup_offer_decide(:L, (select id from sysadmin.setup_copies where status = 'waiting'), true);
select pg_temp.ok((select count(*) from inventory.items where tenant_id = :L) = 1 and (select count(*) from accounting.accounts where tenant_id = :L) = 2, 'on yes it is added');
select pg_temp.fails($$select core.setup_offer_decide('00000000-0000-0000-0000-00000000000a', (select id from sysadmin.setup_copies where target_id = '00000000-0000-0000-0000-00000000000a'), true)$$, 'no longer open', 'an offer is answered once');
select pg_temp.act(:admin);
select public.platform_setup_copy(:S, :L, '{services}'); select pg_temp.act(:owner);
select core.setup_offer_decide(:L, (select id from sysadmin.setup_copies where status = 'waiting'), false);
select pg_temp.ok((select status from sysadmin.setup_copies where target_id = :L and parts = '{services}') = 'refused', 'on no nothing is added');

select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.proname ~ '^(platform_(setup|storage|unit_cost|company_profit)|setup_|space_(limit|check|status))' and n.nspname in ('public', 'core', 'docs') and has_function_privilege('anon', p.oid, 'execute')), 'nothing here is open to visitors');
select pg_temp.ok(not has_function_privilege('authenticated', 'core.setup_copy_run(uuid,uuid)', 'execute') and not has_function_privilege('authenticated', 'core.setup_counts(uuid)', 'execute') and not has_function_privilege('authenticated', 'docs.space_limit(uuid)', 'execute'), 'inner functions are closed to signed-in people');
rollback;
