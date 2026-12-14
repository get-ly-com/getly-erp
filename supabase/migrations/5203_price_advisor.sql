-- 5203: Price advisor. A suggested list price for each stock item, from the company's own records:
--   cost catch-up   cost now against cost a year ago, and the price that keeps the margin you had then
--   margin floor    items whose list price is clearly under the target margin
--   sensitivity     where the price you charged moved before, whether how much you sold moved with it;
--                   it sets how big one step may be and how much volume the extra money allows for
-- Discounts and below-cost sales are already counted on the Pricing page (1110, analytics.pricing_leakage);
-- this adds what to charge next, on the same page.
-- Every suggestion says why. Reading is open to the CEO-view roles; changing a price is owner or admin only,
-- one item at a time, and every change is logged (the log is the price history later runs learn from).
-- Rules only, no AI. Additive: one table, new functions. Undo: supabase/rollback/5203_price_advisor_down.sql

create table if not exists analytics.price_changes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_id uuid not null,
  old_price numeric,
  new_price numeric not null check (new_price >= 0),
  reason text,
  changed_by uuid,
  changed_at timestamptz not null default now()
);
create index if not exists price_changes_item_idx on analytics.price_changes (tenant_id, item_id, changed_at desc);
alter table analytics.price_changes enable row level security;
revoke all on analytics.price_changes from public, anon, authenticated;

-- Money with cents, e.g. "21.19 USD" (prices need them; planning.sim_fmt rounds to whole units).
create or replace function analytics.price_fmt(p_value numeric, p_currency text)
returns text language sql immutable set search_path to '' as $$
  select to_char(round(coalesce(p_value, 0), 2), 'FM999,999,999,990.00') || ' ' || coalesce(p_currency, '');
$$;

-- One row per invoice line with a stock item over the last 12 months, in the company's currency.
create or replace function analytics.price_lines(p_tenant uuid)
returns table (item_id uuid, customer text, day date, qty numeric, unit numeric)
language sql stable security definer set search_path to '' as $$
  select (x->>'item_id')::uuid, coalesce(i.customer_name, 'Unnamed customer'), coalesce(i.invoice_date, i.created_at::date),
         coalesce((x->>'quantity')::numeric, 1), (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1)
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and coalesce(i.invoice_date, i.created_at::date) between current_date - 365 and current_date
     and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
     and coalesce((x->>'quantity')::numeric, 1) > 0;
$$;

-- Unit cost from supplier bills: the average of the first and of the last 90 days in the last 12 months.
create or replace function analytics.price_costs(p_tenant uuid)
returns table (item_id uuid, cost_then numeric, cost_now numeric)
language sql stable security definer set search_path to '' as $$
  with bl as (
    select (x->>'item_id')::uuid item_id, b.bill_date d, (x->>'quantity')::numeric q,
           (x->>'amount')::numeric * coalesce(nullif(b.exchange_rate, 0), 1) amt
      from accounting.bills b
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between current_date - 365 and current_date
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'quantity', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'amount', '') ~ '^[0-9]+(\.[0-9]+)?$'
       and (x->>'quantity')::numeric > 0),
  span as (select item_id, min(d) d0, max(d) d1 from bl group by 1 having max(d) - min(d) >= 90)
  select s.item_id,
         sum(bl.amt) filter (where bl.d < s.d0 + 90) / nullif(sum(bl.q) filter (where bl.d < s.d0 + 90), 0),
         sum(bl.amt) filter (where bl.d > s.d1 - 90) / nullif(sum(bl.q) filter (where bl.d > s.d1 - 90), 0)
    from bl join span s using (item_id) group by s.item_id;
$$;

create or replace function analytics.price_advice(p_tenant uuid, p_target_margin numeric default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  target numeric; target_src text; items jsonb; n_lines int; total_gain numeric; revenue numeric;
begin
  perform analytics.ceo_role(p_tenant);
  if p_target_margin is not null and (p_target_margin < 0 or p_target_margin >= 95) then
    raise exception 'Target margin needs to be between 0 and 95%%' using errcode = '22023';
  end if;

  select count(*), coalesce(sum(l.qty * l.unit), 0) into n_lines, revenue from analytics.price_lines(p_tenant) l;

  -- Target margin: typed, else the middle margin of the company's own items that have a price and a cost
  if p_target_margin is not null then
    target := p_target_margin / 100; target_src := 'typed';
  else
    select percentile_cont(0.5) within group (order by (it.price - it.avg_cost) / it.price) into target
      from inventory.items it where it.tenant_id = p_tenant and it.price > 0 and it.avg_cost > 0 and it.avg_cost < it.price;
    target_src := case when target is null then 'default' else 'your items' end;
    target := round(coalesce(target, 0.3)::numeric, 3);
  end if;

  with
  pa_lines as materialized (select * from analytics.price_lines(p_tenant)),
  it as (select i.id, i.name, i.sku, i.price list, nullif(i.avg_cost, 0) avg_cost from inventory.items i where i.tenant_id = p_tenant and i.price > 0),
  sold as (
    select l.item_id, sum(l.qty) qty, sum(l.qty * l.unit) amt, sum(l.qty * l.unit) / nullif(sum(l.qty), 0) realised,
           -- earlier half against later half of the year: price and monthly volume
           sum(l.qty * l.unit) filter (where l.day < current_date - 182) / nullif(sum(l.qty) filter (where l.day < current_date - 182), 0) p1,
           sum(l.qty * l.unit) filter (where l.day >= current_date - 182) / nullif(sum(l.qty) filter (where l.day >= current_date - 182), 0) p2,
           sum(l.qty) filter (where l.day < current_date - 182) q1, sum(l.qty) filter (where l.day >= current_date - 182) q2,
           count(distinct date_trunc('month', l.day)) months
      from pa_lines l group by l.item_id),
  c as (select * from analytics.price_costs(p_tenant)),
  base as (
    select it.*, s.qty, s.amt, s.realised, s.p1, s.p2, s.q1, s.q2, s.months,
           coalesce(c.cost_now, it.avg_cost) cost_now, c.cost_then,
           -- how much volume moved for each 1% the price moved (only when the price moved 3% or more and both halves sold)
           case when s.p1 > 0 and s.p2 > 0 and abs(s.p2 / s.p1 - 1) >= 0.03 and s.q1 > 0 and s.q2 > 0
                then round(((s.q2 / s.q1 - 1) / (s.p2 / s.p1 - 1))::numeric, 2) end elasticity
      from it left join sold s on s.item_id = it.id
      left join c on c.item_id = it.id),
  calc as (
    select b.*,
      case when b.cost_then > 0 and b.cost_now > b.cost_then * 1.03 and b.p1 > b.cost_then
           then b.cost_now / (1 - (b.p1 - b.cost_then) / b.p1) end catch_up,
      -- only clearly low margins: 5 points or more under the target
      case when b.cost_now > 0 and (b.list - b.cost_now) / b.list < target - 0.05 then b.cost_now / (1 - target) end floor_price
    from base b),
  sug as (
    select c.*,
      greatest(coalesce(c.catch_up, 0), coalesce(c.floor_price, 0)) want,
      -- held steady before: up to 15% in one step; lost volume before or unknown: up to 8%
      case when c.elasticity is not null and c.elasticity > -0.5 then 0.15 else 0.08 end step
    from calc c),
  fin as (
    select s.*,
      -- worth suggesting only from a 2% rise
      case when s.want >= s.list * 1.02 then round(least(s.want, s.list * (1 + s.step)), 2) end suggested
    from sug s)
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'name', f.name, 'sku', f.sku, 'list', f.list, 'realised', round(f.realised, 2), 'cost_now', round(f.cost_now, 2),
      'cost_then', round(f.cost_then, 2), 'qty_year', f.qty, 'sales_year', round(f.amt, 2), 'elasticity', f.elasticity,
      'margin_now', case when f.cost_now > 0 then round((f.list - f.cost_now) / f.list, 3) end,
      'suggested', f.suggested, 'change_pct', case when f.suggested is not null then round((f.suggested / f.list - 1) * 100, 1) end,
      'capped', f.suggested is not null and f.suggested < round(f.want, 2),
      'gain_year', case when f.suggested is not null and f.qty > 0
                        then round((f.suggested - f.list) * f.qty * greatest(0, 1 + coalesce(least(f.elasticity, 0), 0) * (f.suggested / f.list - 1)), 2) end,
      'why', array_remove(array[
        case when f.catch_up is not null then format('Cost went from %s to %s since a year ago. %s keeps the margin you had then (%s%%).',
          analytics.price_fmt(f.cost_then, cur), analytics.price_fmt(f.cost_now, cur), analytics.price_fmt(f.catch_up, cur),
          round((f.p1 - f.cost_then) / f.p1 * 100)) end,
        case when f.floor_price is not null then format('At %s with a cost of %s your margin is %s%%, under the %s%% target; %s reaches it.',
          analytics.price_fmt(f.list, cur), analytics.price_fmt(f.cost_now, cur), round((f.list - f.cost_now) / f.list * 100), round(target * 100),
          analytics.price_fmt(f.floor_price, cur)) end,
        case when f.elasticity is not null then format('When the price you charged moved %s%% between the two halves of the year, how much you sold moved %s%%%s.',
          round((f.p2 / f.p1 - 1) * 100), round((f.q2 / f.q1 - 1) * 100),
          case when f.elasticity > -0.5 then ': sales held up' else ': sales followed the price' end) end,
        case when f.suggested is not null and f.suggested < round(f.want, 2) then format('Capped at %s%% in one step%s; review again after it has been in place a few months.',
          round(f.step * 100), case when f.elasticity is null then ' because there is no earlier price change to learn from' when f.elasticity <= -0.5 then ' because sales followed the price before' else '' end) end
      ], null))
      order by (f.suggested - f.list) * coalesce(f.qty, 0) desc, f.name)
      filter (where f.suggested is not null), '[]'::jsonb)
    into items
    from fin f;

  select coalesce(sum((x->>'gain_year')::numeric), 0) into total_gain from jsonb_array_elements(items) x;

  return jsonb_build_object(
    'currency', cur, 'lines', n_lines, 'enough_data', n_lines > 0,
    'target_margin', round(target, 3), 'target_source', target_src,
    'items', items, 'gain_year', round(total_gain, 2),
    -- the whole set as one price change for the business simulator
    'sim_price_pct', case when revenue > 0 then round(total_gain / revenue * 100, 1) else 0 end,
    'assumptions', jsonb_build_array(
      'Prices and amounts sold come from your sent and paid invoices in the last 12 months, lines with a stock item only.',
      'Cost now and a year ago come from supplier bills for the item (first and last 90 days); with no bills, the item''s average cost is used and there is no cost catch-up.',
      'Target margin (items flagged when 5 points or more under it): ' || case target_src when 'typed' then 'typed in' when 'your items' then 'the middle margin of your own priced items' else '30%, because no item has both a price and a cost' end || '.',
      'Sales response compares the earlier and later half of the year; it is only used where the price you charged moved 3% or more.',
      'Extra a year assumes you sell the same amount, less any drop your own earlier price changes point to.'),
    'note', 'Suggestions from your own records, not a guarantee. Prices only change when you apply them.');
end;
$$;

-- Change one item's list price, logged. Owner or admin only.
create or replace function analytics.price_apply(p_tenant uuid, p_item uuid, p_price numeric, p_reason text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r text; old numeric;
begin
  r := access.base_role(p_tenant, (select auth.uid()));
  if r is null or r not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can change prices' using errcode = '42501';
  end if;
  if p_price is null or p_price < 0 or p_price > 1e12 then raise exception 'The new price needs to be 0 or more' using errcode = '22023'; end if;
  select price into old from inventory.items where id = p_item and tenant_id = p_tenant for update;
  if not found then raise exception 'Item not found' using errcode = 'P0002'; end if;
  update inventory.items set price = round(p_price, 2), updated_at = now() where id = p_item and tenant_id = p_tenant;
  insert into analytics.price_changes (tenant_id, item_id, old_price, new_price, reason, changed_by)
  values (p_tenant, p_item, old, round(p_price, 2), left(nullif(btrim(coalesce(p_reason, '')), ''), 300), (select auth.uid()));
  return jsonb_build_object('old_price', old, 'new_price', round(p_price, 2));
end;
$$;

revoke all on function analytics.price_fmt(numeric, text) from public, anon, authenticated;
revoke all on function analytics.price_lines(uuid) from public, anon, authenticated;
revoke all on function analytics.price_costs(uuid) from public, anon, authenticated;
revoke all on function analytics.price_advice(uuid, numeric) from public, anon;
revoke all on function analytics.price_apply(uuid, uuid, numeric, text) from public, anon;
grant execute on function analytics.price_advice(uuid, numeric) to authenticated;
grant execute on function analytics.price_apply(uuid, uuid, numeric, text) to authenticated;

notify pgrst, 'reload schema';
