-- 7020 Sales per Staff Hour.
--
-- Register sales for each rostered staff hour, over the last 28 full days, three ways: by shift, by day and by location.
-- It answers "which shifts, days and branches earn their staff hours, and which do not".
-- Reads what is already there, nothing new is typed in or stored (no new tables):
--   sales     commerce.orders from the register (channel 'pos'), not cancelled or refunded, order total, by created_at in the
--             company's time zone (scheduler.tz, else UTC). Same sales rule as Peak Hour Staffing (6080).
--   staff     hr.rota_shifts (804) with a person on them (open shifts are not staff). Hours are the shift's own paid hours (break
--             taken off), spread over the hour slots the shift covers, same as 6080. Drafts count: a week is planned before it is published.
--   location  the rota shift's location text (blank = "No location"). A sale belongs to a location when its till session's register
--             name (commerce.shifts.register) matches a rota location (case and spaces ignored). A sale with no matching register
--             is shared between the people rostered in that hour, at any location, by their hours.
--   shift     the shift template name (hr.rota_templates), else the time the shift starts: before 12:00 Morning, before 17:00
--             Afternoon, else Evening.
-- Each hour's sales are shared between the shifts working that hour (at the sale's location) by their share of the hour's staff
-- hours, so every shift carries the sales made while it was on. Sales made when nobody was rostered are reported as "not covered".
-- Named thresholds (returned with the answer):
--   low_ratio  0.7   a location or shift is low when its sales per staff hour are under 70% of the company figure (needs 20+ hours)
--   high_ratio 1.3   ...high when over 130% (20+ hours)
--   day_low    0.6   a day is low when under 60% of the company figure, with at least 8 staff hours
--   min_orders 20    below this many register orders in the window there is not enough trade to judge
-- Not a duplicate of: Peak Hour Staffing (6080, people per weekday-hour and shift moves), Productivity Pulse (5820, revenue per paid
-- hour by team and month from attendance), Labour Cost % (6440, staff COST against sales by cost centre) or Revenue per Employee
-- (6780, revenue per HEAD by month). This one is sales per ROSTERED hour, broken down by rota shift, calendar day and rota location.
-- Rules only, no AI. Owners and admins (hr.is_manager plus the hr.view gate), same as the rota and 6080.

-- Internal: one row per staffed rota shift in the window with its staff hours and the sales it carried.
create or replace function hr.sph7020_shift_sales(p_tenant uuid, p_from date, p_to date, p_tz text)
returns table (shift_id uuid, shift_date date, loc text, band text, staff_hours numeric, sales numeric)
language sql stable security definer set search_path to '' as $f$
  with sh as (
    select r.id, r.shift_date, r.starts_at, r.ends_at, r.hours,
           coalesce(nullif(btrim(r.location), ''), 'No location') loc,
           lower(btrim(coalesce(r.location, ''))) loc_key,
           coalesce(nullif(btrim(t.name), ''),
                    case when r.start_time < time '12:00' then 'Morning' when r.start_time < time '17:00' then 'Afternoon' else 'Evening' end) band
      from hr.rota_shifts r
      left join hr.rota_templates t on t.id = r.template_id and t.tenant_id = r.tenant_id
     where r.tenant_id = p_tenant and r.employee_id is not null and r.ends_at > r.starts_at
       and r.shift_date between p_from - 1 and p_to
  ),
  slots as (   -- staff hours of each shift in each local hour slot inside the window
    select sh.id, sh.loc_key, s.slot,
           sh.hours / nullif(extract(epoch from sh.ends_at - sh.starts_at) / 3600, 0)
             * greatest(extract(epoch from least(sh.ends_at, s.slot + interval '1 hour') - greatest(sh.starts_at, s.slot)) / 3600, 0) ph
      from sh
      cross join lateral generate_series(date_trunc('hour', sh.starts_at), sh.ends_at - interval '1 second', interval '1 hour') s(slot)
     where s.slot::date between p_from and p_to
  ),
  locs as (select distinct loc_key from sh where loc_key <> ''),
  sales as (   -- register sales per local hour slot; loc_key set only when the register name matches a rota location
    select date_trunc('hour', o.created_at at time zone p_tz) slot, l.loc_key, sum(coalesce(o.total, 0)) amt
      from commerce.orders o
      left join commerce.shifts cs on cs.id = o.shift_id and cs.tenant_id = o.tenant_id
      left join locs l on l.loc_key = lower(btrim(coalesce(cs.register, '')))
     where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
       and (o.created_at at time zone p_tz)::date between p_from and p_to
     group by 1, 2
  ),
  slot_tot as (select slot, sum(ph) ph from slots group by slot),
  slot_loc as (select slot, loc_key, sum(ph) ph from slots group by slot, loc_key),
  alloc as (
    select x.id, sum(x.part) amt from (
      select s.id, sa.amt * s.ph / nullif(st.ph, 0) part          -- sale with no matched register: everyone on in that hour
        from sales sa join slots s on s.slot = sa.slot join slot_tot st on st.slot = sa.slot
       where sa.loc_key is null
      union all
      select s.id, sa.amt * s.ph / nullif(sl.ph, 0)                -- sale at a known location: the people on there in that hour
        from sales sa join slots s on s.slot = sa.slot and s.loc_key = sa.loc_key
        join slot_loc sl on sl.slot = sa.slot and sl.loc_key = sa.loc_key
       where sa.loc_key is not null) x
    group by x.id
  )
  select sh.id, sh.shift_date, sh.loc, sh.band, round(sum(s.ph), 2), round(coalesce(max(a.amt), 0), 2)
    from sh join slots s on s.id = sh.id
    left join alloc a on a.id = sh.id
   group by sh.id, sh.shift_date, sh.loc, sh.band
  having sum(s.ph) > 0
$f$;

-- Internal: the whole answer for one company, for the 28 full days before p_today (company-local date).
create or replace function hr.sph7020_calc(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_days constant int := 28;
  c_low constant numeric := 0.7;
  c_high constant numeric := 1.3;
  c_day_low constant numeric := 0.6;
  c_min_hours constant numeric := 20;
  c_min_day_hours constant numeric := 8;
  c_min_orders constant int := 20;
  v_tz text := coalesce(scheduler.tz(p_tenant), 'UTC');
  v_from date := p_today - c_days;
  v_to date := p_today - 1;
  v_orders int; v_total numeric; v_hours numeric; v_sales numeric; v_rate numeric; v_nloc int;
  v_status text; v_rows jsonb; v_loc jsonb; v_band jsonb; v_day jsonb; v_y jsonb; v_low_loc jsonb; v_sentence text; v_cur text;
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;
  v_cur := coalesce((commerce.settings_or_default(p_tenant)).currency, 'USD');

  select count(*), coalesce(sum(coalesce(o.total, 0)), 0) into v_orders, v_total
    from commerce.orders o
   where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
     and (o.created_at at time zone v_tz)::date between v_from and v_to;

  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_rows from hr.sph7020_shift_sales(p_tenant, v_from, v_to, v_tz) x;
  select coalesce(sum(staff_hours), 0), coalesce(sum(sales), 0), count(distinct loc) into v_hours, v_sales, v_nloc
    from jsonb_to_recordset(v_rows) as r(shift_date date, loc text, band text, staff_hours numeric, sales numeric);

  v_status := case when v_hours = 0 then 'no_rota' when v_orders < c_min_orders then 'no_sales' else 'ok' end;
  if v_status <> 'ok' then
    return jsonb_build_object('status', v_status, 'tz', v_tz, 'from', v_from, 'to', v_to, 'days', c_days, 'currency', v_cur,
      'orders', v_orders, 'staff_hours', v_hours,
      'sentence', case v_status when 'no_rota' then 'No staffed shifts on the rota in the last 28 days, so there are no staff hours to measure sales against.'
                    else format('Only %s register sales in the last 28 days, not enough to judge sales per staff hour.', v_orders) end);
  end if;
  v_rate := round(v_sales / v_hours, 2);

  select coalesce(jsonb_agg(jsonb_build_object('location', x.loc, 'staff_hours', x.h, 'sales', x.s, 'shifts', x.n,
           'per_hour', x.r, 'index', x.i,
           'flag', case when v_nloc < 2 or x.h < c_min_hours then 'ok' when x.i < c_low then 'low' when x.i > c_high then 'high' else 'ok' end)
           order by x.r desc nulls last), '[]'::jsonb) into v_loc
    from (select loc, round(sum(staff_hours), 1) h, round(sum(sales), 2) s, count(*) n,
                 round(sum(sales) / nullif(sum(staff_hours), 0), 2) r,
                 round(sum(sales) / nullif(sum(staff_hours), 0) / nullif(v_rate, 0), 2) i
            from jsonb_to_recordset(v_rows) as r(shift_date date, loc text, band text, staff_hours numeric, sales numeric) group by loc) x;

  select coalesce(jsonb_agg(jsonb_build_object('shift', x.band, 'staff_hours', x.h, 'sales', x.s, 'shifts', x.n,
           'per_hour', x.r, 'index', x.i,
           'flag', case when x.h < c_min_hours then 'ok' when x.i < c_low then 'low' when x.i > c_high then 'high' else 'ok' end)
           order by x.r desc nulls last), '[]'::jsonb) into v_band
    from (select band, round(sum(staff_hours), 1) h, round(sum(sales), 2) s, count(*) n,
                 round(sum(sales) / nullif(sum(staff_hours), 0), 2) r,
                 round(sum(sales) / nullif(sum(staff_hours), 0) / nullif(v_rate, 0), 2) i
            from jsonb_to_recordset(v_rows) as r(shift_date date, loc text, band text, staff_hours numeric, sales numeric) group by band) x;

  select coalesce(jsonb_agg(jsonb_build_object('date', d.d, 'dow', extract(isodow from d.d)::int,
           'staff_hours', coalesce(x.h, 0), 'sales', coalesce(x.s, 0), 'per_hour', x.r,
           'index', round(x.r / nullif(v_rate, 0), 2),
           'flag', case when coalesce(x.h, 0) < c_min_day_hours then 'ok' when x.r / nullif(v_rate, 0) < c_day_low then 'low' else 'ok' end)
           order by d.d), '[]'::jsonb) into v_day
    from generate_series(v_from, v_to, interval '1 day') g(dd)
    cross join lateral (select g.dd::date d) d
    left join (select shift_date, round(sum(staff_hours), 1) h, round(sum(sales), 2) s,
                      round(sum(sales) / nullif(sum(staff_hours), 0), 2) r
                 from jsonb_to_recordset(v_rows) as r(shift_date date, loc text, band text, staff_hours numeric, sales numeric) group by shift_date) x on x.shift_date = d.d;

  v_y := v_day -> (jsonb_array_length(v_day) - 1);
  select e into v_low_loc from jsonb_array_elements(v_loc) e where e->>'flag' = 'low' order by (e->>'index')::numeric limit 1;

  v_sentence := format('Over the last 28 days the rota had %s staff hours and register sales of %s: %s per staff hour.',
                  to_char(v_hours, 'FM999,999,990'), to_char(v_total, 'FM999,999,999,990'), to_char(v_rate, 'FM999,999,990.00'))
    || case when v_low_loc is not null then format(' %s takes %s per staff hour, %s%% of the company figure.',
                  v_low_loc->>'location', to_char((v_low_loc->>'per_hour')::numeric, 'FM999,999,990.00'), round(100 * (v_low_loc->>'index')::numeric))
            else '' end
    || case when v_y->>'flag' = 'low' then format(' Yesterday was low: %s per staff hour over %s hours.',
                  to_char((v_y->>'per_hour')::numeric, 'FM999,999,990.00'), v_y->>'staff_hours') else '' end;

  return jsonb_build_object(
    'status', 'ok', 'tz', v_tz, 'from', v_from, 'to', v_to, 'days', c_days, 'currency', v_cur,
    'orders', v_orders, 'sales', round(v_total, 2), 'staff_hours', round(v_hours, 1), 'per_hour', v_rate,
    'not_covered', round(greatest(v_total - v_sales, 0), 2),
    'thresholds', jsonb_build_object('low_ratio', c_low, 'high_ratio', c_high, 'day_low', c_day_low, 'min_hours', c_min_hours,
                                     'min_day_hours', c_min_day_hours, 'min_orders', c_min_orders),
    'locations', v_loc, 'shifts', v_band, 'days_list', v_day, 'yesterday', v_y,
    'sentence', v_sentence);
end $$;

-- What the card calls.
create or replace function hr.sph7020_sales_per_hour(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see sales per staff hour' using errcode = '42501';
  end if;
  return hr.sph7020_calc(p_tenant, (now() at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date);
end $$;

-- Daily: tell the owners once when yesterday's sales per staff hour were low (under 60% of the 28-day figure, 8+ staff hours).
create or replace function hr.sph7020_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; y jsonb; n int := 0;
begin
  for t in
    select distinct r.tenant_id from hr.rota_shifts r
     where r.shift_date between current_date - 3 and current_date and r.employee_id is not null
       and exists (select 1 from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner')
  loop
    begin
      g := hr.sph7020_calc(t.tenant_id, (now() at time zone coalesce(scheduler.tz(t.tenant_id), 'UTC'))::date);
      y := g->'yesterday';
      if g->>'status' = 'ok' and y->>'flag' = 'low' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               format('Low sales per staff hour on %s', to_char((y->>'date')::date, 'FMDy DD Mon')),
               left(g->>'sentence', 2000), '/dashboard/hr/rota#sales-per-hour', 'sph7020:low:' || (y->>'date'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.sph7020_shift_sales(uuid, date, date, text), hr.sph7020_calc(uuid, date), hr.sph7020_notify_all()
  from public, anon, authenticated;
revoke all on function hr.sph7020_sales_per_hour(uuid) from public, anon;
grant execute on function hr.sph7020_sales_per_hour(uuid) to authenticated;

select cron.schedule('sales-per-staff-hour-daily', '36 13 * * *', 'select hr.sph7020_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'sales-per-staff-hour-daily');
