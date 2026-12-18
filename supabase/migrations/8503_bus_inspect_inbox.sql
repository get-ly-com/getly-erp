-- 8503 Event bus: see what came back, one delivery list for every connection, and send many again at once.
--
-- * integrations.deliveries keeps the first 2 KB of the receiver's answer (response_body), kept for the same
--   30 days as the rest of the delivery log.
-- * core.bus_deliveries: deliveries across every subscription of a company, filtered by status, subscription
--   or event type, with what was sent and what came back.
-- * core.bus_replay_many: send chosen deliveries again (up to 200). Each keeps its idempotency key so the
--   receiver can tell it is a repeat.
-- * core.bus_overview now also returns each subscription's filter.

alter table integrations.deliveries add column if not exists response_body text;

create or replace function integrations.collect(p_tenant uuid)
returns integer language plpgsql security definer set search_path to '' as $$
declare
  r record;
  handled int := 0;
  ok boolean;
begin
  for r in
    select x.id, x.sent_at, h.id as response_id, h.status_code, h.error_msg, h.timed_out, h.created, h.content
    from integrations.deliveries x
    left join net._http_response h on h.id = x.request_id
    where x.status = 'sending' and (p_tenant is null or x.tenant_id = p_tenant)
    order by x.sent_at
    limit 1000
    for update of x skip locked
  loop
    if r.response_id is not null then
      ok := r.status_code between 200 and 299;
      perform integrations.finish(r.id, ok, r.status_code,
        case
          when ok then null
          when r.timed_out then 'No answer within 5 seconds'
          when r.error_msg is not null then r.error_msg
          else format('The server answered %s', r.status_code)
        end,
        greatest(0, (extract(epoch from (r.created at time zone 'UTC') - r.sent_at) * 1000)::int));
      update integrations.deliveries set response_body = left(r.content, 2000) where id = r.id;
      handled := handled + 1;
    elsif r.sent_at < now() - interval '10 minutes' then
      perform integrations.finish(r.id, false, null, 'No answer received', null);
      handled := handled + 1;
    end if;
  end loop;
  return handled;
end;
$$;

create or replace function core.bus_deliveries(p_tenant uuid, p_status text default null, p_subscription uuid default null,
  p_event_type text default null, p_limit int default 100)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if p_status is not null and p_status not in ('pending', 'sent', 'delivered', 'failed', 'skipped') then
    raise exception 'Unknown status';
  end if;
  perform integrations.collect(p_tenant);
  return (select coalesce(json_agg(r order by r.created_at desc), '[]'::json) from (
    select b.id, b.subscription_id, s.name as subscription_name, b.event_id, e.event_type, e.entity_table, e.entity_id,
      e.occurred_at, b.idempotency_key, b.replay_id is not null as replay, b.status, b.attempts, b.max_attempts,
      case when b.status = 'pending' then b.next_attempt_at end as next_attempt_at,
      b.last_error, b.created_at, b.finished_at,
      w.status as webhook_status, w.status_code, w.duration_ms, w.payload as request_body, w.response_body
    from core.event_deliveries b
    join core.event_subscriptions s on s.id = b.subscription_id
    join core.events e on e.id = b.event_id
    left join integrations.deliveries w on w.id = b.webhook_delivery_id
    where b.tenant_id = p_tenant
      and (p_status is null or b.status = p_status)
      and (p_subscription is null or b.subscription_id = p_subscription)
      and (p_event_type is null or e.event_type = p_event_type)
    order by b.created_at desc
    limit least(greatest(coalesce(p_limit, 100), 1), 200)) r);
end;
$$;

create or replace function core.bus_replay_many(p_tenant uuid, p_deliveries uuid[])
returns json language plpgsql security definer set search_path to '' as $$
declare
  rid uuid := gen_random_uuid();
  n int;
begin
  perform accounting.require_manager(p_tenant);
  if p_deliveries is null or cardinality(p_deliveries) = 0 then
    raise exception 'Choose at least one delivery';
  end if;
  if cardinality(p_deliveries) > 200 then
    raise exception 'Choose up to 200 deliveries at a time';
  end if;
  insert into core.event_deliveries (tenant_id, subscription_id, event_id, idempotency_key, replay_id, max_attempts)
  select p_tenant, b.subscription_id, b.event_id, b.idempotency_key, rid, s.max_attempts
  from core.event_deliveries b
  join core.event_subscriptions s on s.id = b.subscription_id and s.enabled
  where b.tenant_id = p_tenant and b.id = any(p_deliveries) and b.status in ('failed', 'skipped', 'delivered');
  get diagnostics n = row_count;
  if n = 0 then
    raise exception 'None of those can be sent again. Only finished deliveries on a subscription that is on can be';
  end if;
  return json_build_object('replay_id', rid, 'queued', n, 'skipped', cardinality(p_deliveries) - n);
end;
$$;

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
    'webhooks', (select coalesce(json_agg(json_build_object('id', w.id, 'name', w.name, 'enabled', w.enabled, 'url', w.url,
        'secret_hint', w.secret_hint, 'disabled_reason', w.disabled_reason, 'last_success_at', w.last_success_at,
        'last_failure_at', w.last_failure_at) order by w.name), '[]'::json)
      from integrations.webhooks w where w.tenant_id = p_tenant),
    'event_types', (select coalesce(json_agg(json_build_object('type', x.event_type, 'count', x.n, 'last_at', x.last_at) order by x.n desc), '[]'::json)
      from (select e.event_type, count(*) as n, max(e.occurred_at) as last_at from core.events e
            where e.tenant_id = p_tenant and e.occurred_at > now() - interval '90 days' group by e.event_type) x),
    'subscriptions', (select coalesce(json_agg(r order by r.created_at), '[]'::json) from (
      select s.id, s.name, s.event_types, s.target, s.handler, s.webhook_id, s.enabled, s.max_attempts, s.match, s.conditions,
        s.created_at, s.updated_at,
        h.label as handler_label, w.name as webhook_name, w.enabled as webhook_enabled, w.url as webhook_url,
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

create index if not exists event_deliveries_tenant_time_idx on core.event_deliveries (tenant_id, created_at desc);

revoke all on function core.bus_deliveries(uuid, text, uuid, text, int), core.bus_replay_many(uuid, uuid[]) from public, anon;
grant execute on function core.bus_deliveries(uuid, text, uuid, text, int), core.bus_replay_many(uuid, uuid[]) to authenticated;
