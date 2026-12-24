-- Behaviour test for 9300. Run on a local copy only; everything is rolled back.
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
insert into public.tenants (id, name) values (:A, 'Desk');
insert into public.tenant_members (tenant_id, user_id, role) values (:A, '00000000-0000-0000-0000-000000000009', 'owner');
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it
delete from net._http_response where true; delete from vault.secrets where name = 'platform_robot_password';
-- Answers the last request of a step
create function pg_temp.answer(p_step text, p_status int, p_content text, p_headers jsonb default '{"Access-Control-Allow-Origin": "*"}') returns void language sql as $$
  insert into net._http_response (id, status_code, content, headers, timed_out, created) select request_id, p_status, p_content, p_headers, false, sent_at + interval '250 ms' from platform.robot_steps where step = p_step and state = 'waiting' $$;
create function pg_temp.step(p text) returns text language sql as $$ select state from platform.robot_steps where step = p order by run_id desc limit 1 $$;
create function pg_temp.good_run(p_invoice int default 201) returns text language plpgsql as $$ declare r text; begin
  update platform.robot_settings set run_now = true where id; perform platform.robot_tick();
  perform pg_temp.answer('page', 200, '<title>ErpJoy</title>'), pg_temp.answer('signing', 404, '{"error": "This signing link isn''t valid"}'), pg_temp.answer('sign_in', 200, json_build_object('access_token', repeat('t', 30))::text);
  perform platform.robot_tick(); perform pg_temp.answer('invoice', p_invoice, case p_invoice when 201 then '{"id": "00000000-0000-0000-0000-0000000000ff"}' else '{"error": "Server is away"}' end);
  perform platform.robot_tick(); perform pg_temp.answer('clean_up', 200, '{"success": true}'); perform platform.robot_tick(); perform pg_temp.answer('sign_out', 204, '');
  r := platform.robot_tick(); if r <> 'finished' then r := platform.robot_tick(); end if; return r; end $$;

-- Who may use it
select pg_temp.act(1);
select pg_temp.fails('select public.platform_robot()', '.', 'only platform admins see the robot');
select pg_temp.fails('select public.platform_robot_setup(''https://abcdefghijklmnopqrst.supabase.co'', repeat(''k'', 40))', '.', 'only platform admins set it up');
select pg_temp.ok(not has_function_privilege('anon', 'public.platform_robot()', 'execute') and not has_function_privilege('authenticated', 'platform.robot_tick()', 'execute')
  and not has_function_privilege('authenticated', 'platform.robot_password()', 'execute') and not has_table_privilege('authenticated', 'platform.robot_settings', 'select'), 'the inside parts are closed');
select pg_temp.ok(platform.robot_tick() = 'off', 'nothing runs before it is set up');

select set_config('request.jwt.claims', '{"sub": "00000000-0000-0000-0000-000000000009", "role": "authenticated", "aal": "aal2"}', true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000009', true);
select pg_temp.fails('select public.platform_robot_setup(''https://evil.test'', repeat(''k'', 40))', 'not the address', 'refuses another address');
select pg_temp.fails('select public.platform_robot_run()', 'Set up the robot', 'cannot run before set-up');
select pg_temp.ok(public.platform_robot() = '{"set_up": false}', 'says it is not set up');
select pg_temp.ok((public.platform_robot_setup('https://abcdefghijklmnopqrst.supabase.co', repeat('k', 40))->>'running')::boolean, 'set-up starts the first check');
select pg_temp.ok((select platform.env_of(tenant_id) = 'test' and sysadmin.tenant_plan(tenant_id) = 'paid' from platform.robot_settings), 'its company is a test company');
select pg_temp.ok((select role = 'accountant' from public.tenant_members m join platform.robot_settings s on s.user_id = m.user_id), 'the robot cannot manage a company');
select pg_temp.ok((select u.encrypted_password = extensions.crypt(d.decrypted_secret, u.encrypted_password) from auth.users u join platform.robot_settings s on s.user_id = u.id, vault.decrypted_secrets d where d.name = 'platform_robot_password'), 'the kept password opens the account');
select pg_temp.ok(public.platform_robot()::text !~ (select decrypted_secret from vault.decrypted_secrets where name = 'platform_robot_password') and public.platform_robot()::text !~ 'kkkkk', 'the password and key are never sent to the screen');

-- One good run, step by step
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'started' and (select count(*) from platform.robot_steps) = 3, 'starts three checks');
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'running' and (select count(*) from platform.robot_steps) = 3, 'waits for the answers');
select pg_temp.answer('page', 200, '<title>ErpJoy</title>'), pg_temp.answer('signing', 404, '{"error": "x"}'), pg_temp.answer('sign_in', 200, json_build_object('access_token', repeat('t', 30))::text);
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'running' and pg_temp.step('invoice') = 'waiting', 'then makes an invoice');
select pg_temp.ok((select body->>'_url' = 'https://app.erpjoy.com/api/invoices' and body->'_headers'->>'Authorization' = 'Bearer ' || repeat('t', 30) and body->'_headers'->>'X-Company' = (select tenant_id::text from platform.robot_settings) from net.sent order by id desc limit 1), 'through the app, as the robot, in its own company');
select pg_temp.answer('invoice', 201, '{"id": "00000000-0000-0000-0000-0000000000ff"}');
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'running' and (select body->>'url' like '%/api/invoices/00000000-0000-0000-0000-0000000000ff' and what = 'DELETE' from net.sent order by id desc limit 1), 'then removes that invoice');
select pg_temp.answer('clean_up', 200, '{}'); select platform.robot_tick();
select pg_temp.answer('sign_out', 204, '');
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'finished' and (select state from platform.robot_runs) = 'ok', 'a good run ends well');
select pg_temp.ok((select ms = 250 from platform.robot_steps where step = 'page'), 'keeps how long it took');
select pg_temp.ok(not exists (select 1 from net._http_response where content ~ 'tttttt'), 'the sign-in key is wiped after the run');
select pg_temp.ok(not exists (select 1 from crm.notifications), 'a good run tells nobody');
select pg_temp.ok(platform.robot_tick() = 'waiting', 'rests until the next one is due');
update platform.robot_runs set started_at = now() - interval '11 minutes' where true;
select pg_temp.ok(platform.robot_tick() = 'started', 'starts again after ten minutes');
delete from platform.robot_runs where true;

-- Two failures in a row alert once; then one all-clear
select pg_temp.ok(pg_temp.good_run() = 'finished', 'a clean start');
select pg_temp.good_run(502) as r \gset
select pg_temp.ok(:'r' = 'finished' and pg_temp.step('invoice') = 'failed' and pg_temp.step('clean_up') = 'skipped' and pg_temp.step('sign_out') = 'ok', 'a failed invoice skips the removal and still signs out');
select pg_temp.ok((select detail = 'Answered 502: Server is away' from platform.robot_steps where step = 'invoice' and state = 'failed'), 'says what came back');
select pg_temp.ok(not exists (select 1 from crm.notifications), 'one failure tells nobody');
select pg_temp.ok(platform.robot_tick() = 'started', 'but it looks again at once'); delete from platform.robot_runs where state = 'running';
select pg_temp.good_run(502);
select pg_temp.ok((select count(*) = 1 and min(title) = 'Not working: making an invoice' and min(link) = '/dashboard/platform/problems' from crm.notifications), 'two in a row alert the admin');
select pg_temp.good_run(502);
select pg_temp.ok((select count(*) = 1 from crm.notifications), 'a third failure does not repeat it');
select pg_temp.good_run();
select pg_temp.ok((select count(*) = 1 from crm.notifications where title = 'Working again: making an invoice') and not exists (select 1 from platform.robot_alerts where closed_at is null), 'and says when it works again');
select pg_temp.ok(jsonb_array_length(public.platform_robot()->'alerts') = 1 and jsonb_array_length(public.platform_robot()->'steps') = 6, 'the screen gets the steps and past problems');

-- No answer at all
update platform.robot_settings set run_now = true where id; select platform.robot_tick();
update platform.robot_steps set sent_at = now() - interval '3 minutes' where state = 'waiting';
select platform.robot_tick() as r \gset
select pg_temp.ok(:'r' = 'finished' and pg_temp.step('sign_in') = 'failed' and pg_temp.step('invoice') = 'skipped', 'no answer for two minutes is a failure');

-- What counts as fine
select pg_temp.ok((platform.robot_judge(s, c, b, h::jsonb, 'https://app.erpjoy.com') is null) = fine, what) from (values
  ('signing', 404, '{"error":"x"}', '{"access-control-allow-origin":"https://app.erpjoy.com"}', true, 'signing open to our own page'),
  ('signing', 404, '{"error":"x"}', '{"access-control-allow-origin":"https://other.test"}', false, 'signing closed to our own page'),
  ('signing', 404, '{"error":"x"}', '{}', false, 'signing without permission for browsers'),
  ('signing', 404, 'NOT_FOUND', '{"access-control-allow-origin":"*"}', false, 'signing service missing'),
  ('signing', 502, '{"error":"x"}', '{"access-control-allow-origin":"*"}', false, 'signing service broken'),
  ('page', 200, '<html></html>', null, false, 'an empty page'), ('page', 500, 'ErpJoy', null, false, 'a broken page'),
  ('sign_in', 200, '[]', null, false, 'a sign-in without a key'), ('sign_in', 400, '{"msg":"Invalid login credentials"}', null, false, 'a refused sign-in'),
  ('invoice', 201, '{"id":"nope"}', null, false, 'an invoice without a number'), ('page', null, null, null, false, 'nothing at all')) v(s, c, b, h, fine, what);

select pg_temp.fails('select public.platform_robot_save(true, 2, true)', '5 and 60', 'refuses every two minutes');
select pg_temp.ok(public.platform_robot_save(false, 15, false)->>'is_on' = 'false' and platform.robot_tick() = 'off', 'can be switched off');
insert into core.recycle_bin (tenant_id) select tenant_id from platform.robot_settings; insert into core.recycle_bin (tenant_id) values (:A);
select platform.robot_tidy();
select pg_temp.ok((select count(*) = 1 from core.recycle_bin), 'tidying touches only the robot''s own company');
select public.platform_robot_setup('https://abcdefghijklmnopqrst.supabase.co', repeat('k', 40))->>'is_on' as r \gset
select pg_temp.ok(:'r'::boolean and (select count(*) = 1 from public.tenants where name = 'ErpJoy robot'), 'setting up again renews the password, not the company');
rollback;
