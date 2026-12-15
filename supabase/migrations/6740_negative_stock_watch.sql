-- 6740 Negative stock watch.
--
-- Stock cannot be saved below zero in ErpJoy (inventory.stock_levels and inventory.items both carry a quantity >= 0 check, and
-- inventory.move_stock_at refuses a short issue), so a negative balance is never visible in a "stock now" screen. It still happens
-- through paths that bypass that function: imports, backdated or hand-made movements, restored data. What is left behind is the
-- movement ledger, so this reads the ledger.
--
-- Balance after each movement = stock now at that item and location, minus every movement that came after it. Anchoring on today's
-- real stock level (instead of assuming the ledger starts at zero) means opening stock that was never booked as a movement does not
-- create false alarms. A movement that is an issue (change < 0) and leaves the balance below zero is a "short issue": the units that
-- went out with nothing behind them are min(units issued, shortfall).
--
-- Who caused it: movements carry no user, so the user is read from the record that caused the movement, only where that record
-- stores one: stock count (applied by), transfer (shipped by, else created by), invoice (who created it, from the audit log).
-- Anything else is shown as "Not recorded". Nothing is guessed.
--
-- Cost distortion: a short issue is costed from a book average that has no stock behind it. Booked cost = units short x the unit cost
-- booked on that movement. Replacement cost = unit cost of the supplier receipts (bill-linked, change > 0) in the last 180 days, else
-- the item's current average cost. Distortion = units short x (replacement - booked). Positive means cost of sales was understated.
-- If neither cost is known the item is counted as "unknown cost" and left out of the distortion total.
--
-- Rules only, no AI. Read only: no new tables. Anyone who can read inventory (procure.require_read), like Stock aging.
-- Daily job (12:12 UTC) tells owners and admins once a day when a new short issue appeared in the last 24 hours.

-- Every short issue in the window, with its user where the source record knows one
create or replace function analytics.nsw_events(p_tenant uuid, p_since timestamp)
returns table (move_id uuid, item_id uuid, location_id uuid, at timestamp, change int, cost numeric, reason text,
               bal_before int, bal_after int, units_short int, actor text)
language sql stable security definer set search_path to '' as $$
  with main as (select inventory.main_location(p_tenant) id),
  mv as (
    select m.id, m.item_id, coalesce(m.location_id, (select id from main)) loc, m.created_at, m.change, m.cost, m.reason,
           m.invoice_id, m.count_id, m.transfer_id,
           sum(m.change) over w cum, sum(m.change) over (partition by m.item_id, coalesce(m.location_id, (select id from main))) tot
      from inventory.movements m
     where m.tenant_id = p_tenant and m.change <> 0
    window w as (partition by m.item_id, coalesce(m.location_id, (select id from main)) order by m.created_at, m.id)
  ),
  bal as (
    select v.*, coalesce(l.quantity, 0) - (v.tot - v.cum) as after
      from mv v
      left join inventory.stock_levels l on l.item_id = v.item_id and l.location_id = v.loc and l.tenant_id = p_tenant
  )
  select b.id, b.item_id, b.loc, b.created_at, b.change::int, b.cost, b.reason,
         (b.after - b.change)::int, b.after::int, least(-b.change, -b.after)::int,
         coalesce(u.email, a.user_email)
    from bal b
    left join lateral (
      select coalesce(
        case when b.count_id is not null then (select coalesce(c.applied_by, c.created_by) from inventory.counts c where c.id = b.count_id) end,
        case when b.transfer_id is not null then (select coalesce(t.shipped_by, t.created_by) from inventory.transfers t where t.id = b.transfer_id) end,
        case when b.invoice_id is not null then
          (select g.user_id from accounting.audit_log g
            where g.tenant_id = p_tenant and g.table_name = 'invoices' and g.action = 'insert' and g.row_id = b.invoice_id::text and g.user_id is not null
            order by g.created_at limit 1) end) as uid
    ) w on true
    left join auth.users u on u.id = w.uid
    left join lateral (
      select g.user_email from accounting.audit_log g
       where b.invoice_id is not null and w.uid is null and g.tenant_id = p_tenant and g.table_name = 'invoices'
         and g.action = 'insert' and g.row_id = b.invoice_id::text and g.user_email is not null
       order by g.created_at limit 1
    ) a on true
   where b.change < 0 and b.after < 0 and b.created_at >= p_since
$$;

-- The whole answer for one company. No role check: callers are negative_stock_watch (checks) and the daily job.
create or replace function analytics.nsw_build(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_tot jsonb; v_rows jsonb; v_loc jsonb; v_usr jsonb; v_sentence text; v_dist numeric; v_unk int; v_worst text;
begin
  with ev as (
    select * from analytics.nsw_events(p_tenant, (now() - make_interval(days => v_days))::timestamp)
  ),
  rep as (
    select i.id item_id,
      coalesce(
        (select sum(m.cost) / nullif(sum(m.change), 0) from inventory.movements m
          where m.tenant_id = p_tenant and m.item_id = i.id and m.bill_id is not null and m.change > 0 and m.cost > 0
            and m.created_at >= now() - interval '180 days'),
        nullif(i.avg_cost, 0)) unit,
      case when exists (select 1 from inventory.movements m
          where m.tenant_id = p_tenant and m.item_id = i.id and m.bill_id is not null and m.change > 0 and m.cost > 0
            and m.created_at >= now() - interval '180 days') then 'supplier receipts' else 'average cost' end basis
    from inventory.items i where i.tenant_id = p_tenant and i.id in (select item_id from ev)
  ),
  evc as (
    select e.*, r.unit repl, r.basis,
           e.units_short * abs(e.cost) / abs(e.change) booked,
           case when r.unit is not null then e.units_short * (r.unit - abs(e.cost) / abs(e.change)) end dist,
           coalesce(e.actor, 'Not recorded') who
    from ev e left join rep r on r.item_id = e.item_id
  ),
  pairs as (
    select c.item_id, c.location_id, min(c.at) first_at, max(c.at) last_at, count(*)::int events,
           sum(c.units_short)::int units_short, min(c.bal_after)::int lowest, sum(c.booked) booked,
           sum(c.dist) dist, bool_or(c.repl is null) unknown, max(c.repl) repl, max(c.basis) basis
    from evc c group by c.item_id, c.location_id
  ),
  full_pairs as (
    select p.*, i.sku, i.name, i.unit, l.name loc_name, coalesce(s.quantity, 0) now_qty
    from pairs p
    join inventory.items i on i.id = p.item_id
    left join inventory.locations l on l.id = p.location_id
    left join inventory.stock_levels s on s.item_id = p.item_id and s.location_id = p.location_id
  ),
  by_loc as (
    select loc_name, count(distinct item_id)::int items, sum(units_short)::int units_short, round(coalesce(sum(dist), 0), 2) dist
    from full_pairs group by loc_name
  ),
  by_usr as (
    select who, count(*)::int events, sum(units_short)::int units_short, round(coalesce(sum(dist), 0), 2) dist
    from evc group by who
  )
  select
    jsonb_build_object(
      'items', (select count(distinct item_id) from full_pairs),
      'places', (select count(*) from full_pairs),
      'events', (select count(*) from evc),
      'units_short', (select coalesce(sum(units_short), 0) from full_pairs),
      'booked_cost', (select round(coalesce(sum(booked), 0), 2) from full_pairs),
      'distortion', (select round(coalesce(sum(dist), 0), 2) from full_pairs),
      'unknown_cost_items', (select count(distinct item_id) from full_pairs where unknown),
      'now_negative', (select count(*) from inventory.stock_levels where tenant_id = p_tenant and quantity < 0)),
    coalesce((select jsonb_agg(jsonb_build_object(
        'item_id', x.item_id, 'sku', x.sku, 'name', x.name, 'unit', x.unit, 'location_id', x.location_id, 'location', x.loc_name,
        'now', x.now_qty, 'lowest', x.lowest, 'first_below', x.first_at, 'last_below', x.last_at, 'events', x.events,
        'units_short', x.units_short, 'booked_cost', round(x.booked, 2), 'replacement_unit_cost', round(x.repl, 4),
        'cost_basis', case when x.repl is null then null else x.basis end, 'distortion', round(x.dist, 2))
        order by x.units_short desc, x.last_at desc)
      from (select * from full_pairs order by units_short desc, last_at desc limit 25) x), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('location', loc_name, 'items', items, 'units_short', units_short, 'distortion', dist)
        order by units_short desc) from by_loc), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('user', who, 'events', events, 'units_short', units_short, 'distortion', dist)
        order by (who = 'Not recorded'), units_short desc) from by_usr), '[]'::jsonb)
  into v_tot, v_rows, v_loc, v_usr;

  v_dist := (v_tot->>'distortion')::numeric;
  v_unk := (v_tot->>'unknown_cost_items')::int;
  v_worst := v_rows->0->>'name';

  v_sentence := case
    when (v_tot->>'events')::int = 0 and (v_tot->>'now_negative')::int = 0 then
      format('No item went below zero in the last %s days.', v_days)
    else format('%s item%s went below zero in %s place%s in the last %s days: %s units were issued with nothing behind them%s.',
      v_tot->>'items', case when (v_tot->>'items')::int = 1 then '' else 's' end,
      v_tot->>'places', case when (v_tot->>'places')::int = 1 then '' else 's' end, v_days, v_tot->>'units_short',
      case when v_worst is not null then ' (most on ' || v_worst || ')' else '' end)
    || case when v_dist >= 0.5 then format(' Cost of sales was understated by about %s %s.', to_char(v_dist, 'FM999,999,999,990'), v_cur)
            when v_dist <= -0.5 then format(' Cost of sales was overstated by about %s %s.', to_char(-v_dist, 'FM999,999,999,990'), v_cur)
            else '' end
    || case when v_unk > 0 then format(' %s item%s had no cost to compare, so %s left out of that figure.', v_unk,
        case when v_unk = 1 then '' else 's' end, case when v_unk = 1 then 'it is' else 'they are' end) else '' end
  end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', current_date, 'window_days', v_days,
    'totals', v_tot, 'rows', v_rows, 'by_location', v_loc, 'by_user', v_usr, 'sentence', v_sentence,
    'note', 'Stock cannot be saved below zero, so this reads the stock movement history. The user is shown only where the source record (count, transfer, invoice) stores one.');
end $$;

-- What the card calls
create or replace function analytics.negative_stock_watch(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return analytics.nsw_build(p_tenant, p_days);
end $$;

-- Daily: tell owners and admins once a day when a new short issue appeared in the last 24 hours.
create or replace function analytics.nsw_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM-DD'); v_new int; v_units int;
begin
  for t in
    select distinct m.tenant_id from inventory.movements m
     where m.change < 0 and m.created_at >= now() - interval '1 day'
       and exists (select 1 from public.tenant_members o where o.tenant_id = m.tenant_id and o.role in ('owner', 'admin'))
  loop
    begin
      select count(*)::int, coalesce(sum(units_short), 0)::int into v_new, v_units
        from analytics.nsw_events(t.tenant_id, (now() - interval '1 day')::timestamp);
      if v_new > 0 then
        g := analytics.nsw_build(t.tenant_id, 90);
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s issue%s took stock below zero', v_new, case when v_new = 1 then '' else 's' end),
               left(format('%s units went out with nothing on hand in the last day. ', v_units) || (g->>'sentence'), 2000),
               '/dashboard/inventory/valuation#negative-stock', 'nsw:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.nsw_events(uuid, timestamp), analytics.nsw_build(uuid, int), analytics.nsw_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.negative_stock_watch(uuid, int) from public, anon;
grant execute on function analytics.negative_stock_watch(uuid, int) to authenticated;

select cron.schedule('negative-stock-watch-daily', '12 12 * * *', 'select analytics.nsw_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'negative-stock-watch-daily');
