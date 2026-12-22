-- 8930 Pushover alerts: send chosen ErpJoy events to a company's Pushover account or delivery group.
--
-- Browser and phone-app push already exist (071, 1011, 8420) and stay as they are. This adds:
--   * core.pushover: one connection per company. Both keys live in Vault and are never returned.
--   * core.pushover_catalog(): 24 ready-made alerts, each with its own switch, all off to begin with.
--   * core.pushover_log: the queue and the delivery history (30 days), with the reason when one is held or fails.
--   * A "pushover" action for Workflows (1153), with its own conditions and an outside-working-hours option.
-- Delivery: core.pushover_tick (minute batch) calls /api/push/pushover, which claims a batch, sends it and reports back.
-- Safety: Pushover blocks a server's address after repeated bad requests, and all companies share ours. So a refused
-- key stops that company's sending at once, until someone saves new keys. At most 30 alerts per company in 10 minutes;
-- after that, one "many alerts" message, and the rest are neither sent nor listed. Test companies never send.
-- Rules only, no AI.

create table if not exists core.pushover (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  token_secret_id uuid not null,
  user_secret_id uuid not null,
  key_hint text not null,
  key_version int not null default 1,
  device text,
  sound text,
  enabled boolean not null default true,
  include_details boolean not null default true,
  time_zone text not null default 'UTC',
  work_from int not null default 9 check (work_from between 0 and 23),
  work_to int not null default 17 check (work_to between 1 and 24),
  work_days int[] not null default '{1,2,3,4,5}',
  problem text,
  paused_until timestamptz,
  quota_left int,
  quota_limit int,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (work_from < work_to)
);

create table if not exists core.pushover_alerts (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  alert_key text not null,
  enabled boolean not null default false,
  priority int not null default 0 check (priority between -1 and 1),
  send_when text not null default 'always' check (send_when in ('always', 'work_hours', 'outside_hours')),
  updated_at timestamptz not null default now(),
  primary key (tenant_id, alert_key)
);

create table if not exists core.pushover_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  source text not null check (source in ('alert', 'workflow', 'test', 'summary')),
  label text not null,
  dedupe_key text not null,
  title text not null,
  body text not null default '',
  link text,
  priority int not null default 0,
  status text not null default 'queued' check (status in ('queued', 'sending', 'sent', 'failed', 'held')),
  reason text,
  attempts int not null default 0,
  next_try_at timestamptz not null default now(),
  claimed_at timestamptz,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  unique (tenant_id, dedupe_key)
);
create index if not exists pushover_log_recent on core.pushover_log (tenant_id, created_at desc);
create index if not exists pushover_log_waiting on core.pushover_log (next_try_at) where status in ('queued', 'sending');
create index if not exists pushover_log_created on core.pushover_log (created_at);

alter table core.pushover enable row level security;
alter table core.pushover_alerts enable row level security;
alter table core.pushover_log enable row level security;
-- No policies: only the functions below read or write these
revoke all on core.pushover, core.pushover_alerts, core.pushover_log from public, anon, authenticated;

-- Removing a connection removes its keys. Only this company's own: a test copy carries the same ids.
create or replace function core.pushover_forget_keys()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  delete from vault.secrets s where s.id in (old.token_secret_id, old.user_secret_id)
    and s.name in ('pushover-token-' || old.tenant_id, 'pushover-user-' || old.tenant_id);
  return null;
end;
$$;
drop trigger if exists pushover_forget_keys on core.pushover;
create trigger pushover_forget_keys after delete on core.pushover for each row execute function core.pushover_forget_keys();

create or replace function core.pushover_catalog()
returns table (sort int, key text, area text, label text, events text[])
language sql immutable set search_path to '' as $$
  values
    (1,  'ticket_new',       'Support tickets', 'A new ticket arrives',              array['ticket.created']),
    (2,  'ticket_urgent',    'Support tickets', 'A ticket becomes urgent',           array['ticket.created', 'ticket.updated']),
    (3,  'ticket_assigned',  'Support tickets', 'A ticket is assigned to someone',   array['ticket.updated']),
    (4,  'ticket_reopened',  'Support tickets', 'A solved ticket is opened again',   array['ticket.updated']),
    (5,  'ticket_bad_score', 'Support tickets', 'A customer gives a 1 or 2 rating',  array['ticket.updated']),
    (6,  'lead_new',         'Leads',           'A new lead arrives',                array['lead.created']),
    (7,  'lead_assigned',    'Leads',           'A lead is assigned to someone',     array['lead.updated']),
    (8,  'lead_converted',   'Leads',           'A lead becomes a customer',         array['lead.updated']),
    (9,  'deal_new',         'Deals',           'A new deal is added',               array['deal.created']),
    (10, 'deal_stage',       'Deals',           'A deal moves to another open stage',    array['deal.updated']),
    (11, 'deal_won',         'Deals',           'A deal is won',                     array['deal.updated']),
    (12, 'deal_lost',        'Deals',           'A deal is lost',                    array['deal.updated']),
    (13, 'quote_sent',       'Quotes',          'A quote is sent',                   array['quote.sent']),
    (14, 'quote_accepted',   'Quotes',          'A quote is accepted',               array['quote.accepted']),
    (15, 'quote_declined',   'Quotes',          'A quote is declined',               array['quote.declined']),
    (16, 'payment_in',       'Invoices',        'A customer payment comes in',       array['payment.received']),
    (17, 'invoice_paid',     'Invoices',        'An invoice is paid in full',        array['invoice.paid']),
    (18, 'invoice_void',     'Invoices',        'An invoice is voided',              array['invoice.void']),
    (19, 'task_new',         'Tasks',           'A new task is added',               array['task.created']),
    (20, 'task_assigned',    'Tasks',           'Someone is added to a task',        array['task.updated']),
    (21, 'task_done',        'Tasks',           'A task is finished',                array['task.updated']),
    (22, 'project_new',      'Projects',        'A new project is added',            array['project.created']),
    (23, 'project_done',     'Projects',        'A project is finished',             array['project.updated']),
    (24, 'project_hold',     'Projects',        'A project is put on hold',          array['project.updated'])
$$;

-- Can this company send right now? Null means yes; otherwise the plain-English reason.
create or replace function core.pushover_blocked(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare c core.pushover;
begin
  select * into c from core.pushover where tenant_id = p_tenant;
  if not found then return 'Pushover isn’t connected.'; end if;
  if not c.enabled then return 'Pushover alerts are switched off.'; end if;
  if c.problem is not null then return c.problem; end if;
  if c.paused_until > now() then return 'Your Pushover account has used its messages for this month.'; end if;
  if public.is_test_company(p_tenant) then return 'This is a test copy of your company, so nothing is sent.'; end if;
  return null;
end;
$$;

create or replace function core.pushover_in_hours(c core.pushover, p_at timestamptz)
returns boolean language plpgsql stable set search_path to '' as $$
declare v_local timestamp := p_at at time zone c.time_zone;
begin
  return extract(isodow from v_local)::int = any (c.work_days)
    and extract(hour from v_local)::int >= c.work_from and extract(hour from v_local)::int < c.work_to;
end;
$$;

-- Put one message in the queue. Returns what happened, for the workflow run history.
create or replace function core.pushover_queue(p_tenant uuid, p_source text, p_label text, p_dedupe text,
  p_title text, p_body text, p_link text, p_priority int, p_when text)
returns text language plpgsql security definer set search_path to '' as $$
declare
  burst_limit constant int := 30;
  burst_window constant interval := '10 minutes';
  c core.pushover;
  v_reason text := core.pushover_blocked(p_tenant);
  v_when text := coalesce(p_when, 'always');
  v_recent int;
begin
  if v_reason is not null then return v_reason; end if;
  select * into c from core.pushover where tenant_id = p_tenant;
  if v_when <> 'always' and core.pushover_in_hours(c, now()) <> (v_when = 'work_hours') then
    v_reason := case v_when when 'work_hours' then 'It is outside your working hours.' else 'It is inside your working hours.' end;
  end if;

  select count(*) into v_recent from core.pushover_log
  where tenant_id = p_tenant and created_at > now() - burst_window and source <> 'test' and (status = 'held') = (v_reason is not null);
  if v_recent >= burst_limit then
    if v_reason is null then
      insert into core.pushover_log (tenant_id, source, label, dedupe_key, title, body, link)
      values (p_tenant, 'summary', 'Many alerts at once', 'burst:' || floor(extract(epoch from now()) / 600),
        'Many alerts at once', 'More than 30 alerts in 10 minutes, so the rest are not being sent. Open ErpJoy to see what changed.',
        accounting.app_url() || '/dashboard')
      on conflict (tenant_id, dedupe_key) do nothing;
      v_reason := 'More than 30 alerts in 10 minutes, so this one wasn’t sent.';
    end if;
    return v_reason;
  end if;

  insert into core.pushover_log (tenant_id, source, label, dedupe_key, title, body, link, priority, status, reason)
  values (p_tenant, p_source, left(p_label, 120), p_dedupe, left(coalesce(nullif(btrim(p_title), ''), 'ErpJoy'), 250), left(coalesce(p_body, ''), 1000),
    case when p_link like '/%' then left(accounting.app_url() || p_link, 512) when p_link like 'https://%' and length(p_link) <= 512 then p_link end,
    greatest(-1, least(1, coalesce(p_priority, 0))), case when v_reason is null then 'queued' else 'held' end, v_reason)
  on conflict (tenant_id, dedupe_key) do nothing;
  return coalesce(v_reason, 'queued');
end;
$$;

-- Which ready-made alerts does this event match, and what do they say?
-- p_details = false leaves out names, subjects and amounts.
create or replace function core.pushover_matches(p_tenant uuid, p_type text, p_id uuid, p_payload jsonb, p_details boolean)
returns table (key text, title text, body text, link text)
language plpgsql stable security definer set search_path to '' as $$
declare
  r jsonb := coalesce(p_payload->'record', '{}'::jsonb);
  prev jsonb := coalesce(p_payload->'previous', '{}'::jsonb);
  is_new boolean := p_type like '%.created';
  d boolean := coalesce(p_details, true);
  v_kind text; v_stage text; v_no text; v_cur text; v_what text; v_link text;
begin
  -- Very large records arrive without their old values (8504); the names of what changed are still there
  if coalesce((p_payload->>'trimmed')::boolean, false) and jsonb_typeof(p_payload->'changed') = 'array' then
    select coalesce(jsonb_object_agg(x, null::text), '{}') into prev from jsonb_array_elements_text(p_payload->'changed') x;
  end if;
  case split_part(p_type, '.', 1)
  when 'ticket' then
    v_what := 'Ticket' || coalesce(' #' || (r->>'number'), '');
    v_link := '/dashboard/chat/tickets?t=' || p_id;
    v_no := case when d then concat_ws(' · ', nullif(r->>'subject', ''), nullif(r->>'customer_name', '')) else '' end;
    if is_new then return query select 'ticket_new', 'New ' || lower(left(v_what, 1)) || substr(v_what, 2), v_no, v_link; end if;
    if r->>'priority' = 'urgent' and (is_new or (prev ? 'priority')) then
      return query select 'ticket_urgent', v_what || ' is urgent', v_no, v_link; end if;
    if not is_new and prev ? 'assigned_to' and r->>'assigned_to' is not null then
      return query select 'ticket_assigned', v_what || ' was assigned' || case when d then core.pushover_to(r->>'assigned_to') else '' end, v_no, v_link; end if;
    if prev->>'status' in ('solved', 'closed') and r->>'status' not in ('solved', 'closed') then
      return query select 'ticket_reopened', v_what || ' was opened again', v_no, v_link; end if;
    if prev ? 'csat_rating' and (r->>'csat_rating')::int <= 2 then
      return query select 'ticket_bad_score', v_what || ' got a rating of ' || (r->>'csat_rating') || ' out of 5',
        case when d then coalesce(nullif(r->>'csat_comment', ''), v_no) else '' end, v_link; end if;
  when 'lead' then
    v_link := '/dashboard/crm/lead/' || p_id;
    v_what := case when d then coalesce(': ' || nullif(r->>'name', ''), '') else '' end;
    v_no := case when d then concat_ws(' · ', nullif(r->>'company_name', ''), nullif(r->>'source', '')) else '' end;
    if is_new then return query select 'lead_new', 'New lead' || v_what, v_no, v_link; end if;
    if not is_new and prev ? 'owner_id' and r->>'owner_id' is not null then
      return query select 'lead_assigned', 'Lead assigned' || case when d then core.pushover_to(r->>'owner_id') else '' end || v_what, v_no, v_link; end if;
    if prev ? 'status' and r->>'status' = 'converted' then return query select 'lead_converted', 'Lead became a customer' || v_what, v_no, v_link; end if;
  when 'deal' then
    v_link := '/dashboard/crm/deal/' || p_id;
    v_what := case when d then coalesce(': ' || nullif(r->>'title', ''), '') else '' end;
    v_no := case when d and nullif(r->>'value', '')::numeric > 0 then 'Worth ' || to_char((r->>'value')::numeric, 'FM999,999,999,990.00') else '' end;
    if is_new then return query select 'deal_new', 'New deal' || v_what, v_no, v_link; end if;
    if prev ? 'stage_id' and r->>'stage_id' is not null then
      select s.kind, s.name into v_kind, v_stage from crm.stages s where s.id = (r->>'stage_id')::uuid and s.tenant_id = p_tenant;
      if v_kind = 'won' then return query select 'deal_won', 'Deal won' || v_what, v_no, v_link;
      elsif v_kind = 'lost' then return query select 'deal_lost', 'Deal lost' || v_what,
        case when d then concat_ws(' · ', nullif(v_no, ''), nullif(r->>'lost_reason', '')) else '' end, v_link;
      else return query select 'deal_stage', 'Deal moved to ' || coalesce(v_stage, 'another stage') || v_what, v_no, v_link; end if;
    end if;
  when 'quote' then
    if p_type in ('quote.sent', 'quote.accepted', 'quote.declined') then
      return query select replace(p_type, '.', '_'), 'Quote ' || coalesce((p_payload->>'number') || ' ', '') || 'was ' || split_part(p_type, '.', 2),
        case when d and p_payload->>'total' is not null then 'Total ' || to_char((p_payload->>'total')::numeric, 'FM999,999,999,990.00') else '' end,
        '/dashboard/crm/quote/' || p_id;
    end if;
  when 'payment' then
    if p_type = 'payment.received' then
      select i.invoice_number, i.currency into v_no, v_cur from accounting.invoices i where i.id = (p_payload->>'invoice_id')::uuid and i.tenant_id = p_tenant;
      return query select 'payment_in', case when d then concat_ws(' ', 'Payment of', v_cur, to_char((p_payload->>'amount')::numeric, 'FM999,999,999,990.00'), 'received') else 'Payment received' end,
        coalesce('For invoice ' || v_no, ''), '/dashboard/accounting/invoice/' || (p_payload->>'invoice_id');
    end if;
  when 'invoice' then
    if p_type in ('invoice.paid', 'invoice.void') then
      return query select replace(p_type, '.', '_'), 'Invoice ' || coalesce((p_payload->>'number') || ' ', '') || case p_type when 'invoice.paid' then 'is paid in full' else 'was voided' end,
        case when d and p_payload->>'amount' is not null then concat_ws(' ', p_payload->>'currency', to_char((p_payload->>'amount')::numeric, 'FM999,999,999,990.00')) else '' end,
        '/dashboard/accounting/invoice/' || p_id;
    end if;
  when 'task' then
    v_link := '/dashboard/projects/' || coalesce((r->>'project_id') || '?task=' || p_id, 'my-tasks');
    v_what := case when d then coalesce(': ' || nullif(r->>'title', ''), '') else '' end;
    v_no := case when d and r->>'due_date' is not null then 'Due ' || to_char((r->>'due_date')::date, 'FMDD Mon YYYY') else '' end;
    if is_new then return query select 'task_new', 'New task' || v_what, v_no, v_link; end if;
    if jsonb_typeof(prev->'assignees') = 'array' and exists (select 1 from jsonb_array_elements_text(r->'assignees') a where not (prev->'assignees') ? a) then
      return query select 'task_assigned', 'Task assigned' || case when d then core.pushover_to((select a from jsonb_array_elements_text(r->'assignees') a where not (prev->'assignees') ? a limit 1)) else '' end || v_what, v_no, v_link;
    end if;
    if prev ? 'done_at' and prev->>'done_at' is null and r->>'done_at' is not null then return query select 'task_done', 'Task finished' || v_what, '', v_link; end if;
  when 'project' then
    v_link := '/dashboard/projects/' || p_id;
    v_what := case when d then coalesce(': ' || nullif(r->>'name', ''), '') else coalesce(' ' || (r->>'number'), '') end;
    if is_new then return query select 'project_new', 'New project' || v_what, '', v_link; end if;
    if prev ? 'status' and r->>'status' = 'done' then return query select 'project_done', 'Project finished' || v_what, '', v_link; end if;
    if prev ? 'status' and r->>'status' = 'on_hold' then return query select 'project_hold', 'Project on hold' || v_what, '', v_link; end if;
  else return;
  end case;
end;
$$;

-- " to jane@example.com", or nothing when the person can't be found
create or replace function core.pushover_to(p_user text)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce((select ' to ' || u.email from auth.users u where u.id::text = p_user), '')
$$;

create or replace function core.pushover_on_event()
returns trigger language plpgsql security definer set search_path to '' as $$
declare a record; m record; v_details boolean;
begin
  if not exists (select 1 from core.pushover_alerts x join core.pushover_catalog() k on k.key = x.alert_key
                 where x.tenant_id = new.tenant_id and x.enabled and new.event_type = any (k.events)) then
    return null;
  end if;
  begin
    select include_details into v_details from core.pushover where tenant_id = new.tenant_id;
    if not found then return null; end if;
    for m in select * from core.pushover_matches(new.tenant_id, new.event_type, new.entity_id, new.payload, v_details) loop
      select x.priority, x.send_when, k.label into a
      from core.pushover_alerts x join core.pushover_catalog() k on k.key = x.alert_key
      where x.tenant_id = new.tenant_id and x.alert_key = m.key and x.enabled;
      if found then
        perform core.pushover_queue(new.tenant_id, 'alert', a.label, m.key || ':' || new.id, m.title, m.body, m.link, a.priority, a.send_when);
      end if;
    end loop;
  exception when others then
    -- An alert must never stop the work that raised it
    raise warning 'Pushover alert for event % was skipped: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;
drop trigger if exists pushover_on_event on core.events;
create trigger pushover_on_event after insert on core.events for each row execute function core.pushover_on_event();

-- Does a switched-on alert need this event? p_tenant null asks "for any company?".
create or replace function core.pushover_wants(p_tenant uuid, p_event text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from core.pushover_alerts x
    join core.pushover c on c.tenant_id = x.tenant_id and c.enabled and c.problem is null
    join core.pushover_catalog() k on k.key = x.alert_key
    where x.enabled and (p_tenant is null or x.tenant_id = p_tenant) and p_event = any (k.events))
$$;

-- Teach three existing functions about Pushover by adding lines to whatever version is installed, so a newer
-- version is never overwritten. Stops with an error if the place to add them isn't there.
do $patch$
declare
  p record; def text; at_pos int;
begin
  for p in select * from (values
    ('core.wf_on_event()', 'ELSIF act->>''type'' = ''webhook''',
     'ELSIF act->>''type'' = ''pushover'' THEN -- 8930
          done := done || jsonb_build_object(''type'', ''pushover'', ''result'', core.pushover_queue(NEW.tenant_id, ''workflow'', w.name, ''wf:'' || w.id || '':'' || NEW.id || '':'' || md5(act::text),
            core.wf_fill(act->>''title'', v_payload), core.wf_fill(act->>''body'', v_payload), nullif(act->>''link'', ''''), (act->>''priority'')::int, act->>''when''));
        '),
    ('core.workflow_save(uuid,uuid,jsonb)', 'ELSIF act->>''type'' = ''webhook''',
     'ELSIF act->>''type'' = ''pushover'' THEN -- 8930
      IF coalesce(btrim(act->>''title''), '''') = '''' THEN RAISE EXCEPTION ''Give the Pushover message a title''; END IF;
      IF coalesce(act->>''priority'', ''0'') NOT IN (''-1'', ''0'', ''1'') OR coalesce(act->>''when'', ''always'') NOT IN (''always'', ''work_hours'', ''outside_hours'') THEN
        RAISE EXCEPTION ''Choose how loud the Pushover message is and when it is sent'';
      END IF;
    '),
    ('core.workflow_test_run(uuid,uuid,uuid,integer)', 'elsif act->>''type'' = ''webhook''',
     'elsif act->>''type'' = ''pushover'' then -- 8930
        v_acts := v_acts || jsonb_build_object(''type'', ''pushover'', ''title'', left(core.wf_fill(act->>''title'', v_payload), 250),
          ''body'', left(core.wf_fill(act->>''body'', v_payload), 1000), ''when'', coalesce(act->>''when'', ''always''), ''blocked'', core.pushover_blocked(p_tenant));
      ')
  ) v(fn, anchor, added) loop
    def := pg_get_functiondef(p.fn::regprocedure);
    continue when position(p.added in def) > 0;
    at_pos := position(p.anchor in def);
    if at_pos = 0 then raise exception '8930: % has changed; add the Pushover lines by hand', p.fn; end if;
    execute overlay(def placing p.added || p.anchor from at_pos for length(p.anchor));
  end loop;
end;
$patch$;

-- Change events (8500) are only written for companies with something listening. A switched-on alert now counts, for
-- exactly the events it needs. When alerts are the only listener, one statement writes at most 50 events: no more than
-- 30 alerts would go out anyway, and a big import should not pay for the rest.
do $patch$
declare p record; def text; was text; now_ text; i int;
begin
  for p in select * from (values ('core.emit_inserted_rows()', 'created'), ('core.emit_updated_rows()', 'updated')) v(fn, action) loop
    def := pg_get_functiondef(p.fn::regprocedure);
    continue when position('pushover_wants' in def) > 0;
    for i in 1..3 loop
      was := (array['if not core.anyone_wants_entity_events(TG_ARGV[0]) then', 'where core.wants_entity_events(x.t, TG_ARGV[0]);', '= any(listening) loop'])[i];
      now_ := (array[
        'if not core.anyone_wants_entity_events(TG_ARGV[0]) and not core.pushover_wants(null, TG_ARGV[0] || ''.' || p.action || ''') then',
        'where core.wants_entity_events(x.t, TG_ARGV[0]) or core.pushover_wants(x.t, TG_ARGV[0] || ''.' || p.action || ''');',
        '= any(listening) limit case when (select bool_or(core.wants_entity_events(l, TG_ARGV[0])) from unnest(listening) l) then null else 50 end loop'])[i];
      if (length(def) - length(replace(def, was, ''))) <> length(was) then raise exception '8930: % has changed; add the Pushover check by hand', p.fn; end if;
      def := replace(def, was, now_);
    end loop;
    execute def;
  end loop;
end;
$patch$;

-- ---------------------------------------------------------------- Delivery

create or replace function core.pushover_tick()
returns boolean language plpgsql security definer set search_path to '' as $$
declare v_secret text;
begin
  if not exists (select 1 from core.pushover_log where (status = 'queued' and next_try_at <= now()) or (status = 'sending' and claimed_at < now() - interval '5 minutes')) then
    return false;
  end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'push_dispatch_secret' limit 1;
  if v_secret is null then return false; end if;
  perform net.http_post(url := accounting.app_url() || '/api/push/pushover', body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-dispatch-secret', v_secret), timeout_milliseconds := 60000);
  return true;
end;
$$;

-- For /api/push/pushover, with the shared secret: the next messages and the keys to send them with
create or replace function marketing.pushover_claim(p_secret text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_items jsonb;
begin
  if not marketing.push_secret_ok(p_secret) then raise exception 'Not allowed' using errcode = '42501'; end if;
  delete from core.pushover_log where created_at < now() - interval '30 days';
  -- Given up after three tries, or the connection went away or was stopped since
  update core.pushover_log l set status = 'failed', reason = coalesce(core.pushover_blocked(l.tenant_id), 'Pushover didn’t answer after three tries.')
  where ((l.status = 'queued') or (l.status = 'sending' and l.claimed_at < now() - interval '5 minutes'))
    and (l.attempts >= 3 or core.pushover_blocked(l.tenant_id) is not null);
  with picked as (
    select l.id from core.pushover_log l
    where (l.status = 'queued' and l.next_try_at <= now()) or (l.status = 'sending' and l.claimed_at < now() - interval '5 minutes')
    order by l.priority desc, l.id limit 40 for update skip locked
  ), claimed as (
    update core.pushover_log l set status = 'sending', claimed_at = now(), attempts = attempts + 1
    from picked where l.id = picked.id returning l.*
  )
  select jsonb_agg(jsonb_build_object('id', l.id, 'account', l.tenant_id, 'version', c.key_version, 'token', t.decrypted_secret, 'user', u.decrypted_secret, 'device', c.device, 'sound', c.sound,
      'title', l.title, 'message', coalesce(nullif(l.body, ''), l.title), 'url', l.link, 'priority', l.priority, 'at', extract(epoch from l.created_at)::bigint) order by l.id)
  into v_items
  from claimed l join core.pushover c on c.tenant_id = l.tenant_id
  join vault.decrypted_secrets t on t.id = c.token_secret_id join vault.decrypted_secrets u on u.id = c.user_secret_id;
  return coalesce(v_items, '[]'::jsonb);
end;
$$;

-- What happened to each: ok | bad_keys | quota | refused | later (not tried) | anything else is tried again
create or replace function marketing.pushover_finish(p_secret text, p_results jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; l core.pushover_log; v_sent int := 0; v_problem text;
begin
  if not marketing.push_secret_ok(p_secret) then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_results) is distinct from 'array' then raise exception 'Results must be a list'; end if;
  for r in select x from jsonb_array_elements(p_results) x limit 100 loop
    select * into l from core.pushover_log where id = (r->>'id')::bigint and status = 'sending' for update;
    continue when not found;
    v_problem := null;
    -- New keys were saved while this was on its way: what the old keys got back says nothing about them
    if r->>'result' in ('bad_keys', 'quota') and exists (select 1 from core.pushover c where c.tenant_id = l.tenant_id and c.key_version <> coalesce((r->>'version')::int, 0)) then
      r := '{"result":"later"}';
    end if;
    case r->>'result'
    when 'ok' then
      update core.pushover_log set status = 'sent', sent_at = now(), reason = null where id = l.id;
      update core.pushover set paused_until = null, quota_left = coalesce((r->>'quota_left')::int, quota_left), quota_limit = coalesce((r->>'quota_limit')::int, quota_limit) where tenant_id = l.tenant_id;
      v_sent := v_sent + 1;
    when 'bad_keys' then
      v_problem := 'Pushover didn’t accept your keys. Check them and save again.';
      update core.pushover set problem = v_problem where tenant_id = l.tenant_id;
    when 'quota' then
      v_problem := 'Your Pushover account has used its messages for this month.';
      update core.pushover set quota_left = 0, paused_until = least(now() + interval '32 days', greatest(now() + interval '1 hour', coalesce(to_timestamp((r->>'reset')::bigint), date_trunc('month', now()) + interval '1 month 6 hours'))) where tenant_id = l.tenant_id;
    when 'refused' then
      update core.pushover_log set status = 'failed', reason = left('Pushover refused it: ' || coalesce(r->>'error', 'no reason given'), 300) where id = l.id;
    when 'later' then
      update core.pushover_log set status = 'queued', attempts = greatest(0, attempts - 1) where id = l.id;
    else
      update core.pushover_log set status = case when l.attempts >= 3 then 'failed' else 'queued' end, next_try_at = now() + interval '1 minute' * l.attempts,
        reason = left(coalesce(r->>'error', 'Pushover didn’t answer.'), 300) where id = l.id;
    end case;
    if v_problem is not null then
      update core.pushover_log set status = 'failed', reason = v_problem where tenant_id = l.tenant_id and (id = l.id or status = 'queued');
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      select m.tenant_id, m.user_id, 'Pushover alerts have stopped', v_problem, '/dashboard/integrations/push-alerts', 'pushover-stopped:' || to_char(now(), 'YYYYMMDD')
      from public.tenant_members m where m.tenant_id = l.tenant_id and m.role in ('owner', 'admin')
      on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
    end if;
  end loop;
  return jsonb_build_object('sent', v_sent);
end;
$$;

-- ---------------------------------------------------------------- Settings screen (owners and admins)

create or replace function core.pushover_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare c core.pushover;
begin
  perform marketing.require_admin(p_tenant);
  select * into c from core.pushover where tenant_id = p_tenant;
  return jsonb_build_object(
    'connection', case when c.tenant_id is null then null else jsonb_build_object('key_hint', c.key_hint, 'device', c.device, 'sound', c.sound, 'enabled', c.enabled,
      'include_details', c.include_details, 'time_zone', c.time_zone, 'work_from', c.work_from, 'work_to', c.work_to, 'work_days', c.work_days,
      'blocked', core.pushover_blocked(p_tenant), 'quota_left', c.quota_left, 'quota_limit', c.quota_limit) end,
    'alerts', (select jsonb_agg(jsonb_build_object('key', k.key, 'area', k.area, 'label', k.label, 'enabled', coalesce(x.enabled, false),
        'priority', coalesce(x.priority, 0), 'send_when', coalesce(x.send_when, 'always')) order by k.sort)
      from core.pushover_catalog() k left join core.pushover_alerts x on x.tenant_id = p_tenant and x.alert_key = k.key),
    'log', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'source', l.source, 'label', l.label, 'title', l.title, 'status', l.status, 'reason', l.reason,
        'at', l.created_at) order by l.id desc)
      from (select * from core.pushover_log where tenant_id = p_tenant order by id desc limit 25) l), '[]'::jsonb));
end;
$$;

create or replace function core.pushover_connect(p_tenant uuid, p_token text, p_user text, p_time_zone text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare c core.pushover; v_token text := btrim(p_token); v_user text := btrim(p_user); v_t uuid; v_u uuid; v_zone text := 'UTC';
begin
  perform marketing.require_admin(p_tenant);
  if coalesce(demo.is_demo_tenant(p_tenant), false) then raise exception 'Pushover is turned off in the demo account'; end if;
  if public.is_test_company(p_tenant) then raise exception 'This is a test copy of your company. Connect Pushover in the real one.'; end if;
  if coalesce(v_token, '') !~ '^[A-Za-z0-9]{30}$' then raise exception 'The application token should be 30 letters and numbers'; end if;
  if coalesce(v_user, '') !~ '^[A-Za-z0-9]{30}$' then raise exception 'The user or group key should be 30 letters and numbers'; end if;
  if v_token = v_user then raise exception 'The application token and the user key are two different codes'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pushover:' || p_tenant, 0));
  select * into c from core.pushover where tenant_id = p_tenant;
  if found then
    perform vault.update_secret(c.token_secret_id, v_token);
    perform vault.update_secret(c.user_secret_id, v_user);
    update core.pushover set key_hint = right(v_user, 4), key_version = key_version + 1, problem = null, paused_until = null, quota_left = null, quota_limit = null,
      updated_by = auth.uid(), updated_at = now() where tenant_id = p_tenant;
  else
    if exists (select 1 from pg_catalog.pg_timezone_names where name = p_time_zone) then v_zone := p_time_zone; end if;
    v_t := vault.create_secret(v_token, 'pushover-token-' || p_tenant);
    v_u := vault.create_secret(v_user, 'pushover-user-' || p_tenant);
    insert into core.pushover (tenant_id, token_secret_id, user_secret_id, key_hint, time_zone, updated_by) values (p_tenant, v_t, v_u, right(v_user, 4), v_zone, auth.uid());
  end if;
  return core.pushover_get(p_tenant);
end;
$$;

create or replace function core.pushover_disconnect(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform marketing.require_admin(p_tenant);
  delete from core.pushover where tenant_id = p_tenant;
  update core.pushover_log set status = 'failed', reason = 'Pushover was disconnected.' where tenant_id = p_tenant and status = 'queued';
  return core.pushover_get(p_tenant);
end;
$$;

create or replace function core.pushover_save(p_tenant uuid, p_options jsonb, p_alerts jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_days int[]; v_from int := (p_options->>'work_from')::int; v_to int := (p_options->>'work_to')::int;
  v_device text := nullif(btrim(p_options->>'device'), ''); v_sound text := nullif(btrim(p_options->>'sound'), '');
begin
  perform marketing.require_admin(p_tenant);
  if not exists (select 1 from core.pushover where tenant_id = p_tenant) then raise exception 'Connect Pushover first'; end if;
  if jsonb_typeof(p_alerts) is distinct from 'array' or jsonb_typeof(p_options->'work_days') is distinct from 'array' then raise exception 'Something is missing. Reload the page and try again.'; end if;
  if v_device !~ '^[A-Za-z0-9_-]{1,25}$' then raise exception 'A device name is up to 25 letters, numbers, dashes or underscores'; end if;
  if v_sound !~ '^[A-Za-z0-9_-]{1,40}$' then raise exception 'That sound name isn’t valid'; end if;
  if v_from is null or v_to is null or v_from not between 0 and 23 or v_to not between 1 and 24 or v_from >= v_to then raise exception 'Working hours must start before they end'; end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = p_options->>'time_zone') then raise exception 'Unknown time zone: %', coalesce(p_options->>'time_zone', ''); end if;
  select coalesce(array_agg(distinct x::int order by x::int), '{}') into v_days from jsonb_array_elements_text(p_options->'work_days') x where x ~ '^[1-7]$';
  if exists (select 1 from jsonb_array_elements(p_alerts) a where coalesce(a->>'priority', '0') not in ('-1', '0', '1') or coalesce(a->>'send_when', 'always') not in ('always', 'work_hours', 'outside_hours')) then
    raise exception 'Choose how loud each alert is and when it is sent';
  end if;
  update core.pushover set device = v_device, sound = v_sound, enabled = coalesce((p_options->>'enabled')::boolean, true),
    include_details = coalesce((p_options->>'include_details')::boolean, true), time_zone = p_options->>'time_zone',
    work_from = v_from, work_to = v_to, work_days = v_days, updated_by = auth.uid(), updated_at = now() where tenant_id = p_tenant;
  insert into core.pushover_alerts (tenant_id, alert_key, enabled, priority, send_when)
  select distinct on (k.key) p_tenant, k.key, coalesce((a->>'enabled')::boolean, false), coalesce(a->>'priority', '0')::int, coalesce(a->>'send_when', 'always')
  from jsonb_array_elements(p_alerts) a join core.pushover_catalog() k on k.key = a->>'key'
  on conflict (tenant_id, alert_key) do update set enabled = excluded.enabled, priority = excluded.priority, send_when = excluded.send_when, updated_at = now();
  return core.pushover_get(p_tenant);
end;
$$;

create or replace function core.pushover_test(p_tenant uuid)
returns bigint language plpgsql security definer set search_path to '' as $$
declare v_id bigint; v_reason text;
begin
  perform marketing.require_admin(p_tenant);
  v_reason := core.pushover_blocked(p_tenant);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if (select count(*) from core.pushover_log where tenant_id = p_tenant and source = 'test' and created_at > now() - interval '10 minutes') >= 5 then
    raise exception 'That’s five tests in ten minutes. Wait a little, then try again.';
  end if;
  insert into core.pushover_log (tenant_id, source, label, dedupe_key, title, body, link)
  values (p_tenant, 'test', 'Test', 'test:' || gen_random_uuid(), 'Pushover is working', 'Alerts from ErpJoy will arrive here.', accounting.app_url() || '/dashboard/integrations/push-alerts')
  returning id into v_id;
  perform core.pushover_tick();
  return v_id;
end;
$$;

revoke all on function core.pushover_forget_keys(), core.pushover_catalog(), core.pushover_blocked(uuid), core.pushover_in_hours(core.pushover, timestamptz),
  core.pushover_queue(uuid, text, text, text, text, text, text, int, text), core.pushover_matches(uuid, text, uuid, jsonb, boolean), core.pushover_to(text),
  core.pushover_on_event(), core.pushover_wants(uuid, text), core.pushover_tick() from public, anon, authenticated;
revoke all on function core.pushover_get(uuid), core.pushover_connect(uuid, text, text, text), core.pushover_disconnect(uuid), core.pushover_save(uuid, jsonb, jsonb),
  core.pushover_test(uuid) from public, anon;
grant execute on function core.pushover_get(uuid), core.pushover_connect(uuid, text, text, text), core.pushover_disconnect(uuid), core.pushover_save(uuid, jsonb, jsonb),
  core.pushover_test(uuid) to authenticated;
-- Reached with the public key by our own server route; each checks the shared secret itself
revoke all on function marketing.pushover_claim(text), marketing.pushover_finish(text, jsonb) from public, authenticated;
grant execute on function marketing.pushover_claim(text), marketing.pushover_finish(text, jsonb) to anon;

insert into sysadmin.minute_batch (jobname, command, position)
select 'pushover-send', 'select core.pushover_tick()', coalesce(max(position), 0) + 1 from sysadmin.minute_batch
on conflict (jobname) do nothing;

notify pgrst, 'reload schema';
