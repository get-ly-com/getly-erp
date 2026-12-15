-- 6710 Backorder ageing.
--
-- Sales orders that have been partly delivered still owe the customer something. This shows what is owed (quantity and value),
-- how long the customer has been waiting (by age bucket and by customer), and whether the stock to ship it is on hand now.
--
-- Reuses the fulfilment engine (revenue.fulfil_lines, the same ordered / delivered numbers the Fulfilment page shows) and the
-- stock on hand in inventory.items. Nothing new is stored.
--   A backorder line: an open or invoiced (not cancelled) order that has at least one confirmed delivery, and a stock item line
--   that still has quantity owed (ordered minus delivered). Service lines (no item) are never delivered, so they are left out.
--   Value: owed quantity x the line's unit price, before tax, in the order's own currency (currencies are never added together).
--   Age: days since the order date, in buckets 0-7, 8-30, 31-60, 61-90 and over 90 days.
--   Stock now on hand: oldest orders get the stock first. A line is ready when the item's stock, less what older backorders for the
--   same item already need, covers the quantity owed. An order is ready (all lines), partly ready, or waiting for stock.
-- Rules only, no AI. Read only. Any member of the company with Sales access can open it (same as the Sales orders pages).

-- One row per backorder line, with age and whether stock covers it
create or replace function analytics.boa_lines(p_tenant uuid, p_today date)
returns table (order_id uuid, order_number int, customer_id uuid, customer text, currency text, order_date date,
               age_days int, last_delivered_on date, line_no int, item_id uuid, sku text, description text,
               ordered numeric, delivered numeric, owed numeric, unit_price numeric, value numeric,
               in_stock numeric, line_ready boolean)
language sql stable security definer set search_path to '' as $$
  with part as (
    select o.* from revenue.orders o
     where o.tenant_id = p_tenant and o.status <> 'cancelled' and jsonb_typeof(o.line_items) = 'array'
       and exists (select 1 from revenue.deliveries d where d.order_id = o.id and d.status = 'delivered')
  ), l as (
    select o.id oid, o.number onum, o.customer_id cid, coalesce(c.name, 'Customer') cname, o.currency cur, o.order_date od,
           greatest(p_today - o.order_date, 0) age,
           (select max(d.delivered_on) from revenue.deliveries d where d.order_id = o.id and d.status = 'delivered') lastd,
           f.line_no, f.item_id, i.sku, f.description, f.ordered, f.delivered,
           greatest(f.ordered - f.delivered, 0) owed, coalesce(f.unit_price, 0) up,
           greatest(coalesce(i.quantity, 0), 0)::numeric stock
      from part o
      left join accounting.customers c on c.id = o.customer_id
      cross join lateral revenue.fulfil_lines(o) f
      join inventory.items i on i.id = f.item_id and i.tenant_id = p_tenant
     where f.item_id is not null and f.ordered > f.delivered
  )
  select oid, onum, cid, cname, cur, od, age::int, lastd, line_no, item_id, sku, description, ordered, delivered, owed, up,
         round(owed * up, 2), stock,
         (stock - coalesce(sum(owed) over (partition by item_id order by od, onum, line_no
                                          rows between unbounded preceding and 1 preceding), 0)) >= owed
    from l
$$;

create or replace function analytics.boa_bucket(p_age int)
returns text language sql immutable set search_path to '' as $$
  select case when p_age <= 7 then 'd0_7' when p_age <= 30 then 'd8_30' when p_age <= 60 then 'd31_60'
              when p_age <= 90 then 'd61_90' else 'd90_plus' end
$$;

-- The whole answer for one company. No role check: callers are backorder_ageing (checks) and the daily job.
create or replace function analytics.boa_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  with l as (select * from analytics.boa_lines(p_tenant, p_today)),
  o as (
    select order_id, order_number, customer_id, customer, currency, order_date, age_days, last_delivered_on,
           count(*)::int line_count, sum(owed) units, sum(value) value,
           bool_and(line_ready) all_ready, bool_or(line_ready) any_ready,
           analytics.boa_bucket(age_days) bucket
      from l group by order_id, order_number, customer_id, customer, currency, order_date, age_days, last_delivered_on
  ),
  o2 as (select o.*, case when all_ready then 'ready' when any_ready then 'partial' else 'waiting' end stock_status from o),
  cur_tot as (
    select jsonb_object_agg(currency, round(v, 2)) j from (select currency, sum(value) v from o2 group by currency) x
  ),
  b as (
    select k.key, k.label, k.ord,
           count(o2.order_id)::int orders,
           coalesce(sum(o2.units), 0) units,
           coalesce((select jsonb_object_agg(z.currency, round(z.v, 2))
                       from (select currency, sum(value) v from o2 where o2.bucket = k.key group by currency) z), '{}'::jsonb) value
      from (values ('d0_7', '0 to 7 days', 1), ('d8_30', '8 to 30 days', 2), ('d31_60', '31 to 60 days', 3),
                   ('d61_90', '61 to 90 days', 4), ('d90_plus', 'Over 90 days', 5)) k(key, label, ord)
      left join o2 on o2.bucket = k.key
     group by k.key, k.label, k.ord
  ),
  cu as (
    select customer_id, customer, count(*)::int orders, max(age_days) oldest_days,
           count(*) filter (where stock_status = 'ready')::int ready_orders,
           (select jsonb_object_agg(z.currency, round(z.v, 2))
              from (select currency, sum(value) v from o2 y where y.customer_id = o2.customer_id group by currency) z) value
      from o2 group by customer_id, customer
     order by max(age_days) desc, count(*) desc limit 10
  ),
  rd as (
    select count(*)::int orders,
           coalesce((select jsonb_object_agg(z.currency, round(z.v, 2))
                       from (select currency, sum(value) v from o2 where stock_status = 'ready' group by currency) z), '{}'::jsonb) value
      from o2 where stock_status = 'ready'
  ),
  ol as (
    select o2.*, (select coalesce(jsonb_agg(jsonb_build_object('sku', x.sku, 'description', x.description, 'owed', x.owed,
                    'in_stock', x.in_stock, 'ready', x.line_ready) order by x.line_no), '[]'::jsonb)
                    from (select * from l where l.order_id = o2.order_id order by l.line_no limit 6) x) lines
      from o2 order by age_days desc, order_number limit 15
  )
  select jsonb_build_object(
    'today', p_today,
    'orders', (select count(*) from o2),
    'lines', (select coalesce(sum(line_count), 0) from o2),
    'units', (select coalesce(sum(units), 0) from o2),
    'value', coalesce((select j from cur_tot), '{}'::jsonb),
    'over_30_orders', (select count(*) from o2 where age_days > 30),
    'oldest_days', (select max(age_days) from o2),
    'ready', (select jsonb_build_object('orders', orders, 'value', value) from rd),
    'buckets', (select jsonb_agg(jsonb_build_object('key', key, 'label', label, 'orders', orders, 'units', units, 'value', value) order by ord) from b),
    'customers', coalesce((select jsonb_agg(jsonb_build_object('customer_id', customer_id, 'customer', customer, 'orders', orders,
                  'oldest_days', oldest_days, 'ready_orders', ready_orders, 'value', value) order by oldest_days desc, orders desc) from cu), '[]'::jsonb),
    'top_orders', coalesce((select jsonb_agg(jsonb_build_object('order_id', order_id, 'number', order_number, 'customer', customer,
                  'currency', currency, 'order_date', order_date, 'age_days', age_days, 'last_delivered_on', last_delivered_on,
                  'value', round(value, 2), 'units', units, 'stock_status', stock_status, 'lines', lines)
                  order by age_days desc, order_number) from ol), '[]'::jsonb))
  into r;

  return r || jsonb_build_object('sentence',
    case when (r->>'orders')::int = 0 then 'No partly delivered orders are waiting for stock to be sent.'
    else format('%s partly delivered %s still owe %s units. %s waited more than 30 days. %s can be completed from stock on hand now.',
         r->>'orders', case when (r->>'orders')::int = 1 then 'order' else 'orders' end,
         to_char((r->>'units')::numeric, 'FM999,999,990.##'),
         case when (r->>'over_30_orders')::int = 0 then 'None has'
              when (r->>'over_30_orders')::int = 1 then '1 has' else (r->>'over_30_orders') || ' have' end,
         case when (r->'ready'->>'orders')::int = 0 then 'None' else (r->'ready'->>'orders') end) end);
end $$;

-- What the card calls
create or replace function analytics.backorder_ageing(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  if access.gate(p_tenant, 'revenue.view') = 'deny' then
    raise exception 'Not found' using errcode = '42501';
  end if;
  return analytics.boa_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a week when a backorder older than 30 days can now be completed from stock on hand.
create or replace function analytics.boa_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_ready int;
begin
  for t in
    select distinct o.tenant_id from revenue.orders o
     where o.status <> 'cancelled' and jsonb_typeof(o.line_items) = 'array' and o.order_date < current_date - 30
       and exists (select 1 from revenue.deliveries d where d.order_id = o.id and d.status = 'delivered')
  loop
    begin
      g := analytics.boa_build(t.tenant_id, current_date);
      select count(*) into v_ready from (
        select l.order_id from analytics.boa_lines(t.tenant_id, current_date) l
         group by l.order_id having min(l.age_days) > 30 and bool_and(l.line_ready)) z;
      if v_ready > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Old backorders can ship now', g->>'sentence',
               '/dashboard/revenue/orders#backorders', 'backorder-ageing:' || v_key, 'insights'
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

revoke all on function analytics.boa_lines(uuid, date), analytics.boa_bucket(int), analytics.boa_build(uuid, date),
  analytics.boa_notify_all() from public, anon, authenticated;
revoke all on function analytics.backorder_ageing(uuid) from public, anon;
grant execute on function analytics.backorder_ageing(uuid) to authenticated;

select cron.schedule('backorder-ageing-daily', '3 12 * * *', 'select analytics.boa_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'backorder-ageing-daily');
