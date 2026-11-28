-- 1638: Automatic incidents on the status page, and a failure feed for platform admins.
-- The status page (892) records a check per component every 5 minutes (platform.status_checks) but incidents were only
-- ever posted by hand, so 11,000+ checks produced 0 incidents. This adds:
--   1. A trigger on platform.status_checks. When a component's check fails 3 times in a row an incident is opened on
--      the public status page (started at the first failure, with the first error). When it then passes 2 times in a
--      row the incident is resolved and the outage duration (first failure to first pass) is recorded.
--      One open incident per component: nothing is opened while any unresolved incident already lists that component.
--      The trigger only reads the result a check already wrote; how checks run (platform.status_tick) is unchanged,
--      and any error inside the trigger is turned into a warning so a check is never lost because of it.
--   2. public.platform_failure_feed(p_days): failed cron jobs, pg_net request errors, failed webhook deliveries,
--      failed messages and failed status checks, grouped with counts and the last error. Platform admins only
--      (sysadmin.require_admin, which needs two-step sign-in). Tenants and anon cannot call it.
-- Availability for 7/30/90 days is computed on the page from the daily counts public.status_public() already returns.
-- Additive only. Undo: supabase/rollback/1638_auto_incidents_down.sql

-- Per-component run of consecutive results, updated by the trigger.
create table if not exists platform.status_streaks (
  component text primary key,
  last_state text not null check (last_state in ('up', 'down')),
  run_length integer not null default 0,
  run_started_at timestamptz not null,
  run_first_detail text,
  updated_at timestamptz not null default now()
);

-- Incidents this migration opened automatically (links to the normal incident row).
create table if not exists platform.status_auto_incidents (
  incident_id uuid primary key references platform.status_incidents(id) on delete cascade,
  component text not null,
  failed_checks integer not null,
  first_error text,
  started_at timestamptz not null,
  recovered_at timestamptz,
  resolved_at timestamptz,
  duration_seconds integer,
  created_at timestamptz not null default now()
);
create unique index if not exists status_auto_incidents_one_open on platform.status_auto_incidents (component) where resolved_at is null;

alter table platform.status_streaks enable row level security;
alter table platform.status_auto_incidents enable row level security;
revoke all on platform.status_streaks from public, anon, authenticated;
revoke all on platform.status_auto_incidents from public, anon, authenticated;

create or replace function platform.status_auto_incident_on_check()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  c_open_after constant int := 3;   -- failures in a row that open an incident
  c_close_after constant int := 2;  -- passes in a row that resolve it
  v_streak platform.status_streaks;
  v_name text;
  v_id uuid;
  v_auto platform.status_auto_incidents;
  v_secs int;
begin
  if new.state not in ('up', 'down') then return null; end if;
  if tg_op = 'UPDATE' and old.state is not distinct from new.state then return null; end if;

  begin
    select * into v_streak from platform.status_streaks where component = new.component for update;
    if not found or v_streak.last_state <> new.state then
      insert into platform.status_streaks (component, last_state, run_length, run_started_at, run_first_detail, updated_at)
      values (new.component, new.state, 1, new.checked_at, left(new.detail, 200), now())
      on conflict (component) do update set last_state = excluded.last_state, run_length = 1,
        run_started_at = excluded.run_started_at, run_first_detail = excluded.run_first_detail, updated_at = now()
      returning * into v_streak;
    else
      update platform.status_streaks set run_length = run_length + 1, updated_at = now()
      where component = new.component returning * into v_streak;
    end if;

    if new.state = 'down' and v_streak.run_length >= c_open_after
       and not exists (select 1 from platform.status_incidents i
                       where i.status <> 'resolved' and new.component = any (i.components)) then
      select name into v_name from platform.status_components where key = new.component;
      insert into platform.status_incidents (title, impact, status, components, started_at)
      values (coalesce(v_name, new.component) || ' checks are failing', 'major', 'investigating',
              array[new.component], v_streak.run_started_at)
      returning id into v_id;
      insert into platform.status_incident_updates (incident_id, status, body, created_at)
      values (v_id, 'investigating',
        'Opened automatically: ' || v_streak.run_length || ' checks in a row failed. First failure at '
        || to_char(v_streak.run_started_at at time zone 'utc', 'YYYY-MM-DD HH24:MI') || ' UTC'
        || coalesce(': ' || nullif(v_streak.run_first_detail, ''), '') || '.', new.checked_at);
      insert into platform.status_auto_incidents (incident_id, component, failed_checks, first_error, started_at)
      values (v_id, new.component, v_streak.run_length, v_streak.run_first_detail, v_streak.run_started_at);
    elsif new.state = 'up' and v_streak.run_length >= c_close_after then
      select * into v_auto from platform.status_auto_incidents
      where component = new.component and resolved_at is null for update;
      if found then
        v_secs := greatest(0, round(extract(epoch from (v_streak.run_started_at - v_auto.started_at))))::int;
        update platform.status_auto_incidents
        set recovered_at = v_streak.run_started_at, resolved_at = new.checked_at, duration_seconds = v_secs
        where incident_id = v_auto.incident_id;
        -- Only close it if staff have not already resolved it by hand.
        update platform.status_incidents set status = 'resolved', resolved_at = new.checked_at, updated_at = now()
        where id = v_auto.incident_id and status <> 'resolved';
        if found then
          insert into platform.status_incident_updates (incident_id, status, body, created_at)
          values (v_auto.incident_id, 'resolved',
            'Resolved automatically: ' || v_streak.run_length || ' checks in a row passed. Checks were failing for '
            || case when v_secs < 3600 then greatest(1, round(v_secs / 60.0))::int || ' min'
                    else round(v_secs / 3600.0, 1) || ' h' end || '.', new.checked_at);
        end if;
      end if;
    end if;
  exception when others then
    raise warning 'status auto incident skipped for %: %', new.component, sqlerrm;
  end;
  return null;
end;
$function$;
revoke all on function platform.status_auto_incident_on_check() from public, anon, authenticated;

-- New trigger (no drop-if-exists: dropping takes an exclusive lock on the checks table).
create trigger status_checks_auto_incident
  after insert or update of state on platform.status_checks
  for each row execute function platform.status_auto_incident_on_check();

create or replace function public.platform_failure_feed(p_days integer default 7)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_days int := least(greatest(coalesce(p_days, 7), 1), 30);
  v_since timestamptz;
  v_rows jsonb;
begin
  perform sysadmin.require_admin();
  v_since := now() - make_interval(days => v_days);

  with fails as (
    -- Scheduled jobs that failed
    select 'cron'::text as source, coalesce(j.jobname, 'job ' || d.jobid) as name, d.start_time as at,
           left(d.return_message, 300) as err
    from cron.job_run_details d left join cron.job j on j.jobid = d.jobid
    where d.status = 'failed' and d.start_time >= v_since
    union all
    -- Outbound HTTP calls made with pg_net (pg_net only keeps a few hours of responses)
    select 'http', case when h.timed_out then 'Timed out'
                        when h.status_code is null then 'No answer'
                        else 'Answered ' || h.status_code end,
           h.created, left(coalesce(h.error_msg, 'Answered ' || h.status_code), 300)
    from net._http_response h
    where h.created >= v_since and (h.error_msg is not null or coalesce(h.timed_out, false) or h.status_code >= 500)
    union all
    -- Webhook deliveries that gave up
    select 'webhook', coalesce(w.event, 'webhook'), coalesce(w.finished_at, w.created_at) at time zone 'utc',
           left(coalesce(w.error, 'HTTP ' || w.status_code), 300)
    from integrations.deliveries w
    where w.status = 'failed' and coalesce(w.finished_at, w.created_at) >= (v_since at time zone 'utc')
    union all
    -- SMS, WhatsApp and email messages that failed
    select 'message', m.channel, coalesce(m.sent_at, m.created_at), left(m.error, 300)
    from core.msg_outbox m
    where m.status = 'failed' and coalesce(m.sent_at, m.created_at) >= v_since
    union all
    -- Status page checks that failed
    select 'check', coalesce(sc.name, c.component), c.checked_at, left(c.detail, 300)
    from platform.status_checks c left join platform.status_components sc on sc.key = c.component
    where c.state = 'down' and c.checked_at >= v_since
  ), grouped as (
    select source, name, count(*) as failures, min(at) as first_at, max(at) as last_at,
           (array_agg(err order by at desc))[1] as last_error
    from fails group by source, name
  )
  select coalesce(jsonb_agg(jsonb_build_object('source', source, 'name', name, 'failures', failures,
           'first_at', first_at, 'last_at', last_at, 'last_error', last_error) order by last_at desc), '[]'::jsonb)
  into v_rows from (select * from grouped order by last_at desc limit 200) g;

  return jsonb_build_object('since', v_since, 'days', v_days, 'rows', v_rows,
    'auto_incidents', coalesce((select jsonb_agg(jsonb_build_object('incident_id', a.incident_id, 'component', a.component,
        'started_at', a.started_at, 'recovered_at', a.recovered_at, 'resolved_at', a.resolved_at,
        'duration_seconds', a.duration_seconds, 'first_error', a.first_error) order by a.started_at desc)
      from platform.status_auto_incidents a where a.started_at >= v_since or a.resolved_at is null), '[]'::jsonb));
end;
$function$;
revoke all on function public.platform_failure_feed(integer) from public, anon;
grant execute on function public.platform_failure_feed(integer) to authenticated;

notify pgrst, 'reload schema';
