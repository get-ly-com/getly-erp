-- Test for 8500-8503. Runs everything inside one transaction and rolls back.
-- Run: docker exec -i supabase_db_getly-flowtest psql -U postgres -v ON_ERROR_STOP=1 < this file (after the 4 migrations, in the same session)
\set QUIET on
do $$
declare
  t uuid; u uuid; c uuid; r json; sub uuid; n int; ev record; d uuid[]; hook uuid; legacy uuid; lsub uuid;
begin
  select m.tenant_id, m.user_id into t, u from public.tenant_members m
  join crm.contacts x on x.tenant_id = m.tenant_id where m.role = 'owner' limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('request.jwt.claim.sub', u::text, true);

  -- 1 connect with a filter
  r := core.bus_connect(t, 'Test CRM sync', 'https://hooks.example-receiver.com/in', array['contact.*'], 'all',
        '[{"field":"email","op":"contains","value":"@"}]'::jsonb);
  sub := (r->>'subscription_id')::uuid;
  hook := (r->>'webhook_id')::uuid;
  assert r->>'secret' like 'whsec_%', 'secret returned once';
  raise notice 'PASS connect: %', r->>'subscription_id';

  -- 2 created event + delivery queued
  insert into crm.contacts (tenant_id, name, email) values (t, 'Ev Test', 'ev.test@example.com') returning id into c;
  select count(*) into n from core.events where entity_id = c and event_type = 'contact.created';
  assert n = 1, 'contact.created written'; 
  select count(*) into n from core.event_deliveries b join core.events e on e.id = b.event_id where e.entity_id = c and b.subscription_id = sub;
  assert n = 1, 'delivery queued for contact.created';
  raise notice 'PASS created + queued';

  -- 3 real update -> updated event with changed/previous; versions increase
  update crm.contacts set name = 'Changed' where id = c;
  update crm.contacts set name = 'Changed again' where id = c;
  select count(*) into n from core.events where entity_id = c and event_type = 'contact.updated';
  assert n = 2, format('two contact.updated, got %s', n);
  select * into ev from core.events where entity_id = c and event_type = 'contact.updated' order by version desc limit 1;
  assert ev.version = 2 and ev.payload->'changed' ? 'name' and ev.payload->'previous'->>'name' = 'Changed', 'changed/previous right';
  raise notice 'PASS updated with changed/previous, version %', ev.version;

  -- 4 no-op update and noise-only update -> nothing
  update crm.contacts set name = name where id = c;
  update crm.contacts set updated_at = now() + interval '1 minute' where id = c;
  select count(*) into n from core.events where entity_id = c and event_type = 'contact.updated';
  assert n = 2, format('no-op/noise skipped, got %s', n);
  raise notice 'PASS no-op and noise skipped';

  -- 5 filter: contact with no email -> event but no delivery
  insert into crm.contacts (tenant_id, name) values (t, 'No Mail') returning id into c;
  select count(*) into n from core.event_deliveries b join core.events e on e.id = b.event_id where e.entity_id = c;
  assert n = 0, 'filter blocks contact without email';
  raise notice 'PASS filter blocks';

  -- 6 delete
  delete from crm.contacts where id = c;
  select count(*) into n from core.events where entity_id = c and event_type = 'contact.deleted';
  assert n = 1, 'contact.deleted written';
  raise notice 'PASS deleted';

  -- 7 secrets never sent
  select count(*) into n from core.events e, jsonb_object_keys(e.payload->'record') k
  where e.tenant_id = t and e.event_type like '%.created' and e.occurred_at > now() - interval '1 minute'
    and k ~* '(^|_)(token|secret|password|hash)(_|$)';
  assert n = 0, 'no secret columns in payloads';
  raise notice 'PASS no secrets';

  -- 8 catalog
  r := core.bus_catalog(t);
  assert json_array_length(r) >= 89, format('catalog size %s', json_array_length(r));
  raise notice 'PASS catalog: % types', json_array_length(r);

  -- 9 test send
  r := core.bus_send_test(t, sub, 'contact.created');
  assert (select (payload->'data'->>'test')::boolean from integrations.deliveries where id = (r->>'delivery_id')::uuid), 'test flag set';
  raise notice 'PASS send test: %', r;

  -- 10 deliveries list + replay many
  update core.event_deliveries set status = 'failed', finished_at = now() where subscription_id = sub;
  r := core.bus_deliveries(t, 'failed');
  assert json_array_length(r) >= 1, 'failed inbox lists it';
  select array_agg(id) into d from core.event_deliveries where subscription_id = sub and status = 'failed';
  r := core.bus_replay_many(t, d);
  assert (r->>'queued')::int = cardinality(d), 'replayed all';
  raise notice 'PASS inbox + replay many: %', r;

  -- 11 bad inputs refused
  begin perform core.bus_set_conditions(t, sub, 'all', '[{"field":"x; drop","op":"equals","value":"1"}]'); assert false, 'bad field accepted';
  exception when raise_exception then raise notice 'PASS bad field refused: %', sqlerrm; end;
  begin perform core.bus_set_conditions(t, sub, 'all', '[{"field":"total","op":"greater_than","value":"abc"}]'); assert false;
  exception when raise_exception then raise notice 'PASS bad number refused: %', sqlerrm; end;

  -- 13 a filter that errors only blocks its own subscription
  perform core.bus_save(t, null, 'No filter', array['contact.created'], null, (select webhook_id from core.event_subscriptions where id = sub), true);
  perform core.bus_set_conditions(t, sub, 'all', '[{"field":"email","op":"greater_than","value":"5"}]');
  insert into crm.contacts (tenant_id, name, email) values (t, 'Bad Filter', 'x@y.z') returning id into c;
  select count(*) into n from core.event_deliveries b join core.events e on e.id = b.event_id where e.entity_id = c;
  assert n = 1, format('unfiltered subscription still got it, got %s', n);
  raise notice 'PASS broken filter isolated';

  -- 14 a bare "*" subscription does not switch on change events for products
  update core.event_subscriptions set enabled = false where tenant_id = t;
  perform core.bus_save(t, null, 'Everything', array['*'], null, (select webhook_id from core.event_subscriptions where id = sub), true);
  assert not core.wants_entity_events(t, 'product'), '* switched on product events';
  raise notice 'PASS bare * does not switch on new events';

  -- 15 disconnect removes a bus-made webhook, never a Webhooks-page one
  update core.event_subscriptions set enabled = true where id = sub;
  delete from core.event_subscriptions where tenant_id = t and id <> sub;
  perform core.bus_disconnect(t, sub);
  assert not exists (select 1 from integrations.webhooks where id = hook), 'bus-made webhook removed';
  legacy := (integrations.save_webhook(t, null, 'Legacy', 'https://legacy.example-receiver.com/in', array['invoice.paid'])->>'id')::uuid;
  lsub := core.bus_save(t, null, 'On legacy', array['contact.created'], null, legacy, true);
  perform core.bus_disconnect(t, lsub);
  assert exists (select 1 from integrations.webhooks where id = legacy), 'Webhooks-page webhook kept';
  raise notice 'PASS disconnect removes only bus-made webhooks';

  -- 17 loop breaker: a record changed back and forth stops at 20 events in 5 minutes and tells managers
  insert into crm.contacts (tenant_id, name, email) values (t, 'Loop', 'loop@example.com') returning id into c;
  perform core.bus_save(t, null, 'Loop watch', array['contact.updated'], null, legacy, true);
  for n in 1..25 loop
    update crm.contacts set name = 'Loop ' || n where id = c;
  end loop;
  select count(*) into n from core.events where entity_id = c and event_type = 'contact.updated';
  assert n = 20, format('loop capped at 20, got %s', n);
  assert exists (select 1 from crm.notifications where tenant_id = t and dedupe_key like 'evloop:crm.contacts:' || c || ':%'), 'managers told';
  assert (select name from crm.contacts where id = c) = 'Loop 25', 'business change still saved';
  raise notice 'PASS loop breaker';

  -- 12 another company cannot see it
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
  begin perform core.bus_deliveries(t); assert false, 'stranger read deliveries';
  exception when others then
    if sqlerrm like '%stranger%' then raise; end if;
    raise notice 'PASS stranger refused: %', sqlerrm; end;
end;
$$;
