-- 6300 Price Elasticity Finder.
--
-- The price advisor (5203) guesses at how sales reacted to a price move by comparing two halves of one year, and Check back
-- (5204) only looks at changes made through the advisor from now on. This reads every price change of the last 24 months and
-- measures it properly: units sold per week in the 8 weeks before against the 8 weeks after, per item.
--
-- Where the price changes come from (reused, nothing new is stored):
--   the price log      analytics.price_changes (5203, group_id null = the whole list, 5400): every change made in the app
--   the invoices/orders  a price step seen in the sales lines themselves: the price most items sold at in one month against the
--                      month before, 5% or more apart. The change date is the first sale at the new price after the last sale at
--                      the old one. Used only when the log has no change for that item within 21 days of it (so changes made in a
--                      spreadsheet or by hand on the till are found too).
-- Sales volume comes from the same lines the price advisor (5203) and Discount Doctor (5710) read: invoice lines (sent, part paid,
-- paid) that no shop/till order points at, plus shop/till order lines (paid, packed, shipped; returns taken off).
--
-- The rules, every number is shown on the card:
--   a change counts   only if no other change of that item falls in the 8 weeks either side (otherwise the windows overlap),
--                     8 full weeks have passed since it, the item sold at a steady price (80% of units within 5% of the window's
--                     average) in both windows, and the price the item actually sold at moved 3% or more
--   minimum sample    30 units and 5 selling days in the 8 weeks BEFORE; to say "volume held" the 8 weeks after also need 5 selling days
--   elasticity        change in weekly units / change in realised price. When the rest of the company sold 30+ lines in the before
--                     window, the item's volume change is first divided by the company's own volume change (season, holidays)
--   result            held     elasticity above -0.5 (units fell by less than half the price rise, or did not fall)
--                     softer   between -1 and -0.5
--                     elastic  -1 or lower AND the fall is bigger than normal count noise (2 / sqrt(units before))
--                     unclear  the rest
--   can take a rise   latest reading is held, the middle of the last 3 readings is above -0.5, at least one earlier RISE held,
--                     the item still sells, and nothing changed in the last 8 weeks. The step suggested is the biggest rise that
--                     held, never above 10%
--   sensitive         latest reading is elastic: sales followed the price
-- Rules only, no AI. Does not see stock-outs, so a fall in units may be a stock-out; the card says so.
-- Read only, no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- Undo: supabase/rollback/6300_price_elasticity_down.sql

create or replace function analytics.el_pct(p numeric)
returns text language sql immutable set search_path to '' as $$
  select case when p is null then null when round(p * 100, 1) >= 0 then '+' else '' end || to_char(round(p * 100, 1), 'FM990.0') || '%'
$$;

-- Sales lines with a stock item: quantity and net unit price in the company currency
create or replace function analytics.el_lines(p_tenant uuid, p_from date, p_to date)
returns table (item_id uuid, d date, qty numeric, unit numeric)
language sql stable security definer set search_path to '' as $$
  select (x->>'item_id')::uuid, coalesce(i.invoice_date, i.created_at::date),
         coalesce((x->>'quantity')::numeric, 1), (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1)
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
     and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
     and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
     and coalesce((x->>'quantity')::numeric, 1) > 0 and (x->>'unit_price')::numeric > 0
  union all
  select l.item_id, o.created_at::date, (l.quantity - l.returned)::numeric, l.net / l.quantity
    from commerce.orders o
    join commerce.order_lines l on l.order_id = o.id and l.tenant_id = p_tenant
   where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.created_at::date between p_from and p_to
     and l.item_id is not null and l.quantity > l.returned and l.net > 0
$$;

-- Whole-list price changes from the price log (5203 / 5400), one row per item and day; empty when the log is not there
create or replace function analytics.el_logged(p_tenant uuid, p_from date)
returns table (item_id uuid, d date, old_price numeric, new_price numeric)
language plpgsql stable security definer set search_path to '' as $$
#variable_conflict use_column
begin
  if to_regclass('analytics.price_changes') is null then return; end if;
  if exists (select 1 from information_schema.columns
              where table_schema = 'analytics' and table_name = 'price_changes' and column_name = 'group_id') then
    return query
      select c.item_id, c.changed_at::date, (array_agg(c.old_price order by c.changed_at))[1], (array_agg(c.new_price order by c.changed_at desc))[1]
        from analytics.price_changes c
       where c.tenant_id = p_tenant and c.group_id is null and c.changed_at::date >= p_from
       group by c.item_id, c.changed_at::date;
  else
    return query
      select c.item_id, c.changed_at::date, (array_agg(c.old_price order by c.changed_at))[1], (array_agg(c.new_price order by c.changed_at desc))[1]
        from analytics.price_changes c
       where c.tenant_id = p_tenant and c.changed_at::date >= p_from
       group by c.item_id, c.changed_at::date;
  end if;
end $$;

-- Every price change of the last 24 months with the 8 weeks before against the 8 weeks after
create or replace function analytics.el_events(p_tenant uuid, p_today date default current_date)
returns table (item_id uuid, d date, source text, list_before numeric, list_after numeric, status text, result text,
               units_b numeric, units_a numeric, days_b int, days_a int, price_b numeric, price_a numeric,
               wk_b numeric, wk_a numeric, price_pct numeric, volume_pct numeric, market_pct numeric, elasticity numeric)
language sql stable security definer set search_path to '' as $$
  with
  ln as materialized (select * from analytics.el_lines(p_tenant, p_today - 786, p_today)),
  dl as materialized (select ln.item_id, ln.d, sum(ln.qty) q, sum(ln.qty * ln.unit) amt, count(*) n from ln group by 1, 2),
  cd as materialized (select dl.d, sum(dl.n) n from dl group by 1),
  -- price steps seen in the sales: the price most units sold at each month (3 significant digits), against the month before
  mp as (select ln.item_id, date_trunc('month', ln.d)::date mth, round(ln.unit, 2 - floor(log(ln.unit))::int) price, sum(ln.qty) q
           from ln group by 1, 2, 3),
  dom as (select distinct on (mp.item_id, mp.mth) mp.item_id, mp.mth, mp.price from mp order by mp.item_id, mp.mth, mp.q desc, mp.price desc),
  stp as (select s.item_id, s.mth, s.price, lag(s.price) over w pp, lag(s.mth) over w pm
            from dom s window w as (partition by s.item_id order by s.mth)),
  cand as (select * from stp where pp > 0 and pm is not null and mth - pm <= 93 and abs(price / pp - 1) >= 0.05),
  lo as (select c.item_id, c.mth, c.price, c.pp, c.pm,
                coalesce(max(l.d) filter (where l.unit between c.pp * 0.98 and c.pp * 1.02), c.pm - 1) last_old
           from cand c join ln l on l.item_id = c.item_id and l.d >= c.pm and l.d < (c.mth + interval '1 month')::date
          group by c.item_id, c.mth, c.price, c.pp, c.pm),
  fn as (select o.item_id, min(l.d) d, o.pp, o.price pn
           from lo o join ln l on l.item_id = o.item_id and l.d > o.last_old and l.d < (o.mth + interval '1 month')::date
                 and l.unit between o.price * 0.98 and o.price * 1.02
          group by o.item_id, o.mth, o.pp, o.price),
  lg as (select g.item_id, g.d, g.old_price, g.new_price from analytics.el_logged(p_tenant, p_today - 730) g
          where g.new_price is distinct from g.old_price),
  allev as (
    select distinct on (u.item_id, u.d) u.item_id, u.d, u.src, u.lb, u.la
      from (select lg.item_id, lg.d, 'price log'::text src, lg.old_price lb, lg.new_price la, 1 pri from lg
            union all
            select f.item_id, f.d, 'sales'::text, f.pp, f.pn, 2 from fn f
             where f.d >= p_today - 730
               and not exists (select 1 from lg where lg.item_id = f.item_id and abs(lg.d - f.d) <= 21)) u
     order by u.item_id, u.d, u.pri),
  ev as (select a.*, lag(a.d) over w pd, lead(a.d) over w nd from allev a window w as (partition by a.item_id order by a.d)),
  m as (
    select e.item_id, e.d, e.src, e.lb, e.la, e.pd, e.nd,
           coalesce(sum(x.q) filter (where x.d < e.d), 0) qb, coalesce(sum(x.q) filter (where x.d >= e.d), 0) qa,
           coalesce(sum(x.amt) filter (where x.d < e.d), 0) ab, coalesce(sum(x.amt) filter (where x.d >= e.d), 0) aa,
           (count(x.d) filter (where x.d < e.d))::int db, (count(x.d) filter (where x.d >= e.d))::int da,
           coalesce(sum(x.n) filter (where x.d < e.d), 0) nib, coalesce(sum(x.n) filter (where x.d >= e.d), 0) nia
      from ev e left join dl x on x.item_id = e.item_id and x.d >= e.d - 56 and x.d < e.d + 56
     group by e.item_id, e.d, e.src, e.lb, e.la, e.pd, e.nd),
  mk as (
    select e.item_id, e.d, coalesce(sum(c.n) filter (where c.d < e.d), 0) cb, coalesce(sum(c.n) filter (where c.d >= e.d), 0) ca
      from ev e left join cd c on c.d >= e.d - 56 and c.d < e.d + 56 group by e.item_id, e.d),
  calc as (
    select m.*, mk.cb - m.nib ob, mk.ca - m.nia oa,
           case when m.qb > 0 then m.ab / m.qb end p_b, case when m.qa > 0 then m.aa / m.qa end p_a,
           m.qb / 8.0 w_b, m.qa / 8.0 w_a
      from m join mk using (item_id, d)),
  -- share of units in each window sold within 5% of that window's average price (a promo or a mid-window step breaks it)
  sb as (
    select c.item_id, c.d,
           coalesce(sum(x.q) filter (where x.d < c.d and abs(x.amt / x.q / c.p_b - 1) <= 0.05), 0) / nullif(c.qb, 0) st_b,
           coalesce(sum(x.q) filter (where x.d >= c.d and abs(x.amt / x.q / c.p_a - 1) <= 0.05), 0) / nullif(c.qa, 0) st_a
      from calc c left join dl x on x.item_id = c.item_id and x.d >= c.d - 56 and x.d < c.d + 56
     where c.p_b > 0
     group by c.item_id, c.d, c.qb, c.qa),
  c1 as (select c.*, sb.st_b, sb.st_a from calc c left join sb on sb.item_id = c.item_id and sb.d = c.d),
  c2 as (
    select c.*,
           coalesce(c.p_a / c.p_b - 1, case when c.la > 0 and c.lb > 0 then c.la / c.lb - 1 end) ppct,
           case when c.ob >= 30 then c.oa::numeric / c.ob - 1 end mpct
      from c1 c),
  c3 as (
    select c.*, case when c.w_b > 0 then ((c.w_a / c.w_b) / (1 + coalesce(c.mpct, 0))) - 1 end vpct from c2 c),
  c4 as (
    select c.*, case when c.ppct is not null and abs(c.ppct) >= 0.03 and c.vpct is not null then c.vpct / c.ppct end el,
           case when c.d + 56 > p_today then 'too_recent'
                when (c.pd is not null and c.d - c.pd < 56) or (c.nd is not null and c.nd - c.d < 56) then 'overlap'
                when c.qb < 30 or c.db < 5 then 'thin'
                when coalesce(c.st_b, 0) < 0.8 or (c.qa > 0 and coalesce(c.st_a, 0) < 0.8) then 'unsteady'
                when c.ppct is null or abs(c.ppct) < 0.03 then 'no_price_move'
                else 'ok' end st
      from c3 c)
  select c.item_id, c.d, c.src, c.lb, c.la, c.st,
         case when c.st <> 'ok' then null
              when c.el > -0.5 and c.da >= 5 then 'held'
              when c.el <= -1 and c.vpct < -2 / sqrt(c.qb) then 'elastic'
              when c.el <= -0.5 and c.el > -1 then 'softer'
              else 'unclear' end,
         round(c.qb, 1), round(c.qa, 1), c.db, c.da, round(c.p_b, 4), round(c.p_a, 4), round(c.w_b, 2), round(c.w_a, 2),
         round(c.ppct, 4), round(c.vpct, 4), round(c.mpct, 4), round(c.el, 2)
    from c4 c
$$;

-- The whole answer for one company. No role check: callers are price_elasticity (checks) and the monthly job.
create or replace function analytics.el_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_out jsonb;
begin
  with
  ev as materialized (select * from analytics.el_events(p_tenant, p_today)),
  usable as (select e.*, row_number() over (partition by e.item_id order by e.d desc) rn
               from ev e where e.status = 'ok' and e.result in ('held', 'softer', 'elastic')),
  last3 as (select * from usable where rn <= 3),
  agg as (
    select r.item_id, (percentile_cont(0.5) within group (order by r.elasticity))::numeric med_e, count(*) n_used,
           max(r.price_pct) filter (where r.result = 'held' and r.price_pct > 0) tested_up,
           (array_agg(r.result order by r.d desc))[1] latest_result,
           jsonb_agg(jsonb_build_object(
             'on', r.d, 'source', r.source, 'result', r.result,
             'price_before', r.price_b, 'price_after', r.price_a, 'price_pct', r.price_pct,
             'units_week_before', r.wk_b, 'units_week_after', r.wk_a, 'volume_pct', r.volume_pct,
             'market_pct', r.market_pct, 'elasticity', r.elasticity, 'units_before', r.units_b, 'days_before', r.days_b,
             'days_after', r.days_a) order by r.d desc) events
      from last3 r group by r.item_id),
  lastchg as (select e.item_id, max(e.d) last_change from ev e group by 1),
  now_s as (select l.item_id, sum(l.qty) q, sum(l.qty * l.unit) amt
              from analytics.el_lines(p_tenant, p_today - 55, p_today) l group by 1),
  cls as (
    select a.*, lc.last_change, it.name, it.sku, it.avg_cost, ns.q q_now, ns.amt / nullif(ns.q, 0) p_now,
           case when a.latest_result = 'elastic' then 'sensitive'
                when a.latest_result = 'held' and a.med_e > -0.5 and a.tested_up is not null
                     and lc.last_change <= p_today - 56 and coalesce(ns.q, 0) > 0 then 'can_rise'
                else 'mixed' end verdict,
           least(0.10, coalesce(a.tested_up, 0)) t
      from agg a
      join lastchg lc on lc.item_id = a.item_id
      join inventory.items it on it.id = a.item_id and it.tenant_id = p_tenant
      left join now_s ns on ns.item_id = a.item_id),
  gain as (
    select c.*,
           round(52 * (c.q_now / 8.0) * c.p_now * ((1 + c.t) * (1 + least(c.med_e, 0) * c.t) - 1), 2) sales_gain,
           case when c.avg_cost > 0 then round(52 * (c.q_now / 8.0) * (((c.p_now * (1 + c.t)) - c.avg_cost) * (1 + least(c.med_e, 0) * c.t) - (c.p_now - c.avg_cost)), 2) end profit_gain
      from cls c),
  rise as (
    select jsonb_build_object(
             'item_id', g.item_id, 'name', g.name, 'sku', g.sku, 'price_now', round(g.p_now, 2), 'units_week_now', round(g.q_now / 8.0, 2),
             'median_elasticity', round(g.med_e, 2), 'tested_up_to_pct', round(g.tested_up * 100, 1), 'try_pct', round(g.t * 100, 1),
             'try_price', round(g.p_now * (1 + g.t), 2), 'readings', g.n_used,
             'sales_gain_year', g.sales_gain, 'profit_gain_year', g.profit_gain, 'events', g.events,
             'why', format('The price last moved %s on %s and units a week went from %s to %s (%s). %s readings agree that volume held; a rise of %s is inside what held before.',
                           analytics.el_pct((g.events->0->>'price_pct')::numeric), to_char((g.events->0->>'on')::date, 'FMDD Mon YYYY'),
                           to_char((g.events->0->>'units_week_before')::numeric, 'FM999,990.0'), to_char((g.events->0->>'units_week_after')::numeric, 'FM999,990.0'),
                           analytics.el_pct((g.events->0->>'volume_pct')::numeric), g.n_used, analytics.el_pct(g.t)))
           j, g.sales_gain sg
      from gain g where g.verdict = 'can_rise'),
  sens as (
    select jsonb_build_object(
             'item_id', g.item_id, 'name', g.name, 'sku', g.sku, 'price_now', round(g.p_now, 2), 'median_elasticity', round(g.med_e, 2),
             'readings', g.n_used, 'events', g.events,
             'why', format('The price last moved %s on %s and units a week went from %s to %s (%s): sales followed the price. A stock-out in those weeks would look the same, so check before acting.',
                           analytics.el_pct((g.events->0->>'price_pct')::numeric), to_char((g.events->0->>'on')::date, 'FMDD Mon YYYY'),
                           to_char((g.events->0->>'units_week_before')::numeric, 'FM999,990.0'), to_char((g.events->0->>'units_week_after')::numeric, 'FM999,990.0'),
                           analytics.el_pct((g.events->0->>'volume_pct')::numeric))) j, abs(g.med_e) k
      from gain g where g.verdict = 'sensitive'),
  wait as (
    select jsonb_build_object('item_id', e.item_id, 'name', it.name, 'changed_on', e.d, 'readable_on', e.d + 56) j, e.d
      from ev e join inventory.items it on it.id = e.item_id and it.tenant_id = p_tenant where e.status = 'too_recent'),
  cnt as (
    select count(distinct e.item_id) items, count(*) events,
           count(*) filter (where e.status = 'ok') measured,
           count(*) filter (where e.status = 'thin') thin, count(*) filter (where e.status = 'overlap') overlap,
           count(*) filter (where e.status = 'no_price_move') no_move, count(*) filter (where e.status = 'unsteady') unsteady, count(*) filter (where e.status = 'too_recent') too_recent
      from ev e)
  select jsonb_build_object(
    'currency', v_cur, 'today', p_today,
    'rules', jsonb_build_object('weeks', 8, 'months', 24, 'min_units_before', 30, 'min_days_before', 5, 'min_days_after_to_say_held', 5,
                                'min_price_move_pct', 3, 'max_try_pct', 10),
    'counts', jsonb_build_object('items_with_changes', cnt.items, 'changes', cnt.events, 'measured', cnt.measured, 'too_thin', cnt.thin,
                                 'overlapping', cnt.overlap, 'unsteady_price', cnt.unsteady, 'price_barely_moved', cnt.no_move, 'too_recent', cnt.too_recent,
                                 'can_rise', (select count(*) from rise), 'sensitive', (select count(*) from sens)),
    'can_rise', coalesce((select jsonb_agg(r.j order by r.sg desc nulls last) from (select * from rise order by sg desc nulls last limit 20) r), '[]'::jsonb),
    'sensitive', coalesce((select jsonb_agg(s.j order by s.k desc) from (select * from sens order by k desc limit 10) s), '[]'::jsonb),
    'waiting', coalesce((select jsonb_agg(w.j order by w.d) from (select * from wait order by d limit 5) w), '[]'::jsonb),
    'sentence', case
      when cnt.events = 0 then 'No price changes in the last 24 months, in the price log or in what you sold, so there is nothing to measure yet.'
      else format('%s price change%s on %s item%s in the last 24 months; %s could be measured. %s item%s held volume and can take a rise, %s sold less when the price moved.',
                  cnt.events, case when cnt.events = 1 then '' else 's' end, cnt.items, case when cnt.items = 1 then '' else 's' end, cnt.measured,
                  (select count(*) from rise), case when (select count(*) from rise) = 1 then '' else 's' end, (select count(*) from sens)) end)
    into v_out from cnt;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.price_elasticity(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.el_build(p_tenant, current_date);
end $$;

-- Monthly: tell the owners once a month when items held their volume after a price change
create or replace function analytics.el_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; v_key text := to_char(current_date, 'YYYY-MM'); v_n int;
begin
  for t in
    select distinct m2.tenant_id tid from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.created_at >= current_date - 100)
  loop
    begin
      g := analytics.el_build(t.tid, current_date);
      v_n := (g->'counts'->>'can_rise')::int;
      if v_n > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tid, o.user_id, v_n || ' item' || case when v_n = 1 then '' else 's' end || ' can take a price rise',
               left(g->>'sentence' || ' Biggest first: ' || coalesce((select string_agg(x->>'name', ', ') from (select x from jsonb_array_elements(g->'can_rise') x limit 3) q), ''), 2000),
               '/dashboard/analytics/pricing#elasticity', 'elasticity:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tid and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      raise warning 'el_notify_all: company % skipped: %', t.tid, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.el_pct(numeric), analytics.el_lines(uuid, date, date),
  analytics.el_logged(uuid, date), analytics.el_events(uuid, date), analytics.el_build(uuid, date),
  analytics.el_notify_all() from public, anon, authenticated;
revoke all on function analytics.price_elasticity(uuid) from public, anon;
grant execute on function analytics.price_elasticity(uuid) to authenticated;

-- 10:00 UTC on the 1st of each month (06:30-06:50 is taken)
select cron.schedule('price-elasticity-monthly', '0 10 1 * *', 'select analytics.el_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'price-elasticity-monthly');
