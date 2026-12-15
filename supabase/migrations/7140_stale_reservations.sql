-- 7140 Stale stock reservations.
--
-- Stock promised to sales orders that have not shipped at all. While those orders sit there, the stock they claim cannot be
-- promised to anyone else. This shows which old orders are holding stock, how much (units, sales value, cost), and which items
-- now have newer orders that cannot be filled because the old ones still hold the stock.
--
-- Reuses the fulfilment engine (revenue.fulfil_lines: ordered, delivered and picking per line, the numbers the Fulfilment page
-- shows), revenue.deliveries and inventory.items. Nothing new is stored. Report only: no order, item or customer is changed.
-- Partly delivered orders are backorders and belong to 6710 Backorder ageing; this report covers orders with nothing delivered.
--   A held line: an order that is not cancelled, has no confirmed delivery, was not invoiced whole without delivery notes,
--   and a stock item line with quantity still owed. Service lines (no item) never hold stock.
--   Stale: the order is more than 30 days old, or part of the line has sat on a picking delivery note for more than 7 days.
--   Blocking: for each item, all open demand (every unshipped quantity on every live order, partly delivered ones too) is
--   compared with stock on hand. Where demand is more than stock, the stale holds are taking stock that newer orders need:
--   blocked = the smallest of (stale quantity held, demand above stock, newer demand).
--   Value: owed quantity x line unit price before tax, per order currency (never added across currencies). Cost: owed x the
--   item's average cost.
-- Rules only, no AI. Read only. Anyone in the company with Sales access can open it (same as the Sales and Fulfilment pages).

-- Every unshipped stock line on live orders (fresh and stale), with how long it has been held
create or replace function analytics.ssr7140_open_lines(p_tenant uuid, p_today date)
returns table (order_id uuid, order_number int, customer_id uuid, customer text, currency text, order_date date,
               age_days int, any_delivered boolean, pick_since date, line_no int, item_id uuid, description text,
               owed numeric, picking numeric, unit_price numeric)
language sql stable security definer set search_path to '' as $$
  select o.id, o.number, o.customer_id, coalesce(c.name, 'Customer'), o.currency, o.order_date,
         greatest(p_today - o.order_date, 0)::int,
         exists (select 1 from revenue.deliveries d where d.order_id = o.id and d.status = 'delivered'),
         (select min(d.created_at)::date from revenue.deliveries d where d.order_id = o.id and d.status = 'picking'),
         f.line_no, f.item_id, f.description, greatest(f.ordered - f.delivered, 0), coalesce(f.picking, 0), coalesce(f.unit_price, 0)
    from revenue.orders o
    left join accounting.customers c on c.id = o.customer_id
   cross join lateral revenue.fulfil_lines(o) f
   where o.tenant_id = p_tenant and o.status <> 'cancelled' and jsonb_typeof(o.line_items) = 'array'
     and not (o.invoice_id is not null
              and not exists (select 1 from revenue.deliveries d where d.order_id = o.id and d.status <> 'cancelled'))
     and f.item_id is not null and f.ordered > f.delivered
$$;

-- Stale holds only: orders with nothing delivered, held too long
create or replace function analytics.ssr7140_lines(p_tenant uuid, p_today date)
returns table (order_id uuid, order_number int, customer_id uuid, customer text, currency text, order_date date,
               age_days int, pick_since date, pick_days int, line_no int, item_id uuid, sku text, item text,
               owed numeric, picking numeric, unit_price numeric, value numeric, cost numeric, reason text)
language sql stable security definer set search_path to '' as $$
  select l.order_id, l.order_number, l.customer_id, l.customer, l.currency, l.order_date, l.age_days, l.pick_since,
         case when l.pick_since is null then null else greatest(p_today - l.pick_since, 0)::int end,
         l.line_no, l.item_id, i.sku, coalesce(i.name, l.description), l.owed, l.picking, l.unit_price,
         round(l.owed * l.unit_price, 2), round(l.owed * coalesce(i.avg_cost, 0), 2),
         case when l.picking > 0 and l.pick_since is not null and p_today - l.pick_since > 7 then 'picked' else 'ordered' end
    from analytics.ssr7140_open_lines(p_tenant, p_today) l
    join inventory.items i on i.id = l.item_id and i.tenant_id = p_tenant
   where not l.any_delivered
     and (l.age_days > 30 or (l.picking > 0 and l.pick_since is not null and p_today - l.pick_since > 7))
$$;

-- Per item: stale quantity held, newer demand, stock on hand and how much newer demand the stale holds block
create or replace function analytics.ssr7140_items(p_tenant uuid, p_today date)
returns table (item_id uuid, sku text, item text, on_hand numeric, stale_held numeric, fresh_demand numeric, blocked numeric)
language sql stable security definer set search_path to '' as $$
  with alld as (select o.item_id, sum(o.owed) demand from analytics.ssr7140_open_lines(p_tenant, p_today) o group by o.item_id),
  st as (select s.item_id, sum(s.owed) held from analytics.ssr7140_lines(p_tenant, p_today) s group by s.item_id)
  select st.item_id, i.sku, i.name, greatest(coalesce(i.quantity, 0), 0)::numeric, st.held, alld.demand - st.held,
         greatest(least(st.held, alld.demand - greatest(coalesce(i.quantity, 0), 0), alld.demand - st.held), 0)
    from st join alld on alld.item_id = st.item_id
    join inventory.items i on i.id = st.item_id
$$;

create or replace function analytics.ssr7140_bucket(p_age int)
returns text language sql immutable set search_path to '' as $$
  select case when p_age <= 30 then 'd0_30' when p_age <= 60 then 'd31_60' when p_age <= 90 then 'd61_90' else 'd90_plus' end
$$;

-- The whole answer for one company. No role check: callers are stale_reservations (checks) and the daily job.
create or replace function analytics.ssr7140_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  with l as (select * from analytics.ssr7140_lines(p_tenant, p_today)),
  it as (select * from analytics.ssr7140_items(p_tenant, p_today)),
  o as (
    select order_id, order_number, customer, currency, order_date, age_days, max(pick_days) pick_days,
           count(*)::int line_count, sum(owed) units, sum(value) value, sum(cost) cost,
           bool_or(reason = 'picked') picked, analytics.ssr7140_bucket(age_days) bucket,
           bool_or(item_id in (select item_id from it where blocked > 0)) blocking
      from l group by order_id, order_number, customer, currency, order_date, age_days
  ),
  b as (
    select k.key, k.label, k.ord, count(o.order_id)::int orders, coalesce(sum(o.units), 0) units,
           coalesce((select jsonb_object_agg(z.currency, round(z.v, 2))
                       from (select currency, sum(value) v from o where o.bucket = k.key group by currency) z), '{}'::jsonb) value
      from (values ('d0_30', 'Up to 30 days (picked, not sent)', 1), ('d31_60', '31 to 60 days', 2),
                   ('d61_90', '61 to 90 days', 3), ('d90_plus', 'Over 90 days', 4)) k(key, label, ord)
      left join o on o.bucket = k.key
     group by k.key, k.label, k.ord
  ),
  top as (select * from o order by blocking desc, age_days desc, order_number limit 15),
  bi as (select * from it where blocked > 0 order by blocked desc, sku limit 10)
  select jsonb_build_object(
    'today', p_today,
    'orders', (select count(*) from o),
    'lines', (select count(*) from l),
    'units', (select coalesce(sum(units), 0) from o),
    'value', coalesce((select jsonb_object_agg(currency, round(v, 2)) from (select currency, sum(value) v from o group by currency) x), '{}'::jsonb),
    'cost', (select coalesce(round(sum(cost), 2), 0) from o),
    'picked_orders', (select count(*) from o where picked),
    'oldest_days', (select max(age_days) from o),
    'blocking_orders', (select count(*) from o where blocking),
    'blocked_items', (select count(*) from it where blocked > 0),
    'blocked_units', (select coalesce(sum(blocked), 0) from it),
    'buckets', (select jsonb_agg(jsonb_build_object('key', key, 'label', label, 'orders', orders, 'units', units, 'value', value) order by ord) from b),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item_id', item_id, 'sku', sku, 'item', item, 'on_hand', on_hand,
               'stale_held', stale_held, 'fresh_demand', fresh_demand, 'blocked', blocked) order by blocked desc, sku) from bi), '[]'::jsonb),
    'top_orders', coalesce((select jsonb_agg(jsonb_build_object('order_id', order_id, 'number', order_number, 'customer', customer,
               'currency', currency, 'order_date', order_date, 'age_days', age_days, 'pick_days', pick_days, 'picked', picked,
               'units', units, 'value', round(value, 2), 'blocking', blocking) order by blocking desc, age_days desc, order_number) from top), '[]'::jsonb))
  into r;

  return r || jsonb_build_object('sentence',
    case when (r->>'orders')::int = 0 then 'No old unshipped orders are holding stock.'
    else format('%s %s not shipped %s holding %s units. %s',
         r->>'orders', case when (r->>'orders')::int = 1 then 'order' else 'orders' end,
         case when (r->>'orders')::int = 1 then 'is' else 'are' end,
         to_char((r->>'units')::numeric, 'FM999,999,990.##'),
         case when (r->>'blocked_items')::int = 0 then 'No newer order is short of stock because of them.'
              else format('Newer orders are short of %s units across %s %s because of them.',
                     to_char((r->>'blocked_units')::numeric, 'FM999,999,990.##'), r->>'blocked_items',
                     case when (r->>'blocked_items')::int = 1 then 'item' else 'items' end) end) end);
end $$;

-- What the card calls
create or replace function analytics.stale_reservations(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  if access.gate(p_tenant, 'revenue.view') = 'deny' then
    raise exception 'Not found' using errcode = '42501';
  end if;
  return analytics.ssr7140_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a week when stale holds leave newer orders short of stock.
create or replace function analytics.ssr7140_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct o.tenant_id from revenue.orders o
     where o.status <> 'cancelled' and jsonb_typeof(o.line_items) = 'array' and o.order_date < current_date - 7
       and not exists (select 1 from revenue.deliveries d where d.order_id = o.id and d.status = 'delivered')
  loop
    begin
      g := analytics.ssr7140_build(t.tenant_id, current_date);
      if (g->>'blocked_items')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Old orders are holding stock', g->>'sentence',
               '/dashboard/revenue/fulfilment#stale-reservations', 'stale-reservations:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ssr7140_open_lines(uuid, date), analytics.ssr7140_lines(uuid, date),
  analytics.ssr7140_items(uuid, date), analytics.ssr7140_bucket(int), analytics.ssr7140_build(uuid, date),
  analytics.ssr7140_notify_all() from public, anon, authenticated;
revoke all on function analytics.stale_reservations(uuid) from public, anon;
grant execute on function analytics.stale_reservations(uuid) to authenticated;

select cron.schedule('stale-reservations-daily', '12 14 * * *', 'select analytics.ssr7140_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'stale-reservations-daily');
