-- 1597: Device health check on the device page. Read only, rules only, no AI.
--  * Reporting: how many of the last 7 days' hours had at least one reading, and the longest gaps.
--  * Unusual readings: for each metric, the last 24 hours' hourly averages compared with the
--    device's own normal band (mean +/- 3 standard deviations of its hourly averages from the 30 days
--    before that). Needs at least 48 hours of history; otherwise it says so instead of guessing.
-- Adds one function to the existing iot schema. No tables, no changes to existing objects.

create function iot.device_health(p_tenant uuid, p_device uuid)
returns json
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  d iot.devices;
  v_start timestamptz;
  v_hours int;
  v_seen int;
  v_gaps json;
  v_metrics json;
  v_sim boolean;
begin
  perform iot.require_reader(p_tenant);
  select * into d from iot.devices x where x.id = p_device and x.tenant_id = p_tenant;
  if d.id is null then
    raise exception 'Device not found';
  end if;

  -- Reporting window: the last 7 days of full hours, but never before the device was added
  v_start := greatest(date_trunc('hour', now() - interval '7 days'), date_trunc('hour', d.created_at));
  v_hours := greatest(0, (extract(epoch from (date_trunc('hour', now()) - v_start)) / 3600)::int);

  with seen as (
    select distinct date_trunc('hour', r.ts) as h
    from iot.readings r
    where r.device_id = d.id and r.ts >= v_start and r.ts < date_trunc('hour', now())
  ), slots as (
    select g.h, (s.h is not null) as has
    from generate_series(v_start, date_trunc('hour', now()) - interval '1 hour', interval '1 hour') as g(h)
    left join seen s on s.h = g.h
  ), runs as (
    select h, has, h - make_interval(hours => (row_number() over (partition by has order by h))::int) as grp from slots
  ), gaps as (
    select min(h) as gap_from, max(h) + interval '1 hour' as gap_to, count(*)::int as hours
    from runs where not has group by grp
  )
  select (select count(*)::int from seen),
         (select coalesce(json_agg(x order by x.hours desc, x."from" desc), '[]'::json) from (
            select gap_from as "from", gap_to as "to", hours from gaps where hours >= 2
            order by hours desc, gap_from desc limit 5) x)
    into v_seen, v_gaps;

  select coalesce(json_agg(m order by m.metric), '[]'::json), bool_or(m.simulated)
    into v_metrics, v_sim
  from (
    select l.metric, l.unit, b.mean, b.sd, b.base_hours, c.recent_hours, c.recent_avg, c.outside, c.extreme, c.extreme_at,
      (coalesce(b.sim, false) or coalesce(c.sim, false)) as simulated,
      case
        when coalesce(b.base_hours, 0) < 48 then 'not_enough_history'
        when coalesce(c.recent_hours, 0) = 0 then 'no_recent_readings'
        when c.outside > 0 then 'unusual'
        else 'normal'
      end as status,
      case when b.base_hours >= 48 then round((b.mean - 3 * b.sd)::numeric, 3) end as band_low,
      case when b.base_hours >= 48 then round((b.mean + 3 * b.sd)::numeric, 3) end as band_high
    from iot.latest l
    left join lateral (
      select round(avg(h.avg_value)::numeric, 3)::double precision as mean,
        coalesce(stddev_samp(h.avg_value), 0) as sd, count(*)::int as base_hours, bool_or(h.simulated) as sim
      from iot.readings_hourly h
      where h.device_id = d.id and h.metric = l.metric
        and h.hour >= date_trunc('hour', now() - interval '31 days') and h.hour < date_trunc('hour', now() - interval '24 hours')
    ) b on true
    left join lateral (
      select count(*)::int as recent_hours, round(avg(x.a)::numeric, 3) as recent_avg,
        count(*) filter (where b.base_hours >= 48 and abs(x.a - b.mean) > greatest(3 * b.sd, 1e-9))::int as outside,
        (array_agg(round(x.a::numeric, 3) order by abs(x.a - b.mean) desc))[1] as extreme,
        (array_agg(x.hr order by abs(x.a - b.mean) desc))[1] as extreme_at,
        bool_or(x.sim) as sim
      from (
        select date_trunc('hour', r.ts) as hr, avg(r.value) as a, bool_or(r.simulated) as sim
        from iot.readings r
        where r.device_id = d.id and r.metric = l.metric and r.ts >= now() - interval '24 hours' and r.ts <= now() + interval '5 minutes'
        group by 1
      ) x
    ) c on true
    where l.device_id = d.id and l.tenant_id = p_tenant
    limit 20
  ) m;

  return json_build_object(
    'at', now(),
    'window_from', v_start,
    'reporting', json_build_object('hours', v_hours, 'hours_with_readings', v_seen,
      'pct', case when v_hours > 0 then round(100.0 * v_seen / v_hours) end, 'gaps', v_gaps),
    'metrics', v_metrics,
    'simulated', coalesce(v_sim, false) or d.simulated);
end;
$$;

revoke all on function iot.device_health(uuid, uuid) from public, anon;
grant execute on function iot.device_health(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
