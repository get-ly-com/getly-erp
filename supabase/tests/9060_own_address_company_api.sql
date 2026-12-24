-- Behaviour test for 9060. Run on a local copy only; everything is rolled back.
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
create function pg_temp.act(n int) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), 'role', 'authenticated', 'aal', 'aal2')::text, true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), true) $$;
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
\set K 'repeat(''k'', 40)'
insert into auth.users (id, email) select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n || '@e.test' from generate_series(1, 9) n;
insert into sysadmin.admins (user_id, role) values ('00000000-0000-0000-0000-000000000009', 'owner');
set local session_replication_role = replica;
insert into public.tenants (id, name) values (:A, 'Alpha'), (:B, 'Beta');
insert into public.tenant_members (tenant_id, user_id, role) values (:A, '00000000-0000-0000-0000-000000000001', 'owner'), (:A, '00000000-0000-0000-0000-000000000002', 'viewer'), (:B, '00000000-0000-0000-0000-000000000003', 'owner');
set local session_replication_role = origin;

-- Own address
select pg_temp.act(1);
select pg_temp.fails(format('select core.app_domain_save(%L, %L)', :A, 'app.alpha.test'), 'not available', 'own address is off until released');
update platform.feature_flags set rollout = 'all' where key = 'app.own_domain';
select pg_temp.fails(format('select core.app_domain_save(%L, %L)', :A, d), p, 'refuses ' || d) from (values ('alpha', 'full address'), ('app.erpjoy.com', 'your business owns'), ('x.vercel.app', 'your business owns'), ('a b.test.com', 'full address')) v(d, p);
select core.app_domain_save(:A, 'https://App.Alpha.com/login') as d \gset
select pg_temp.ok(:'d'::jsonb->>'domain' = 'app.alpha.com' and :'d'::jsonb->>'status' = 'pending' and :'d'::jsonb->>'proof_name' = '_erpjoy.app.alpha.com' and length(:'d'::jsonb->>'proof') = 39, 'saves a clean address with a secret text');
select core.app_domain_save(:A, 'app.alpha.com')->>'proof' as p2 \gset
select pg_temp.ok(:'p2' = :'d'::jsonb->>'proof', 'saving the same address keeps the secret text');
select pg_temp.ok(public.app_by_domain('app.alpha.com') is null, 'an unproven address opens nothing');
select pg_temp.fails(format('select public.srv_app_domain_checked(%L, %L, %L, true, true, null)', 'wrong', :A, 'app.alpha.com'), 'not switched on', 'the browser cannot say an address is proven');
select public.srv_app_domain_checked(:K, :A, 'app.alpha.com', false, true, 'Text missing')->>'status' as s \gset
select pg_temp.ok(:'s' = 'pending', 'pointing here without proof is not enough');
select public.srv_app_domain_checked(:K, :A, 'app.alpha.com', true, true, 'ok')->>'status' as s \gset
select pg_temp.ok(:'s' = 'live', 'proven and pointing here goes live');
select pg_temp.ok(public.app_by_domain('APP.alpha.com') = '{"company": "Alpha"}', 'a live address gives the company name and nothing else');
select pg_temp.ok(public.own_address_ok('app.alpha.com') and not public.own_address_ok('app.other.com'), 'the company''s own people may stay signed in at its address');
insert into public.tenant_members (tenant_id, user_id, role) values (:B, '00000000-0000-0000-0000-000000000002', 'viewer');
select pg_temp.act(2);
select pg_temp.ok(not public.own_address_ok('app.alpha.com'), 'someone who also works in another company may not');
insert into platform.account_tenants (account_id, tenant_id) values ('00000000-0000-0000-0000-0000000000f1', :A), ('00000000-0000-0000-0000-0000000000f1', :B);
select pg_temp.ok(public.own_address_ok('app.alpha.com'), 'unless both companies belong to the same customer');
delete from platform.account_tenants where account_id = '00000000-0000-0000-0000-0000000000f1'; delete from public.tenant_members where tenant_id = :B and user_id = '00000000-0000-0000-0000-000000000002';
select pg_temp.act(9);
select pg_temp.ok(not public.own_address_ok('app.alpha.com') and not has_function_privilege('anon', 'public.own_address_ok(text)', 'execute'), 'and never an ErpJoy admin');
select pg_temp.act(2);
select pg_temp.fails(format('select core.app_domain(%L)', :A), 'owners and admins', 'a viewer cannot see it');
select pg_temp.act(3);
select pg_temp.fails(format('select core.app_domain(%L)', :A), 'not found', 'another company cannot see it');
select pg_temp.fails(format('insert into commerce.shop_domains (tenant_id, domain) values (%L, %L)', :B, 'app.alpha.com'), 'already opens', 'a shop cannot take a live app address');
select core.app_domain_save(:B, 'app.alpha.com') is not null as x \gset
select pg_temp.ok((select status from core.app_domains where tenant_id = :A) = 'live', 'asking for a taken address changes nothing for its owner');
select public.srv_app_domain_checked(:K, :B, 'app.alpha.com', true, true, 'ok')->>'status' as s \gset
select pg_temp.ok(:'s' = 'live' and (select status from core.app_domains where tenant_id = :A) = 'problem' and public.app_by_domain('app.alpha.com')->>'company' = 'Beta', 'the new proven owner of a domain gets it');
update platform.feature_flags set rollout = 'off' where key = 'app.own_domain';
select pg_temp.ok(public.app_by_domain('app.alpha.com') is null, 'switching the feature off stops the address');
select core.app_domain_save(:B, '') as x \gset
select pg_temp.ok(not exists (select 1 from core.app_domains where tenant_id = :B), 'an address can be removed even when the feature is off');

-- Company API
select pg_temp.fails('select public.platform_api_client_create(''X key'', array[''read''], ''live'', 5)', 'admin|allowed|not found', 'only platform admins make keys');
select pg_temp.act(9);
select pg_temp.fails('select public.platform_api_client_create(''X key'', array[''delete''], ''live'', 5)', 'may do', 'unknown rights are refused');
select public.platform_api_client_create('Reseller', array['read', 'create', 'plan', 'status'], 'test', 2) as k \gset
select public.platform_api_client_create('Other', array['read'], 'live', 2) as o \gset
select pg_temp.ok(not exists (select 1 from platform.api_clients c where to_jsonb(c)::text like '%' || (:'k'::jsonb->>'key') || '%') and public.platform_api_clients()::text not like '%key_hash%', 'the key itself is never stored or shown again');
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
\set KEY '(:''k''::jsonb->>''key'')'
\set OTHER '(:''o''::jsonb->>''key'')'
select pg_temp.ok((public.companies_api(repeat('x', 74), 'list')->>'status')::int = 401 and (public.companies_api(null, 'list')->>'status')::int = 401, 'a wrong key gets nothing');
select public.companies_api(:KEY, 'create', null, '{"name":"Shiny Homes","owner_email":"U4@e.test","external_id":"c-1"}') as r \gset
select pg_temp.ok((:'r'::jsonb->>'status')::int = 201 and :'r'::jsonb#>>'{body,plan}' = 'free' and :'r'::jsonb#>>'{body,environment}' = 'test' and :'r'::jsonb#>>'{body,owner,joined}' = 'false', 'makes a free test company with a waiting owner');
select :'r'::jsonb#>>'{body,id}' as cid \gset
select public.companies_api(:KEY, 'create', null, '{"name":"Shiny Homes","owner_email":"u4@e.test","external_id":"c-1"}') as r2 \gset
select pg_temp.ok((:'r2'::jsonb->>'status')::int = 200 and :'r2'::jsonb#>>'{body,id}' = :'cid', 'the same request twice makes one company');
select pg_temp.ok((public.companies_api(:KEY, 'create', null, '{"name":"X","owner_email":"a@b.co"}')->>'status')::int = 400 and (public.companies_api(:KEY, 'create', null, '{"name":"Xx","owner_email":"nope"}')->>'status')::int = 400, 'checks name and email');
select pg_temp.ok((public.companies_api(:OTHER, 'get', :'cid')->>'status')::int = 404 and (public.companies_api(:KEY, 'get', :A)->>'status')::int = 404 and (public.companies_api(:KEY, 'update', :A, '{"status":"suspended"}')->>'status')::int = 404, 'a key cannot see or touch companies it did not make');
select pg_temp.ok((public.companies_api(:OTHER, 'create', null, '{"name":"Xx","owner_email":"a@b.co"}')->>'status')::int = 403, 'a read key cannot create');
select public.companies_api(:KEY, 'update', :'cid', '{"plan":"paid","status":"suspended"}') as u \gset
select pg_temp.ok(:'u'::jsonb#>>'{body,plan}' = 'paid' and :'u'::jsonb#>>'{body,status}' = 'suspended', 'changes plan and status');
select public.companies_api(:KEY, 'update', :'cid', '{"status":"active","space_gb":20}') as u \gset
select pg_temp.ok((:'u'::jsonb->>'status')::int = 403 and (select is_active from public.tenants where id = :'cid') = false, 'one refused change stops the whole request');
select pg_temp.ok((public.companies_api(:KEY, 'update', :'cid', '{"name":"Hacked"}')->>'status')::int = 400 and (public.companies_api(:KEY, 'update', :'cid', '{"status":null}')->>'status')::int = 400 and (public.companies_api(:KEY, 'update', :'cid', '{"plan":"gold"}')->>'status')::int = 400, 'unknown changes are refused');
select public.companies_api(:KEY, 'update', :'cid', '{"status":"active"}') as u \gset
select pg_temp.ok(:'u'::jsonb#>>'{body,status}' = 'active', 'a key can reopen a company it suspended');
update public.tenants set is_active = false where id = :'cid';
select pg_temp.ok((public.companies_api(:KEY, 'update', :'cid', '{"status":"active"}')->>'status')::int = 409, 'but not one ErpJoy suspended');
update public.tenants set is_active = true where id = :'cid';
update sysadmin.tenant_plans set reason = 'Paid by card' where tenant_id = :'cid';
select pg_temp.ok((public.companies_api(:KEY, 'update', :'cid', '{"plan":"free"}')->>'status')::int = 409, 'nor change a plan the customer pays for');
select public.companies_api(:KEY, 'create', null, '{"name":"Second","owner_email":"u5@e.test"}')->>'status' as s \gset
select pg_temp.ok(:'s' = '201' and (public.companies_api(:KEY, 'create', null, '{"name":"Third","owner_email":"u5@e.test"}')->>'status')::int = 403, 'stops at the company limit');
select pg_temp.ok(jsonb_array_length(public.companies_api(:KEY, 'list')#>'{body,companies}') = 2 and jsonb_array_length(public.companies_api(:OTHER, 'list')#>'{body,companies}') = 0, 'lists only its own companies');
select pg_temp.ok((select count(*) from sysadmin.audit where detail->>'by_api_key' = 'Reseller') = 5 and not exists (select 1 from sysadmin.audit where detail::text like '%u4@e.test%'), 'every change is in the admin record, without the owner’s email');

-- The owner joins
select pg_temp.act(5);
select pg_temp.fails(format('select public.accept_invite(%L)', (select id from public.tenant_invites where tenant_id = :'cid')), 'not found', 'only the invited email can take the company');
select pg_temp.act(4);
select public.accept_invite((select id from public.tenant_invites where tenant_id = :'cid')) as j \gset
select pg_temp.ok((select role from public.tenant_members where tenant_id = :'cid') = 'owner', 'the owner joins as owner');
insert into public.tenant_invites (tenant_id, email, role) values (:'cid', 'u6@e.test', 'owner');
select pg_temp.act(6);
select pg_temp.fails(format('select public.accept_invite(%L)', (select id from public.tenant_invites where email = 'u6@e.test')), 'already has an owner', 'there is no second owner by invitation');
select pg_temp.ok((public.companies_api(:KEY, 'update', :'cid', '{"owner_email":"new@e.test"}')->>'status')::int = 409, 'the owner cannot be swapped after joining');
delete from public.tenant_members where tenant_id = :'cid';
select pg_temp.ok((public.companies_api(:KEY, 'update', :'cid', '{"owner_email":"new@e.test"}')->>'status')::int = 409, 'nor after that owner is gone');
update public.srv_rate_buckets set hits = 60 where bucket like 'companies_api:%';
select pg_temp.ok((public.companies_api(:KEY, 'list')->>'status')::int = 429, 'stops at 60 calls a minute');
delete from public.srv_rate_buckets;
select pg_temp.act(9);
select public.platform_api_client_revoke((:'k'::jsonb->>'id')::uuid);
select pg_temp.ok((public.companies_api(:KEY, 'list')->>'status')::int = 401, 'a revoked key stops at once');
delete from sysadmin.admins;
select pg_temp.ok((public.companies_api(:OTHER, 'list')->>'status')::int = 401, 'a key stops when its maker is no longer an admin');
select pg_temp.ok(not has_function_privilege('anon', 'public.platform_api_client_create(text,text[],text,integer)', 'execute') and not has_function_privilege('authenticated', 'platform.api_company_create(platform.api_clients,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.platform_set_tenant_plan(uuid,text,text)', 'execute') and not has_table_privilege('authenticated', 'platform.api_clients', 'select') and has_function_privilege('anon', 'public.companies_api(text,text,uuid,jsonb)', 'execute'), 'rights are as intended');
rollback;
