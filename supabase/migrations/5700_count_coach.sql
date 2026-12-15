-- 5700 Stock Count Coach.
--
-- Cycle counting already exists: ABC classes with a count rhythm per class (inventory.abc_settings, abc_effective, 1630s),
-- procure.cycle_plan (which item at which warehouse is due, from the last applied count) and procure.start_cycle_count.
-- What was missing is a DAILY, sized list ("count these N today, most valuable and most worrying first") and the history
-- of count gaps by item and by counter. This migration adds exactly that and reuses everything else:
--   * item classes and rhythm: procure.cycle_plan (A/B/C from the latest ABC run and overrides, or the built-in fallback)
--   * count results: inventory.counts (status applied) + inventory.count_lines (counted, difference)
--   * who counted: inventory.count_entries.counted_by (latest scan of the item), else the person who started the sheet,
--     else the person who applied it
--   * value of a gap: difference x the item's average cost (the same way the leak detector 5332 values count losses)
-- Rules only, no AI. Read only, no new tables.
--
-- The daily list
--   candidates  every item+warehouse that is due (cycle_plan.due_on <= today) and is not already on an open count sheet,
--               plus items whose last count was off by 5% or more (at least 1 unit) and were counted 14+ days ago
--   today size  steady-state need = sum of 1/rhythm days over all spots, at least 10, at most 200
--   ordering    class weight (A 3, B 2, C 1) x (1 + how late, as a share of its rhythm; never counted counts as one full
--               rhythm late) + 2 if the last count was off + 1 if the one before was off too + up to 0.5 for stock value
--               + up to 0.5 for stock movements since the last count
-- Variance history (last 180 days of applied counts)
--   by item     times counted, times off, net and absolute units and value, repeat offenders (off in 60%+ of 3+ counts)
--   by counter  (owners and admins only) lines counted, share off, units off per 100 counted, value; a counter is flagged
--               only with 20+ lines, 3+ counters on the team, a gap rate of 5%+ and at least twice the team middle value
-- Flags are a reason to look, not proof.

-- Every spot (item at a warehouse) with its rank for the day
create or replace function inventory.cc_plan(p_tenant uuid, p_today date)
returns table (item_id uuid, sku text, name text, location_id uuid, location text, bin text, quantity int, class text,
               every_days int, last_counted timestamp, due_on date, pick boolean, days_late int, value numeric,
               score numeric, reasons text[])
language sql stable security definer set search_path to '' as $$
  with plan as (
    select p.*, round(p.quantity * coalesce(i.avg_cost, 0), 2) as val
    from procure.cycle_plan(p_tenant) p
    join inventory.items i on i.id = p.item_id and i.tenant_id = p_tenant
  ), busy as (
    select distinct cl.item_id, c.location_id
    from inventory.counts c join inventory.count_lines cl on cl.count_id = c.id
    where c.tenant_id = p_tenant and c.status = 'open'
  ), top as (
    select greatest(max(val), 0) as max_val from plan
  ), enriched as (
    select p.*, v.d1, v.d2, v.s1,
      (v.d1 is not null and v.d1 <> 0 and abs(v.d1)::numeric / v.s1 >= 0.05) as risky,
      (v.d1 is not null and v.d1 <> 0 and v.d2 is not null and v.d2 <> 0) as twice_off,
      (select count(*) from inventory.movements m
        where m.tenant_id = p_tenant and m.item_id = p.item_id and m.count_id is null
          and coalesce(m.location_id, p.location_id) = p.location_id
          and m.created_at > greatest(coalesce(p.last_counted, p_today - 365), p_today - 365))::int as moves,
      (b.item_id is not null) as on_open_sheet
    from plan p
    left join busy b on b.item_id = p.item_id and b.location_id = p.location_id
    left join lateral (
      select (array_agg(x.diff order by x.at desc))[1] as d1,
             (array_agg(x.diff order by x.at desc))[2] as d2,
             (array_agg(x.stock order by x.at desc))[1] as s1
      from (select cl.difference as diff, greatest(cl.counted - cl.difference, cl.counted, 1) as stock, ct.applied_at as at
              from inventory.counts ct join inventory.count_lines cl on cl.count_id = ct.id
             where ct.tenant_id = p_tenant and ct.location_id = p.location_id and cl.item_id = p.item_id
               and ct.status = 'applied' and cl.counted is not null and cl.difference is not null
             order by ct.applied_at desc limit 2) x
    ) v on true
  )
  select e.item_id, e.sku, e.name, e.location_id, e.location, e.bin, e.quantity, e.class, e.every_days,
         e.last_counted, e.due_on,
         not e.on_open_sheet and (e.due_on <= p_today
           or (e.risky and e.last_counted is not null and e.last_counted::date <= p_today - 14)),
         case when e.last_counted is null then 0 else greatest(p_today - e.due_on, 0) end,
         e.val,
         round((case e.class when 'A' then 3 when 'B' then 2 else 1 end)
           * (1 + case when e.last_counted is null then 1 else greatest(p_today - e.due_on, 0)::numeric / greatest(e.every_days, 1) end)
           + case when e.risky then 2 else 0 end + case when e.twice_off then 1 else 0 end
           + 0.5 * case when t.max_val > 0 then e.val / t.max_val else 0 end
           + 0.5 * least(e.moves, 20) / 20.0, 3),
         array_remove(array[
           case when e.last_counted is null then 'Never counted'
                else format('Last counted %s days ago (class %s, every %s days)', p_today - e.last_counted::date, e.class, e.every_days) end,
           case when e.risky then format('Last count was off by %s%s', case when e.d1 > 0 then '+' else '' end, e.d1) end,
           case when e.twice_off then 'Off in the last two counts' end,
           case when e.moves >= 10 then format('%s stock movements since the last count', e.moves) end
         ], null)
  from enriched e cross join top t
$$;

-- Today's list: sized, ranked, grouped by warehouse
create or replace function inventory.cc_today(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_spots int; v_never int; v_due int; v_a_late int; v_quota int; v_listed int; v_value numeric; v_locs jsonb; v_days int;
begin
  with p as materialized (select * from inventory.cc_plan(p_tenant, p_today)),
  q as (
    select count(*) as spots, count(*) filter (where last_counted is null) as never,
           count(*) filter (where pick) as due, count(*) filter (where pick and class = 'A' and due_on <= p_today) as a_late,
           least(200, greatest(10, ceil(coalesce(sum(1.0 / greatest(every_days, 1)), 0))))::int as quota
    from p
  ), ranked as (
    select p.*, row_number() over (order by p.score desc, p.name, p.location) as rn from p where p.pick
  ), chosen as (select r.* from ranked r cross join q where r.rn <= q.quota)
  select q.spots, q.never, q.due, q.a_late, q.quota,
    (select count(*) from chosen), (select coalesce(sum(value), 0) from chosen),
    coalesce((select jsonb_agg(l.j order by l.n desc, l.name) from (
      select c.location as name, count(*) as n, jsonb_build_object(
        'location_id', c.location_id, 'location', c.location, 'count', count(*),
        'item_ids', jsonb_agg(c.item_id order by c.rn),
        'items', jsonb_agg(jsonb_build_object('item_id', c.item_id, 'sku', c.sku, 'name', c.name, 'bin', c.bin,
            'quantity', c.quantity, 'class', c.class, 'every_days', c.every_days, 'last_counted', c.last_counted,
            'days_late', c.days_late, 'value', c.value, 'reasons', to_jsonb(c.reasons)) order by c.rn)) as j
      from chosen c group by c.location_id, c.location) l), '[]'::jsonb)
  into v_spots, v_never, v_due, v_a_late, v_quota, v_listed, v_value, v_locs
  from q;

  v_days := case when v_due > v_quota then ceil(v_due::numeric / v_quota)::int else 1 end;
  return jsonb_build_object('spots', v_spots, 'never_counted', v_never, 'due', v_due, 'a_overdue', v_a_late,
    'quota', v_quota, 'listed', v_listed, 'value_listed', round(v_value, 2),
    'backlog', greatest(v_due - v_listed, 0), 'days_to_clear', case when v_due > 0 then v_days else 0 end,
    'locations', v_locs);
end $$;

-- Gaps by item
create or replace function inventory.cc_items(p_tenant uuid, p_from date)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(r.j order by r.abs_value desc nulls last, r.abs_units desc), '[]'::jsonb)
  from (
    select sum(abs(cl.difference) * coalesce(i.avg_cost, 0)) as abs_value, sum(abs(cl.difference)) as abs_units,
      jsonb_build_object('item_id', i.id, 'sku', i.sku, 'name', i.name,
        'counted', count(*), 'off', count(*) filter (where cl.difference <> 0),
        'net_units', sum(cl.difference), 'abs_units', sum(abs(cl.difference)),
        'net_value', round(sum(cl.difference * coalesce(i.avg_cost, 0)), 2),
        'abs_value', round(sum(abs(cl.difference) * coalesce(i.avg_cost, 0)), 2),
        'last_off', max(ct.applied_at) filter (where cl.difference <> 0),
        'repeat', count(*) >= 3 and count(*) filter (where cl.difference <> 0) >= 0.6 * count(*)) as j
    from inventory.counts ct
    join inventory.count_lines cl on cl.count_id = ct.id
    join inventory.items i on i.id = cl.item_id and i.tenant_id = p_tenant
    where ct.tenant_id = p_tenant and ct.status = 'applied' and ct.applied_at >= p_from
      and cl.counted is not null and cl.difference is not null
    group by i.id, i.sku, i.name
    having count(*) filter (where cl.difference <> 0) > 0
    order by 1 desc nulls last, 2 desc limit 8
  ) r
$$;

-- Gaps by counter (callers must be owner or admin)
create or replace function inventory.cc_counters(p_tenant uuid, p_from date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with lines as (
    select coalesce(
             (select e.counted_by from inventory.count_entries e
               where e.count_id = cl.count_id and e.item_id = cl.item_id and e.counted_by is not null
               order by e.counted_at desc limit 1), ct.created_by, ct.applied_by) as who,
           cl.difference as d, greatest(cl.counted - cl.difference, cl.counted, 1) as stock,
           cl.difference * coalesce(i.avg_cost, 0) as val, ct.applied_at as at
    from inventory.counts ct
    join inventory.count_lines cl on cl.count_id = ct.id
    join inventory.items i on i.id = cl.item_id and i.tenant_id = p_tenant
    where ct.tenant_id = p_tenant and ct.status = 'applied' and ct.applied_at >= p_from
      and cl.counted is not null and cl.difference is not null
  ), per as (
    select who, count(*) as n, count(*) filter (where d <> 0) as off, sum(abs(d)) as abs_u,
           round(100.0 * sum(abs(d)) / nullif(sum(stock), 0), 1) as gap_pct,
           round(sum(val), 2) as net_v, round(sum(abs(val)), 2) as abs_v, max(at) as last_at
    from lines group by who
  ), mid as (
    select percentile_cont(0.5) within group (order by gap_pct) as m, count(*) as k
    from per where who is not null and n >= 20
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', p.who, 'name', case when p.who is null then 'Not recorded' else coalesce(procure.user_name(p.who), 'Unknown') end,
      'lines', p.n, 'off', p.off, 'off_pct', round(100.0 * p.off / p.n, 1), 'gap_pct', p.gap_pct,
      'team_gap_pct', round(m.m::numeric, 1), 'net_value', p.net_v, 'abs_value', p.abs_v, 'last_count', p.last_at,
      'flag', p.who is not null and p.n >= 20 and m.k >= 3 and p.gap_pct >= 5 and p.gap_pct >= 2 * coalesce(m.m, 0)
     ) order by p.gap_pct desc nulls last, p.n desc), '[]'::jsonb)
  from (select * from per order by gap_pct desc nulls last limit 10) p cross join mid m
$$;

-- Overall accuracy: share of count lines that matched exactly, last 30 days against the 30 before
create or replace function inventory.cc_accuracy(p_tenant uuid, p_today date, p_from date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with l as (
    select cl.difference d, ct.applied_at::date as day, cl.difference * coalesce(i.avg_cost, 0) as val
    from inventory.counts ct
    join inventory.count_lines cl on cl.count_id = ct.id
    join inventory.items i on i.id = cl.item_id and i.tenant_id = p_tenant
    where ct.tenant_id = p_tenant and ct.status = 'applied' and ct.applied_at >= p_from
      and cl.counted is not null and cl.difference is not null
  )
  select jsonb_build_object(
    'lines', count(*), 'off', count(*) filter (where d <> 0),
    'net_value', round(coalesce(sum(val), 0), 2), 'abs_value', round(coalesce(sum(abs(val)), 0), 2),
    'accuracy_pct', round(100.0 * count(*) filter (where d = 0) / nullif(count(*), 0), 1),
    'last_30_pct', round(100.0 * count(*) filter (where d = 0 and day > p_today - 30) / nullif(count(*) filter (where day > p_today - 30), 0), 1),
    'prev_30_pct', round(100.0 * count(*) filter (where d = 0 and day <= p_today - 30 and day > p_today - 60)
                         / nullif(count(*) filter (where day <= p_today - 30 and day > p_today - 60), 0), 1),
    'last_30_lines', count(*) filter (where day > p_today - 30))
  from l
$$;

-- The whole answer for one company. No role check: callers are count_coach (checks) and the daily job.
create or replace function inventory.cc_build(p_tenant uuid, p_today date, p_managers boolean)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 180;
  t jsonb := inventory.cc_today(p_tenant, p_today);
  a jsonb := inventory.cc_accuracy(p_tenant, p_today, v_from);
  v_sentence text;
begin
  v_sentence := case
    when (t->>'spots')::int = 0 then 'No stock is held yet, so there is nothing to count.'
    when (t->>'listed')::int = 0 then 'Nothing is due for counting today.'
    else format('Count %s %s today, worth %s at cost.%s%s', t->>'listed', case when (t->>'listed')::int = 1 then 'item' else 'items' end,
      to_char((t->>'value_listed')::numeric, 'FM999,999,999,990'),
      case when (t->>'a_overdue')::int > 0 then format(' %s of your most valuable items are overdue.', t->>'a_overdue') else '' end,
      case when (t->>'backlog')::int > 0
           then format(' %s more are due; at this pace the backlog clears in about %s days.', t->>'backlog', t->>'days_to_clear') else '' end)
    end;
  return jsonb_build_object(
    'today', p_today, 'sentence', v_sentence, 'plan', t, 'accuracy', a,
    'items', inventory.cc_items(p_tenant, v_from),
    'counters', case when p_managers then inventory.cc_counters(p_tenant, v_from) end,
    'is_manager', p_managers, 'window_days', 180);
end $$;

-- What the card calls
create or replace function inventory.count_coach(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return inventory.cc_build(p_tenant, current_date, inventory.count_is_manager(p_tenant));
end $$;

-- Weekly: tell the owners when three or more of the most valuable (A) items are overdue for counting.
create or replace function inventory.cc_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; s jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from inventory.stock_levels s where s.tenant_id = m.tenant_id and s.quantity > 0)
  loop
    begin
      s := inventory.cc_today(t.tenant_id, current_date);
      if (s->>'a_overdue')::int >= 3 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (s->>'a_overdue') || ' high-value items are overdue for counting',
               format('Start with %s items today (%s are due in all). Open the Stock Count Coach on Inventory.', s->>'listed', s->>'due'),
               '/dashboard/inventory#count-coach', 'countcoach:' || v_key, 'insights'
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

revoke all on function inventory.cc_plan(uuid, date), inventory.cc_today(uuid, date), inventory.cc_items(uuid, date),
  inventory.cc_counters(uuid, date), inventory.cc_accuracy(uuid, date, date), inventory.cc_build(uuid, date, boolean),
  inventory.cc_notify_all() from public, anon, authenticated;
revoke all on function inventory.count_coach(uuid) from public, anon;
grant execute on function inventory.count_coach(uuid) to authenticated;

select cron.schedule('count-coach-weekly', '45 6 * * 1', 'select inventory.cc_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'count-coach-weekly');
