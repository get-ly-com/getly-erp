-- 6140 Holiday impact planner.
--
-- Lists the public holidays in the next 60 days and, for each one, what is likely to happen: sales against a normal day, who is
-- on the rota, whether that is enough people, and what the holiday pay premium costs.
--
--   Holidays      the company calendar (hr.holidays) plus the verified country pack of the home country (the same two sources the
--                 holiday import agent 1663 uses). The calendar name wins when both list the same date.
--   Last year     the same holiday last year, found by name in the calendar or pack (a moving holiday keeps its name, not its date).
--                 No match: the same calendar date one year earlier, and the card says so.
--   Sales         invoices (sent, partial, paid; base amount, the same sales the season prep planner 5740 reads) plus shop and register
--                 orders that have no invoice, in the base currency, cancelled and refunded left out. By day, company time zone.
--   Normal day    the average of the same weekday 1 to 4 weeks before and after last year's holiday, other holidays left out.
--                 Fewer than 2 of those days with any sales: not enough history, no forecast.
--   Expected      this year's normal day (the same weekday over the last 8 weeks, holidays left out, at least 3 with sales) times last
--                 year's holiday sales divided by last year's normal day. Closed days count as they are: zero sales is a real result.
--   Staff         hr.rota_shifts on the day with a person on them (open shifts are counted apart). Usual hours = average staffed hours
--                 for that weekday over the last 8 weeks. Needed hours = usual hours x the same sales ratio (at most 3x). The gap is
--                 needed minus rostered. People needed = needed hours / the usual hours per person on that weekday.
--   Pay premium   the multiplier for working a public holiday: the country pack payroll section when it carries one
--                 (holiday_pay_multiplier or holiday_multiplier), else the company's own overtime settings (hr.overtime_settings.holiday_multiplier).
--                 With neither, no premium is computed (the answer says so, nothing is assumed). Premium cost = rostered hours x each
--                 person's hourly rate (hr.compensation: hourly as is, salary / (52 x hours per week)) x (multiplier - 1).
--                 Extra staff cost = gap hours x the average hourly rate x the multiplier (1 when none).
--   Overlap       when the season prep planner (5740) or peak hour staffing (6080) is installed, each holiday says if it falls inside
--                 a season prep window (the lift is already part of that plan) or on a weekday with hours already flagged short.
--                 Neither is required: without them this simply leaves the line out.
-- Rules only, no AI. Read only: no new tables. Owners and admins (hr.is_manager), same as the rota.

-- Holidays between two dates from both sources
create or replace function hr.hi_holidays(p_tenant uuid, p_from date, p_to date)
returns table (day date, name text, src text)
language sql stable security definer set search_path to '' as $$
  with home as (
    select coalesce(
      (select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant and tc.is_home limit 1),
      (select tp.code from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'country' order by tp.installed_at desc limit 1)) country
  ), pk as (
    select cp.pack from accounting.country_packs cp join home h on h.country = cp.country where cp.status = 'verified'
  ), p as (
    select case when d->>'date' ~ '^\d{4}-\d{2}-\d{2}$' then (d->>'date')::date end as day, left(btrim(d->>'name'), 100) as name
      from pk, jsonb_array_elements(case when jsonb_typeof(pk.pack->'holidays') = 'array' then pk.pack->'holidays' else '[]'::jsonb end) d
     where length(btrim(coalesce(d->>'name', ''))) > 0
  ), u as (
    select h.holiday_date as day, h.name, 'calendar' as src, 1 as pr from hr.holidays h
     where h.tenant_id = p_tenant and h.holiday_date between p_from and p_to
    union all
    select p.day, p.name, 'country pack', 2 from p where p.day between p_from and p_to
  )
  select distinct on (u.day) u.day, u.name, u.src from u order by u.day, u.pr
$$;

-- Sales by day (base currency), a row for every day in the range
create or replace function hr.hi_sales_day(p_tenant uuid, p_from date, p_to date)
returns table (d date, amt numeric)
language sql stable security definer set search_path to '' as $$
  with z as (
    select case when exists (select 1 from pg_catalog.pg_timezone_names n where n.name = scheduler.tz(p_tenant)) then scheduler.tz(p_tenant) else 'UTC' end tz,
           coalesce(accounting.base_currency(p_tenant), 'USD') cur
  ), s as (
    select i.invoice_date d, coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate) amt
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.invoice_date between p_from and p_to
    union all
    select (o.created_at at time zone z.tz)::date, o.total
      from commerce.orders o, z
     where o.tenant_id = p_tenant and o.invoice_id is null and o.status not in ('cancelled', 'refunded') and o.currency = z.cur
       and o.created_at >= p_from - 1 and o.created_at < p_to + 2
       and (o.created_at at time zone z.tz)::date between p_from and p_to
  )
  select g::date, coalesce(sum(s.amt), 0)
    from generate_series(p_from, p_to, interval '1 day') g left join s on s.d = g::date
   group by 1
$$;

-- Hourly rate of one pay record
create or replace function hr.hi_rate(p_type text, p_amount numeric, p_hours_week numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when p_amount is null or p_amount <= 0 then null
              when p_type = 'hourly' then p_amount
              else p_amount / (52 * greatest(coalesce(p_hours_week, 40), 1)) end
$$;

-- The whole answer for one company. No role check: callers are holiday_impact (checks) and the daily job.
create or replace function hr.hi_calc(p_tenant uuid, p_today date, p_days int default 60)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_comp_weeks constant int := 4;      -- same weekdays taken each side of last year's holiday
  c_min_base constant int := 2;        -- of those, at least this many must have sales
  c_norm_days constant int := 56;      -- window for this year's normal day and usual staffing
  c_min_norm constant int := 3;        -- normal-day weekdays with sales needed
  c_notable constant numeric := 25;    -- a change of this much (percent) either way is worth a notice
  c_cap constant numeric := 3;         -- staffing never scales past this many times the usual
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_country text; v_pack_status text; v_pk jsonb;
  v_mult numeric; v_mult_src text;
  v_avg_rate numeric;
  v_recent_hol date[];
  v_sp boolean := to_regprocedure('analytics.sp_windows(uuid,date)') is not null;
  v_ps boolean := to_regprocedure('hr.peak_staff_calc(uuid,date)') is not null;
  v_peak jsonb := null;
  h record; v_dow int; v_ly date; v_basis text; v_ly_hol date[];
  v_ly_sales numeric; v_ly_base numeric; v_ly_n int; v_ly_pos int;
  v_norm numeric; v_norm_pos int; v_ratio numeric; v_change numeric; v_expected numeric; v_status text;
  v_ros_n int; v_ros_hours numeric; v_open int; v_ros_cost numeric; v_ros_norate int;
  v_use_hours numeric; v_use_people numeric; v_use_days int; v_need_hours numeric; v_gap_hours numeric; v_need_people int; v_gap_people int; v_per_person numeric;
  v_prem numeric; v_extra numeric; v_over jsonb; v_sp_rec record; v_blk jsonb;
  v_items jsonb := '[]'::jsonb; v_item jsonb; v_text text; v_d text;
  v_tot_prem numeric := 0; v_tot_extra numeric := 0; v_tot_delta numeric := 0; v_n int := 0; v_notable int := 0; v_short int := 0;
  v_first jsonb; v_sentence text;
begin
  select coalesce(
      (select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant and tc.is_home limit 1),
      (select tp.code from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'country' order by tp.installed_at desc limit 1))
    into v_country;
  select cp.status, cp.pack->'payroll' into v_pack_status, v_pk from accounting.country_packs cp where cp.country = v_country;

  -- holiday pay multiplier: pack first (only a verified pack), then the company's own setting
  if v_pack_status = 'verified' and jsonb_typeof(v_pk) = 'object' then
    select (x.val)::numeric into v_mult from (
      select v val from (values (v_pk->>'holiday_pay_multiplier'), (v_pk->>'holiday_multiplier')) t(v)
       where v ~ '^[0-9]+(\.[0-9]+)?$' limit 1) x;
    if v_mult is not null and v_mult >= 1 and v_mult <= 5 then v_mult_src := 'country pack'; else v_mult := null; end if;
  end if;
  if v_mult is null then
    select o.holiday_multiplier into v_mult from hr.overtime_settings o where o.tenant_id = p_tenant;
    if v_mult is not null and v_mult >= 1 then v_mult_src := 'company overtime settings'; else v_mult := null; end if;
  end if;

  select avg(hr.hi_rate(c.pay_type, c.amount, c.hours_per_week)) into v_avg_rate
    from hr.employees e join hr.compensation c on c.employee_id = e.id
   where e.tenant_id = p_tenant and c.tenant_id = p_tenant and e.start_date <= p_today and (e.end_date is null or e.end_date >= p_today)
     and hr.hi_rate(c.pay_type, c.amount, c.hours_per_week) between 1 and 1000;

  if not exists (select 1 from hr.hi_holidays(p_tenant, p_today, p_today + p_days)) then
    return jsonb_build_object('status', case when v_country is null and not exists (select 1 from hr.holidays x where x.tenant_id = p_tenant) then 'no_country' else 'no_holidays' end,
      'currency', v_cur, 'today', p_today, 'days', p_days, 'country', v_country, 'pack_status', v_pack_status, 'holidays', '[]'::jsonb,
      'sentence', case when v_country is null and not exists (select 1 from hr.holidays x where x.tenant_id = p_tenant)
        then 'No home country and no holiday calendar yet, so there are no public holidays to plan for.'
        else format('No public holidays in the next %s days.', p_days) end);
  end if;

  v_recent_hol := array(select hh.day from hr.hi_holidays(p_tenant, p_today - c_norm_days, p_today - 1) hh);
  if v_ps then
    begin execute 'select hr.peak_staff_calc($1, $2)' into v_peak using p_tenant, p_today;
    exception when others then v_peak := null; end;
  end if;

  for h in select * from hr.hi_holidays(p_tenant, p_today, p_today + p_days) order by day loop
    v_dow := extract(isodow from h.day)::int;
    v_ratio := null; v_change := null; v_expected := null; v_ly_sales := null; v_ly_base := null; v_norm := null;

    -- the same holiday last year, by name; otherwise the same calendar date
    select a.day into v_ly from hr.hi_holidays(p_tenant, h.day - 400, h.day - 330) a
     where lower(btrim(a.name)) = lower(btrim(h.name)) order by abs(a.day - (h.day - 365)) limit 1;
    if v_ly is not null then v_basis := 'same holiday last year'; else v_ly := (h.day - interval '1 year')::date; v_basis := 'same date last year'; end if;
    v_ly_hol := array(select hh.day from hr.hi_holidays(p_tenant, v_ly - 30, v_ly + 30) hh);

    -- last year's holiday against its own normal days
    select (select s.amt from hr.hi_sales_day(p_tenant, v_ly, v_ly) s),
           avg(b.amt), count(*)::int, count(*) filter (where b.amt > 0)::int
      into v_ly_sales, v_ly_base, v_ly_n, v_ly_pos
      from hr.hi_sales_day(p_tenant, v_ly - 7 * c_comp_weeks, v_ly + 7 * c_comp_weeks) b
     where b.d <> v_ly and (b.d - v_ly) % 7 = 0 and b.d <> all (v_ly_hol);

    -- this year's normal day for that weekday
    select avg(s.amt), count(*) filter (where s.amt > 0)::int into v_norm, v_norm_pos
      from hr.hi_sales_day(p_tenant, p_today - c_norm_days, p_today - 1) s
     where extract(isodow from s.d)::int = v_dow and s.d <> all (v_recent_hol);

    if coalesce(v_ly_pos, 0) >= c_min_base and v_ly_base > 0 and coalesce(v_norm_pos, 0) >= c_min_norm and v_norm > 0 then
      v_ratio := v_ly_sales / v_ly_base;
      v_change := round((v_ratio - 1) * 100, 1);
      v_expected := round(v_norm * v_ratio, 2);
      v_status := 'ok';
    else
      v_status := case when coalesce(v_ly_pos, 0) < c_min_base or coalesce(v_ly_base, 0) <= 0 then 'no_last_year' else 'no_recent_sales' end;
    end if;

    -- who is on the rota that day, and what the premium costs
    select count(distinct r.employee_id) filter (where r.employee_id is not null)::int,
           coalesce(sum(r.hours) filter (where r.employee_id is not null), 0),
           count(*) filter (where r.employee_id is null)::int,
           coalesce(sum(r.hours * coalesce(hr.hi_rate(c.pay_type, c.amount, c.hours_per_week), v_avg_rate)) filter (where r.employee_id is not null), 0),
           count(*) filter (where r.employee_id is not null and hr.hi_rate(c.pay_type, c.amount, c.hours_per_week) is null and v_avg_rate is null)::int
      into v_ros_n, v_ros_hours, v_open, v_ros_cost, v_ros_norate
      from hr.rota_shifts r left join hr.compensation c on c.employee_id = r.employee_id and c.tenant_id = p_tenant
     where r.tenant_id = p_tenant and r.shift_date = h.day;

    -- usual staffing that weekday
    select avg(t.hrs), avg(t.ppl), count(*)::int into v_use_hours, v_use_people, v_use_days from (
      select r.shift_date, sum(r.hours) hrs, count(distinct r.employee_id) ppl from hr.rota_shifts r
       where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between p_today - c_norm_days and p_today - 1
         and extract(isodow from r.shift_date)::int = v_dow and r.shift_date <> all (v_recent_hol)
       group by r.shift_date) t;

    v_need_hours := null; v_gap_hours := null; v_need_people := null; v_gap_people := null; v_extra := null; v_prem := null;
    if v_status = 'ok' and v_use_days > 0 and v_use_hours > 0 then
      v_need_hours := round(v_use_hours * least(v_ratio, c_cap), 1);
      v_gap_hours := round(v_need_hours - v_ros_hours, 1);
      v_per_person := v_use_hours / greatest(v_use_people, 1);
      v_need_people := ceil(v_need_hours / nullif(v_per_person, 0) - 0.0001)::int;
      v_gap_people := v_need_people - v_ros_n;
      if v_gap_hours > 0 and v_avg_rate is not null then v_extra := round(v_gap_hours * v_avg_rate * coalesce(v_mult, 1), 2); end if;
    end if;
    if v_mult is not null and v_ros_norate = 0 then v_prem := round(v_ros_cost * (v_mult - 1), 2); end if;

    -- overlaps with season prep (5740) and peak hour staffing (6080) when they are installed
    v_over := '[]'::jsonb;
    if v_sp then
      begin
        execute 'select start_this, end_this, round(avg_rev / baseline, 1) lift from analytics.sp_windows($1, $2) where $3 between start_this and end_this limit 1'
          into v_sp_rec using p_tenant, p_today, h.day;
        if v_sp_rec.start_this is not null then
          v_over := v_over || jsonb_build_object('kind', 'season_prep', 'link', '/dashboard/today#season-prep',
            'text', format('Falls inside your busy season %s to %s (about %sx a normal week last year). Its lift is already part of the season prep plan, so do not plan stock or staff for it twice.',
              to_char(v_sp_rec.start_this, 'FMDD Mon'), to_char(v_sp_rec.end_this, 'FMDD Mon'), v_sp_rec.lift));
        end if;
      exception when others then null; end;
    end if;
    if v_peak is not null and v_peak->>'status' = 'ok' then
      select x into v_blk from jsonb_array_elements(v_peak->'under') x where (x->>'dow')::int = v_dow limit 1;
      if v_blk is not null then
        v_over := v_over || jsonb_build_object('kind', 'peak_staff', 'link', '/dashboard/hr/rota#peak-staff',
          'text', format('Peak hour staffing already finds %s %s:00 to %s:00 short of people on ordinary days. Fix that first, then add this holiday on top.',
            (array['Mon','Tue','Wed','Thu','Fri','Sat','Sun'])[v_dow], lpad(v_blk->>'from', 2, '0'), lpad(v_blk->>'to', 2, '0')));
      end if;
    end if;

    v_d := to_char(h.day, 'FMDD Mon');
    v_text := case
      when v_status = 'ok' and v_ratio < 0.15 then format('%s: this day is usually close to dead (last year %s, against %s on a normal %s). Plan for next to nothing.',
          h.name, to_char(v_ly_sales, 'FM999,999,999,990'), to_char(v_ly_base, 'FM999,999,999,990'), to_char(v_ly, 'FMDay'))
      when v_status = 'ok' then format('%s: last year sales were %s a normal %s; expect about %s against %s on a normal %s%s.',
          h.name, case when abs(v_change) < 0.5 then 'in line with' else abs(v_change) || '% ' || case when v_change >= 0 then 'above' else 'below' end end, to_char(v_ly, 'FMDay'),
          to_char(v_expected, 'FM999,999,999,990'), to_char(v_norm, 'FM999,999,999,990'), to_char(h.day, 'FMDay'),
          case when v_gap_people is not null and v_gap_people > 0 then format('; the rota is %s short', v_gap_people)
               when v_gap_people is not null and v_gap_people < 0 and v_need_people is not null then format('; %s more rostered than the day needs', -v_gap_people) else '' end)
      when v_status = 'no_last_year' then format('%s: not enough sales around this holiday last year to forecast it.', h.name)
      else format('%s: not enough recent %ss with sales to forecast it.', h.name, to_char(h.day, 'FMDay')) end;

    v_item := jsonb_build_object(
      'date', h.day, 'name', h.name, 'source', h.src, 'weekday', to_char(h.day, 'FMDay'), 'days_away', h.day - p_today,
      'status', v_status, 'last_year_date', v_ly, 'basis', v_basis, 'weekday_differs', extract(isodow from v_ly)::int <> v_dow,
      'last_year_sales', case when v_ly_sales is not null then round(v_ly_sales, 2) end,
      'last_year_normal', case when v_ly_base is not null then round(v_ly_base, 2) end,
      'normal_day', case when v_norm is not null then round(v_norm, 2) end,
      'change_pct', v_change, 'expected_sales', v_expected,
      'expected_delta', case when v_expected is not null then round(v_expected - v_norm, 2) end,
      'rostered_people', v_ros_n, 'rostered_hours', round(v_ros_hours, 1), 'open_shifts', v_open,
      'usual_hours', case when v_use_days > 0 then round(v_use_hours, 1) end,
      'needed_hours', v_need_hours, 'gap_hours', v_gap_hours, 'needed_people', v_need_people, 'gap_people', v_gap_people,
      'premium_cost', v_prem, 'extra_staff_cost', v_extra,
      'overlaps', v_over, 'text', v_text);
    v_items := v_items || v_item;

    v_n := v_n + 1;
    if v_status = 'ok' and abs(v_change) >= c_notable then v_notable := v_notable + 1; end if;
    if v_gap_people is not null and v_gap_people >= 1 then v_short := v_short + 1; end if;
    v_tot_prem := v_tot_prem + coalesce(v_prem, 0);
    v_tot_extra := v_tot_extra + coalesce(v_extra, 0);
    v_tot_delta := v_tot_delta + coalesce(v_expected - v_norm, 0);
  end loop;

  v_first := v_items->0;
  v_sentence := format('%s public holiday%s in the next %s days; next is %s on %s (%s day%s away).%s%s%s',
    v_n, case when v_n = 1 then '' else 's' end, p_days, v_first->>'name', to_char((v_first->>'date')::date, 'FMDD Mon'),
    v_first->>'days_away', case when (v_first->>'days_away') = '1' then '' else 's' end,
    case when v_notable > 0 then format(' %s of them move sales by %s%% or more.', v_notable, c_notable::int) else '' end,
    case when v_short > 0 then format(' %s %s short of people on the rota.', v_short, case when v_short = 1 then 'is' else 'are' end) else '' end,
    case when v_mult is null then ' No holiday pay multiplier is set, so no premium is counted.' else '' end);

  return jsonb_build_object('status', 'ok', 'currency', v_cur, 'today', p_today, 'days', p_days, 'country', v_country, 'pack_status', v_pack_status,
    'multiplier', v_mult, 'multiplier_source', v_mult_src, 'avg_hourly_rate', case when v_avg_rate is not null then round(v_avg_rate, 2) end,
    'thresholds', jsonb_build_object('notable_pct', c_notable, 'staff_cap', c_cap, 'comparison_weeks', c_comp_weeks, 'normal_days', c_norm_days),
    'holidays', v_items,
    'summary', jsonb_build_object('count', v_n, 'notable', v_notable, 'short_staffed', v_short, 'expected_delta', round(v_tot_delta, 2),
      'premium_cost', round(v_tot_prem, 2), 'extra_staff_cost', round(v_tot_extra, 2)),
    'sentence', v_sentence);
end $$;

-- What the card calls. Company-local "today" decides the window.
create or replace function hr.holiday_impact(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see the holiday impact planner' using errcode = '42501';
  end if;
  return hr.hi_calc(p_tenant, (now() at time zone case when exists (select 1 from pg_catalog.pg_timezone_names n where n.name = scheduler.tz(p_tenant))
                                                        then scheduler.tz(p_tenant) else 'UTC' end)::date, 60);
end $$;

-- Daily: tell the owners once per holiday when one is within 14 days and it moves sales by 25% or more, or the rota is short of people.
create or replace function hr.holiday_impact_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; x jsonb; n int := 0; v_title text; v_body text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from hr.hi_holidays(m.tenant_id, current_date, current_date + 14))
  loop
    begin
      g := hr.hi_calc(t.tenant_id, current_date, 14);
      continue when g->>'status' <> 'ok';
      for x in select e from jsonb_array_elements(g->'holidays') e loop
        continue when not (
          (x->>'status' = 'ok' and abs((x->>'change_pct')::numeric) >= 25)
          or coalesce((x->>'gap_people')::int, 0) >= 1);
        v_title := format('%s on %s: %s', x->>'name', to_char((x->>'date')::date, 'FMDD Mon'),
          case when coalesce((x->>'gap_people')::int, 0) >= 1 then format('rota is %s short', x->>'gap_people')
               else format('sales %s%s%%', case when (x->>'change_pct')::numeric >= 0 then '+' else '' end, x->>'change_pct') end);
        v_body := left(x->>'text'
          || case when x->>'premium_cost' is not null then format(' Holiday pay premium on the current rota: about %s %s.', to_char((x->>'premium_cost')::numeric, 'FM999,999,999,990'), g->>'currency') else '' end, 2000);
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, v_title, v_body, '/dashboard/hr#holiday-impact', 'holidayimpact:' || (x->>'date'), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.hi_holidays(uuid, date, date), hr.hi_sales_day(uuid, date, date), hr.hi_rate(text, numeric, numeric),
  hr.hi_calc(uuid, date, int), hr.holiday_impact_notify_all() from public, anon, authenticated;
revoke all on function hr.holiday_impact(uuid) from public, anon;
grant execute on function hr.holiday_impact(uuid) to authenticated;

select cron.schedule('holiday-impact-daily', '8 9 * * *', 'select hr.holiday_impact_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'holiday-impact-daily');
