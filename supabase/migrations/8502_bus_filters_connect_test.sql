-- 8502 Event bus: filters, one-form connect, and a test send.
--
-- * Filters: a subscription can carry conditions ("total greater than 10000", "status equals paid"). They use the
--   same rules as workflows (core.wf_test). Field names are the record's own fields, e.g. "total", or a path
--   such as "previous.status". "all" = every condition must hold, "any" = one is enough.
-- * Connect: one call makes the signed webhook and the subscription together and shows the signing secret once.
--   Webhooks made this way are only fed by the bus, so their own legacy event list may be empty.
-- * Test: sends the company's latest real event of a type (or an empty sample) to the subscription's webhook,
--   marked "test": true, straight away.

alter table core.event_subscriptions
  add column if not exists match text not null default 'all',
  add column if not exists conditions jsonb not null default '[]'::jsonb;
alter table core.event_subscriptions drop constraint if exists event_subscriptions_match_check;
alter table core.event_subscriptions add constraint event_subscriptions_match_check check (match in ('all', 'any'));
alter table core.event_subscriptions drop constraint if exists event_subscriptions_conditions_check;
alter table core.event_subscriptions add constraint event_subscriptions_conditions_check
  check (jsonb_typeof(conditions) = 'array' and jsonb_array_length(conditions) <= 10);

-- Bus-only webhooks have no legacy event list
alter table integrations.webhooks drop constraint if exists webhooks_events_check;
alter table integrations.webhooks add constraint webhooks_events_check
  check (cardinality(events) <= 20 and events <@ integrations.event_names());

-- What a condition is tested against: the record's fields at the top, plus changed/previous
create or replace function core.bus_context(p_payload jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select (coalesce(p_payload, '{}'::jsonb) - 'record') || coalesce(p_payload->'record', '{}'::jsonb);
$$;

create or replace function core.bus_passes(p_match text, p_conditions jsonb, p_payload jsonb)
returns boolean language sql immutable set search_path to '' as $$
  select case when p_match = 'any'
    then coalesce(jsonb_array_length(p_conditions), 0) = 0 or coalesce(bool_or(core.wf_test(core.bus_context(p_payload), c)), false)
    else coalesce(bool_and(core.wf_test(core.bus_context(p_payload), c)), true) end
  from jsonb_array_elements(coalesce(p_conditions, '[]'::jsonb)) c;
$$;

-- A filter that errors (bad data in the event) counts as "does not pass" for that subscription only
create or replace function core.bus_passes_safe(p_match text, p_conditions jsonb, p_payload jsonb)
returns boolean language plpgsql immutable set search_path to '' as $$
begin
  if coalesce(jsonb_array_length(p_conditions), 0) = 0 then
    return true;
  end if;
  return core.bus_passes(p_match, p_conditions, p_payload);
exception when others then
  raise warning 'event bus filter error: %', sqlerrm;
  return false;
end;
$$;

create or replace function core.bus_fanout()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if not exists (select 1 from core.event_subscriptions s where s.tenant_id = NEW.tenant_id and s.enabled) then
    return null;
  end if;
  insert into core.event_deliveries (tenant_id, subscription_id, event_id, idempotency_key, max_attempts)
  select NEW.tenant_id, s.id, NEW.id, NEW.id::text, s.max_attempts
  from core.event_subscriptions s
  where s.tenant_id = NEW.tenant_id and s.enabled and core.bus_matches(s.event_types, NEW.event_type)
    and core.bus_passes_safe(s.match, s.conditions, NEW.payload)
  on conflict (subscription_id, idempotency_key) where replay_id is null do nothing;
  return null;
exception when others then
  raise warning 'event bus: % not queued: %', NEW.id, sqlerrm;
  return null;
end;
$$;

create or replace function core.bus_clean_conditions(p_conditions jsonb)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare
  c jsonb;
  out jsonb := '[]'::jsonb;
begin
  if p_conditions is null or jsonb_typeof(p_conditions) <> 'array' then
    return '[]'::jsonb;
  end if;
  if jsonb_array_length(p_conditions) > 10 then
    raise exception 'Use up to 10 conditions';
  end if;
  for c in select * from jsonb_array_elements(p_conditions) loop
    if coalesce(c->>'field', '') !~ '^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*){0,3}$' then
      raise exception '"%" is not a field name', coalesce(c->>'field', '');
    end if;
    if coalesce(c->>'op', '') not in ('equals', 'not_equals', 'contains', 'greater_than', 'less_than', 'is_set', 'is_empty') then
      raise exception 'Unknown condition "%"', coalesce(c->>'op', '');
    end if;
    if c->>'op' in ('greater_than', 'less_than') and (c->>'value') !~ '^-?[0-9]+(\.[0-9]+)?$' then
      raise exception 'Enter a number for "%"', c->>'field';
    end if;
    out := out || jsonb_build_array(jsonb_build_object('field', c->>'field', 'op', c->>'op', 'value', left(coalesce(c->>'value', ''), 200)));
  end loop;
  return out;
end;
$$;

create or replace function core.bus_set_conditions(p_tenant uuid, p_id uuid, p_match text, p_conditions jsonb)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if coalesce(p_match, 'all') not in ('all', 'any') then
    raise exception 'Choose all or any';
  end if;
  update core.event_subscriptions s set match = coalesce(p_match, 'all'), conditions = core.bus_clean_conditions(p_conditions), updated_at = now()
  where s.id = p_id and s.tenant_id = p_tenant;
  if not found then
    raise exception 'Subscription not found';
  end if;
end;
$$;

create or replace function core.bus_connect(p_tenant uuid, p_name text, p_url text, p_types text[], p_match text default 'all', p_conditions jsonb default '[]')
returns json language plpgsql security definer set search_path to '' as $$
declare
  problem text := integrations.url_problem(btrim(coalesce(p_url, '')));
  hook uuid := gen_random_uuid();
  sub uuid;
  signing_secret text;
begin
  perform accounting.require_manager(p_tenant);
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then
    raise exception 'Enter a name of up to 80 characters';
  end if;
  if problem is not null then
    raise exception '%', problem;
  end if;
  if (select count(*) from integrations.webhooks w where w.tenant_id = p_tenant) >= (integrations.limits()->>'webhooks_per_company')::int then
    raise exception 'A company can have up to % webhooks', integrations.limits()->>'webhooks_per_company';
  end if;

  signing_secret := 'whsec_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into integrations.webhooks (id, tenant_id, name, url, events, secret_id, secret_hint, created_by)
  values (hook, p_tenant, btrim(p_name), btrim(p_url), '{}',
    vault.create_secret(signing_secret, 'integrations_webhook_' || hook, 'Webhook signing secret'),
    right(signing_secret, 4), auth.uid());

  -- bus_save checks the event types and the 20-subscription limit; any error undoes the webhook too
  sub := core.bus_save(p_tenant, null, p_name, p_types, null, hook, true);
  perform core.bus_set_conditions(p_tenant, sub, p_match, p_conditions);
  return json_build_object('webhook_id', hook, 'subscription_id', sub, 'secret', signing_secret);
end;
$$;

create or replace function core.bus_send_test(p_tenant uuid, p_subscription uuid, p_event_type text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  s core.event_subscriptions;
  ev_type text;
  sample jsonb;
  item uuid;
  test_key text;
begin
  perform accounting.require_manager(p_tenant);
  select * into s from core.event_subscriptions x where x.id = p_subscription and x.tenant_id = p_tenant;
  if not found then
    raise exception 'Subscription not found';
  end if;
  if s.target <> 'webhook' then
    raise exception 'Only subscriptions that send to a webhook can be tested';
  end if;
  if not exists (select 1 from integrations.webhooks w where w.id = s.webhook_id and w.enabled) then
    raise exception 'Turn the webhook on first';
  end if;
  if exists (select 1 from integrations.deliveries d where d.webhook_id = s.webhook_id and d.payload->'data'->>'test' = 'true'
      and d.created_at > now() - interval '10 seconds') then
    raise exception 'A test was just sent. Wait a few seconds and try again.';
  end if;

  ev_type := coalesce(nullif(btrim(p_event_type), ''),
    (select t from unnest(s.event_types) t where t !~ '\*' limit 1),
    (select k.event_type from core.event_catalog k where core.bus_matches(s.event_types, k.event_type) order by k.event_type limit 1),
    'test.sample');
  if not core.bus_matches(s.event_types, ev_type) then
    raise exception 'This subscription does not take % events', ev_type;
  end if;

  select e.payload into sample from core.events e
  where e.tenant_id = p_tenant and e.event_type = ev_type order by e.occurred_at desc limit 1;
  if sample is null then
    select jsonb_build_object('record', coalesce(jsonb_object_agg(col.column_name, null), '{}'::jsonb)) into sample
    from core.event_catalog k
    join information_schema.columns col on col.table_schema = split_part(k.entity_table, '.', 1)
      and col.table_name = split_part(k.entity_table, '.', 2)
    where k.event_type = ev_type
      and col.column_name !~* '(^|_)(token|secret|password|passcode|hash|salt|iban|cvv|pin)(_|$)|bank_account|account_number|card_number';
  end if;

  test_key := 'test-' || gen_random_uuid();
  if integrations.enqueue(p_tenant, ev_type, jsonb_build_object(
      'event_id', null, 'event_type', ev_type, 'payload', coalesce(sample, '{}'::jsonb),
      'idempotency_key', test_key, 'replay', false, 'test', true), s.webhook_id) = 0 then
    raise exception 'The daily limit of webhook events has been reached';
  end if;
  select d.id into item from integrations.deliveries d
  where d.webhook_id = s.webhook_id and d.payload->'data'->>'idempotency_key' = test_key;
  perform integrations.dispatch(item);
  return json_build_object('delivery_id', item, 'event_type', ev_type);
end;
$$;

revoke all on function core.bus_context(jsonb), core.bus_passes(text, jsonb, jsonb), core.bus_passes_safe(text, jsonb, jsonb), core.bus_clean_conditions(jsonb) from public, anon, authenticated;
-- Remove a connection. Its webhook goes too, but only if bus_connect made it (no legacy event list) and no
-- other subscription uses it; webhooks made on the Webhooks page are never touched.
create or replace function core.bus_disconnect(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare
  hook uuid;
begin
  perform accounting.require_manager(p_tenant);
  delete from core.event_subscriptions s where s.id = p_id and s.tenant_id = p_tenant returning s.webhook_id into hook;
  if not found then
    raise exception 'Connection not found';
  end if;
  if hook is not null
     and not exists (select 1 from core.event_subscriptions s where s.webhook_id = hook)
     and exists (select 1 from integrations.webhooks w where w.id = hook and w.tenant_id = p_tenant and cardinality(w.events) = 0) then
    -- integrations.drop_secret (trigger on webhooks) removes its signing secret from the vault
    delete from integrations.webhooks w where w.id = hook;
  end if;
end;
$$;

revoke all on function core.bus_disconnect(uuid, uuid) from public, anon;
grant execute on function core.bus_disconnect(uuid, uuid) to authenticated;
revoke all on function core.bus_set_conditions(uuid, uuid, text, jsonb), core.bus_connect(uuid, text, text, text[], text, jsonb),
  core.bus_send_test(uuid, uuid, text) from public, anon;
grant execute on function core.bus_set_conditions(uuid, uuid, text, jsonb), core.bus_connect(uuid, text, text, text[], text, jsonb),
  core.bus_send_test(uuid, uuid, text) to authenticated;
