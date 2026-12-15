-- 6610 Stock Cover Days.
--
-- "How many days of stock do I have left of each item, at the rate it is selling now?" Two lists come out of it:
--   running out   items whose stock lasts 14 days or less at the recent sales rate, plus items already at zero that still sell
--   too much      items that would last 180 days or more (cash sitting on the shelf, valued at what the surplus cost),
--                 and items with stock that have not sold at all in 180 days (all their stock value is tied up)
-- Sales rate = units sold in the last 60 days / 60 (an item younger than 60 days uses its age; under 14 days old is left out,
-- one lucky day is not a rate). Units sold come from the same two places the rest of the product reads them:
--   * invoice lines with an item_id on sent, partly paid and paid invoices (as procure.monthly_demand), and
--   * counter-sale stock movements that carry no invoice (the POS posts these straight to inventory.movements).
-- Surplus value = (on hand - 90 days of sales) x average cost; 90 days is the line between sensible and too much.
-- Reused, not duplicated: Smart Reorder (5341) and Reorder already draft the purchase orders, and planning.slow_stock builds
-- the markdown plan from the same stock. This card only measures cover and points to them. Rules only, no AI.
-- Read only: no new tables. Owners, admins and accountants with inventory access.

-- Units sold per item in a date range: invoice lines plus invoice-less counter sales
create or replace function analytics.scd_sold(p_tenant uuid, p_from date, p_to date)
returns table (item_id uuid, units numeric)
language sql stable security definer set search_path to '' as $$
  select s.item_id, sum(s.q) from (
    select (l->>'item_id')::uuid item_id, (l->>'quantity')::numeric q
      from accounting.invoices i, jsonb_array_elements(i.line_items) l
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date >= p_from and i.invoice_date <= p_to
       and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    union all
    select m.item_id, -m.change::numeric
      from inventory.movements m
     where m.tenant_id = p_tenant and m.invoice_id is null and m.change < 0 and m.reason ilike 'Counter sales%'
       and m.created_at::date >= p_from and m.created_at::date <= p_to
  ) s
  group by s.item_id
$$;

-- One row per item that needs attention: kind = out | soon | excess | dead
create or replace function analytics.scd_items(p_tenant uuid, p_today date default current_date)
returns table (kind text, item_id uuid, sku text, name text, unit text, on_hand numeric, daily_rate numeric,
               cover_days numeric, stock_value numeric, surplus_value numeric, order_qty numeric)
language sql stable security definer set search_path to '' as $$
  with k as (select 60 rate_days, 14 min_age, 180 dead_days, 14::numeric soon, 180::numeric excess,
                    90::numeric target, 30::numeric order_for, 100::numeric min_value),
  sold_rate as (select * from analytics.scd_sold(p_tenant, p_today - 59, p_today)),
  sold_long as (select * from analytics.scd_sold(p_tenant, p_today - 179, p_today)),
  base as (
    select i.id, i.sku, i.name, i.unit, i.quantity::numeric qty, coalesce(i.avg_cost, 0) cost,
           greatest(p_today - i.created_at::date, 0) age,
           coalesce(r.units, 0) u60, coalesce(l.units, 0) u180
      from inventory.items i
      left join sold_rate r on r.item_id = i.id
      left join sold_long l on l.item_id = i.id
     where i.tenant_id = p_tenant
  ), rated as (
    select b.*, k.*,
           case when b.age >= k.min_age then b.u60 / least(k.rate_days, b.age) end rate
      from base b cross join k
  ), cls as (
    select r.*,
           case when r.rate > 0 and r.qty > 0 then r.qty / r.rate end cover,
           greatest(r.qty, 0) * r.cost val,
           greatest(r.qty - r.rate * r.target, 0) * r.cost surplus
      from rated r
  ), picked as (
    select c.*,
           case
             when c.rate > 0 and c.qty <= 0 then 'out'
             when c.cover is not null and c.cover <= c.soon then 'soon'
             when c.cover is not null and c.cover >= c.excess and c.surplus >= c.min_value then 'excess'
             when c.rate is not null and c.u180 = 0 and c.qty > 0 and c.val >= c.min_value and c.age >= c.dead_days then 'dead'
           end kd
      from cls c
  )
  select p.kd, p.id, p.sku, p.name, p.unit, p.qty, round(p.rate, 3),
         case when p.cover is not null then round(p.cover, 1) end,
         round(p.val, 2),
         round(case p.kd when 'excess' then p.surplus when 'dead' then p.val else 0 end, 2),
         case when p.kd in ('out', 'soon') then greatest(ceil(p.rate * p.order_for - greatest(p.qty, 0)), 1) end
    from picked p where p.kd is not null
$$;

-- The whole answer for one company. No role check: callers are stock_cover_days (checks) and the daily job.
create or replace function analytics.scd_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_run jsonb; v_exc jsonb; v_dead jsonb; v_c jsonb; v_sentence text;
begin
  with r as materialized (select * from analytics.scd_items(p_tenant, p_today)),
  j as (select kind, jsonb_build_object('item_id', item_id, 'sku', sku, 'name', name, 'unit', unit, 'on_hand', on_hand,
          'daily_rate', daily_rate, 'cover_days', cover_days, 'stock_value', stock_value, 'surplus_value', surplus_value,
          'order_qty', order_qty, 'kind', kind) o,
          row_number() over (partition by case when kind in ('out', 'soon') then 'run' else kind end
            order by case kind when 'out' then 0 when 'soon' then 1 else 2 end, cover_days nulls first, surplus_value desc, name) rn
        from r)
  select
    (select coalesce(jsonb_agg(o order by rn), '[]') from j where kind in ('out', 'soon') and rn <= 25),
    (select coalesce(jsonb_agg(o order by rn), '[]') from j where kind = 'excess' and rn <= 25),
    (select coalesce(jsonb_agg(o order by rn), '[]') from j where kind = 'dead' and rn <= 15),
    jsonb_build_object(
      'out', (select count(*) from r where kind = 'out'),
      'soon', (select count(*) from r where kind = 'soon'),
      'excess', (select count(*) from r where kind = 'excess'),
      'dead', (select count(*) from r where kind = 'dead'),
      'excess_value', (select coalesce(round(sum(surplus_value), 2), 0) from r where kind = 'excess'),
      'dead_value', (select coalesce(round(sum(surplus_value), 2), 0) from r where kind = 'dead'))
  into v_run, v_exc, v_dead, v_c;

  v_sentence := case
    when (v_c->>'out')::int + (v_c->>'soon')::int = 0 and (v_c->>'excess')::int + (v_c->>'dead')::int = 0
      then 'No item is about to run out and none has far too much stock.'
    else concat_ws(' ',
      case when (v_c->>'out')::int + (v_c->>'soon')::int > 0 then format('%s item%s out or running out within 14 days.',
        (v_c->>'out')::int + (v_c->>'soon')::int, case when (v_c->>'out')::int + (v_c->>'soon')::int = 1 then ' is' else 's are' end) end,
      case when (v_c->>'excess')::int + (v_c->>'dead')::int > 0 then format('%s of cash is tied up in surplus stock (6 months or more of cover, or no sale in 6 months).',
        v_cur || ' ' || to_char((v_c->>'excess_value')::numeric + (v_c->>'dead_value')::numeric, 'FM999,999,999,990')) end)
    end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'counts', v_c, 'sentence', v_sentence,
    'running_out', v_run, 'too_much', v_exc, 'no_sales', v_dead,
    'rule', 'Days left = on hand / units sold per day over the last 60 days. Running out: 14 days or fewer. Too much: 180 days or more, valued at cost above 90 days of sales.');
end $$;

-- What the card calls
create or replace function analytics.stock_cover_days(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'inventory.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see stock cover' using errcode = '42501';
  end if;
  return analytics.scd_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week when items are about to run out or cash is sitting in surplus stock.
create or replace function analytics.scd_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; c jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from inventory.items i where i.tenant_id = m.tenant_id and i.quantity <> 0)
  loop
    begin
      g := analytics.scd_build(t.tenant_id, current_date);
      c := g->'counts';
      if (c->>'out')::int + (c->>'soon')::int > 0 or (c->>'excess_value')::numeric + (c->>'dead_value')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when (c->>'out')::int + (c->>'soon')::int > 0
                    then format('%s item%s running out of stock', (c->>'out')::int + (c->>'soon')::int,
                                case when (c->>'out')::int + (c->>'soon')::int = 1 then '' else 's' end)
                    else 'Cash is sitting in surplus stock' end,
               g->>'sentence', '/dashboard/inventory/reorder#stock-cover', 'scd:' || v_key, 'insights'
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

revoke all on function analytics.scd_sold(uuid, date, date), analytics.scd_items(uuid, date),
  analytics.scd_build(uuid, date), analytics.scd_notify_all() from public, anon, authenticated;
revoke all on function analytics.stock_cover_days(uuid) from public, anon;
grant execute on function analytics.stock_cover_days(uuid) to authenticated;

select cron.schedule('stock-cover-days-daily', '33 11 * * *', 'select analytics.scd_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'stock-cover-days-daily');
