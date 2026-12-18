-- 8710 Send security logs to your own tools (SIEM export: Splunk, Datadog, Microsoft Sentinel, any HTTPS webhook).
--
-- What it reuses instead of building a second pipeline:
--   * core.events + the event bus (3010, 8500-8504). Security happenings become core.events rows with
--     event_type security.*. A plain HTTPS webhook is just an event-bus subscription to security.* on an
--     integrations.webhooks row, so it gets the existing HMAC-SHA256 signing (X-Webhook-Signature), Vault
--     secret, retries with backoff, delivery log, auto-off with an alert, replay and "send test".
--   * Vault (vault.create_secret) for every token; only the last 4 characters are kept to show.
--   * integrations.url_problem (public https only), integrations.alert_managers (pause alert), pg_net, and the
--     8620 minute batch (no new cron connection).
-- What is new (only what the webhook sender can't do): vendor formats and auth headers, and many events per
-- request. security.log_streams holds Splunk / Datadog / Sentinel destinations; security.log_stream_queue and
-- security.log_stream_batches carry events to them in batches of up to 200 (Splunk: one request per event,
-- 50 per batch), with retries (1 min, 5 min, 30 min, 2 h) and a pause plus an owner/admin alert after 5 failed
-- tries in a row.
--
-- Events are only written to core.events for a company that has a log stream or a bus subscription naming
-- security.* (or an exact security type), so nothing grows for anyone else.
--
-- Event format (one JSON object per event, stable names, schema "erpjoy.security.v1"):
--   event_id, event_type, occurred_at (ISO-8601 UTC), tenant {id, name}, actor {user_id, email}, ip, country,
--   outcome, details {...}, source, source_id
-- Event types: security.sign_in, security.threat_alert, security.ai_guard, security.export,
--   security.access_change, security.role_change, security.audit_entry, security.test
--
-- Microsoft Sentinel / Azure Monitor: uses the Logs Ingestion API (data collection endpoint + rule + stream).
-- The older HTTP Data Collector API was retired by Microsoft on 2026-09-14, so it is not offered. The Logs
-- Ingestion API needs a Microsoft Entra access token, which is fetched with a form POST; pg_net can only send
-- JSON bodies, so the token step is not done here. A Sentinel stream saves its settings and waits ("needs the
-- Azure sign-in step") until a service stores a token with security.log_stream_store_access_token.
--
-- Owner only. Undo: supabase/rollback/8710_log_stream_down.sql

create schema if not exists security;

-- ------------------------------------------------------------------ tables
create table if not exists security.log_streams (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  kind text not null check (kind in ('splunk', 'datadog', 'sentinel')),
  endpoint text not null check (length(endpoint) between 9 and 600),
  settings jsonb not null default '{}'::jsonb check (jsonb_typeof(settings) = 'object'),
  event_types text[] not null default '{}',             -- empty = every security event
  secret_id uuid not null,                              -- Vault: Splunk token / Datadog API key / Azure client secret
  secret_hint text not null,
  access_token_id uuid,                                 -- Vault: Sentinel access token (stored by a service)
  access_token_expires_at timestamptz,
  status text not null default 'active' check (status in ('active', 'paused')),
  paused_reason text,
  paused_at timestamptz,
  failures_in_row int not null default 0,
  last_success_at timestamptz,
  last_failure_at timestamptz,
  last_error text,
  dropped_events bigint not null default 0,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists log_streams_tenant on security.log_streams (tenant_id);

create table if not exists security.log_stream_queue (
  id bigint generated always as identity primary key,
  stream_id uuid not null references security.log_streams(id) on delete cascade,
  tenant_id uuid not null,
  event_id uuid not null,
  queued_at timestamptz not null default now(),
  unique (stream_id, event_id)
);
create index if not exists log_stream_queue_stream on security.log_stream_queue (stream_id, id);

create table if not exists security.log_stream_batches (
  id uuid primary key default gen_random_uuid(),
  stream_id uuid not null references security.log_streams(id) on delete cascade,
  tenant_id uuid not null,
  is_test boolean not null default false,
  events jsonb not null check (jsonb_typeof(events) = 'array'),
  event_count int not null,
  status text not null default 'pending' check (status in ('pending', 'sending', 'delivered', 'failed')),
  attempts int not null default 0,
  max_attempts int not null default 5 check (max_attempts between 1 and 10),
  next_attempt_at timestamptz not null default now(),
  request_ids bigint[] not null default '{}',
  sent_at timestamptz,
  status_code int,
  error text,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists log_stream_batches_due on security.log_stream_batches (next_attempt_at) where status = 'pending';
create index if not exists log_stream_batches_sending on security.log_stream_batches (sent_at) where status = 'sending';
create index if not exists log_stream_batches_stream on security.log_stream_batches (stream_id, created_at desc);

alter table security.log_streams enable row level security;
alter table security.log_stream_queue enable row level security;
alter table security.log_stream_batches enable row level security;
revoke all on security.log_streams, security.log_stream_queue, security.log_stream_batches from public, anon, authenticated;

-- Security events in core.events carry IPs and other people's emails: only owners and admins may read them.
-- Restrictive, so it narrows the existing members-can-read policy (161) for security.* rows only.
drop policy if exists events_security_owner_admin on core.events;
create policy events_security_owner_admin on core.events as restrictive for select to authenticated
  using (event_type not like 'security.%'
         or exists (select 1 from public.tenant_members m
                    where m.tenant_id = events.tenant_id and m.user_id = auth.uid() and m.role in ('owner', 'admin')));

-- ------------------------------------------------------------------ catalog (event bus screens list these)
do $$
begin
  if to_regclass('core.event_catalog') is not null then
    insert into core.event_catalog (event_type, module, entity_table, label, description) values
      ('security.sign_in', 'security', 'security.login_events', 'Sign-in', 'Someone signed in or a sign-in failed. outcome is success or failure; carries IP and country.'),
      ('security.threat_alert', 'security', 'security.threat_alerts', 'Threat alert', 'Threat watch raised an alert (new country, odd hours, impossible travel, failed sign-ins, bulk export, mass delete, role grant).'),
      ('security.ai_guard', 'security', 'security.ai_guard_events', 'AI guard', 'AI guard flagged or blocked a request to an AI feature.'),
      ('security.export', 'security', 'security.export_log', 'Data export', 'Someone exported data. outcome is allowed, masked, approved, needs_approval or blocked.'),
      ('security.access_change', 'security', 'access.events', 'Permission change', 'A permission or access rule was changed.'),
      ('security.role_change', 'security', 'public.tenant_members', 'Role change', 'A person was added, removed, or given a different role.'),
      ('security.audit_entry', 'security', 'accounting.audit_log', 'Audit log entry', 'A record was added, changed or deleted and written to the audit log.'),
      ('security.test', 'security', null, 'Test event', 'A test sent from Security > Send logs to your tools.')
    on conflict (event_type) do update set module = excluded.module, entity_table = excluded.entity_table,
      label = excluded.label, description = excluded.description;
  end if;
end $$;

-- ------------------------------------------------------------------ building events
create or replace function security.log_event(p_type text, p_tenant uuid, p_at timestamptz, p_user uuid, p_email text,
  p_ip text, p_country text, p_outcome text, p_details jsonb, p_source text, p_source_id text)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'schema', 'erpjoy.security.v1',
    'event_type', p_type,
    'occurred_at', to_char(coalesce(p_at, now()) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'tenant', jsonb_build_object('id', p_tenant, 'name', (select t.name from public.tenants t where t.id = p_tenant)),
    'actor', jsonb_build_object('user_id', p_user,
      'email', coalesce(p_email, (select u.email from auth.users u where u.id = p_user))),
    'ip', p_ip,
    'country', p_country,
    'outcome', p_outcome,
    'details', coalesce(p_details, '{}'::jsonb),
    'source', p_source,
    'source_id', p_source_id)
$$;
revoke all on function security.log_event(text, uuid, timestamptz, uuid, text, text, text, text, jsonb, text, text) from public, anon, authenticated;

-- Removes secret-looking fields from an audit change set.
create or replace function security.log_clean_changes(p jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select case when jsonb_typeof(p) <> 'object' then null
    else coalesce((select jsonb_object_agg(k, v) from jsonb_each(p) e(k, v)
      where k !~* '(secret|token|password|passwd|hash|api_key|private_key|iban|account_number|card|cvv|ssn)'), '{}'::jsonb) end
$$;

-- One source row (as jsonb) -> (tenant, event). Sign-ins belong to every company the person is in.
create or replace function security.log_map(p_source text, r jsonb)
returns table (tenant_id uuid, event jsonb) language plpgsql stable security definer set search_path to '' as $$
declare
  uid uuid;
begin
  if p_source = 'security.login_events' then
    uid := coalesce((r->>'user_id')::uuid,
      (select u.id from auth.users u where lower(u.email) = lower(r->>'email') limit 1));
    if uid is null then return; end if;
    return query select m.tenant_id, security.log_event('security.sign_in', m.tenant_id, (r->>'created_at')::timestamptz,
        uid, r->>'email', r->>'ip', r->>'country',
        case when (r->>'success')::boolean then 'success' else 'failure' end,
        jsonb_strip_nulls(jsonb_build_object('reason', r->>'reason', 'city', r->>'city', 'user_agent', r->>'user_agent')),
        p_source, r->>'id')
      from public.tenant_members m where m.user_id = uid;
  elsif p_source = 'security.threat_alerts' then
    return query select (r->>'tenant_id')::uuid, security.log_event('security.threat_alert', (r->>'tenant_id')::uuid,
        (r->>'happened_at')::timestamptz, (r->>'user_id')::uuid, r->>'email', null, null, 'alert',
        jsonb_build_object('rule', r->>'rule', 'severity', r->>'severity', 'title', r->>'title', 'what', r->>'what',
          'why', r->>'why', 'status', r->>'status', 'evidence', r->'evidence'),
        p_source, r->>'id');
  elsif p_source = 'security.ai_guard_events' then
    return query select (r->>'tenant_id')::uuid, security.log_event('security.ai_guard', (r->>'tenant_id')::uuid,
        (r->>'created_at')::timestamptz, (r->>'user_id')::uuid, null, null, null,
        case r->>'verdict' when 'block' then 'blocked' else 'flagged' end,
        jsonb_build_object('feature', r->>'feature', 'verdict', r->>'verdict', 'reasons', r->'reasons', 'masked', (r->>'masked')::int),
        p_source, r->>'id');
  elsif p_source = 'security.export_log' then
    return query select (r->>'tenant_id')::uuid, security.log_event('security.export', (r->>'tenant_id')::uuid,
        (r->>'created_at')::timestamptz, (r->>'user_id')::uuid, r->>'email', null, null, r->>'outcome',
        jsonb_build_object('export', r->>'source', 'format', r->>'format', 'rows', (r->>'row_count')::int,
          'columns', r->'columns', 'masked_columns', r->'masked_columns', 'role', r->>'role', 'reason', r->>'reason'),
        p_source, r->>'id');
  elsif p_source = 'access.events' then
    return query select (r->>'tenant_id')::uuid, security.log_event('security.access_change', (r->>'tenant_id')::uuid,
        (r->>'created_at')::timestamptz, (r->>'user_id')::uuid, null, null, null, 'changed',
        jsonb_build_object('kind', r->>'kind', 'permission', r->>'perm_key', 'target_user', r->>'target_user', 'detail', r->'detail'),
        p_source, r->>'id');
  elsif p_source = 'accounting.audit_log' then
    return query select (r->>'tenant_id')::uuid, security.log_event('security.audit_entry', (r->>'tenant_id')::uuid,
        ((r->>'created_at')::timestamp at time zone 'UTC'), (r->>'user_id')::uuid, r->>'user_email', null, null, r->>'action',
        jsonb_build_object('table', r->>'table_name', 'row_id', r->>'row_id', 'label', r->>'label',
          'changes', security.log_clean_changes(r->'changes')),
        p_source, r->>'id');
  end if;
end;
$$;
revoke all on function security.log_map(text, jsonb) from public, anon, authenticated;

-- ------------------------------------------------------------------ who is listening
create or replace function security.log_type_listed(p_types text[], p_type text)
returns boolean language sql immutable set search_path to '' as $$
  select exists (select 1 from unnest(p_types) t where t = p_type or t = 'security.*')
$$;

-- Any company at all? (cheap first check in every trigger)
create or replace function security.log_anyone()
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from security.log_streams)
      or exists (select 1 from core.event_subscriptions s where s.enabled
                 and exists (select 1 from unnest(s.event_types) t where t like 'security.%'))
$$;
revoke all on function security.log_anyone() from public, anon, authenticated;

create or replace function security.log_wanted(p_tenant uuid, p_type text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from security.log_streams l where l.tenant_id = p_tenant
                 and (cardinality(l.event_types) = 0 or security.log_type_listed(l.event_types, p_type)))
      or exists (select 1 from core.event_subscriptions s where s.tenant_id = p_tenant and s.enabled
                 and security.log_type_listed(s.event_types, p_type))
$$;
revoke all on function security.log_wanted(uuid, text) from public, anon, authenticated;

-- Writes one security event into core.events (the event bus fans it out to webhooks; the trigger below to streams).
create or replace function security.log_emit(p_tenant uuid, p_event jsonb, p_table text, p_key text)
returns uuid language plpgsql security definer set search_path to '' as $$
begin
  if p_tenant is null or not security.log_wanted(p_tenant, p_event->>'event_type') then
    return null;
  end if;
  return core.emit(p_tenant, p_event->>'event_type', p_table,
    md5(p_table || ':' || p_tenant || ':' || p_key)::uuid, p_event, 1, null);
end;
$$;
revoke all on function security.log_emit(uuid, jsonb, text, text) from public, anon, authenticated;

-- Statement trigger for the source tables. TG_ARGV[0] is the source table name. Never stops the write.
create or replace function security.log_capture()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
  x record;
begin
  if not security.log_anyone() then
    return null;
  end if;
  for x in execute 'select m.tenant_id, m.event from new_rows n cross join lateral security.log_map($1, to_jsonb(n)) m'
    using TG_ARGV[0]
  loop
    perform security.log_emit(x.tenant_id, x.event, TG_ARGV[0], coalesce(x.event->>'source_id', gen_random_uuid()::text));
  end loop;
  return null;
exception when others then
  raise warning 'log stream: % not captured: %', TG_ARGV[0], sqlerrm;
  return null;
end;
$$;
revoke all on function security.log_capture() from public, anon, authenticated;

-- Role changes (row trigger: membership writes are rare)
create or replace function security.log_capture_roles()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
  t uuid := coalesce(NEW.tenant_id, OLD.tenant_id);
  who uuid := coalesce(NEW.user_id, OLD.user_id);
  act text := lower(TG_OP);
begin
  if TG_OP = 'UPDATE' and NEW.role is not distinct from OLD.role then
    return null;
  end if;
  if not security.log_anyone() then
    return null;
  end if;
  perform security.log_emit(t,
    security.log_event('security.role_change', t, now(), auth.uid(), null, null, null,
      case act when 'insert' then 'added' when 'delete' then 'removed' else 'changed' end,
      jsonb_build_object('member_user_id', who,
        'member_email', (select u.email from auth.users u where u.id = who),
        'old_role', case when TG_OP <> 'INSERT' then OLD.role end,
        'new_role', case when TG_OP <> 'DELETE' then NEW.role end),
      'public.tenant_members', who::text),
    'public.tenant_members', who::text || ':' || act || ':' || clock_timestamp()::text);
  return null;
exception when others then
  raise warning 'log stream: role change not captured: %', sqlerrm;
  return null;
end;
$$;
revoke all on function security.log_capture_roles() from public, anon, authenticated;

do $$
declare
  src text;
  trg text;
begin
  foreach src in array array['security.login_events', 'security.threat_alerts', 'security.ai_guard_events',
                             'security.export_log', 'access.events', 'accounting.audit_log'] loop
    if to_regclass(src) is null then
      continue;
    end if;
    trg := 'log_stream_capture';
    execute format('drop trigger if exists %I on %s', trg, src);
    execute format('create trigger %I after insert on %s referencing new table as new_rows '
                   'for each statement execute function security.log_capture(%L)', trg, src, src);
  end loop;
  drop trigger if exists log_stream_roles on public.tenant_members;
  create trigger log_stream_roles after insert or update of role or delete on public.tenant_members
    for each row execute function security.log_capture_roles();
end $$;

-- core.events -> queue for each log stream that wants it (paused streams keep queueing)
create or replace function security.log_stream_fanout()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  insert into security.log_stream_queue (stream_id, tenant_id, event_id)
  select l.id, NEW.tenant_id, NEW.id from security.log_streams l
  where l.tenant_id = NEW.tenant_id
    and (cardinality(l.event_types) = 0 or security.log_type_listed(l.event_types, NEW.event_type))
  on conflict (stream_id, event_id) do nothing;
  return null;
exception when others then
  raise warning 'log stream: event % not queued: %', NEW.id, sqlerrm;
  return null;
end;
$$;
revoke all on function security.log_stream_fanout() from public, anon, authenticated;
drop trigger if exists log_stream_fanout on core.events;
create trigger log_stream_fanout after insert on core.events for each row
  when (NEW.event_type like 'security.%') execute function security.log_stream_fanout();

-- ------------------------------------------------------------------ sending
-- Vendor body / headers for one batch. Returns {url, headers, bodies: [jsonb...]} (one body per request).
create or replace function security.log_stream_request(p_stream security.log_streams, p_events jsonb, p_secret text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s jsonb := p_stream.settings;
begin
  if p_stream.kind = 'datadog' then
    return jsonb_build_object('url', p_stream.endpoint,
      'headers', jsonb_build_object('Content-Type', 'application/json', 'DD-API-KEY', p_secret, 'User-Agent', 'ErpJoy-LogStream/1.0'),
      'bodies', jsonb_build_array((select coalesce(jsonb_agg(e || jsonb_build_object(
          'ddsource', 'erpjoy', 'service', coalesce(s->>'service', 'erpjoy'), 'hostname', 'erpjoy',
          'ddtags', 'event_type:' || (e->>'event_type') || ',outcome:' || coalesce(e->>'outcome', 'none'),
          'message', e->>'event_type')), '[]'::jsonb) from jsonb_array_elements(p_events) e)));
  elsif p_stream.kind = 'splunk' then
    return jsonb_build_object('url', p_stream.endpoint,
      'headers', jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Splunk ' || p_secret, 'User-Agent', 'ErpJoy-LogStream/1.0'),
      'bodies', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
          'time', extract(epoch from (e->>'occurred_at')::timestamptz),
          'host', 'erpjoy', 'source', 'erpjoy', 'sourcetype', coalesce(s->>'sourcetype', 'erpjoy:security'),
          'index', s->>'index', 'event', e))), '[]'::jsonb) from jsonb_array_elements(p_events) e));
  else -- sentinel: Logs Ingestion API, p_secret is the Entra access token
    return jsonb_build_object('url', p_stream.endpoint,
      'headers', jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || p_secret, 'User-Agent', 'ErpJoy-LogStream/1.0'),
      'bodies', jsonb_build_array((select coalesce(jsonb_agg(jsonb_build_object(
          'TimeGenerated', e->>'occurred_at', 'EventType', e->>'event_type', 'Outcome', e->>'outcome',
          'TenantId', e->'tenant'->>'id', 'ActorUserId', e->'actor'->>'user_id', 'ActorEmail', e->'actor'->>'email',
          'Ip', e->>'ip', 'Country', e->>'country', 'Source', e->>'source', 'EventId', e->>'event_id',
          'Details', e->'details')), '[]'::jsonb) from jsonb_array_elements(p_events) e)));
  end if;
end;
$$;
revoke all on function security.log_stream_request(security.log_streams, jsonb, text) from public, anon, authenticated;

-- Records a failed try: retry with backoff, or give up; pause the stream after 5 failures in a row.
create or replace function security.log_stream_failed(p_batch uuid, p_code int, p_error text)
returns void language plpgsql security definer set search_path to '' as $$
declare
  b security.log_stream_batches;
  l security.log_streams;
  backoff interval[] := array[interval '1 minute', interval '5 minutes', interval '30 minutes', interval '2 hours', interval '12 hours'];
begin
  select * into b from security.log_stream_batches where id = p_batch for update;
  if b.id is null then return; end if;
  update security.log_stream_batches set
    status = case when b.attempts >= b.max_attempts then 'failed' else 'pending' end,
    next_attempt_at = now() + backoff[least(greatest(b.attempts, 1), 5)],
    finished_at = case when b.attempts >= b.max_attempts then now() end,
    status_code = p_code, error = left(p_error, 300)
  where id = p_batch;
  if b.is_test then
    update security.log_streams set last_error = left('Test: ' || p_error, 300), last_failure_at = now() where id = b.stream_id;
    return;
  end if;
  update security.log_streams set failures_in_row = failures_in_row + 1, last_failure_at = now(), last_error = left(p_error, 300),
    updated_at = now()
  where id = b.stream_id returning * into l;
  if l.failures_in_row >= 5 and l.status = 'active' then
    update security.log_streams set status = 'paused', paused_at = now(),
      paused_reason = 'Paused after 5 failed tries in a row: ' || left(p_error, 200)
    where id = l.id;
    perform integrations.alert_managers(l.tenant_id, 'Security log sending paused',
      format('"%s" failed 5 times in a row (%s), so it was paused. Events are kept for 7 days. Fix it and press Resume in Security > Send logs to your tools.',
        l.name, left(p_error, 120)),
      'log-stream-paused:' || l.id || ':' || to_char(now(), 'YYYY-MM-DD HH24'));
  end if;
end;
$$;
revoke all on function security.log_stream_failed(uuid, int, text) from public, anon, authenticated;

-- Sends one batch with pg_net (the requests leave when the transaction commits).
create or replace function security.log_stream_dispatch(p_batch uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare
  b security.log_stream_batches;
  l security.log_streams;
  secret text;
  req jsonb;
  body jsonb;
  ids bigint[] := '{}';
begin
  select * into b from security.log_stream_batches where id = p_batch for update;
  if b.id is null or b.status <> 'pending' then return 'skipped'; end if;
  select * into l from security.log_streams where id = b.stream_id;
  if l.status <> 'active' and not b.is_test then return 'paused'; end if;

  if l.kind = 'sentinel' then
    if l.access_token_id is null or coalesce(l.access_token_expires_at, now()) < now() + interval '2 minutes' then
      update security.log_streams set last_error = 'Waiting for the Azure sign-in step (access token not available yet)'
        where id = l.id;
      return 'waiting';
    end if;
    select s.decrypted_secret into secret from vault.decrypted_secrets s where s.id = l.access_token_id;
  else
    select s.decrypted_secret into secret from vault.decrypted_secrets s where s.id = l.secret_id;
  end if;
  if secret is null then
    raise exception 'The token is missing. Enter it again.';
  end if;

  req := security.log_stream_request(l, b.events, secret);
  for body in select x from jsonb_array_elements(req->'bodies') x loop
    ids := ids || net.http_post(url := req->>'url', body := body, headers := req->'headers', timeout_milliseconds := 10000);
  end loop;
  update security.log_stream_batches set status = 'sending', request_ids = ids, sent_at = now(), attempts = attempts + 1
    where id = p_batch;
  return 'sending';
end;
$$;
revoke all on function security.log_stream_dispatch(uuid) from public, anon, authenticated;

-- Every minute (8620 minute batch): read answers, make new batches, send what is due, tidy up.
create or replace function security.log_stream_tick()
returns json language plpgsql security definer set search_path to '' as $$
declare
  r record;
  b record;
  codes int[];
  answered int;
  bad int;
  err text;
  made int := 0;
  sent int := 0;
  got int := 0;
  cap int;
  taken jsonb;
  n int;
begin
  if not exists (select 1 from security.log_streams) then
    return json_build_object('collected', 0, 'batched', 0, 'sent', 0);
  end if;

  -- 1. answers
  for b in select x.id, x.stream_id, x.is_test, x.request_ids, x.sent_at, x.event_count
           from security.log_stream_batches x where x.status = 'sending' order by x.sent_at limit 500 for update skip locked loop
    select count(h.id), array_agg(h.status_code), count(*) filter (where h.id is not null and (h.timed_out or h.status_code is null or h.status_code not between 200 and 299)),
           max(coalesce(h.error_msg, case when h.timed_out then 'No answer within 10 seconds' end))
      into answered, codes, bad, err
      from unnest(b.request_ids) q(rid) left join net._http_response h on h.id = q.rid;
    if answered < cardinality(b.request_ids) and b.sent_at > now() - interval '10 minutes' then
      continue;
    end if;
    got := got + 1;
    if answered = cardinality(b.request_ids) and bad = 0 then
      update security.log_stream_batches set status = 'delivered', finished_at = now(), status_code = codes[1], error = null where id = b.id;
      if b.is_test then
        update security.log_streams set last_error = null where id = b.stream_id;
      else
        update security.log_streams set failures_in_row = 0, last_success_at = now(), last_error = null where id = b.stream_id;
      end if;
    else
      perform security.log_stream_failed(b.id,
        (select c from unnest(codes) c where c is not null and c not between 200 and 299 limit 1),
        coalesce(err, case when answered < cardinality(b.request_ids) then 'No answer received'
          else format('The server answered %s', (select c from unnest(codes) c where c is not null and c not between 200 and 299 limit 1)) end));
    end if;
  end loop;

  -- 2. new batches: one batch in flight per stream keeps events in order
  for r in select l.id, l.tenant_id, l.kind from security.log_streams l
           where l.status = 'active'
             and exists (select 1 from security.log_stream_queue q where q.stream_id = l.id)
             and not exists (select 1 from security.log_stream_batches x where x.stream_id = l.id and not x.is_test and x.status in ('pending', 'sending'))
  loop
    cap := case when r.kind = 'splunk' then 50 else 200 end;
    with picked as (
      delete from security.log_stream_queue q where q.id in (
        select q2.id from security.log_stream_queue q2 where q2.stream_id = r.id order by q2.id limit cap)
      returning q.id, q.event_id)
    select coalesce(jsonb_agg(e.payload || jsonb_build_object('event_id', e.id) order by p.id), '[]'::jsonb), count(e.id)
      into taken, n
      from picked p join core.events e on e.id = p.event_id;
    if n > 0 then
      insert into security.log_stream_batches (stream_id, tenant_id, events, event_count) values (r.id, r.tenant_id, taken, n);
      made := made + 1;
    end if;
  end loop;

  -- 3. send what is due
  for b in select x.id from security.log_stream_batches x join security.log_streams l on l.id = x.stream_id
           where x.status = 'pending' and x.next_attempt_at <= now() and (l.status = 'active' or x.is_test)
           order by x.next_attempt_at limit 100
  loop
    begin
      if security.log_stream_dispatch(b.id) = 'sending' then sent := sent + 1; end if;
    exception when others then
      update security.log_stream_batches set attempts = attempts + 1 where id = b.id;
      perform security.log_stream_failed(b.id, null, 'Could not send: ' || sqlerrm);
    end;
  end loop;

  -- 4. tidy: queue older than 7 days (paused too long), finished batches after 30 days
  with old as (
    delete from security.log_stream_queue q where q.id in (
      select q2.id from security.log_stream_queue q2 where q2.queued_at < now() - interval '7 days' limit 5000)
    returning q.stream_id)
  update security.log_streams l set dropped_events = l.dropped_events + o.n
    from (select stream_id, count(*) n from old group by stream_id) o where l.id = o.stream_id;
  delete from security.log_stream_batches where id in (
    select id from security.log_stream_batches where finished_at < now() - interval '30 days' limit 1000);

  return json_build_object('collected', got, 'batched', made, 'sent', sent);
end;
$$;
revoke all on function security.log_stream_tick() from public, anon, authenticated;

-- For a future service that fetches the Entra token for Sentinel streams (service role only).
create or replace function security.log_stream_store_access_token(p_stream uuid, p_token text, p_expires_at timestamptz)
returns void language plpgsql security definer set search_path to '' as $$
declare
  l security.log_streams;
begin
  select * into l from security.log_streams where id = p_stream and kind = 'sentinel' for update;
  if l.id is null then raise exception 'Not found'; end if;
  if l.access_token_id is not null then
    delete from vault.secrets where id = l.access_token_id;
  end if;
  update security.log_streams set
    access_token_id = vault.create_secret(p_token, 'log_stream_token_' || l.id || '_' || extract(epoch from clock_timestamp())::bigint, 'Sentinel access token'),
    access_token_expires_at = p_expires_at, last_error = null
  where id = l.id;
end;
$$;
revoke all on function security.log_stream_store_access_token(uuid, text, timestamptz) from public, anon, authenticated;

-- ------------------------------------------------------------------ owner screen
-- Checks the destination and returns {endpoint, settings}.
create or replace function security.log_stream_target(p_kind text, p_endpoint text, p_settings jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s jsonb := coalesce(p_settings, '{}'::jsonb);
  url text;
  problem text;
begin
  if p_kind = 'datadog' then
    if coalesce(s->>'site', 'datadoghq.com') not in ('datadoghq.com', 'us3.datadoghq.com', 'us5.datadoghq.com', 'datadoghq.eu', 'ap1.datadoghq.com', 'ap2.datadoghq.com', 'ddog-gov.com') then
      raise exception 'Choose your Datadog site';
    end if;
    url := 'https://http-intake.logs.' || coalesce(s->>'site', 'datadoghq.com') || '/api/v2/logs';
    return jsonb_build_object('endpoint', url, 'settings', jsonb_strip_nulls(jsonb_build_object(
      'site', coalesce(s->>'site', 'datadoghq.com'), 'service', left(nullif(btrim(s->>'service'), ''), 60))));
  elsif p_kind = 'splunk' then
    url := btrim(coalesce(p_endpoint, ''));
    if url !~* '/services/collector(/event)?/?$' then
      raise exception 'Use your Splunk HTTP Event Collector address, ending in /services/collector/event';
    end if;
    -- Splunk's own HEC port 8088 is allowed; any other port is not
    problem := integrations.url_problem(regexp_replace(url, '^(https://[^/:]+):8088/', '\1/', 'i'));
    if problem is not null then raise exception '%', problem; end if;
    if s ? 'index' and s->>'index' !~ '^[a-z0-9_][a-z0-9_-]{0,79}$' then raise exception 'The Splunk index name is not valid'; end if;
    return jsonb_build_object('endpoint', url, 'settings', jsonb_strip_nulls(jsonb_build_object(
      'index', nullif(s->>'index', ''), 'sourcetype', left(coalesce(nullif(btrim(s->>'sourcetype'), ''), 'erpjoy:security'), 80))));
  elsif p_kind = 'sentinel' then
    url := rtrim(btrim(coalesce(s->>'dce', '')), '/');
    problem := integrations.url_problem(url);
    if problem is not null then raise exception 'Data collection endpoint: %', problem; end if;
    if url !~* '\.ingest\.monitor\.azure\.(com|us|cn)$' then
      raise exception 'Use the data collection endpoint shown in Azure, like https://my-dce-abcd.eastus-1.ingest.monitor.azure.com';
    end if;
    if coalesce(s->>'dcr_id', '') !~ '^dcr-[0-9a-f]{32}$' then raise exception 'Enter the data collection rule immutable ID (dcr-...)'; end if;
    if coalesce(s->>'stream', '') !~ '^Custom-[A-Za-z0-9_]{1,100}$' then raise exception 'Enter the stream name, like Custom-ErpJoySecurity_CL'; end if;
    if coalesce(s->>'azure_tenant_id', '') !~* '^[0-9a-f-]{36}$' or coalesce(s->>'client_id', '') !~* '^[0-9a-f-]{36}$' then
      raise exception 'Enter the Azure directory (tenant) ID and the app (client) ID';
    end if;
    return jsonb_build_object('endpoint', url || '/dataCollectionRules/' || (s->>'dcr_id') || '/streams/' || (s->>'stream') || '?api-version=2023-01-01',
      'settings', jsonb_build_object('dce', url, 'dcr_id', s->>'dcr_id', 'stream', s->>'stream',
        'azure_tenant_id', lower(s->>'azure_tenant_id'), 'client_id', lower(s->>'client_id')));
  end if;
  raise exception 'Choose Splunk, Datadog or Microsoft Sentinel';
end;
$$;
revoke all on function security.log_stream_target(text, text, jsonb) from public, anon, authenticated;

create or replace function security.log_stream_clean_types(p_types text[])
returns text[] language plpgsql immutable set search_path to '' as $$
declare
  clean text[];
begin
  select coalesce(array_agg(distinct t), '{}') into clean from unnest(coalesce(p_types, '{}')) t where btrim(t) <> '';
  if exists (select 1 from unnest(clean) t where t not in ('security.sign_in', 'security.threat_alert', 'security.ai_guard',
      'security.export', 'security.access_change', 'security.role_change', 'security.audit_entry')) then
    raise exception 'Unknown event type';
  end if;
  return clean;
end;
$$;

create or replace function public.log_stream_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner']);
  return jsonb_build_object(
    'streams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'name', l.name, 'kind', l.kind, 'endpoint', l.endpoint, 'settings', l.settings,
        'event_types', l.event_types, 'token_hint', '****' || l.secret_hint, 'status', l.status,
        'paused_reason', l.paused_reason, 'failures_in_row', l.failures_in_row, 'last_success_at', l.last_success_at,
        'last_failure_at', l.last_failure_at, 'last_error', l.last_error, 'dropped_events', l.dropped_events,
        'waiting', (select count(*) from security.log_stream_queue q where q.stream_id = l.id),
        'sent_7d', (select coalesce(sum(x.event_count), 0) from security.log_stream_batches x
                    where x.stream_id = l.id and x.status = 'delivered' and not x.is_test and x.created_at > now() - interval '7 days'),
        'created_at', l.created_at) order by l.created_at)
      from security.log_streams l where l.tenant_id = p_tenant), '[]'::jsonb),
    'batches', coalesce((select jsonb_agg(jsonb_build_object(
        'id', x.id, 'stream_id', x.stream_id, 'is_test', x.is_test, 'events', x.event_count, 'status', x.status,
        'attempts', x.attempts, 'max_attempts', x.max_attempts,
        'next_attempt_at', case when x.status = 'pending' then x.next_attempt_at end,
        'status_code', x.status_code, 'error', x.error, 'created_at', x.created_at, 'finished_at', x.finished_at) order by x.created_at desc)
      from (select * from security.log_stream_batches y where y.tenant_id = p_tenant order by y.created_at desc limit 50) x), '[]'::jsonb),
    'webhooks', coalesce((select jsonb_agg(jsonb_build_object('subscription_id', s.id, 'name', s.name, 'event_types', s.event_types,
        'enabled', s.enabled, 'webhook_id', s.webhook_id) order by s.created_at)
      from core.event_subscriptions s where s.tenant_id = p_tenant and s.target = 'webhook'
        and exists (select 1 from unnest(s.event_types) t where t like 'security.%')), '[]'::jsonb));
end;
$$;

create or replace function public.log_stream_save(p_tenant uuid, p_id uuid, p_name text, p_kind text, p_endpoint text,
  p_settings jsonb, p_token text, p_event_types text[])
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  t jsonb;
  l security.log_streams;
  token text := nullif(btrim(coalesce(p_token, '')), '');
  sid uuid;
begin
  perform security.require_role(p_tenant, array['owner']);
  if length(btrim(coalesce(p_name, ''))) not between 1 and 80 then raise exception 'Enter a name of up to 80 characters'; end if;
  t := security.log_stream_target(p_kind, p_endpoint, p_settings);
  if token is not null and (length(token) not between 8 and 4000 or token ~ '[[:space:][:cntrl:]]') then
    raise exception 'The token looks wrong. Paste it again without spaces.';
  end if;

  if p_id is null then
    if token is null then raise exception 'Enter the token or API key'; end if;
    if (select count(*) from security.log_streams x where x.tenant_id = p_tenant) >= 5 then
      raise exception 'A company can send to up to 5 log tools';
    end if;
    l.id := gen_random_uuid();
    insert into security.log_streams (id, tenant_id, name, kind, endpoint, settings, event_types, secret_id, secret_hint, created_by)
    values (l.id, p_tenant, btrim(p_name), p_kind, t->>'endpoint', t->'settings', security.log_stream_clean_types(p_event_types),
      vault.create_secret(token, 'log_stream_' || l.id, 'Security log stream token'), right(token, 4), auth.uid())
    returning * into l;
  else
    select * into l from security.log_streams x where x.id = p_id and x.tenant_id = p_tenant for update;
    if l.id is null then raise exception 'Not found' using errcode = '42501'; end if;
    if l.kind <> p_kind then raise exception 'The kind of tool can''t be changed. Add a new one instead.'; end if;
    if token is not null then
      sid := vault.create_secret(token, 'log_stream_' || l.id || '_' || extract(epoch from clock_timestamp())::bigint, 'Security log stream token');
      delete from vault.secrets where id = l.secret_id;
    end if;
    update security.log_streams set name = btrim(p_name), endpoint = t->>'endpoint', settings = t->'settings',
      event_types = security.log_stream_clean_types(p_event_types),
      secret_id = coalesce(sid, secret_id), secret_hint = case when token is not null then right(token, 4) else secret_hint end,
      updated_at = now()
    where id = l.id returning * into l;
  end if;
  return jsonb_build_object('id', l.id, 'token_hint', '****' || l.secret_hint);
end;
$$;

create or replace function public.log_stream_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  l security.log_streams;
begin
  perform security.require_role(p_tenant, array['owner']);
  delete from security.log_streams x where x.id = p_id and x.tenant_id = p_tenant returning * into l;
  if l.id is null then raise exception 'Not found' using errcode = '42501'; end if;
  delete from vault.secrets where id in (l.secret_id, l.access_token_id);
  return jsonb_build_object('deleted', true);
end;
$$;

-- Pause or resume by hand. Resume clears the failure count and retries waiting batches now.
create or replace function public.log_stream_set_paused(p_tenant uuid, p_id uuid, p_paused boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  l security.log_streams;
begin
  perform security.require_role(p_tenant, array['owner']);
  update security.log_streams x set status = case when p_paused then 'paused' else 'active' end,
    paused_at = case when p_paused then now() end,
    paused_reason = case when p_paused then 'Paused by the owner' end,
    failures_in_row = case when p_paused then failures_in_row else 0 end, updated_at = now()
  where x.id = p_id and x.tenant_id = p_tenant returning * into l;
  if l.id is null then raise exception 'Not found' using errcode = '42501'; end if;
  if not p_paused then
    update security.log_stream_batches set next_attempt_at = now() where stream_id = l.id and status = 'pending';
  end if;
  return jsonb_build_object('status', l.status);
end;
$$;

-- One made-up event, sent now. The answer shows in the list within a minute.
create or replace function public.log_stream_send_test(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  l security.log_streams;
  bid uuid;
  ev jsonb;
  res text;
begin
  perform security.require_role(p_tenant, array['owner']);
  select * into l from security.log_streams x where x.id = p_id and x.tenant_id = p_tenant;
  if l.id is null then raise exception 'Not found' using errcode = '42501'; end if;
  if exists (select 1 from security.log_stream_batches x where x.stream_id = l.id and x.is_test and x.created_at > now() - interval '10 seconds') then
    raise exception 'Wait a few seconds before sending another test';
  end if;
  ev := security.log_event('security.test', p_tenant, now(), auth.uid(), null, null, null, 'success',
      jsonb_build_object('message', 'Test event from ErpJoy. If you can see this, security logs reach your tool.'),
      'security.log_streams', l.id::text) || jsonb_build_object('event_id', gen_random_uuid());
  insert into security.log_stream_batches (stream_id, tenant_id, is_test, events, event_count, max_attempts)
  values (l.id, p_tenant, true, jsonb_build_array(ev), 1, 1) returning id into bid;
  res := security.log_stream_dispatch(bid);
  return jsonb_build_object('batch_id', bid, 'state', res);
end;
$$;

-- Plain HTTPS webhook: an event-bus subscription to security.* on a new signed webhook (3010/8502 machinery).
create or replace function public.log_stream_connect_webhook(p_tenant uuid, p_name text, p_url text)
returns json language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner']);
  if to_regprocedure('core.bus_connect(uuid,text,text,text[],text,jsonb)') is null then
    raise exception 'Webhooks are not set up on this server yet';
  end if;
  return core.bus_connect(p_tenant, p_name, p_url, array['security.*'], 'all', '[]'::jsonb);
end;
$$;

-- Download fallback: every security event in a date range (up to 92 days, 50,000 events), read from the
-- source tables so it works even before any stream existed. The download is itself written to the export log.
create or replace function public.log_stream_download(p_tenant uuid, p_from date, p_to date, p_types text[] default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  types text[] := security.log_stream_clean_types(p_types);
  t0 timestamptz := p_from::timestamptz;
  t1 timestamptz := (p_to + 1)::timestamptz;
  members uuid[];
  emails text[];
  out jsonb := '[]'::jsonb;
  part jsonb;
  total int;
begin
  perform security.require_role(p_tenant, array['owner']);
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a start and end date'; end if;
  if p_to - p_from > 92 then raise exception 'Choose up to 92 days at a time'; end if;
  select array_agg(m.user_id), array_agg(lower(u.email)) into members, emails
    from public.tenant_members m left join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant;

  if to_regclass('security.login_events') is not null and (cardinality(types) = 0 or 'security.sign_in' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from security.login_events s
               where s.created_at >= $1 and s.created_at < $2 and (s.user_id = any ($3) or lower(s.email) = any ($4))
               order by s.created_at limit 50000) s cross join lateral security.log_map(''security.login_events'', to_jsonb(s)) m
             where m.tenant_id = $5'
      into part using t0, t1, members, emails, p_tenant;
    out := out || part;
  end if;
  if to_regclass('security.threat_alerts') is not null and (cardinality(types) = 0 or 'security.threat_alert' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from security.threat_alerts s where s.tenant_id = $3
               and s.happened_at >= $1 and s.happened_at < $2 order by s.happened_at limit 50000) s
             cross join lateral security.log_map(''security.threat_alerts'', to_jsonb(s)) m' into part using t0, t1, p_tenant;
    out := out || part;
  end if;
  if to_regclass('security.ai_guard_events') is not null and (cardinality(types) = 0 or 'security.ai_guard' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from security.ai_guard_events s where s.tenant_id = $3
               and s.created_at >= $1 and s.created_at < $2 order by s.created_at limit 50000) s
             cross join lateral security.log_map(''security.ai_guard_events'', to_jsonb(s)) m' into part using t0, t1, p_tenant;
    out := out || part;
  end if;
  if to_regclass('security.export_log') is not null and (cardinality(types) = 0 or 'security.export' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from security.export_log s where s.tenant_id = $3
               and s.created_at >= $1 and s.created_at < $2 order by s.created_at limit 50000) s
             cross join lateral security.log_map(''security.export_log'', to_jsonb(s)) m' into part using t0, t1, p_tenant;
    out := out || part;
  end if;
  if to_regclass('access.events') is not null and (cardinality(types) = 0 or 'security.access_change' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from access.events s where s.tenant_id = $3
               and s.created_at >= $1 and s.created_at < $2 order by s.created_at limit 50000) s
             cross join lateral security.log_map(''access.events'', to_jsonb(s)) m' into part using t0, t1, p_tenant;
    out := out || part;
  end if;
  if to_regclass('accounting.audit_log') is not null and (cardinality(types) = 0 or 'security.audit_entry' = any (types)) then
    execute 'select coalesce(jsonb_agg(m.event), ''[]'') from (select * from accounting.audit_log s where s.tenant_id = $3
               and s.created_at >= ($1 at time zone ''UTC'') and s.created_at < ($2 at time zone ''UTC'') order by s.created_at limit 50000) s
             cross join lateral security.log_map(''accounting.audit_log'', to_jsonb(s)) m' into part using t0, t1, p_tenant;
    out := out || part;
  end if;
  if cardinality(types) = 0 or 'security.role_change' = any (types) then
    select coalesce(jsonb_agg(e.payload || jsonb_build_object('event_id', e.id)), '[]') into part
      from core.events e where e.tenant_id = p_tenant and e.event_type = 'security.role_change'
        and e.occurred_at >= t0 and e.occurred_at < t1;
    out := out || part;
  end if;

  select coalesce(jsonb_agg(x order by x->>'occurred_at'), '[]'::jsonb), count(*) into out, total
    from (select x from jsonb_array_elements(out) x order by x->>'occurred_at' limit 50000) y;

  if to_regclass('security.export_log') is not null then
    execute 'insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, outcome, reason)
             values ($1, auth.uid(), (select u.email from auth.users u where u.id = auth.uid()), ''owner'', ''security_logs'', ''json'', $2, ''allowed'', $3)'
      using p_tenant, total, format('Security logs %s to %s', p_from, p_to);
  end if;
  return jsonb_build_object('events', out, 'count', total, 'capped', total >= 50000);
end;
$$;

revoke all on function public.log_stream_overview(uuid), public.log_stream_save(uuid, uuid, text, text, text, jsonb, text, text[]),
  public.log_stream_delete(uuid, uuid), public.log_stream_set_paused(uuid, uuid, boolean), public.log_stream_send_test(uuid, uuid),
  public.log_stream_connect_webhook(uuid, text, text), public.log_stream_download(uuid, date, date, text[]) from public, anon;
grant execute on function public.log_stream_overview(uuid), public.log_stream_save(uuid, uuid, text, text, text, jsonb, text, text[]),
  public.log_stream_delete(uuid, uuid), public.log_stream_set_paused(uuid, uuid, boolean), public.log_stream_send_test(uuid, uuid),
  public.log_stream_connect_webhook(uuid, text, text), public.log_stream_download(uuid, date, date, text[]) to authenticated;

-- ------------------------------------------------------------------ schedule (8620 minute batch, else own job)
do $$
begin
  if to_regclass('sysadmin.minute_batch') is not null then
    insert into sysadmin.minute_batch (jobname, command, position)
    values ('security-log-stream', 'select security.log_stream_tick()', 90)
    on conflict (jobname) do update set command = excluded.command;
  elsif to_regclass('cron.job') is not null then
    perform cron.schedule('security-log-stream', '* * * * *', 'select security.log_stream_tick()');
  end if;
end $$;
