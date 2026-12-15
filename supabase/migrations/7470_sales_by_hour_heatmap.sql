-- 7470 Sales by Hour Heatmap.
--
-- Average register sales for each weekday and hour over the last 12 full weeks, in the company's own time zone, and what that
-- says about opening hours and shifts:
--   trim     an hour at the start or end of a day's usual trading that brings in under 3% of that day's sales: open later or
--            close earlier (walked in from each edge, stops at the first hour that earns its keep, never trims the whole day)
--   peak     runs of hours selling 1.5 times the average trading hour or more: put the most people on
--   quiet    a weekday selling under half of the average trading day: a short day or a closed day
-- Reads what is already there, no new tables, nothing changed (report only):
--   sales    commerce.orders from the register (channel 'pos'), not cancelled or refunded, total less any part refund, by
--            created_at in the company's time zone (scheduler.tz: scheduler setting, else country pack, else UTC). Same sales
--            rule as Peak Hour Staffing (6080) and Sales per Staff Hour (7020). Online orders are left out: they do not need
--            the doors open.
--   usual    an hour is part of usual trading when it had a sale on at least 3 of the 12 same weekdays (25%).
-- Every weekday occurs exactly 12 times in the window, so each cell is a plain weekly average.
-- Named thresholds (returned with the answer so the card can show them): trim_share 0.03, peak_index 1.5, quiet_day 0.5,
-- usual_weeks 3, min_orders 40.
-- Not a duplicate of: Peak Hour Staffing 6080 (needs a rota; compares people rostered with sales and moves shifts) or Sales per
-- Staff Hour 7020 (sales per rostered hour by shift, day and location). This one needs no rota at all: it is the trade's own
-- shape by hour and weekday, for setting opening hours and where shifts should start and end. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Internal: weekly average sales and orders for each weekday and hour, and on how many of the weeks the hour had a sale.
create or replace function analytics.hh7470_grid(p_tenant uuid, p_from date, p_to date, p_tz text, p_weeks int)
returns table (dow int, hod int, sales numeric, orders numeric, weeks_seen int)
language sql stable security definer set search_path to '' as $f$
  with o as (
    select o.created_at at time zone p_tz lt,
           greatest(coalesce(o.total, 0) - coalesce(o.refunded, 0), 0) amt
      from commerce.orders o
     where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
       and (o.created_at at time zone p_tz)::date between p_from and p_to
  )
  select extract(isodow from lt)::int, extract(hour from lt)::int, sum(amt) / p_weeks, count(*)::numeric / p_weeks,
         count(distinct lt::date)::int
    from o group by 1, 2
$f$;

create or replace function analytics.hh7470_calc(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_weeks constant int := 12;
  c_trim constant numeric := 0.03;
  c_peak constant numeric := 1.5;
  c_quiet constant numeric := 0.5;
  c_usual constant int := 3;
  c_min_orders constant int := 40;
  v_days constant text[] := array['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
  v_tz text := coalesce(scheduler.tz(p_tenant), 'UTC');
  v_from date; v_to date; v_orders int; v_week numeric; v_hour_avg numeric; v_day_avg numeric;
  v_g jsonb; v_cells jsonb; v_days_j jsonb := '[]'::jsonb; v_trim jsonb := '[]'::jsonb; v_peaks jsonb; v_quiet jsonb;
  d int; v_open int; v_close int; v_lo int; v_hi int; v_day numeric; v_share numeric; v_cut numeric; v_sentence text;
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;
  v_to := p_today - 1;
  v_from := v_to - (c_weeks * 7 - 1);

  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_g from analytics.hh7470_grid(p_tenant, v_from, v_to, v_tz, c_weeks) x;

  select coalesce(round(sum(orders) * c_weeks), 0)::int, coalesce(sum(sales), 0) into v_orders, v_week from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int);
  if v_orders < c_min_orders or v_week <= 0 then
    return jsonb_build_object('status', 'no_sales', 'tz', v_tz, 'from', v_from, 'to', v_to, 'weeks', c_weeks, 'orders', v_orders,
      'min_orders', c_min_orders, 'cells', '[]'::jsonb, 'days', '[]'::jsonb, 'trim', '[]'::jsonb, 'peaks', '[]'::jsonb,
      'quiet_days', '[]'::jsonb, 'sentence', 'Not enough register sales in the last 12 weeks to draw the week by hour.');
  end if;

  -- average usual trading hour and average trading day (days with any usual hour)
  select avg(sales) into v_hour_avg from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where weeks_seen >= c_usual;
  select avg(t) into v_day_avg from (select sum(sales) t from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) group by dow having max(weeks_seen) >= c_usual) x;
  v_hour_avg := coalesce(nullif(v_hour_avg, 0), v_week / greatest((select count(*) from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int)), 1));

  select coalesce(jsonb_agg(jsonb_build_object('dow', g.dow, 'hour', g.hod, 'sales', round(g.sales, 2), 'orders', round(g.orders, 2),
           'weeks_seen', g.weeks_seen, 'usual', g.weeks_seen >= c_usual, 'index', round(g.sales / v_hour_avg, 2),
           'share_of_day', round(g.sales / nullif(t.total, 0), 4)) order by g.dow, g.hod), '[]'::jsonb)
    into v_cells
    from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) join (select dow, sum(sales) total from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) group by dow) t using (dow);

  -- per weekday: usual opening span, then trim quiet edge hours inward
  for d in 1..7 loop
    select min(hod), max(hod) into v_open, v_close from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where dow = d and weeks_seen >= c_usual;
    select coalesce(sum(sales), 0) into v_day from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where dow = d;
    if v_open is null then
      v_days_j := v_days_j || jsonb_build_object('dow', d, 'open', null, 'close', null, 'sales', round(v_day, 2));
      continue;
    end if;
    v_lo := v_open; v_hi := v_close;
    loop   -- from the opening edge
      exit when v_lo >= v_hi;
      select coalesce(sum(sales), 0) / nullif(v_day, 0) into v_share from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where dow = d and hod = v_lo;
      exit when v_share >= c_trim;
      v_lo := v_lo + 1;
    end loop;
    loop   -- from the closing edge
      exit when v_hi <= v_lo;
      select coalesce(sum(sales), 0) / nullif(v_day, 0) into v_share from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where dow = d and hod = v_hi;
      exit when v_share >= c_trim;
      v_hi := v_hi - 1;
    end loop;
    if v_lo > v_open or v_hi < v_close then
      select coalesce(sum(sales), 0) into v_cut from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int)
       where dow = d and (hod between v_open and v_lo - 1 or hod between v_hi + 1 and v_close);
      v_trim := v_trim || jsonb_build_object('dow', d, 'open', v_open, 'close', v_close + 1, 'new_open', v_lo, 'new_close', v_hi + 1,
        'hours', (v_lo - v_open) + (v_close - v_hi), 'sales_at_stake', round(v_cut, 2),
        'text', format('%s: open %s:00 instead of %s:00 and close %s:00 instead of %s:00, %s hour%s less for %s%% of the day''s sales',
          v_days[d], lpad(v_lo::text, 2, '0'), lpad(v_open::text, 2, '0'), lpad((v_hi + 1)::text, 2, '0'), lpad((v_close + 1)::text, 2, '0'),
          (v_lo - v_open) + (v_close - v_hi), case when (v_lo - v_open) + (v_close - v_hi) = 1 then '' else 's' end,
          round(100 * v_cut / nullif(v_day, 0), 1)));
    end if;
    v_days_j := v_days_j || jsonb_build_object('dow', d, 'open', v_open, 'close', v_close + 1, 'sales', round(v_day, 2));
  end loop;

  -- peak runs: consecutive usual hours on the same weekday at 1.5 times the average trading hour or more
  with p as (select dow, hod, sales from jsonb_to_recordset(v_g) g(dow int, hod int, sales numeric, orders numeric, weeks_seen int) where weeks_seen >= c_usual and sales >= c_peak * v_hour_avg),
  isl as (select p.*, hod - (row_number() over (partition by dow order by hod))::int grp from p),
  blk as (select dow, min(hod) f, max(hod) + 1 t, count(*)::int hours, avg(sales) avg_sales, sum(sales) total from isl group by dow, grp)
  select coalesce(jsonb_agg(jsonb_build_object('dow', dow, 'from', f, 'to', t, 'hours', hours, 'avg_sales', round(avg_sales, 2),
           'index', round(avg_sales / v_hour_avg, 2), 'share_of_week', round(total / v_week, 4)) order by total desc, dow, f), '[]'::jsonb)
    into v_peaks from blk;

  -- quiet weekdays: under half the average trading day (a weekday with no usual hours counts as closed, not quiet)
  select coalesce(jsonb_agg(jsonb_build_object('dow', (x->>'dow')::int, 'sales', (x->>'sales')::numeric,
           'vs_average', round((x->>'sales')::numeric / v_day_avg, 2)) order by (x->>'sales')::numeric), '[]'::jsonb)
    into v_quiet from jsonb_array_elements(v_days_j) x
   where x->>'open' is not null and v_day_avg > 0 and (x->>'sales')::numeric < c_quiet * v_day_avg;

  v_sentence := concat_ws(' ',
    case when jsonb_array_length(v_peaks) > 0 then format('Busiest: %s %s:00 to %s:00, %s times an average trading hour.',
      v_days[(v_peaks->0->>'dow')::int], lpad(v_peaks->0->>'from', 2, '0'), lpad(v_peaks->0->>'to', 2, '0'), v_peaks->0->>'index') end,
    case when jsonb_array_length(v_trim) > 0 then format('%s weekday%s could open later or close earlier for little lost trade.',
      jsonb_array_length(v_trim), case when jsonb_array_length(v_trim) = 1 then '' else 's' end) end,
    case when jsonb_array_length(v_quiet) > 0 then format('%s sells under half an average day.', v_days[(v_quiet->0->>'dow')::int]) end);
  if v_sentence = '' then v_sentence := 'Trade is spread evenly across the hours you open: no hour stands out to cut or to staff up.'; end if;

  return jsonb_build_object(
    'status', 'ok', 'tz', v_tz, 'from', v_from, 'to', v_to, 'weeks', c_weeks, 'orders', v_orders,
    'currency', coalesce((commerce.settings_or_default(p_tenant)).currency, 'USD'),
    'week_sales', round(v_week, 2), 'avg_hour_sales', round(v_hour_avg, 2), 'avg_day_sales', round(v_day_avg, 2),
    'thresholds', jsonb_build_object('trim_share', c_trim, 'peak_index', c_peak, 'quiet_day', c_quiet, 'usual_weeks', c_usual,
      'min_orders', c_min_orders),
    'cells', v_cells, 'days', v_days_j, 'trim', v_trim, 'peaks', v_peaks, 'quiet_days', v_quiet, 'sentence', v_sentence);
end $$;

-- What the card calls. Company-local "today" decides which 12 weeks are used.
create or replace function analytics.hh7470_heatmap(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.hh7470_calc(p_tenant, (now() at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date);
end $$;

-- Daily run, at most one note a week per owner: only when some weekday has quiet edge hours to trim.
create or replace function analytics.hh7470_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0;
begin
  for t in
    select distinct o.tenant_id from commerce.orders o
     where o.channel = 'pos' and o.created_at >= now() - interval '85 days'
       and exists (select 1 from public.tenant_members m where m.tenant_id = o.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.hh7470_calc(t.tenant_id, (now() at time zone coalesce(scheduler.tz(t.tenant_id), 'UTC'))::date);
      if g->>'status' = 'ok' and jsonb_array_length(g->'trim') > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Opening hours: some hours barely sell',
               left(g->>'sentence' || ' ' || (g->'trim'->0->>'text') || '.', 2000),
               '/dashboard/shop#hour-heatmap', 'hourheat:' || to_char(current_date, 'IYYY-IW'), 'insights'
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

revoke all on function analytics.hh7470_grid(uuid, date, date, text, int), analytics.hh7470_calc(uuid, date),
  analytics.hh7470_notify_all() from public, anon, authenticated;
revoke all on function analytics.hh7470_heatmap(uuid) from public, anon;
grant execute on function analytics.hh7470_heatmap(uuid) to authenticated;

select cron.schedule('hour-heatmap-daily', '51 15 * * *', 'select analytics.hh7470_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'hour-heatmap-daily');
