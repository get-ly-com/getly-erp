-- 6000 Stock Cost Drift.
--
-- inventory.items.avg_cost is what every margin, quote and stock value is worked out from. When the latest supplier price has
-- moved away from it, those figures are wrong. This lists the items where the two differ by at least a chosen % and says what
-- that does to:
--   stock on hand      quantity x (latest cost - average cost): the stock is carried at a cost that is no longer today's
--   last 30 days sales invoiced lines with that item: the margin booked at average cost against the margin at latest cost
--   selling below cost items whose list price is under the latest cost, and units invoiced in the last 30 days under it
-- Latest cost = the newest purchase price for the item in the last 365 days, from procure._purchase_prices (5330: approved or
-- billed purchase orders and bills that name the item, in base currency). That function is reused as is.
-- Not repeated here (reused, not rebuilt):
--   procure.price_creep (5330) / analytics.price_creep (5400): a supplier's price rising from one purchase to the next
--   analytics.price_advice (5203): what to charge next; its cost catch-up uses bill averages, not the stock cost
--   analytics.margin_map (5342): profit by branch and customer from the ledger
-- Sales lines are read the same way as analytics.price_lines (5203): sent, partial and paid invoices, line item_id, unit_price
-- x exchange rate. Rules only, no AI. Read only, no new tables. Owners, admins and accountants (analytics.ceo_role).

-- Every flagged item for one company. No role check: callers are cost_drift (checks) and the daily job.
create or replace function analytics.cd_build(p_tenant uuid, p_min_pct numeric default 10)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_items jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_n int; v_drift int; v_below int; v_stock numeric; v_stock_abs numeric; v_sold numeric; v_loss numeric; v_value numeric;
  v_nocost int; v_sentence text;
begin
  with latest as (
    select distinct on (pp.item_id) pp.item_id, pp.vendor_id, pp.bought_on, pp.unit_price, pp.source
      from procure._purchase_prices(p_tenant) pp
     where pp.bought_on between current_date - 365 and current_date
     order by pp.item_id, pp.bought_on desc, pp.doc_id desc
  ), sold_lines as (
    select (x->>'item_id')::uuid item_id,
           coalesce((x->>'quantity')::numeric, 1) qty,
           (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1) unit
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and coalesce(i.invoice_date, i.created_at::date) between current_date - 30 and current_date
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
       and coalesce((x->>'quantity')::numeric, 1) > 0
  ), sold as (
    select s.item_id, sum(s.qty) qty, sum(s.qty * s.unit) revenue,
           sum(s.qty) filter (where s.unit < l.unit_price) below_qty,
           sum((l.unit_price - s.unit) * s.qty) filter (where s.unit < l.unit_price) below_loss
      from sold_lines s join latest l on l.item_id = s.item_id
     group by s.item_id
  ), base as (
    select it.id, it.sku, it.name, it.quantity, it.avg_cost, it.price list_price,
           l.unit_price latest_cost, l.bought_on latest_on, l.source, v.name vendor,
           round((l.unit_price - it.avg_cost) / it.avg_cost * 100, 1) drift_pct,
           coalesce(s.qty, 0) sold_qty, coalesce(s.revenue, 0) sold_rev,
           coalesce(s.below_qty, 0) below_qty, coalesce(s.below_loss, 0) below_loss
      from inventory.items it
      join latest l on l.item_id = it.id
      left join sold s on s.item_id = it.id
      left join accounting.vendors v on v.id = l.vendor_id
     where it.tenant_id = p_tenant and it.avg_cost > 0
  ), calc as (
    select b.*,
           b.quantity * (b.latest_cost - b.avg_cost) stock_effect,
           b.sold_qty * (b.latest_cost - b.avg_cost) sold_effect,
           (coalesce(b.list_price, 0) > 0 and b.list_price < b.latest_cost) list_below,
           (abs(b.drift_pct) >= p_min_pct) is_drift
      from base b
  ), flagged as (
    select * from calc where is_drift or list_below or below_qty > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_id', f.id, 'sku', f.sku, 'item', f.name, 'quantity', f.quantity,
           'avg_cost', round(f.avg_cost, 4), 'latest_cost', f.latest_cost, 'latest_on', f.latest_on,
           'vendor', f.vendor, 'source', f.source,
           'drift_pct', f.drift_pct, 'direction', case when f.latest_cost > f.avg_cost then 'up' else 'down' end,
           'is_drift', f.is_drift,
           'list_price', f.list_price,
           'list_margin_booked_pct', case when f.list_price > 0 then round((f.list_price - f.avg_cost) / f.list_price * 100, 1) end,
           'list_margin_latest_pct', case when f.list_price > 0 then round((f.list_price - f.latest_cost) / f.list_price * 100, 1) end,
           'stock_effect', round(f.stock_effect, 2),
           'sold_qty', f.sold_qty, 'sold_revenue', round(f.sold_rev, 2),
           'sold_margin_booked', round(f.sold_rev - f.sold_qty * f.avg_cost, 2),
           'sold_margin_latest', round(f.sold_rev - f.sold_qty * f.latest_cost, 2),
           'sold_effect', round(f.sold_effect, 2),
           'list_below_cost', f.list_below, 'below_qty', f.below_qty, 'below_loss', round(f.below_loss, 2),
           'exposure', round(abs(f.stock_effect) + abs(f.sold_effect) + f.below_loss, 2))
         order by abs(f.stock_effect) + abs(f.sold_effect) + f.below_loss desc, f.name), '[]'::jsonb)
    into v_items
    from (select * from flagged order by abs(stock_effect) + abs(sold_effect) + below_loss desc, name limit 100) f;

  select count(*), count(*) filter (where (e->>'is_drift')::boolean),
         count(*) filter (where (e->>'list_below_cost')::boolean or (e->>'below_qty')::numeric > 0),
         coalesce(sum((e->>'stock_effect')::numeric) filter (where (e->>'is_drift')::boolean), 0),
         coalesce(sum(abs((e->>'stock_effect')::numeric)) filter (where (e->>'is_drift')::boolean), 0),
         coalesce(sum((e->>'sold_effect')::numeric) filter (where (e->>'is_drift')::boolean), 0),
         coalesce(sum((e->>'below_loss')::numeric), 0)
    into v_n, v_drift, v_below, v_stock, v_stock_abs, v_sold, v_loss
    from jsonb_array_elements(v_items) e;

  select coalesce(sum(it.quantity * it.avg_cost), 0) into v_value from inventory.items it where it.tenant_id = p_tenant;
  -- stock with no cost on record cannot be compared
  select count(*) into v_nocost from inventory.items it
   where it.tenant_id = p_tenant and it.quantity > 0 and it.avg_cost = 0
     and exists (select 1 from procure._purchase_prices(p_tenant) pp where pp.item_id = it.id and pp.bought_on >= current_date - 365);

  v_sentence := case
    when v_n = 0 then format('No item differs from its latest purchase price by %s%% or more.', trim_scale(p_min_pct)::text)
    else format('%s item%s %s a stock cost %s%% or more away from the latest purchase price%s%s.',
           v_drift, case when v_drift = 1 then '' else 's' end, case when v_drift = 1 then 'has' else 'have' end,
           trim_scale(p_min_pct)::text,
           case when v_drift > 0 then format(', so stock on hand is carried %s %s%s than replacing it would cost',
             to_char(abs(v_stock), 'FM999,999,999,990'), v_cur, case when v_stock >= 0 then ' lower' else ' higher' end) else '' end,
           case when v_below > 0 then format('. %s item%s sell%s below the latest cost (%s lost on the last 30 days of sales)',
             v_below, case when v_below = 1 then '' else 's' end, case when v_below = 1 then 's' else '' end,
             to_char(v_loss, 'FM999,999,999,990') || ' ' || v_cur) else '' end) end;

  return jsonb_build_object(
    'currency', v_cur, 'min_pct', p_min_pct, 'today', current_date,
    'items', v_items,
    'drift_items', v_drift, 'below_cost_items', v_below,
    'stock_effect_net', round(v_stock, 2), 'stock_effect_gross', round(v_stock_abs, 2),
    'sold_effect_30d', round(v_sold, 2), 'below_loss_30d', round(v_loss, 2),
    'stock_value_at_avg', round(v_value, 2), 'uncosted_items', v_nocost,
    'sentence', v_sentence);
end $$;

-- What the card and the page call
create or replace function analytics.cost_drift(p_tenant uuid, p_min_pct numeric default 10)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_min_pct is null or p_min_pct < 1 or p_min_pct > 100 then
    raise exception 'Pick a difference between 1%% and 100%%' using errcode = '22023';
  end if;
  return analytics.cd_build(p_tenant, p_min_pct);
end $$;

-- Daily 08:30 UTC: tell the owners once a week when stock costs have drifted or something sells below its latest cost.
create or replace function analytics.cost_drift_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from inventory.items it where it.tenant_id = m.tenant_id and it.avg_cost > 0)
  loop
    begin
      g := analytics.cd_build(t.tenant_id, 10);
      if (g->>'drift_items')::int > 0 or (g->>'below_cost_items')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when (g->>'below_cost_items')::int > 0
                    then (g->>'below_cost_items') || ' item(s) selling below their latest cost'
                    else (g->>'drift_items') || ' item(s) with a stale stock cost' end,
               g->>'sentence', '/dashboard/inventory/valuation#cost-drift', 'cost-drift:' || v_key, 'insights'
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

revoke all on function analytics.cd_build(uuid, numeric), analytics.cost_drift_notify_all() from public, anon, authenticated;
revoke all on function analytics.cost_drift(uuid, numeric) from public, anon;
grant execute on function analytics.cost_drift(uuid, numeric) to authenticated;

select cron.schedule('cost-drift-daily', '30 8 * * *', 'select analytics.cost_drift_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'cost-drift-daily');
