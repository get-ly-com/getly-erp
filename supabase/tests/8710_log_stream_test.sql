-- Test for 8710 (send security logs to your own tools). One transaction, rolled back. No URL is called:
-- pg_net requests are queued in the transaction and dropped by the ROLLBACK; answers are faked in net._http_response.
-- Run: (cat stubs-if-needed; cat 8710_log_stream.sql; cat this file) | docker exec -i supabase_db_getly-localtest psql -U postgres -v ON_ERROR_STOP=1
-- with BEGIN before and ROLLBACK after (see the end of this file).
\set QUIET on
do $$
declare
  t uuid; owner_id uuid; admin_id uuid; other uuid; r jsonb; sid uuid; sid2 uuid; n int; b record; rid bigint; l record; ok boolean;
begin
  select m.tenant_id, m.user_id into t, owner_id from public.tenant_members m where m.role = 'owner' limit 1;
  select m.user_id into admin_id from public.tenant_members m where m.tenant_id = t and m.role <> 'owner' limit 1;
  if admin_id is null then
    select u.id into admin_id from auth.users u where u.id not in (select user_id from public.tenant_members where tenant_id = t) limit 1;
    insert into public.tenant_members (tenant_id, user_id, role) values (t, admin_id, 'admin');  -- also a role_change, but no stream yet
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', owner_id, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', owner_id::text, true);

  -- 0 nothing listening: no security events written
  insert into security.ai_guard_events (tenant_id, feature, verdict, user_id) values (t, 'quiet', 'flag', owner_id);
  select count(*) into n from core.events where tenant_id = t and event_type like 'security.%';
  assert n = 0, 'no events without a listener';
  raise notice 'PASS no listener -> no events';

  -- 1 owner adds Datadog; token goes to Vault, only hint comes back
  r := public.log_stream_save(t, null, 'Datadog EU', 'datadog', null, '{"site":"datadoghq.eu"}', 'dd_api_key_1234567890abcd', null);
  sid := (r->>'id')::uuid;
  assert r->>'token_hint' = '****abcd', 'hint only';
  select * into l from security.log_streams where id = sid;
  assert l.endpoint = 'https://http-intake.logs.datadoghq.eu/api/v2/logs', 'datadog endpoint';
  assert (select decrypted_secret from vault.decrypted_secrets where id = l.secret_id) = 'dd_api_key_1234567890abcd', 'token in vault';
  r := public.log_stream_overview(t);
  assert r::text not like '%dd_api_key%', 'overview never returns the token';
  raise notice 'PASS save datadog, token in vault, not in overview';

  -- 2 Splunk with HEC port 8088; bad urls refused
  r := public.log_stream_save(t, null, 'Splunk', 'splunk', 'https://splunk.acme-corp.com:8088/services/collector/event', '{"index":"sec"}', 'hec-token-0000-1111', array['security.sign_in','security.threat_alert']);
  sid2 := (r->>'id')::uuid;
  begin
    perform public.log_stream_save(t, null, 'x', 'splunk', 'https://10.0.0.5/services/collector/event', '{}', 'hec-token-0000-1111', null);
    assert false, 'private address must fail';
  exception when raise_exception then null; end;
  begin
    perform public.log_stream_save(t, null, 'x', 'splunk', 'https://splunk.acme-corp.com:9999/services/collector/event', '{}', 'hec-token-0000-1111', null);
    assert false, 'odd port must fail';
  exception when raise_exception then null; end;
  raise notice 'PASS splunk saved; private/odd-port urls refused';

  -- 3 collection per source
  insert into security.login_events (user_id, email, success, ip, country) values (owner_id, null, true, '203.0.113.9', 'GB');
  insert into security.login_events (user_id, email, success, ip, country, reason) values (owner_id, null, false, '198.51.100.7', 'US', 'bad password');
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, title, what, why, fingerprint, happened_at)
    values (t, 'new_country', 'medium', owner_id, 'New country', 'Sign-in from US', 'Never seen before', 'fp-8710-test', now());
  insert into security.ai_guard_events (tenant_id, feature, verdict, user_id) values (t, 'ask', 'block', owner_id);
  insert into security.export_log (tenant_id, user_id, source, format, row_count, outcome) values (t, owner_id, 'contacts.csv', 'csv', 10, 'masked');
  insert into access.events (tenant_id, user_id, kind, perm_key) values (t, owner_id, 'grant', 'sales.view');
  insert into accounting.audit_log (tenant_id, table_name, row_id, action, user_id, changes)
    values (t, 'accounting.accounts', 'x1', 'update', owner_id, '{"name":{"old":"a","new":"b"},"api_key":"leak"}');
  update public.tenant_members set role = 'viewer' where tenant_id = t and user_id = admin_id;
  select count(*) into n from core.events where tenant_id = t and event_type like 'security.%';
  assert n >= 8, format('8 events expected, got %s', n);
  assert exists (select 1 from core.events where tenant_id = t and event_type = 'security.sign_in' and payload->>'outcome' = 'failure' and payload->>'ip' = '198.51.100.7'), 'failed sign-in with ip';
  assert exists (select 1 from core.events where tenant_id = t and event_type = 'security.role_change' and payload->'details'->>'new_role' = 'viewer'), 'role change';
  assert not exists (select 1 from core.events where tenant_id = t and event_type = 'security.audit_entry' and payload::text like '%leak%'), 'secret fields stripped';
  assert (select payload ?& array['event_type','occurred_at','tenant','actor','ip','country','outcome','details'] from core.events where tenant_id = t and event_type = 'security.export' limit 1), 'stable fields';
  select count(*) into n from security.log_stream_queue where stream_id = sid;
  assert n >= 8, format('datadog queue all types, got %s', n);
  select count(*) into n from security.log_stream_queue where stream_id = sid2;
  assert n = 3, format('splunk only sign_in + threat_alert, got %s', n);
  raise notice 'PASS collection: sign-in ok/fail, threat, ai guard, export, access, audit (secrets stripped), role change; type filter';

  -- 4 batching: one batch per stream, splunk one request per event
  r := security.log_stream_tick()::jsonb;
  assert (r->>'batched')::int = 2, format('two batches, got %s', r);
  select * into b from security.log_stream_batches where stream_id = sid;
  assert b.status = 'sending' and cardinality(b.request_ids) = 1 and b.event_count >= 8 and b.attempts = 1, 'datadog: 1 request';
  assert (select cardinality(request_ids) from security.log_stream_batches where stream_id = sid2) = 3, 'splunk: 3 requests';
  assert not exists (select 1 from security.log_stream_queue where stream_id in (sid, sid2)), 'queue emptied';
  raise notice 'PASS batching (datadog 1 request for % events, splunk 3 requests)', b.event_count;

  -- 5 failure -> retry with backoff; success resets
  insert into net._http_response (id, status_code, timed_out, created) values (b.request_ids[1], 500, false, now());
  perform security.log_stream_tick();
  select * into b from security.log_stream_batches where id = b.id;
  assert b.status = 'pending' and b.status_code = 500 and b.next_attempt_at > now() + interval '50 seconds', 'retry later';
  assert (select failures_in_row from security.log_streams where id = sid) = 1, 'failure counted';
  raise notice 'PASS retry with backoff, next try %', b.next_attempt_at;

  -- 6 five failures in a row -> paused + alert
  for i in 1..4 loop
    update security.log_stream_batches set next_attempt_at = now() - interval '1 second' where id = b.id;
    perform security.log_stream_tick();
    select * into b from security.log_stream_batches where id = b.id;
    insert into net._http_response (id, status_code, timed_out, created) values (b.request_ids[1], 403, false, now()) on conflict do nothing;
    perform security.log_stream_tick();
  end loop;
  select * into l from security.log_streams where id = sid;
  assert l.status = 'paused' and l.failures_in_row >= 5, format('paused, got %s %s', l.status, l.failures_in_row);
  assert exists (select 1 from crm.notifications where tenant_id = t and title = 'Security log sending paused'), 'alert sent';
  -- paused: still queues, does not send
  insert into security.ai_guard_events (tenant_id, feature, verdict, user_id) values (t, 'paused', 'flag', owner_id);
  assert exists (select 1 from security.log_stream_queue where stream_id = sid), 'paused stream keeps queueing';
  raise notice 'PASS paused after 5 failures, alert, keeps queueing';

  -- 7 resume
  r := public.log_stream_set_paused(t, sid, false);
  assert (select status = 'active' and failures_in_row = 0 from security.log_streams where id = sid), 'resumed';
  -- 8 test event
  r := public.log_stream_send_test(t, sid2);
  assert r->>'state' = 'sending', format('test sent %s', r);
  raise notice 'PASS resume + send test';

  -- 9 sentinel waits for token, never counts failures
  r := public.log_stream_save(t, null, 'Sentinel', 'sentinel', null, jsonb_build_object('dce','https://erpjoy-dce-ab12.eastus-1.ingest.monitor.azure.com',
       'dcr_id','dcr-0123456789abcdef0123456789abcdef','stream','Custom-ErpJoySecurity_CL',
       'azure_tenant_id','11111111-2222-3333-4444-555555555555','client_id','66666666-7777-8888-9999-000000000000'), 'client-secret-xyz', null);
  insert into security.ai_guard_events (tenant_id, feature, verdict, user_id) values (t, 'sentinel', 'flag', owner_id);
  perform security.log_stream_tick();
  select * into l from security.log_streams where id = (r->>'id')::uuid;
  assert l.failures_in_row = 0 and l.last_error like 'Waiting for the Azure%', 'sentinel waits';
  raise notice 'PASS sentinel saved, waits for token';

  -- 10 download fallback
  r := public.log_stream_download(t, current_date - 1, current_date, null);
  assert (r->>'count')::int >= 8, format('download count %s', r->>'count');
  raise notice 'PASS download % events', r->>'count';

  -- 11 owner only; admin can't; no table/secret access for app users
  perform set_config('request.jwt.claims', json_build_object('sub', admin_id, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', admin_id::text, true);
  begin
    perform public.log_stream_overview(t);
    assert false, 'non-owner must be refused';
  exception when insufficient_privilege then null; end;
  begin
    perform public.log_stream_send_test(t, sid);
    assert false, 'non-owner test refused';
  exception when insufficient_privilege then null; end;
  ok := has_table_privilege('authenticated', 'security.log_streams', 'select')
     or has_table_privilege('authenticated', 'vault.decrypted_secrets', 'select')
     or has_function_privilege('authenticated', 'security.log_stream_dispatch(uuid)', 'execute')
     or has_function_privilege('authenticated', 'security.log_stream_store_access_token(uuid,text,timestamptz)', 'execute');
  assert not ok, 'app users cannot read streams, secrets or call internals';
  raise notice 'PASS owner only; secrets not readable';
end $$;
