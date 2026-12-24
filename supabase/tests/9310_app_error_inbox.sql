-- Behaviour test for 9310. Run on a local copy only; everything is rolled back.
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
set local session_replication_role = replica;
insert into auth.users (id, email) select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n || '@e.test' from generate_series(1, 9) n;
insert into sysadmin.admins (user_id, role) values ('00000000-0000-0000-0000-000000000009', 'owner');
insert into public.tenants (id, name) select ('00000000-0000-0000-0000-00000000000' || x)::uuid, 'Company ' || x from unnest(array['a','b','c','d']) x;
insert into public.tenant_members (tenant_id, user_id, role) values (:A, '00000000-0000-0000-0000-000000000001', 'viewer'), (:B, '00000000-0000-0000-0000-000000000002', 'owner'),
  ('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-000000000003', 'owner'), ('00000000-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-000000000009', 'owner');
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it
create function pg_temp.tell(p_tenant uuid, m text, r text default 'r1', pg text default '/dashboard/crm') returns void language sql as $$ select public.app_error_report(p_tenant, jsonb_build_object('kind', 'screen', 'message', m, 'page', pg, 'release', r)) $$;
create function pg_temp.admin() returns void language sql as $$ select set_config('request.jwt.claims', '{"sub": "00000000-0000-0000-0000-000000000009", "role": "authenticated", "aal": "aal2"}', true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', true) $$;

-- Cleaning
select pg_temp.ok(platform.error_clean(i, 300) = o, what) from (values
  ('Bad address sara@shop.ae here', 'Bad address <email> here', 'takes out emails'), ('Invoice 48213 failed', 'Invoice <n> failed', 'takes out numbers'),
  ('id 5f3c2b1a-0000-4000-8000-1234567890ab gone', 'id <id> gone', 'takes out ids'), ('Unexpected "Ahmed Khan" at', 'Unexpected <text> at', 'takes out quoted text'),
  ('crm.list_opportunities_by_stage failed', 'crm.list_opportunities_by_stage failed', 'keeps the names of functions'), ('key abcdefGHIJKLmnopqrstuvwxyz gone', 'key <id> gone', 'takes out keys'), ('Bad name ''Sarah Khan'' given', 'Bad name <text> given', 'takes out short quoted names'), ('He said ''Pat O''Neil, +44 20'' twice', 'He said <text> twice', 'a name with an apostrophe'),
  ('Unexpected token ''P'', "Patricia O''N"... is not valid JSON', 'SyntaxError: an answer was not valid JSON', 'an answer that could not be read'), ('Cannot read properties of undefined (reading ''total'')', 'Cannot read properties of undefined (reading ''total'')', 'keeps field names'), ('open ''Sara Al', 'open <text>', 'a single quote cut short'), ('open "Sara Al', 'open <text>', 'a quote cut short'), ('see https://x.test/a?token=1', 'see <link>', 'takes out links'), (E'a\nb\tc', 'a b c', 'one line only')) v(i, o, what);

select pg_temp.act(1);
select pg_temp.tell(:A, 'Invoice 1001 broke'), pg_temp.tell(:A, 'Invoice 2002 broke');
select pg_temp.ok((select count(*) = 1 and min(message) = 'Invoice <n> broke' from platform.app_errors) and (select sum(n) = 2 and count(*) = 1 from platform.app_error_hits), 'the same cause is one line, counted twice');
select pg_temp.tell(:B, 'Other thing');
select pg_temp.ok(exists (select 1 from platform.app_error_hits h join platform.app_errors e on e.id = h.error_id where e.message = 'Other thing' and h.tenant_id is null), 'nobody can blame a company they are not in');
select pg_temp.tell(null, 'Third thing');
select pg_temp.ok(exists (select 1 from platform.app_error_hits h join platform.app_errors e on e.id = h.error_id where e.message = 'Third thing' and h.tenant_id = :A), 'someone with one company is counted under it');
select public.app_error_report(:A, x::jsonb) from unnest(array['[]', '{}', '{"kind": "nope"}', 'null', '{"kind": null, "message": "x"}']) x;
select public.app_error_report(:A, jsonb_build_object('kind', 'screen', 'message', repeat('x ', 3000)));
select pg_temp.ok((select count(*) = 3 from platform.app_errors), 'nonsense and huge reports are dropped');
select pg_temp.tell(:A, 'Page test', 'r1', '/dashboard/crm/[id]?email=a@b.c<script>');
select pg_temp.ok((select page = '/dashboard/crm/[id]' from platform.app_errors where message = 'Page test'), 'only the plain page name is kept');
select public.app_error_report(:A, jsonb_build_object('kind', 'call', 'message', 'crm.list_deals: took too long', 'place', 'crm.list_deals', 'page', p)) from unnest(array['/dashboard/crm', '/dashboard/today']) p;
select pg_temp.ok((select count(*) = 1 from platform.app_errors where message like 'crm.list_deals%'), 'one failing call is one line, whichever page asked');
select pg_temp.fails('select public.platform_app_errors()', '.', 'a company user cannot read the inbox');
select pg_temp.ok(not has_table_privilege('anon', 'platform.app_errors', 'select') and has_function_privilege('anon', 'public.app_error_report(uuid,jsonb)', 'execute') and not has_function_privilege('anon', 'public.platform_app_errors(text,int)', 'execute'), 'signed-out pages may report, never read');

-- Three companies: one alert
select pg_temp.act(2); select pg_temp.tell(:B, 'Invoice 5 broke 777');
select pg_temp.tell(:B, 'Invoice 3003 broke');
select pg_temp.ok(not exists (select 1 from crm.notifications), 'two companies is not an alert yet');
select pg_temp.act(3); select pg_temp.tell('00000000-0000-0000-0000-00000000000c', 'Invoice 4004 broke'), pg_temp.tell('00000000-0000-0000-0000-00000000000c', 'Invoice 4004 broke');
select pg_temp.ok((select count(*) = 1 and min(body) like '3 companies%' from crm.notifications), 'three companies is one alert');

select pg_temp.admin();
select pg_temp.ok((x->'rows'->0->>'companies') = '3' and x->'rows'->0->>'first_release' = 'r1' and jsonb_array_length(x->'rows'->0->'company_names') = 3, 'the widest problem comes first, with its companies and release') from public.platform_app_errors() x;
select id as e from platform.app_errors where message = 'Invoice <n> broke' \gset
select public.platform_app_error_set(:'e', 'fixed', 'New check');
select pg_temp.act(1); select pg_temp.tell(:A, 'Invoice 1 broke', 'r1'), pg_temp.tell(:A, 'Invoice 1001 broke', 'r1');
select pg_temp.ok((select status = 'fixed' from platform.app_errors where id = :'e'), 'an old open page does not reopen a fixed error');
select pg_temp.tell(:A, 'Invoice 1001 broke', 'r2');
select pg_temp.ok((select status = 'open' and came_back from platform.app_errors where id = :'e'), 'a newer release does');
select pg_temp.admin(); select public.platform_app_error_set(:'e', 'fixed'); select pg_temp.act(1); select pg_temp.tell(:A, 'Other page', 'r1'), pg_temp.tell(:A, 'Invoice 1001 broke', 'r1');
select pg_temp.ok((select status = 'fixed' from platform.app_errors where id = :'e'), 'nor does one from two releases ago');
select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('request.jwt.claim.sub', '', true); select pg_temp.tell(null, 'Invoice 1001 broke', 'made-up');
select pg_temp.ok((select status = 'fixed' from platform.app_errors where id = :'e'), 'and a signed-out page cannot claim a new release');
select pg_temp.fails('select public.srv_app_error_report(''nope'', ''{}'')', 'Not allowed', 'the server door needs a key');
select public.srv_app_error_report(repeat('k', 40), '{"kind": "server", "message": "Page crashed", "page": "/shop/[slug]", "release": "r2"}');
select pg_temp.ok((select count(*) = 1 from platform.app_errors where message = 'Page crashed'), 'our own server can report');
insert into public.tenant_members (tenant_id, user_id, role) select ('00000000-0000-0000-0000-00000000000' || x)::uuid, '00000000-0000-0000-0000-000000000006', 'viewer' from unnest(array['a','b','c']) x;
select pg_temp.act(6); select pg_temp.tell(('00000000-0000-0000-0000-00000000000' || x)::uuid, 'One busy person') from unnest(array['a','b','c']) x;
select pg_temp.ok((select count(*) = 3 from platform.app_error_hits h join platform.app_errors e on e.id = h.error_id where e.message = 'One busy person') and not exists (select 1 from crm.notifications where body like '%busy%'), 'one person in three companies sets off no alert');
select pg_temp.admin(); select public.platform_app_error_set(:'e', 'ignored'); select pg_temp.act(1); select pg_temp.tell(:A, 'Invoice 1001 broke', 'r3');
select pg_temp.ok((select status = 'ignored' from platform.app_errors where id = :'e'), 'an ignored one stays ignored');
select pg_temp.admin(); select pg_temp.fails('select public.platform_app_error_set(gen_random_uuid(), ''fixed'')', 'no longer', 'an unknown error'), pg_temp.fails('select public.platform_app_error_set(gen_random_uuid(), ''gone'')', 'Unknown', 'an unknown list');

-- Caps
select pg_temp.act(4); select pg_temp.tell(null, 'flood ' || chr(97 + n / 26) || chr(97 + n % 26)) from generate_series(0, 60) n;
select pg_temp.ok((select count(*) = 10 from platform.app_errors where message like 'flood%'), 'one person can add 10 new ones an hour');
select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('request.jwt.claim.sub', '', true);
select pg_temp.tell(null, 'anon ' || chr(97 + n / 26) || chr(97 + n % 26)) from generate_series(0, 60) n;
select pg_temp.ok((select count(*) = 5 from platform.app_errors where message like 'anon%'), 'one signed-out visitor can add 5 new ones an hour');
select pg_temp.act(5); select pg_temp.tell(null, 'still room');
select pg_temp.ok(exists (select 1 from platform.app_errors where message = 'still room'), 'which does not block signed-in people');

update platform.app_error_hits set hour = now() - interval '91 days' where true; update platform.app_errors set last_seen = now() - interval '91 days' where id <> :'e'; select platform.app_error_tidy();
select pg_temp.ok((select count(*) = 1 from platform.app_errors) and not exists (select 1 from platform.app_error_hits), 'gone after 90 days');
rollback;
