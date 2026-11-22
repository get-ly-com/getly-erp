-- 1110: Pricing leakage. Money given away on price in the last 12 months, from the company's own invoices, by rules:
--   discount   stock items sold below their list price (inventory.items.price): list price less the higher of the
--              price charged and the cost, times quantity (the part below cost is counted under below_cost instead)
--   below_cost stock items sold below their average cost: cost less price charged, times quantity
--   spread     lines with no list price (services, free-text lines) sold below the usual price for the same line
--              (the median of that description over the year, needs 3+ sales): median less price, times quantity
-- The three never overlap. Plus a review list (no money claimed): stock items whose list price is now within 10% of
-- their cost. Amounts in the base currency; list prices and costs are taken as base-currency figures. No AI.
--
-- API: analytics.pricing_leakage(p_tenant) -> jsonb (owner, admin, accountant; CEO view gate)

-- One row per invoice line sold in the window, unit price in the base currency, with list price and cost if a stock item
create or replace function intelligence.pl_lines(p_tenant uuid, p_from date)
returns table(inv uuid, invoice_number text, customer text, item_id uuid, item text, descr text, qty numeric, unit numeric, list numeric, cost numeric)
language sql stable security definer set search_path = '' as $$
  select i.id, i.invoice_number, coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer'),
         it.id, it.name, lower(btrim(coalesce(x->>'description', ''))),
         coalesce(case when x->>'quantity' ~ '^-?[0-9.]+$' then (x->>'quantity')::numeric end, 1),
         coalesce(case when x->>'unit_price' ~ '^-?[0-9.]+$' then (x->>'unit_price')::numeric end, 0)
           * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)),
         nullif(it.price, 0), nullif(it.avg_cost, 0)
  from accounting.invoices i
  cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
  left join inventory.items it on it.tenant_id = p_tenant and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = (x->>'item_id')::uuid
  where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > p_from and i.amount > 0 $$;
revoke all on function intelligence.pl_lines(uuid, date) from public, anon, authenticated;

create or replace function intelligence.pricing_leakage_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  y0 date := p_today - 365;
  sales numeric; s_disc numeric; s_cost numeric; s_spread numeric; n_lines int; n_priced int;
  by_item jsonb; by_customer jsonb; f_cost jsonb; f_spread jsonb; thin jsonb;
begin
  select coalesce(sum(qty * unit), 0), count(*), count(*) filter (where list is not null) into sales, n_lines, n_priced
  from intelligence.pl_lines(p_tenant, y0) where qty > 0;

  -- 1 and 2: stock items below list price, and below cost
  with l as (select *, case when list is not null and unit < list then (list - greatest(unit, coalesce(cost, 0))) * qty else 0 end disc,
                       case when cost is not null and unit < cost then (cost - unit) * qty else 0 end loss
             from intelligence.pl_lines(p_tenant, y0) where qty > 0 and item_id is not null)
  select coalesce(sum(greatest(disc, 0)), 0), coalesce(sum(loss), 0),
         coalesce((select jsonb_agg(jsonb_build_object('item', item, 'list', round(list, 2), 'avg_sold', round(avg_sold, 2), 'off_pct', round((1 - avg_sold / list) * 100, 1),
                    'lines', n, 'given', round(given, 2)) order by given desc)
                   from (select item, max(list) list, sum(qty * unit) / nullif(sum(qty), 0) avg_sold, count(*) n, sum(greatest(disc, 0)) given
                         from l where disc > 0 group by item order by sum(greatest(disc, 0)) desc limit 10) z), '[]'::jsonb),
         coalesce((select jsonb_agg(jsonb_build_object('customer', customer, 'given', round(given, 2), 'lines', n, 'off_pct', round(off_pct, 1)) order by given desc)
                   from (select customer, sum(greatest(disc, 0)) given, count(*) n,
                                sum(greatest(disc, 0)) / nullif(sum(list * qty), 0) * 100 off_pct
                         from l where disc > 0 group by customer order by sum(greatest(disc, 0)) desc limit 10) z), '[]'::jsonb),
         coalesce((select jsonb_agg(jsonb_build_object('item', item, 'customer', customer, 'invoice', invoice_number, 'cost', round(cost, 2), 'sold', round(unit, 2), 'qty', qty, 'lost', round(loss, 2)) order by loss desc)
                   from (select * from l where loss > 0 order by loss desc limit 10) z), '[]'::jsonb)
    into s_disc, s_cost, by_item, by_customer, f_cost from l;

  -- 3: lines with no list price, below the usual price for the same description
  with l as (select * from intelligence.pl_lines(p_tenant, y0) where qty > 0 and list is null and descr <> '' and unit > 0),
  usual as (select descr, percentile_cont(0.5) within group (order by unit) med, count(*) n from l group by descr having count(*) >= 3),
  gap as (select l.customer, l.descr, l.invoice_number, u.med, l.unit, (u.med - l.unit) * l.qty given from l join usual u on u.descr = l.descr where l.unit < u.med * 0.97)
  select coalesce(sum(given), 0),
         coalesce((select jsonb_agg(jsonb_build_object('line', descr, 'customer', customer, 'invoice', invoice_number, 'usual', round(med::numeric, 2), 'charged', round(unit, 2), 'given', round(given::numeric, 2)) order by given desc)
                   from (select * from gap order by given desc limit 10) z), '[]'::jsonb)
    into s_spread, f_spread from gap;

  -- Review: list price within 10% of cost
  select coalesce(jsonb_agg(jsonb_build_object('item', name, 'list', round(price, 2), 'cost', round(avg_cost, 2), 'margin_pct', round((price / avg_cost - 1) * 100, 1)) order by price / avg_cost), '[]'::jsonb)
    into thin from (select name, price, avg_cost from inventory.items where tenant_id = p_tenant and coalesce(price, 0) > 0 and coalesce(avg_cost, 0) > 0
                    and price < avg_cost * 1.10 order by price / avg_cost limit 15) z;

  return jsonb_build_object(
    'base', base, 'as_of', p_today, 'enough_data', n_lines > 0,
    'totals', jsonb_build_object('sales', round(sales, 2), 'leakage', round(s_disc + s_cost + s_spread, 2),
      'leakage_pct', round((s_disc + s_cost + s_spread) / nullif(sales, 0) * 100, 1), 'lines', n_lines, 'priced_lines', n_priced),
    'findings', jsonb_build_array(
      jsonb_build_object('key', 'discount', 'title', 'Discounts off your list price', 'money', round(s_disc, 2), 'by_item', by_item, 'by_customer', by_customer,
        'how', 'Stock items sold below their list price: list price less the price charged (or the cost, if lower), times quantity.',
        'actions', jsonb_build_array('Set a most-discount rule (for example 10%) and require approval above it', 'Give the biggest discounts below an end date or a volume condition', 'Review the customers below at their next order')),
      jsonb_build_object('key', 'below_cost', 'title', 'Sold for less than it cost you', 'money', round(s_cost, 2), 'list', f_cost,
        'how', 'Stock items sold below their average cost: cost less price charged, times quantity.',
        'actions', jsonb_build_array('Raise or check the price on these items before the next sale', 'Block invoices below cost unless an owner approves', 'Check the cost is right (a wrong cost makes this look worse than it is)')),
      jsonb_build_object('key', 'spread', 'title', 'Same service, lower price for some customers', 'money', round(s_spread, 2), 'list', f_spread,
        'how', 'Lines without a list price sold 3+ times: the usual (middle) price less the price charged, times quantity. Differences under 3% are ignored.',
        'actions', jsonb_build_array('Put your main services in the item list with a set price', 'Bring the customers below up to the usual price at renewal', 'Write down when a lower price is agreed, and why'))),
    'review', jsonb_build_object('thin_margin', thin));
end $$;
revoke all on function intelligence.pricing_leakage_core(uuid, date) from public, anon, authenticated;

create or replace function analytics.pricing_leakage(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.pricing_leakage_core(p_tenant, current_date);
end $$;
revoke all on function analytics.pricing_leakage(uuid) from public, anon;
grant execute on function analytics.pricing_leakage(uuid) to authenticated;

notify pgrst, 'reload schema';
