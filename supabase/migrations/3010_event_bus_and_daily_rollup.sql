-- 3010: Event bus with replay, and a nightly per-company daily rollup of the books.
--
-- Event bus. core.events is already written by database triggers through core.emit (invoices, bills,
-- payments, purchase orders, quotes, orders, field jobs, stock alerts, purchase requests and receipts),
-- and core.workflows already reacts to it, fire and forget. This adds durable delivery on top:
--   - core.event_subscriptions: a company subscribes event types (exact, "invoice.*" or "*") to either a
--     built-in handler (core.event_handlers, a fixed list) or one of its own webhooks (integrations.webhooks,
--     so outside delivery reuses the existing signed sender: HMAC-SHA256 over "timestamp.body" with the
--     webhook's own secret in Vault, retries and auto-off after repeated failures).
--   - core.event_deliveries: one row per event per subscription, with attempts, status and the last error.
--     The idempotency key is the event id, so an event reaches a subscription once; a replay sends it again
--     with the same key so the receiver can ignore copies it already handled.
--   - a trigger on core.events fans new events out to matching subscriptions; pg_cron runs core.bus_tick()
--     every minute to deliver, retry with backoff (1 min, 5 min, 30 min, 2 h, 12 h) and copy webhook results back.
--   - replay of one event or a time range (up to 92 days / 1,000 events) for one subscription.
--   Only owners and admins can see or change any of it (accounting.require_manager, like Integrations).
--
-- Daily rollup. analytics.daily_rollup holds one row per company per day for the last 400 days, rebuilt
-- every night from the books: sales (invoices, net of tax, base currency), cash in and out (cash accounts,
-- a reversal nets against the entry it undoes, as in analytics.period_totals), closing balances of the
-- Accounts Receivable (1200), Accounts Payable (2000) and Inventory (1400) accounts, head count, and payroll
-- cost from approved or paid pay runs (shown to owners and admins only, as on the dashboard).
-- analytics.snapshots (point-in-time numbers since the day it started) is left as it is.
--
-- Additive only: new tables, functions, one new trigger on core.events and two pg_cron jobs.
-- Undo: supabase/rollback/3010_event_bus_and_daily_rollup_down.sql

-- =====================================================================================================
-- Event bus
-- =====================================================================================================

create table if not exists core.event_handlers (
  key text primary key check (key ~ '^[a-z][a-z0-9_]*$'),
  fn regproc not null,
  label text not null,
  description text not null
);

create table if not exists core.event_subscriptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  event_types text[] not null check (cardinality(event_types) between 1 and 30),
  target text not null check (target in ('handler', 'webhook')),
  handler text references core.event_handlers(key),
  webhook_id uuid references integrations.webhooks(id) on delete cascade,
  enabled boolean not null default true,
  max_attempts integer not null default 5 check (max_attempts between 1 and 10),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((target = 'handler' and handler is not null and webhook_id is null)
      or (target = 'webhook' and webhook_id is not null and handler is null))
);
create index if not exists event_subscriptions_tenant_idx on core.event_subscriptions (tenant_id) where enabled;
create index if not exists event_subscriptions_webhook_idx on core.event_subscriptions (webhook_id);

create table if not exists core.event_deliveries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  subscription_id uuid not null references core.event_subscriptions(id) on delete cascade,
  event_id uuid not null references core.events(id) on delete cascade,
  idempotency_key text not null,
  replay_id uuid,
  status text not null default 'pending' check (status in ('pending', 'sent', 'delivered', 'failed', 'skipped')),
  attempts integer not null default 0,
  max_attempts integer not null default 5,
  next_attempt_at timestamptz not null default now(),
  last_error text,
  result jsonb,
  webhook_delivery_id uuid,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
-- The idempotency rule: one normal delivery per event per subscription. Replays are extra rows.
create unique index if not exists event_deliveries_once_idx on core.event_deliveries (subscription_id, idempotency_key) where replay_id is null;
create index if not exists event_deliveries_due_idx on core.event_deliveries (next_attempt_at) where status = 'pending';
create index if not exists event_deliveries_sent_idx on core.event_deliveries (webhook_delivery_id) where status = 'sent';
create index if not exists event_deliveries_sub_idx on core.event_deliveries (subscription_id, created_at desc);
create index if not exists event_deliveries_tenant_idx on core.event_deliveries (tenant_id);
create index if not exists event_deliveries_event_idx on core.event_deliveries (event_id);
create index if not exists event_deliveries_done_idx on core.event_deliveries (finished_at) where finished_at is not null;

alter table core.event_handlers enable row level security;
alter table core.event_subscriptions enable row level security;
alter table core.event_deliveries enable row level security;
revoke all on core.event_handlers, core.event_subscriptions, core.event_deliveries from public, anon, authenticated;

-- "invoice.created" matches itself, "invoice.*" matches every invoice event, "*" matches everything
create or replace function core.bus_matches(p_types text[], p_type text)
returns boolean language sql immutable set search_path to '' as $$
  select exists (
    select 1 from unnest(p_types) x
    where x = '*' or x = p_type or (right(x, 2) = '.*' and starts_with(p_type, left(x, -1))));
$$;

-- Built-in handler: tells the company's owners and admins in the app. Once per event per subscription,
-- so a replay does not notify twice.
create or replace function core.bus_h_notify_managers(p_tenant uuid, p_event jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  n integer;
begin
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  select p_tenant, m.user_id,
    left('Event: ' || (p_event->>'event_type'), 200),
    left(format('%s on %s at %s', p_event->>'event_type', coalesce(p_event->>'entity_table', 'a record'),
      to_char((p_event->>'occurred_at')::timestamptz at time zone 'UTC', 'YYYY-MM-DD HH24:MI "UTC"')), 500),
    '/dashboard/integrations/platform',
    'bus:' || (p_event->>'subscription_id') || ':' || (p_event->>'id')
  from public.tenant_members m
  where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('notified', n);
end;
$$;

-- Built-in handler: checks the record the event is about is still there (useful to test a subscription,
-- and to find events whose record was deleted since).
create or replace function core.bus_h_record_check(p_tenant uuid, p_event jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  rel regclass := to_regclass(p_event->>'entity_table');
  has_tenant boolean;
  found boolean;
begin
  if rel is null or p_event->>'entity_id' is null then
    return jsonb_build_object('checked', false, 'reason', 'The event names no record');
  end if;
  select exists (select 1 from pg_attribute a where a.attrelid = rel and a.attname = 'tenant_id' and not a.attisdropped) into has_tenant;
  if has_tenant then
    execute format('select exists (select 1 from %s where id = $1 and tenant_id = $2)', rel) into found
      using (p_event->>'entity_id')::uuid, p_tenant;
  else
    execute format('select exists (select 1 from %s where id = $1)', rel) into found using (p_event->>'entity_id')::uuid;
  end if;
  return jsonb_build_object('checked', true, 'record_exists', found);
end;
$$;

insert into core.event_handlers (key, fn, label, description) values
  ('notify_managers', 'core.bus_h_notify_managers', 'Tell owners and admins',
   'Puts a notice in the app for every owner and admin. Each event notifies once, even if it is replayed.'),
  ('record_check', 'core.bus_h_record_check', 'Check the record still exists',
   'Looks up the record the event is about and notes whether it is still there. Changes nothing.')
on conflict (key) do nothing;

-- New event: queue it for every matching subscription of that company. Never stops the write that emitted it.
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
  on conflict (subscription_id, idempotency_key) where replay_id is null do nothing;
  return null;
exception when others then
  raise warning 'event bus: % not queued: %', NEW.id, sqlerrm;
  return null;
end;
$$;

drop trigger if exists bus_fanout on core.events;
create trigger bus_fanout after insert on core.events for each row execute function core.bus_fanout();

-- Every minute: copy finished webhook results back, deliver what is due, retry with backoff, tidy old rows.
create or replace function core.bus_tick()
returns json language plpgsql security definer set search_path to '' as $$
declare
  d record;
  h regproc;
  ev jsonb;
  res jsonb;
  n integer;
  wid uuid;
  synced integer := 0;
  done integer := 0;
  failed integer := 0;
  backoff interval[] := array[interval '1 minute', interval '5 minutes', interval '30 minutes', interval '2 hours', interval '12 hours'];
begin
  if not exists (select 1 from core.event_deliveries where status in ('pending', 'sent')) then
    return json_build_object('synced', 0, 'done', 0, 'failed', 0);
  end if;

  -- Handed to the webhook sender: take its final answer
  update core.event_deliveries b set
    status = case when w.status = 'delivered' then 'delivered' else 'failed' end,
    last_error = case when w.status = 'delivered' then null else coalesce(w.error, 'The webhook did not accept it') end,
    result = jsonb_build_object('status_code', w.status_code, 'webhook_attempts', w.attempts),
    finished_at = now()
  from integrations.deliveries w
  where b.status = 'sent' and w.id = b.webhook_delivery_id and w.status in ('delivered', 'failed');
  get diagnostics synced = row_count;

  update core.event_deliveries b set status = 'failed', finished_at = now(),
    last_error = 'The webhook delivery record is gone (older than 30 days or removed)'
  where b.status = 'sent' and b.created_at < now() - interval '1 day'
    and not exists (select 1 from integrations.deliveries w where w.id = b.webhook_delivery_id);

  for d in
    select b.id, b.tenant_id, b.event_id, b.subscription_id, b.idempotency_key, b.replay_id,
      s.enabled, s.target, s.handler, s.webhook_id
    from core.event_deliveries b join core.event_subscriptions s on s.id = b.subscription_id
    where b.status = 'pending' and b.next_attempt_at <= now()
    order by b.next_attempt_at
    limit 200
    for update of b skip locked
  loop
    if not d.enabled then
      update core.event_deliveries set status = 'skipped', last_error = 'The subscription is turned off', finished_at = now()
        where id = d.id;
      continue;
    end if;

    select to_jsonb(e) || jsonb_build_object('idempotency_key', d.idempotency_key, 'replay', d.replay_id is not null,
        'delivery_id', d.id, 'subscription_id', d.subscription_id)
      into ev from core.events e where e.id = d.event_id;

    begin
      if d.target = 'handler' then
        select x.fn into h from core.event_handlers x where x.key = d.handler;
        if h is null then
          raise exception 'Unknown handler %', d.handler;
        end if;
        execute format('select %s($1, $2)', h) into res using d.tenant_id, ev;
        update core.event_deliveries set status = 'delivered', attempts = attempts + 1, result = res,
          last_error = null, finished_at = now()
          where id = d.id;
      else
        n := integrations.enqueue(d.tenant_id, ev->>'event_type', jsonb_build_object(
          'event_id', ev->>'id', 'event_type', ev->>'event_type', 'record_table', ev->>'entity_table',
          'record_id', ev->>'entity_id', 'occurred_at', ev->>'occurred_at', 'payload', ev->'payload',
          'idempotency_key', d.idempotency_key, 'replay', d.replay_id is not null, 'bus_delivery_id', d.id), d.webhook_id);
        if coalesce(n, 0) = 0 then
          raise exception 'The webhook is turned off, or today''s webhook limit is reached';
        end if;
        select w.id into wid from integrations.deliveries w
          where w.webhook_id = d.webhook_id and w.payload->'data'->>'bus_delivery_id' = d.id::text
          order by w.created_at desc limit 1;
        update core.event_deliveries set status = 'sent', attempts = attempts + 1, webhook_delivery_id = wid, last_error = null
          where id = d.id;
      end if;
      done := done + 1;
    exception when others then
      update core.event_deliveries set attempts = attempts + 1,
        status = case when attempts + 1 >= max_attempts then 'failed' else 'pending' end,
        next_attempt_at = now() + backoff[least(attempts + 1, 5)],
        finished_at = case when attempts + 1 >= max_attempts then now() end,
        last_error = left(sqlerrm, 300)
        where id = d.id;
      failed := failed + 1;
    end;
  end loop;

  -- Keep 90 days of finished deliveries
  delete from core.event_deliveries where id in (
    select id from core.event_deliveries where finished_at < now() - interval '90 days' limit 1000);

  return json_build_object('synced', synced, 'done', done, 'failed', failed);
end;
$$;

-- What the Platform page shows: subscriptions, handlers, the company's webhooks and the event types seen
create or replace function core.bus_overview(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  member_role text;
begin
  select m.role into member_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if member_role is null then
    raise exception 'Not found';
  end if;
  if member_role not in ('owner', 'admin') then
    return json_build_object('is_manager', false);
  end if;
  perform accounting.require_manager(p_tenant);
  return json_build_object(
    'is_manager', true,
    'handlers', (select coalesce(json_agg(json_build_object('key', h.key, 'label', h.label, 'description', h.description) order by h.label), '[]'::json)
      from core.event_handlers h),
    'webhooks', (select coalesce(json_agg(json_build_object('id', w.id, 'name', w.name, 'enabled', w.enabled) order by w.name), '[]'::json)
      from integrations.webhooks w where w.tenant_id = p_tenant),
    'event_types', (select coalesce(json_agg(json_build_object('type', x.event_type, 'count', x.n, 'last_at', x.last_at) order by x.n desc), '[]'::json)
      from (select e.event_type, count(*) as n, max(e.occurred_at) as last_at from core.events e
            where e.tenant_id = p_tenant and e.occurred_at > now() - interval '90 days' group by e.event_type) x),
    'subscriptions', (select coalesce(json_agg(r order by r.created_at), '[]'::json) from (
      select s.id, s.name, s.event_types, s.target, s.handler, s.webhook_id, s.enabled, s.max_attempts, s.created_at, s.updated_at,
        h.label as handler_label, w.name as webhook_name, w.enabled as webhook_enabled,
        (select count(*) from core.event_deliveries b where b.subscription_id = s.id and b.status in ('pending', 'sent')) as waiting,
        (select count(*) from core.event_deliveries b where b.subscription_id = s.id and b.status = 'delivered' and b.created_at > now() - interval '7 days') as delivered_7,
        (select count(*) from core.event_deliveries b where b.subscription_id = s.id and b.status = 'failed' and b.created_at > now() - interval '7 days') as failed_7,
        (select max(b.created_at) from core.event_deliveries b where b.subscription_id = s.id) as last_at
      from core.event_subscriptions s
      left join core.event_handlers h on h.key = s.handler
      left join integrations.webhooks w on w.id = s.webhook_id
      where s.tenant_id = p_tenant) r)
  );
end;
$$;

create or replace function core.bus_save(p_tenant uuid, p_id uuid, p_name text, p_types text[], p_handler text, p_webhook uuid, p_enabled boolean)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  saved uuid;
  t text;
  clean text[];
begin
  perform accounting.require_manager(p_tenant);
  if p_name is null or length(btrim(p_name)) not between 1 and 80 then
    raise exception 'Give the subscription a name (up to 80 characters)';
  end if;
  select array_agg(distinct lower(btrim(x))) into clean from unnest(p_types) x where btrim(x) <> '';
  if clean is null or cardinality(clean) = 0 then
    raise exception 'Choose at least one event type';
  end if;
  if cardinality(clean) > 30 then
    raise exception 'Choose up to 30 event types';
  end if;
  foreach t in array clean loop
    if t !~ '^(\*|[a-z][a-z0-9_]*\.(\*|[a-z][a-z0-9_]*))$' then
      raise exception '"%" is not an event type. Use a name like invoice.created, invoice.* for all invoice events, or * for everything', t;
    end if;
  end loop;
  if (p_handler is null) = (p_webhook is null) then
    raise exception 'Send it to one place: a built-in action or one of your webhooks';
  end if;
  if p_handler is not null and not exists (select 1 from core.event_handlers h where h.key = p_handler) then
    raise exception 'Unknown action';
  end if;
  if p_webhook is not null and not exists (select 1 from integrations.webhooks w where w.id = p_webhook and w.tenant_id = p_tenant) then
    raise exception 'Webhook not found';
  end if;

  if p_id is null then
    if (select count(*) from core.event_subscriptions s where s.tenant_id = p_tenant) >= 20 then
      raise exception 'A company can have up to 20 event subscriptions';
    end if;
    insert into core.event_subscriptions (tenant_id, name, event_types, target, handler, webhook_id, enabled, created_by)
    values (p_tenant, btrim(p_name), clean, case when p_handler is not null then 'handler' else 'webhook' end,
      p_handler, p_webhook, coalesce(p_enabled, true), auth.uid())
    returning id into saved;
  else
    update core.event_subscriptions s set name = btrim(p_name), event_types = clean,
      target = case when p_handler is not null then 'handler' else 'webhook' end,
      handler = p_handler, webhook_id = p_webhook, enabled = coalesce(p_enabled, s.enabled), updated_at = now()
    where s.id = p_id and s.tenant_id = p_tenant
    returning s.id into saved;
    if saved is null then
      raise exception 'Subscription not found';
    end if;
  end if;
  return saved;
end;
$$;

create or replace function core.bus_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  delete from core.event_subscriptions s where s.id = p_id and s.tenant_id = p_tenant;
  if not found then
    raise exception 'Subscription not found';
  end if;
end;
$$;

-- Delivery log for one subscription, newest first
create or replace function core.bus_log(p_tenant uuid, p_subscription uuid, p_status text default null)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from core.event_subscriptions s where s.id = p_subscription and s.tenant_id = p_tenant) then
    raise exception 'Subscription not found';
  end if;
  if p_status is not null and p_status not in ('pending', 'sent', 'delivered', 'failed', 'skipped') then
    raise exception 'Unknown status';
  end if;
  return (select coalesce(json_agg(r order by r.created_at desc), '[]'::json) from (
    select b.id, b.event_id, e.event_type, e.entity_table, e.entity_id, e.occurred_at, b.idempotency_key,
      b.replay_id is not null as replay, b.status, b.attempts, b.max_attempts,
      case when b.status = 'pending' then b.next_attempt_at end as next_attempt_at,
      b.last_error, b.result, b.created_at, b.finished_at,
      w.status as webhook_status, w.status_code as webhook_status_code, w.attempts as webhook_attempts
    from core.event_deliveries b
    join core.events e on e.id = b.event_id
    left join integrations.deliveries w on w.id = b.webhook_delivery_id
    where b.subscription_id = p_subscription and b.tenant_id = p_tenant
      and (p_status is null or b.status = p_status)
    order by b.created_at desc
    limit 100) r);
end;
$$;

create or replace function core.bus_retry(p_tenant uuid, p_delivery uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  update core.event_deliveries b set status = 'pending', attempts = 0, next_attempt_at = now(), finished_at = null, last_error = null
  where b.id = p_delivery and b.tenant_id = p_tenant and b.status in ('failed', 'skipped')
    and exists (select 1 from core.event_subscriptions s where s.id = b.subscription_id and s.enabled);
  if not found then
    raise exception 'Only failed or skipped deliveries on a subscription that is on can be sent again';
  end if;
end;
$$;

-- Send one event, or every matching event in a time range, to one subscription again. Each replay keeps the
-- event's idempotency key so the receiver can tell it already has it.
create or replace function core.bus_replay(p_tenant uuid, p_subscription uuid, p_from timestamptz, p_to timestamptz, p_event uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  s core.event_subscriptions;
  e core.events;
  rid uuid := gen_random_uuid();
  n integer;
begin
  perform accounting.require_manager(p_tenant);
  select * into s from core.event_subscriptions x where x.id = p_subscription and x.tenant_id = p_tenant;
  if not found then
    raise exception 'Subscription not found';
  end if;
  if not s.enabled then
    raise exception 'Turn the subscription on before replaying';
  end if;
  if (select count(*) from core.event_deliveries b where b.subscription_id = s.id and b.status = 'pending') >= 5000 then
    raise exception 'This subscription already has 5,000 deliveries waiting. Try again when they have gone out';
  end if;

  if p_event is not null then
    select * into e from core.events x where x.id = p_event and x.tenant_id = p_tenant;
    if not found then
      raise exception 'Event not found';
    end if;
    if not core.bus_matches(s.event_types, e.event_type) then
      raise exception 'This subscription does not take % events', e.event_type;
    end if;
    insert into core.event_deliveries (tenant_id, subscription_id, event_id, idempotency_key, replay_id, max_attempts)
    values (p_tenant, s.id, e.id, e.id::text, rid, s.max_attempts);
    return json_build_object('replay_id', rid, 'queued', 1);
  end if;

  if p_from is null or p_to is null or p_from >= p_to then
    raise exception 'Choose a start before the end';
  end if;
  if p_to - p_from > interval '92 days' then
    raise exception 'Choose up to 92 days';
  end if;
  select count(*) into n from core.events x
  where x.tenant_id = p_tenant and x.occurred_at >= p_from and x.occurred_at < p_to and core.bus_matches(s.event_types, x.event_type);
  if n > 1000 then
    raise exception 'That range has % events. Choose a shorter range (up to 1,000 events)', n;
  end if;
  insert into core.event_deliveries (tenant_id, subscription_id, event_id, idempotency_key, replay_id, max_attempts)
  select p_tenant, s.id, x.id, x.id::text, rid, s.max_attempts
  from core.events x
  where x.tenant_id = p_tenant and x.occurred_at >= p_from and x.occurred_at < p_to and core.bus_matches(s.event_types, x.event_type);
  get diagnostics n = row_count;
  return json_build_object('replay_id', rid, 'queued', n);
end;
$$;

revoke all on function core.bus_matches(text[], text), core.bus_h_notify_managers(uuid, jsonb), core.bus_h_record_check(uuid, jsonb),
  core.bus_fanout(), core.bus_tick() from public, anon, authenticated;
revoke all on function core.bus_overview(uuid), core.bus_save(uuid, uuid, text, text[], text, uuid, boolean), core.bus_delete(uuid, uuid),
  core.bus_log(uuid, uuid, text), core.bus_retry(uuid, uuid), core.bus_replay(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function core.bus_overview(uuid), core.bus_save(uuid, uuid, text, text[], text, uuid, boolean), core.bus_delete(uuid, uuid),
  core.bus_log(uuid, uuid, text), core.bus_retry(uuid, uuid), core.bus_replay(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated;

-- =====================================================================================================
-- Daily rollup (warehouse)
-- =====================================================================================================

create table if not exists analytics.daily_rollup (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  day date not null,
  sales numeric not null default 0,
  invoices integer not null default 0,
  cash_in numeric not null default 0,
  cash_out numeric not null default 0,
  ar_balance numeric not null default 0,
  ap_balance numeric not null default 0,
  stock_value numeric not null default 0,
  headcount integer not null default 0,
  payroll_cost numeric not null default 0,
  refreshed_at timestamptz not null default now(),
  primary key (tenant_id, day)
);
alter table analytics.daily_rollup enable row level security;
revoke all on analytics.daily_rollup from public, anon, authenticated;

-- Rebuild the rows for one company and a range of days from the books. Same sources and rules as
-- analytics.period_totals; balances are account balances at the end of each day.
create or replace function analytics.rollup_refresh(p_tenant uuid, p_from date, p_to date)
returns integer language plpgsql security definer set search_path to '' as $$
declare
  n integer;
begin
  if p_from is null or p_to is null or p_from > p_to then
    return 0;
  end if;
  insert into analytics.daily_rollup as r (tenant_id, day, sales, invoices, cash_in, cash_out, ar_balance, ap_balance,
    stock_value, headcount, payroll_cost, refreshed_at)
  with days as (
    select generate_series(p_from, p_to, interval '1 day')::date as day
  ), sales as (
    select i.invoice_date as day,
      sum(round(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * i.exchange_rate, 2)) as revenue,
      count(*) as n
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.invoice_date between p_from and p_to
    group by 1
  ), cash_roots as (
    -- Net cash per entry and its reversals, dated on the first of them, so a voided payment nets to nothing
    -- and moving money between two bank accounts counts as neither in nor out
    select min(e.entry_date) as day, sum(l.debit - l.credit) as cash
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.is_cash and e.entry_date <= p_to
    group by coalesce(e.reversal_of, e.id)
  ), cash as (
    select c.day, coalesce(sum(c.cash) filter (where c.cash > 0), 0) as cash_in,
      coalesce(-sum(c.cash) filter (where c.cash < 0), 0) as cash_out
    from cash_roots c where c.day >= p_from
    group by c.day
  ), moves as (
    -- Everything before the first day is folded into it, so the running total is the closing balance
    select greatest(e.entry_date, p_from) as day,
      sum(case when a.code = '1200' then l.debit - l.credit else 0 end) as ar,
      sum(case when a.code = '2000' then l.credit - l.debit else 0 end) as ap,
      sum(case when a.code = '1400' then l.debit - l.credit else 0 end) as stock
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.tenant_id = p_tenant and a.code in ('1200', '2000', '1400') and e.entry_date <= p_to
    group by 1
  ), pay as (
    select p.pay_date as day, sum(p.gross + p.employer_costs) as payroll
    from hr.pay_runs p
    where p.tenant_id = p_tenant and p.status in ('approved', 'paid') and p.pay_date between p_from and p_to
    group by 1
  )
  select p_tenant, d.day, coalesce(s.revenue, 0), coalesce(s.n, 0)::int, coalesce(c.cash_in, 0), coalesce(c.cash_out, 0),
    sum(coalesce(m.ar, 0)) over w, sum(coalesce(m.ap, 0)) over w, sum(coalesce(m.stock, 0)) over w,
    (select count(*) from hr.employees x
      where x.tenant_id = p_tenant and x.start_date <= d.day and (x.end_date is null or x.end_date >= d.day))::int,
    coalesce(p.payroll, 0), now()
  from days d
  left join sales s on s.day = d.day
  left join cash c on c.day = d.day
  left join moves m on m.day = d.day
  left join pay p on p.day = d.day
  window w as (order by d.day rows between unbounded preceding and current row)
  on conflict (tenant_id, day) do update set sales = excluded.sales, invoices = excluded.invoices,
    cash_in = excluded.cash_in, cash_out = excluded.cash_out, ar_balance = excluded.ar_balance,
    ap_balance = excluded.ap_balance, stock_value = excluded.stock_value, headcount = excluded.headcount,
    payroll_cost = excluded.payroll_cost, refreshed_at = excluded.refreshed_at;
  get diagnostics n = row_count;
  return n;
end;
$$;

-- Nightly: the last 400 full days for every company that has books, staff or pay runs.
-- A whole rebuild each night, so a back-dated entry corrects every later day.
create or replace function analytics.rollup_all()
returns integer language plpgsql security definer set search_path to '' as $$
declare
  t uuid;
  n integer := 0;
begin
  for t in
    select x.id from public.tenants x
    where x.is_active is not false
      and (exists (select 1 from accounting.journal_lines l where l.tenant_id = x.id)
        or exists (select 1 from accounting.invoices i where i.tenant_id = x.id)
        or exists (select 1 from hr.employees e where e.tenant_id = x.id))
  loop
    begin
      n := n + analytics.rollup_refresh(t, current_date - 400, current_date - 1);
    exception when others then
      raise warning 'daily rollup skipped %: %', t, sqlerrm;
    end;
  end loop;
  delete from analytics.daily_rollup where day < current_date - 400;
  return n;
end;
$$;

-- For charts: one row per day. Payroll only for owners and admins.
create or replace function analytics.rollup_series(p_tenant uuid, p_from date, p_to date)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  member_role text := analytics.require_role(p_tenant);
  sees_pay boolean := member_role in ('owner', 'admin');
begin
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a start date before the end date';
  end if;
  if p_to - p_from > 400 then
    raise exception 'Choose up to 400 days';
  end if;
  return json_build_object(
    'currency', coalesce((select s.base_currency from accounting.settings s where s.tenant_id = p_tenant), 'USD'),
    'sees_payroll', sees_pay,
    'refreshed_at', (select max(r.refreshed_at) from analytics.daily_rollup r where r.tenant_id = p_tenant),
    'days', (select coalesce(json_agg(json_build_object(
        'day', r.day, 'sales', r.sales, 'invoices', r.invoices, 'cash_in', r.cash_in, 'cash_out', r.cash_out,
        'ar', r.ar_balance, 'ap', r.ap_balance, 'stock_value', r.stock_value, 'headcount', r.headcount,
        'payroll', case when sees_pay then r.payroll_cost end) order by r.day), '[]'::json)
      from analytics.daily_rollup r where r.tenant_id = p_tenant and r.day between p_from and p_to));
end;
$$;

-- Owners and admins can rebuild their own company now instead of waiting for the night run
create or replace function analytics.rollup_rebuild(p_tenant uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  last_at timestamptz;
  n integer;
begin
  perform accounting.require_manager(p_tenant);
  select max(r.refreshed_at) into last_at from analytics.daily_rollup r where r.tenant_id = p_tenant;
  if last_at > now() - interval '5 minutes' then
    raise exception 'The daily numbers were rebuilt a few minutes ago. Try again shortly';
  end if;
  n := analytics.rollup_refresh(p_tenant, current_date - 400, current_date - 1);
  return json_build_object('days', n, 'refreshed_at', now());
end;
$$;

revoke all on function analytics.rollup_refresh(uuid, date, date), analytics.rollup_all() from public, anon, authenticated;
revoke all on function analytics.rollup_series(uuid, date, date), analytics.rollup_rebuild(uuid) from public, anon;
grant execute on function analytics.rollup_series(uuid, date, date), analytics.rollup_rebuild(uuid) to authenticated;

-- =====================================================================================================
-- Schedules
-- =====================================================================================================
select cron.schedule('core-event-bus', '* * * * *', $$SELECT core.bus_tick()$$);
select cron.schedule('analytics-daily-rollup', '45 2 * * *', $$SELECT analytics.rollup_all()$$);

notify pgrst, 'reload schema';
