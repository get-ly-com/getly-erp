-- 6680 Small Order Cost.
--
-- Every order costs the same to handle (pick, pack, invoice, deliver, collect), whatever it is worth. On a large order that is
-- noise; on a small one it eats the gross margin and sometimes more. This shows, from invoices already booked, which orders are
-- too small to pay for their own handling, by customer and by channel, how much margin that loses, and a minimum order value.
-- Rules only, no AI. Read only except one setting.
--
-- Inputs (nothing new except the setting):
--   orders     accounting.invoices sent / part-paid / paid in the last p_days (default 365), in the base currency, before tax
--   cost       same as the True Margin Map's customer numbers (intelligence.customer_profit_core): stock cost booked against the
--              invoice (inventory.movements), else the stock item's average cost for lines that name an item.
--              Lines with no known cost (services, free-text lines) are costed at the company's own known gross margin, and
--              the share of sales costed exactly is returned as cost_known_pct so the screen can say so.
--   channel    commerce.orders.channel (POS or online shop) when the invoice came from a shop order; revenue.orders (sales order);
--              otherwise a direct invoice
--   handling   analytics.soc_settings.handling_cost: the fixed cost of handling one order, in the base currency.
--              DEFAULT 5.00 (analytics.soc_default_cost) until the company sets its own; the answer says when the default is used.
-- Rules:
--   gross margin of an order      = net sales - cost
--   margin after handling         = gross margin - handling cost
--   an order LOSES money          when its gross margin is below the handling cost; margin lost = handling cost - gross margin
--   minimum order value           = handling cost / gross margin % (the order value at which margin just pays for handling),
--                                   rounded up to 2 significant figures; for a customer only when they have 3 or more orders
--   a SMALL order                 is one below the company's minimum order value
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view and the margin map.

create table if not exists analytics.soc_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  handling_cost numeric not null check (handling_cost >= 0 and handling_cost <= 1000000),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table analytics.soc_settings enable row level security;
revoke all on analytics.soc_settings from public, anon, authenticated;

-- The documented default handling cost per order (base currency)
create or replace function analytics.soc_default_cost()
returns numeric language sql immutable set search_path to '' as $$ select 5::numeric $$;

-- Round a positive number up to 2 significant figures
create or replace function analytics.soc_round_up(p numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when p is null or p <= 0 then null
    else ceil(p / power(10::numeric, floor(log(p))::int - 1)) * power(10::numeric, floor(log(p))::int - 1) end
$$;

-- One row per order (invoice) in the window: net sales and the stock cost known for it, base currency
create or replace function analytics.soc_orders(p_tenant uuid, p_from date, p_to date)
returns table (invoice_id uuid, customer_id uuid, cname text, channel text, sales numeric, cogs_known numeric, costed numeric)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.id, i.customer_id, coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer') cname, i.amount, i.subtotal, i.line_items,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) b,
           coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) fx
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > p_from and coalesce(i.invoice_date, i.created_at::date) <= p_to),
  net as (select inv.*, inv.b * coalesce(nullif(inv.subtotal, 0), inv.amount) / inv.amount sales_net from inv),
  moved as (
    select m.invoice_id, -sum(m.cost) cost from inventory.movements m join inv on inv.id = m.invoice_id
     where m.tenant_id = p_tenant group by m.invoice_id),
  lines as (
    select inv.id, x->>'item_id' item_id, coalesce((x->>'quantity')::numeric, 1) qty,
           coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0) * inv.fx line_b
      from inv, jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) x),
  linecost as (
    select l.id,
           sum(l.line_b) filter (where l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') costed_sales,
           sum(l.qty * coalesce(it.avg_cost, 0)) filter (where it.id is not null) fallback_cost
      from lines l
      left join inventory.items it on it.tenant_id = p_tenant
        and l.item_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = l.item_id::uuid
     group by l.id),
  shop as (select o.invoice_id, min(o.channel) channel from commerce.orders o where o.tenant_id = p_tenant and o.invoice_id is not null group by o.invoice_id),
  so as (select o.invoice_id from revenue.orders o where o.tenant_id = p_tenant and o.invoice_id is not null group by o.invoice_id)
  select n.id, n.customer_id, n.cname,
         case when shop.channel = 'pos' then 'POS' when shop.channel = 'online' then 'Online shop' when shop.channel is not null then initcap(shop.channel)
              when so.invoice_id is not null then 'Sales orders' else 'Direct invoices' end,
         n.sales_net,
         coalesce(m.cost, lc.fallback_cost, 0),
         case when coalesce(m.cost, lc.fallback_cost, 0) <= 0 then 0
              when m.cost is not null then least(coalesce(nullif(lc.costed_sales, 0), n.sales_net), n.sales_net)
              else least(coalesce(lc.costed_sales, 0), n.sales_net) end
    from net n left join moved m on m.invoice_id = n.id left join linecost lc on lc.id = n.id
    left join shop on shop.invoice_id = n.id left join so on so.invoice_id = n.id
$$;

-- The whole answer for one company. No role check: callers are small_order_cost (checks) and the daily job.
create or replace function analytics.soc_build(p_tenant uuid, p_today date default current_date, p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_set numeric; v_cost numeric; v_default boolean;
  v_from date := p_today - p_days;
  v_orders int; v_costed numeric; v_cogs numeric; v_sales numeric; v_gm_known numeric; v_gm_pct numeric; v_min numeric;
  v_tot jsonb; v_chan jsonb; v_cust jsonb; v_sentence text;
begin
  select s.handling_cost into v_set from analytics.soc_settings s where s.tenant_id = p_tenant;
  v_default := v_set is null;
  v_cost := coalesce(v_set, analytics.soc_default_cost());

  select count(*), coalesce(sum(sales), 0), coalesce(sum(costed), 0), coalesce(sum(cogs_known) filter (where costed > 0), 0)
    into v_orders, v_sales, v_costed, v_cogs
    from analytics.soc_orders(p_tenant, v_from, p_today);

  if v_orders = 0 then
    return jsonb_build_object('status', 'no_orders', 'currency', v_cur, 'as_of', p_today, 'days', p_days, 'handling_cost', v_cost,
      'handling_is_default', v_default, 'sentence', 'No sent or paid invoices in this period, so there is nothing to measure yet.');
  end if;
  if v_costed <= 0 then
    return jsonb_build_object('status', 'no_cost_data', 'currency', v_cur, 'as_of', p_today, 'days', p_days, 'handling_cost', v_cost,
      'handling_is_default', v_default, 'orders', v_orders,
      'sentence', 'No order has a known stock cost, so margins cannot be measured. Link invoice lines to stock items to see this.');
  end if;

  -- the company's own known gross margin on the sales that do have a cost; used for lines with none
  v_gm_known := 1 - v_cogs / v_costed;

  with o as (
    select t.*, t.sales - t.cogs_known - (t.sales - t.costed) * (1 - v_gm_known) gm
      from analytics.soc_orders(p_tenant, v_from, p_today) t),
  tot as (select coalesce(sum(sales), 0) sales, coalesce(sum(gm), 0) gm from o)
  select (select case when tot.sales > 0 then tot.gm / tot.sales end from tot) into v_gm_pct;

  v_min := case when v_gm_pct > 0 then analytics.soc_round_up(v_cost / v_gm_pct) end;

  with o as (
    select t.*, t.sales - t.cogs_known - (t.sales - t.costed) * (1 - v_gm_known) gm,
           (v_min is not null and t.sales < v_min) small
      from analytics.soc_orders(p_tenant, v_from, p_today) t),
  seg_c as (
    select o.customer_id, (array_agg(o.cname order by o.sales desc))[1] cname, count(*) orders, sum(o.sales) sales, sum(o.gm) gm,
           count(*) filter (where o.small) small_orders, count(*) filter (where o.gm < v_cost) losing_orders,
           coalesce(sum(v_cost - o.gm) filter (where o.gm < v_cost), 0) lost
      from o group by o.customer_id),
  seg_h as (
    select o.channel, count(*) orders, sum(o.sales) sales, sum(o.gm) gm,
           count(*) filter (where o.small) small_orders, count(*) filter (where o.gm < v_cost) losing_orders,
           coalesce(sum(v_cost - o.gm) filter (where o.gm < v_cost), 0) lost
      from o group by o.channel)
  select
    jsonb_build_object(
      'orders', (select count(*) from o), 'sales', round((select sum(sales) from o), 2), 'gross_margin', round((select sum(gm) from o), 2),
      'small_orders', (select count(*) from o where small),
      'small_share_pct', round(100.0 * (select count(*) from o where small) / (select count(*) from o), 1),
      'small_sales', round(coalesce((select sum(sales) from o where small), 0), 2),
      'small_gross_margin', round(coalesce((select sum(gm) from o where small), 0), 2),
      'handling_on_small', round(v_cost * (select count(*) from o where small), 2),
      'losing_orders', (select count(*) from o where gm < v_cost),
      'margin_lost', round(coalesce((select sum(v_cost - gm) from o where gm < v_cost), 0), 2),
      'cost_known_pct', round(100 * least(v_costed / nullif((select sum(sales) from o), 0), 1))),
    (select coalesce(jsonb_agg(jsonb_build_object('channel', h.channel, 'orders', h.orders, 'sales', round(h.sales, 2),
        'avg_order', round(h.sales / h.orders, 2), 'gross_margin_pct', round(100 * h.gm / nullif(h.sales, 0), 1),
        'small_orders', h.small_orders, 'losing_orders', h.losing_orders, 'margin_lost', round(h.lost, 2),
        'min_order_value', case when h.orders >= 3 and h.gm > 0 then round(analytics.soc_round_up(v_cost / (h.gm / h.sales)), 2) end)
        order by h.lost desc, h.orders desc), '[]'::jsonb) from seg_h h),
    (select coalesce(jsonb_agg(c order by (c->>'margin_lost')::numeric desc), '[]'::jsonb) from (
       select jsonb_build_object('customer_id', s.customer_id, 'customer', coalesce(cu.name, s.cname), 'orders', s.orders, 'sales', round(s.sales, 2),
           'avg_order', round(s.sales / s.orders, 2), 'gross_margin_pct', round(100 * s.gm / nullif(s.sales, 0), 1),
           'small_orders', s.small_orders, 'losing_orders', s.losing_orders, 'margin_lost', round(s.lost, 2),
           'min_order_value', case when s.orders >= 3 and s.gm > 0 then round(analytics.soc_round_up(v_cost / (s.gm / s.sales)), 2) end) c
         from seg_c s left join accounting.customers cu on cu.id = s.customer_id and cu.tenant_id = p_tenant
        where s.lost > 0 order by s.lost desc limit 15) x)
  into v_tot, v_chan, v_cust;

  v_sentence := case
    when v_cost = 0 then 'The handling cost per order is set to 0, so no order can lose money on handling. Set your real cost to see the effect.'
    when v_min is null then 'Your gross margin is too thin to cover even the handling cost of an order, so no minimum order value would fix it. Review prices first.'
    when (v_tot->>'losing_orders')::int = 0 then format('No order in this period lost money after a handling cost of %s. The order value at which margin pays for handling is about %s.', to_char(v_cost, 'FM999,999,990.00'), v_min::float8::text)
    else format('%s of %s orders (%s%%) earned less margin than their handling cost of %s, losing %s %s in total. A minimum order of about %s would stop that.',
           v_tot->>'losing_orders', v_tot->>'orders', round(100.0 * (v_tot->>'losing_orders')::int / (v_tot->>'orders')::int), to_char(v_cost, 'FM999,999,990.00'),
           to_char((v_tot->>'margin_lost')::numeric, 'FM999,999,990'), v_cur, v_min::float8::text) end;

  return jsonb_build_object('status', 'ok', 'currency', v_cur, 'as_of', p_today, 'days', p_days,
    'handling_cost', v_cost, 'handling_is_default', v_default, 'default_handling_cost', analytics.soc_default_cost(),
    'gross_margin_pct', round(100 * v_gm_pct, 1), 'min_order_value', round(v_min, 2),
    'totals', v_tot, 'channels', v_chan, 'customers', v_cust, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.small_order_cost(p_tenant uuid, p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.soc_build(p_tenant, current_date, least(greatest(coalesce(p_days, 365), 30), 730));
end $$;

-- Set the company's own handling cost per order (base currency). Null goes back to the default.
create or replace function analytics.soc_set_handling_cost(p_tenant uuid, p_cost numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_cost is null then
    delete from analytics.soc_settings where tenant_id = p_tenant;
  else
    if p_cost < 0 or p_cost > 1000000 then raise exception 'The handling cost must be between 0 and 1,000,000'; end if;
    insert into analytics.soc_settings (tenant_id, handling_cost, updated_by, updated_at)
    values (p_tenant, round(p_cost, 2), auth.uid(), now())
    on conflict (tenant_id) do update set handling_cost = excluded.handling_cost, updated_by = excluded.updated_by, updated_at = now();
  end if;
  return analytics.soc_build(p_tenant, current_date, 365);
end $$;

-- Daily: tell the owners once a month when small orders have been losing money over the last 90 days.
create or replace function analytics.soc_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.invoice_date >= current_date - 40)
  loop
    begin
      g := analytics.soc_build(t.tenant_id, current_date, 90);
      if g->>'status' = 'ok' and g->>'min_order_value' is not null
         and (g#>>'{totals,losing_orders}')::int >= 5 and (g#>>'{totals,margin_lost}')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Small orders are losing money', g->>'sentence',
               '/dashboard/analytics/customer-profit#small-orders', 'smallorders:' || v_key, 'insights'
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

revoke all on function analytics.soc_default_cost(), analytics.soc_round_up(numeric),
  analytics.soc_orders(uuid, date, date), analytics.soc_build(uuid, date, int), analytics.soc_notify_all() from public, anon, authenticated;
revoke all on function analytics.small_order_cost(uuid, int), analytics.soc_set_handling_cost(uuid, numeric) from public, anon;
grant execute on function analytics.small_order_cost(uuid, int), analytics.soc_set_handling_cost(uuid, numeric) to authenticated;

select cron.schedule('small-order-cost-daily', '54 11 * * *', 'select analytics.soc_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'small-order-cost-daily');
