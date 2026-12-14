-- 6080 Peak hour staffing.
--
-- Shows, for each weekday and hour, how much the shop sells against how many people are rostered, over the last 8 full
-- weeks, and says which hours are short of people, which have more people than the trade needs, and which shifts could move.
--   sales   commerce.orders from the register (channel 'pos'), not cancelled or refunded, by created_at in the company's
--           time zone (scheduler.tz: the scheduler setting, else the country pack, else UTC). Order total, base of the order currency.
--   staff   hr.rota_shifts with a person on them (open shifts are not staff). A shift is spread over the hours it covers, in
--           the company's local clock, and its break is taken off evenly. Drafts count: a week is planned before it is published.
-- Every weekday occurs exactly 8 times in the window, so each cell is a plain average: sales per hour and people per hour.
-- Named thresholds (returned with the answer so the card can show them):
--   under_ratio 1.5   an hour is under-staffed when its sales per staff hour are 1.5 times the company's own average, or when
--                     nobody is usually rostered (less than half a person), and it averages at least 1 order
--   over_ratio  0.5   over-staffed when sales per staff hour are half the company average or less, with at least 1.5 people
--                     usually rostered and at least one person more than the sales need (never takes the last person)
--   min_orders  40    below this many register orders in the 8 weeks there is not enough trade to judge
-- "Need" for an hour is sales divided by the company's average sales per staff hour, rounded up, never below 1.
-- Suggested moves pair a short block with a block that has spare people, the same weekday first. They are suggestions only:
-- nothing in the rota is changed. Read-only against orders and the rota, no new tables, rules only, no AI.
-- Does not repeat: staff load 5620 (per person strain: hours, streaks, overtime, leave) or productivity 5820 (revenue per
-- paid hour by team and month). This is per weekday and hour of the week, and what to do with the shifts.
-- Owners and admins (hr.is_manager), same as the rota and staff load.

-- Internal: average sales, orders and people for each weekday and hour of the window (every weekday occurs p_weeks times).
create or replace function hr.peak_staff_grid(p_tenant uuid, p_from date, p_to date, p_tz text, p_weeks int)
returns table (dow int, hod int, sales numeric, orders numeric, staff numeric)
language sql stable security definer set search_path to '' as $f$
  with sales as (
    select extract(isodow from o.created_at at time zone p_tz)::int dow, extract(hour from o.created_at at time zone p_tz)::int hod,
           sum(coalesce(o.total, 0)) amt, count(*) n
      from commerce.orders o
     where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
       and (o.created_at at time zone p_tz)::date between p_from and p_to
     group by 1, 2
  ),
  slots as (   -- each shift spread over the hour slots it touches (local clock), break taken off evenly
    select s.slot, r.hours / nullif(extract(epoch from r.ends_at - r.starts_at) / 3600, 0)
             * greatest(extract(epoch from least(r.ends_at, s.slot + interval '1 hour') - greatest(r.starts_at, s.slot)) / 3600, 0) ph
      from hr.rota_shifts r
      cross join lateral generate_series(date_trunc('hour', r.starts_at), r.ends_at - interval '1 second', interval '1 hour') s(slot)
     where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between p_from - 1 and p_to and r.ends_at > r.starts_at
  ),
  staff as (
    select extract(isodow from slot)::int dow, extract(hour from slot)::int hod, sum(ph) ph
      from slots where slot::date between p_from and p_to group by 1, 2
  )
  select coalesce(a.dow, b.dow), coalesce(a.hod, b.hod), coalesce(a.amt, 0) / p_weeks, coalesce(a.n, 0)::numeric / p_weeks, coalesce(b.ph, 0) / p_weeks
    from sales a full join staff b on a.dow = b.dow and a.hod = b.hod
$f$;

create or replace function hr.peak_staff_calc(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_weeks constant int := 8;
  c_under constant numeric := 1.5;
  c_over constant numeric := 0.5;
  c_min_orders constant int := 40;
  v_tz text := coalesce(scheduler.tz(p_tenant), 'UTC');
  v_from date; v_to date;
  v_orders int; v_shifts int; v_sales numeric; v_staff numeric; v_rate numeric;
  v_cells jsonb; v_ub jsonb; v_ob jsonb; v_moves jsonb := '[]'::jsonb;
  v_cap int[]; v_need int[]; v_n_o int; v_n_u int;
  r_u record; r_o record; v_hours int; v_k int; v_status text; v_sentence text;
  v_days constant text[] := array['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = v_tz) then v_tz := 'UTC'; end if;
  v_to := p_today - 1;
  v_from := v_to - (c_weeks * 7 - 1);

  select count(*) into v_orders from commerce.orders o
   where o.tenant_id = p_tenant and o.channel = 'pos' and o.status not in ('cancelled', 'refunded')
     and (o.created_at at time zone v_tz)::date between v_from and v_to;
  select count(*) into v_shifts from hr.rota_shifts r
   where r.tenant_id = p_tenant and r.employee_id is not null and r.shift_date between v_from - 1 and v_to;

  v_status := case when v_orders < c_min_orders then 'no_sales' when v_shifts = 0 then 'no_rota' else 'ok' end;
  if v_status <> 'ok' then
    return jsonb_build_object('status', v_status, 'tz', v_tz, 'from', v_from, 'to', v_to, 'weeks', c_weeks, 'orders', v_orders,
      'min_orders', c_min_orders, 'cells', '[]'::jsonb, 'under', '[]'::jsonb, 'over', '[]'::jsonb, 'moves', '[]'::jsonb,
      'summary', jsonb_build_object('under_hours', 0, 'over_hours', 0), 'sentence',
      case v_status when 'no_sales' then 'Not enough register sales in the last 8 weeks to judge staffing.'
                    else 'No staffed shifts on the rota in the last 8 weeks, so there is nothing to compare sales with.' end);
  end if;

  -- 1. company average sales per staff hour, over hours that have staff
  select coalesce(sum(g.sales) filter (where g.staff > 0), 0), coalesce(sum(g.staff), 0) into v_sales, v_staff
    from hr.peak_staff_grid(p_tenant, v_from, v_to, v_tz, c_weeks) g;

  v_rate := case when v_staff > 0 then v_sales / v_staff end;
  if v_rate is null or v_rate <= 0 then
    return jsonb_build_object('status', 'no_sales', 'tz', v_tz, 'from', v_from, 'to', v_to, 'weeks', c_weeks, 'orders', v_orders,
      'min_orders', c_min_orders, 'cells', '[]'::jsonb, 'under', '[]'::jsonb, 'over', '[]'::jsonb, 'moves', '[]'::jsonb,
      'summary', jsonb_build_object('under_hours', 0, 'over_hours', 0),
      'sentence', 'No sales fall inside staffed hours, so the rota cannot be compared with trade.');
  end if;

  -- 2. flag each cell; keep every hour with sales or staff
  with g as (select * from hr.peak_staff_grid(p_tenant, v_from, v_to, v_tz, c_weeks)),
  f as (
    select g.*, case when g.staff > 0 then g.sales / g.staff end per_staff,
           greatest(1, ceil(g.sales / v_rate - 0.0001))::int need
      from g
  ),
  fl as (
    select f.*,
      case
        when f.orders >= 1 and (f.staff < 0.5 or f.per_staff >= c_under * v_rate) then 'under'
        when f.staff >= 1.5 and f.per_staff <= c_over * v_rate and floor(f.staff - f.need) >= 1 then 'over'
        else 'ok' end flag
      from f
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'dow', dow, 'hour', hod, 'sales', round(sales, 2), 'orders', round(orders, 2), 'staff', round(staff, 2),
           'per_staff', round(per_staff, 2), 'index', case when per_staff is not null then round(per_staff / v_rate, 2) end,
           'flag', flag, 'need', case when flag = 'under' then greatest(need - ceil(staff - 0.0001)::int, 1)
                                      when flag = 'over' then floor(staff - need)::int end)
           order by dow, hod), '[]'::jsonb)
    into v_cells from fl where sales > 0 or staff > 0;

  -- 3. consecutive flagged hours on the same weekday become blocks
  with c as (
    select (x->>'dow')::int dow, (x->>'hour')::int hod, x->>'flag' flag, (x->>'sales')::numeric sales, (x->>'staff')::numeric staff,
           (x->>'orders')::numeric orders, (x->>'need')::int need
      from jsonb_array_elements(v_cells) x where x->>'flag' in ('under', 'over')
  ),
  isl as (select c.*, hod - (row_number() over (partition by dow, flag order by hod))::int grp from c),
  blk as (
    select flag, dow, min(hod) from_hr, max(hod) + 1 to_hr, count(*)::int hours, round(avg(sales), 2) sales, round(avg(staff), 2) staff,
           max(need) need, min(need) cap, round(sum(sales), 2) sales_total
      from isl group by flag, dow, grp
  )
  select coalesce(jsonb_agg(jsonb_build_object('dow', dow, 'from', from_hr, 'to', to_hr, 'hours', hours, 'avg_sales', sales,
           'avg_staff', staff, 'short_by', least(need, 3)) order by sales_total desc, dow, from_hr) filter (where flag = 'under'), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object('dow', dow, 'from', from_hr, 'to', to_hr, 'hours', hours, 'avg_sales', sales,
           'avg_staff', staff, 'spare', cap) order by hours * cap desc, dow, from_hr) filter (where flag = 'over'), '[]'::jsonb)
    into v_ub, v_ob from blk;

  -- 4. suggested moves: one person at a time from a block with spare people to a short block, same weekday first
  v_n_u := jsonb_array_length(v_ub); v_n_o := jsonb_array_length(v_ob);
  v_need := array(select least((x->>'short_by')::int, 3) from jsonb_array_elements(v_ub) x);
  v_cap := array(select (x->>'spare')::int from jsonb_array_elements(v_ob) x);
  for r_u in select x, ord::int i from jsonb_array_elements(v_ub) with ordinality t(x, ord) loop
    while v_need[r_u.i] > 0 and jsonb_array_length(v_moves) < 6 loop
      select y, ord::int j into r_o from jsonb_array_elements(v_ob) with ordinality t2(y, ord)
       where v_cap[ord::int] > 0
       order by ((y->>'dow') = (r_u.x->>'dow')) desc, (y->>'hours')::int desc, ord limit 1;
      exit when not found;
      v_hours := least((r_u.x->>'hours')::int, (r_o.y->>'hours')::int);
      v_k := least(v_need[r_u.i], v_cap[r_o.j]);
      v_moves := v_moves || jsonb_build_object(
        'from_dow', (r_o.y->>'dow')::int, 'from_hour', (r_o.y->>'from')::int, 'from_to', (r_o.y->>'to')::int,
        'to_dow', (r_u.x->>'dow')::int, 'to_hour', (r_u.x->>'from')::int, 'to_to', (r_u.x->>'to')::int,
        'people', v_k, 'hours', v_hours,
        'text', format('Move %s from %s %s:00 to %s:00 onto %s %s:00 to %s:00 (%s hour%s)',
          case when v_k = 1 then 'one person' else v_k || ' people' end,
          v_days[(r_o.y->>'dow')::int], lpad((r_o.y->>'from'), 2, '0'), lpad((r_o.y->>'to'), 2, '0'),
          v_days[(r_u.x->>'dow')::int], lpad((r_u.x->>'from'), 2, '0'), lpad((r_u.x->>'to'), 2, '0'), v_hours, case when v_hours = 1 then '' else 's' end));
      v_cap[r_o.j] := v_cap[r_o.j] - v_k;
      v_need[r_u.i] := v_need[r_u.i] - v_k;
    end loop;
  end loop;

  v_sentence := case
    when v_n_u = 0 and v_n_o = 0 then 'Staffing follows the trade: no hour is clearly short of people or clearly overstaffed.'
    else
      case when v_n_u > 0 then format('%s %s:00 to %s:00 is short of people: %s sales an hour for about %s staff, %s times the usual per person.',
             v_days[(v_ub->0->>'dow')::int], lpad(v_ub->0->>'from', 2, '0'), lpad(v_ub->0->>'to', 2, '0'),
             round((v_ub->0->>'avg_sales')::numeric), round((v_ub->0->>'avg_staff')::numeric, 1),
             round((v_ub->0->>'avg_sales')::numeric / nullif((v_ub->0->>'avg_staff')::numeric, 0) / v_rate, 1)) || ' ' else '' end
      || case when v_n_o > 0 then format('%s %s:00 to %s:00 has the most spare people (about %s staff, %s sales an hour).',
             v_days[(v_ob->0->>'dow')::int], lpad(v_ob->0->>'from', 2, '0'), lpad(v_ob->0->>'to', 2, '0'),
             round((v_ob->0->>'avg_staff')::numeric, 1), round((v_ob->0->>'avg_sales')::numeric)) else '' end
    end;

  return jsonb_build_object(
    'status', 'ok', 'tz', v_tz, 'from', v_from, 'to', v_to, 'weeks', c_weeks, 'orders', v_orders,
    'currency', coalesce((commerce.settings_or_default(p_tenant)).currency, 'USD'),
    'avg_sales_per_staff_hour', round(v_rate, 2),
    'thresholds', jsonb_build_object('under_ratio', c_under, 'over_ratio', c_over, 'min_orders', c_min_orders),
    'cells', v_cells, 'under', v_ub, 'over', v_ob, 'moves', v_moves,
    'summary', jsonb_build_object(
      'under_hours', (select coalesce(sum((x->>'hours')::int), 0) from jsonb_array_elements(v_ub) x),
      'over_hours', (select coalesce(sum((x->>'hours')::int), 0) from jsonb_array_elements(v_ob) x)),
    'sentence', v_sentence);
end $$;

-- What the card calls. Company-local "today" decides which 8 weeks are used.
create or replace function hr.peak_staff(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) or access.gate(p_tenant, 'hr.view') = 'deny' then
    raise exception 'Only owners and admins can see peak hour staffing' using errcode = '42501';
  end if;
  return hr.peak_staff_calc(p_tenant, (now() at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date);
end $$;

-- Weekly (Monday): tell the owners once a week when a block of busy hours is short of people.
create or replace function hr.peak_staff_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_title text; v_move text;
begin
  for t in
    select distinct r.tenant_id from hr.rota_shifts r
     where r.shift_date >= current_date - 60 and r.employee_id is not null
       and exists (select 1 from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner')
  loop
    begin
      g := hr.peak_staff_calc(t.tenant_id, (now() at time zone coalesce(scheduler.tz(t.tenant_id), 'UTC'))::date);
      if g->>'status' = 'ok' and jsonb_array_length(g->'under') > 0 then
        v_title := format('Busy hours short of staff: %s %s:00 to %s:00',
          (array['Mon','Tue','Wed','Thu','Fri','Sat','Sun'])[(g->'under'->0->>'dow')::int],
          lpad(g->'under'->0->>'from', 2, '0'), lpad(g->'under'->0->>'to', 2, '0'));
        v_move := g->'moves'->0->>'text';
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, v_title, left(g->>'sentence' || coalesce(' Suggestion: ' || v_move || '.', ''), 2000),
               '/dashboard/hr/rota#peak-staff', 'peakstaff:' || v_key, 'insights'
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

revoke all on function hr.peak_staff_grid(uuid, date, date, text, int), hr.peak_staff_calc(uuid, date), hr.peak_staff_notify_all() from public, anon, authenticated;
revoke all on function hr.peak_staff(uuid) from public, anon;
grant execute on function hr.peak_staff(uuid) to authenticated;

select cron.schedule('peak-staff-weekly', '46 8 * * 1', 'select hr.peak_staff_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'peak-staff-weekly');
