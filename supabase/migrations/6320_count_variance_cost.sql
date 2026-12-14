-- 6320 Stock Count Variance Cost.
--
-- What already exists, and what this adds:
--   * Stock count coach (5700) shows count GAPS in units for the last 180 days: by item, and by counter as a rate
--     (lines off, units off per 100 counted). It has no money by place, no monthly trend and no counter-by-place view.
--   * Waste and shrink tracker (5770) shows money lost in counts by place and month with the other causes of stock loss
--     (damage, expiry, transit, write-downs), and no names.
--   * Leak detector (5332) shows count shortages per staff member over 7 to 365 days beside till figures.
-- This looks only at applied stock counts over 12 months and answers: how much money did counting lose and find, where,
-- who was counting, how is it moving month by month, and which item at which place keeps coming up short. The new
-- parts are the counter-by-place breakdown, the 12-month trend with a 3-month comparison, and repeat offenders named
-- with the person who counted them most often when they were short. It does not change 5700, 5770 or 5332.
--
-- Rules, no AI. Read only, no new tables.
--   value of a count line   what the books actually took off or put on stock for that line (the stock movement the count
--                           made, at the cost of the time); if a line has no movement, difference x the item's average cost
--   lost / gained           lines with a negative value / lines with a positive value; never netted away against each other
--                           in the lost and gained figures, net is shown beside them
--   who counted             the latest phone scan of the item on that count (inventory.count_entries.counted_by), else the
--                           person who started the sheet, else the person who applied it (same rule as the count coach)
--   loss rate               money lost as a share of the value of stock the lines expected to find
--   counter flag            20+ lines counted, 3+ counters with 20+ lines, loss rate 1% or more and at least twice the
--                           team middle (median). A flag is a reason to look or recount with a second person, not proof.
--   repeat offender         the same item at the same place short in 3+ counts and in at least 60% of its counts
--   trend                   average lost per month over the last 3 full months against the 3 before
-- Owners and admins only (counter names): inventory.count_is_manager, the same check the count coach uses.

-- Every applied count line in a date range, with its money value and who counted it. Value is negative for a loss.
create or replace function inventory.cv_lines(p_tenant uuid, p_from date, p_to date)
returns table (count_id uuid, number int, item_id uuid, item text, sku text, location_id uuid, location text, who uuid,
               applied_on date, diff int, expected int, value numeric, stock_value numeric)
language sql stable security definer set search_path to '' as $$
  select ct.id, ct.number, i.id, i.name, i.sku, ct.location_id, coalesce(l.name, 'Unknown place'),
         coalesce(e.counted_by, ct.created_by, ct.applied_by),
         ct.applied_at::date, cl.difference, cl.expected,
         case when cl.difference = 0 then 0
              else coalesce(mv.cost, cl.difference * coalesce(i.avg_cost, 0)) end,
         cl.expected * coalesce(i.avg_cost, 0)
  from inventory.counts ct
  join inventory.count_lines cl on cl.count_id = ct.id and cl.tenant_id = p_tenant
  join inventory.items i on i.id = cl.item_id and i.tenant_id = p_tenant
  left join inventory.locations l on l.id = ct.location_id and l.tenant_id = p_tenant
  left join lateral (
    select x.counted_by from inventory.count_entries x
     where x.count_id = cl.count_id and x.item_id = cl.item_id and x.counted_by is not null
     order by x.counted_at desc limit 1) e on true
  left join lateral (
    select sum(m.cost) as cost from inventory.movements m
     where m.tenant_id = p_tenant and m.count_id = cl.count_id and m.item_id = cl.item_id) mv on true
  where ct.tenant_id = p_tenant and ct.status = 'applied'
    and ct.applied_at::date between p_from and p_to
    and cl.counted is not null and cl.difference is not null
$$;

-- All the numbers for one company
create or replace function inventory.cv_data(p_tenant uuid, p_today date, p_months int)
returns jsonb language sql stable security definer set search_path to '' as $$
  with cfg as (
    select (date_trunc('month', p_today) - make_interval(months => p_months - 1))::date as from_day,
           date_trunc('month', p_today)::date as this_month
  ), l as materialized (
    select x.*, date_trunc('month', x.applied_on)::date as mon
    from cfg, inventory.cv_lines(p_tenant, cfg.from_day, p_today) x
  ), tot as (
    select count(*) as lines, count(*) filter (where diff <> 0) as off, count(distinct count_id) as sheets,
           coalesce(-sum(value) filter (where value < 0), 0) as lost,
           coalesce(sum(value) filter (where value > 0), 0) as gained,
           coalesce(sum(value), 0) as net, coalesce(sum(stock_value), 0) as stock_value,
           min(applied_on) as first_count
    from l
  ), mon as (
    select g.m::date as m, coalesce(a.lost, 0) as lost, coalesce(a.gained, 0) as gained, coalesce(a.lines, 0) as lines,
           coalesce(a.off, 0) as off, coalesce(a.sheets, 0) as sheets
    from cfg, generate_series(cfg.from_day, cfg.this_month, interval '1 month') g(m)
    left join (select mon, count(*) as lines, count(*) filter (where diff <> 0) as off, count(distinct count_id) as sheets,
                      -sum(value) filter (where value < 0) as lost, sum(value) filter (where value > 0) as gained
               from l group by mon) a on a.mon = g.m::date
  ), trend as (
    select coalesce(avg(lost) filter (where m >= cfg.this_month - interval '3 months' and m < cfg.this_month), 0) as recent,
           coalesce(avg(lost) filter (where m >= cfg.this_month - interval '6 months' and m < cfg.this_month - interval '3 months'), 0) as prior,
           count(*) filter (where m >= cfg.this_month - interval '6 months' and m < cfg.this_month and lines > 0) as active_months
    from mon cross join cfg
  ), loc as (
    select location_id, location, count(*) as lines, count(*) filter (where diff <> 0) as off,
           coalesce(-sum(value) filter (where value < 0), 0) as lost, coalesce(sum(value) filter (where value > 0), 0) as gained,
           coalesce(sum(value), 0) as net, coalesce(sum(stock_value), 0) as sv
    from l group by location_id, location
  ), per as (
    select who, count(*) as lines, count(*) filter (where diff <> 0) as off,
           coalesce(-sum(value) filter (where value < 0), 0) as lost, coalesce(sum(value) filter (where value > 0), 0) as gained,
           coalesce(sum(value), 0) as net, coalesce(sum(stock_value), 0) as sv,
           count(distinct mon) filter (where value < 0) as months_short, count(distinct mon) as months_active,
           max(applied_on) as last_count
    from l group by who
  ), mid as (
    select percentile_cont(0.5) within group (order by 100.0 * lost / nullif(sv, 0)) as m, count(*) as k
    from per where who is not null and lines >= 20
  ), ctr as (
    select p.*, round(100.0 * p.lost / nullif(p.sv, 0), 2) as rate,
           (p.who is not null and p.lines >= 20 and m.k >= 3 and 100.0 * p.lost / nullif(p.sv, 0) >= 1
             and 100.0 * p.lost / nullif(p.sv, 0) >= 2 * coalesce(m.m, 0)) as flag,
           round(m.m::numeric, 2) as team_rate
    from per p cross join mid m
  ), cxl as (
    select who, location_id, location, count(*) as lines, count(*) filter (where diff <> 0) as off,
           coalesce(-sum(value) filter (where value < 0), 0) as lost, coalesce(sum(value) filter (where value > 0), 0) as gained,
           coalesce(sum(value), 0) as net, coalesce(sum(stock_value), 0) as sv
    from l group by who, location_id, location
    having coalesce(-sum(value) filter (where value < 0), 0) > 0
  ), ipl as (
    select item_id, item, sku, location_id, location, count(*) as counts_n, count(*) filter (where diff < 0) as short_n,
           coalesce(-sum(value) filter (where value < 0), 0) as lost, coalesce(sum(value) filter (where value > 0), 0) as gained,
           max(applied_on) filter (where diff < 0) as last_short
    from l group by item_id, item, sku, location_id, location
  ), rep as (
    select i.*, (select jsonb_build_object('user_id', s.who, 'n', s.n) from (
                   select z.who, count(*) as n from l z
                    where z.item_id = i.item_id and z.location_id = i.location_id and z.diff < 0
                    group by z.who order by count(*) desc, z.who nulls last limit 1) s) as main
    from ipl i
    where i.counts_n >= 3 and i.short_n >= 3 and i.short_n >= 0.6 * i.counts_n and i.lost > 0
    order by i.lost desc limit 8
  )
  select jsonb_build_object(
    'from', (select from_day from cfg), 'to', p_today, 'months', p_months,
    'totals', (select jsonb_build_object('lines', lines, 'off', off, 'counts', sheets, 'lost', round(lost, 2),
                 'gained', round(gained, 2), 'net', round(net, 2), 'first_count', first_count,
                 'lost_pct', round(100.0 * lost / nullif(stock_value, 0), 2)) from tot),
    'monthly', (select coalesce(jsonb_agg(jsonb_build_object('month', m, 'lost', round(lost, 2), 'gained', round(gained, 2),
                 'net', round(gained - lost, 2), 'lines', lines, 'off', off, 'counts', sheets) order by m), '[]') from mon),
    'trend', (select jsonb_build_object('recent_avg', round(recent, 2), 'prior_avg', round(prior, 2),
                 'change_pct', case when prior > 0 then round(100 * (recent - prior) / prior) end,
                 'direction', case when active_months < 2 then null
                                   when prior = 0 and recent = 0 then 'flat'
                                   when prior = 0 then 'up'
                                   when recent >= prior * 1.15 then 'up'
                                   when recent <= prior * 0.85 then 'down' else 'flat' end) from trend),
    'places', (select coalesce(jsonb_agg(jsonb_build_object('location_id', location_id, 'location', location, 'lines', lines,
                 'off', off, 'lost', round(lost, 2), 'gained', round(gained, 2), 'net', round(net, 2),
                 'loss_pct', round(100.0 * lost / nullif(sv, 0), 2)) order by lost desc), '[]')
               from (select * from loc where lost > 0 or gained > 0 order by lost desc limit 8) q),
    'counters', (select coalesce(jsonb_agg(jsonb_build_object('user_id', who,
                   'name', case when who is null then 'Not recorded' else coalesce(procure.user_name(who), 'Unknown') end,
                   'lines', lines, 'off', off, 'lost', round(lost, 2), 'gained', round(gained, 2), 'net', round(net, 2),
                   'loss_pct', rate, 'team_loss_pct', team_rate, 'months_short', months_short, 'months_active', months_active,
                   'last_count', last_count, 'flag', flag) order by lost desc), '[]')
                 from (select * from ctr where lost > 0 or gained > 0 order by lost desc limit 8) q),
    'counter_places', (select coalesce(jsonb_agg(jsonb_build_object('user_id', who,
                   'name', case when who is null then 'Not recorded' else coalesce(procure.user_name(who), 'Unknown') end,
                   'location_id', location_id, 'location', location, 'lines', lines, 'off', off, 'lost', round(lost, 2),
                   'gained', round(gained, 2), 'net', round(net, 2), 'loss_pct', round(100.0 * lost / nullif(sv, 0), 2))
                   order by lost desc), '[]')
                 from (select * from cxl order by lost desc limit 8) q),
    'repeat', (select coalesce(jsonb_agg(jsonb_build_object('item_id', item_id, 'item', item, 'sku', sku,
                   'location_id', location_id, 'location', location, 'counts', counts_n, 'short', short_n,
                   'lost', round(lost, 2), 'gained', round(gained, 2), 'last_short', last_short,
                   'main_counter', case when main is null then null else
                       case when (main->>'user_id') is null then 'Not recorded'
                            else coalesce(procure.user_name((main->>'user_id')::uuid), 'Unknown') end end,
                   'main_counter_short', (main->>'n')::int) order by lost desc), '[]') from rep)
  )
$$;

-- The whole answer for one company, with the sentence. No role check: callers are count_variance (checks) and the monthly job.
create or replace function inventory.cv_build(p_tenant uuid, p_today date default current_date, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 12), 3), 24);
  d jsonb := inventory.cv_data(p_tenant, p_today, v_months);
  t jsonb := d->'totals'; tr jsonb := d->'trend';
  v_place jsonb := (d->'places'->0); v_flag jsonb; v_sentence text;
begin
  select f into v_flag from jsonb_array_elements(d->'counters') f where (f->>'flag')::boolean limit 1;
  v_sentence := case
    when (t->>'lines')::int = 0 then 'No stock counts have been finished yet, so there is no count variance to price. Finished counts start the history.'
    when (t->>'lost')::numeric = 0 and (t->>'gained')::numeric = 0 then format('%s count lines matched the books exactly in the last %s months. Nothing was lost or found.', t->>'lines', v_months)
    else format('Stock counts lost %s and found %s in the last %s months (net %s) over %s counts.',
         to_char((t->>'lost')::numeric, 'FM999,999,999,990'), to_char((t->>'gained')::numeric, 'FM999,999,999,990'), v_months,
         to_char((t->>'net')::numeric, 'FM999,999,999,990'), t->>'counts')
      || case when v_place is not null and (v_place->>'lost')::numeric > 0
              then format(' Most was lost at %s (%s).', v_place->>'location', to_char((v_place->>'lost')::numeric, 'FM999,999,999,990')) else '' end
      || case tr->>'direction'
           when 'up' then ' Losses are running higher than the 3 months before.'
           when 'down' then ' Losses are running lower than the 3 months before.' else '' end
      || case when v_flag is not null then format(' %s stands out against the team.', v_flag->>'name') else '' end
    end;
  return d || jsonb_build_object('today', p_today, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function inventory.count_variance(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not inventory.count_is_manager(p_tenant) then
    raise exception 'Only owners and admins can see the count variance cost';
  end if;
  return inventory.cv_build(p_tenant, current_date, 12);
end $$;

-- Monthly (1st, 10:04 UTC): tell the owners when last month's count losses ran 1.5x the 3 months before (and at least 3
-- count lines were short), or when a counter stands out against the team. Once per company per month.
create or replace function inventory.cv_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; d jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
  v_last date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_lost numeric; v_prior numeric; v_flag jsonb; v_title text; v_body text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from inventory.counts c where c.tenant_id = m.tenant_id and c.status = 'applied'
                    and c.applied_at >= current_date - 70)
  loop
    begin
      d := inventory.cv_build(t.tenant_id, current_date, 12);
      select (x->>'lost')::numeric into v_lost from jsonb_array_elements(d->'monthly') x where (x->>'month')::date = v_last;
      select coalesce(avg((x->>'lost')::numeric), 0) into v_prior from jsonb_array_elements(d->'monthly') x
       where (x->>'month')::date >= v_last - interval '3 months' and (x->>'month')::date < v_last;
      select f into v_flag from jsonb_array_elements(d->'counters') f where (f->>'flag')::boolean limit 1;
      v_title := null;
      if coalesce(v_lost, 0) > 0 and v_prior > 0 and v_lost >= 1.5 * v_prior
         and (select coalesce((x->>'off')::int, 0) from jsonb_array_elements(d->'monthly') x where (x->>'month')::date = v_last) >= 3 then
        v_title := 'Stock counts lost more than usual last month';
        v_body := format('Counts lost %s last month against an average of %s over the 3 months before. Open the count variance card on Inventory counts.',
                         to_char(v_lost, 'FM999,999,999,990'), to_char(v_prior, 'FM999,999,999,990'));
      elsif v_flag is not null then
        v_title := 'A counter stands out in stock count losses';
        v_body := format('%s lost %s in counts, well above the team (%s%% of the stock counted against a team middle of %s%%). This is a reason to recount with a second person, not proof.',
                         v_flag->>'name', to_char((v_flag->>'lost')::numeric, 'FM999,999,999,990'), v_flag->>'loss_pct', coalesce(v_flag->>'team_loss_pct', '0'));
      end if;
      if v_title is not null then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, v_title, v_body, '/dashboard/inventory/counts#count-variance', 'countvar:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function inventory.cv_lines(uuid, date, date), inventory.cv_data(uuid, date, int),
  inventory.cv_build(uuid, date, int), inventory.cv_notify_all() from public, anon, authenticated;
revoke all on function inventory.count_variance(uuid) from public, anon;
grant execute on function inventory.count_variance(uuid) to authenticated;

select cron.schedule('count-variance-monthly', '4 10 1 * *', 'select inventory.cv_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'count-variance-monthly');
