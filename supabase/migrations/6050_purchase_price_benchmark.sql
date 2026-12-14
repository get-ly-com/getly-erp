-- 6050 Purchase price benchmark.
--
-- The same stock item (item_id) bought from two or more suppliers in the last 12 months: what each supplier charged per unit,
-- the best price, and what the whole year's volume would have cost at the best price. Prices come from the existing
-- procure._purchase_prices (5330): every placed purchase order line plus every bill line without a PO, already in base currency.
-- Nothing is re-worked here:
--   * Price creep (5330 / 5400) follows ONE supplier's price for an item over time. This compares DIFFERENT suppliers over the same year.
--   * The supplier scorecard (procure.supplier_scorecard, 1633, shown with backups in 5610) is used only to put each supplier's
--     risk colour next to its price, so a cheap but red supplier is visible. No second score is made.
-- A supplier's price for an item is its quantity-weighted average over the 12 months. The saving for an item is
--   what was spent on the item - (all quantity bought x the best supplier's average price).
-- Only items where the dearest supplier is at least p_min_pct above the best are listed. If the dearest is more than 3x the best the
-- units probably differ (a box against a single piece), so the item is shown with "check units" and left out of the total.
-- Rules only, no AI. Read only, no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- The calculation. p_risk maps vendor id to the scorecard colour (red, yellow, green); empty when not known.
create or replace function analytics.bp_build(p_tenant uuid, p_risk jsonb default '{}'::jsonb, p_min_pct numeric default 2)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := current_date - 365; v_items jsonb; v_cur text := accounting.base_currency(p_tenant); v_compared int;
begin
  if p_min_pct is null or p_min_pct not between 0 and 100 then
    raise exception 'Pick a price gap between 0%% and 100%%' using errcode = '22023';
  end if;

  with p as (
    select pp.item_id, pp.vendor_id, pp.bought_on, pp.qty, pp.unit_price, pp.doc_id
      from procure._purchase_prices(p_tenant) pp
     where pp.bought_on >= v_from and pp.bought_on <= current_date and pp.vendor_id is not null
  ), pv as (
    select item_id, vendor_id, sum(qty) qty, sum(qty * unit_price) spend, count(distinct doc_id) docs,
           max(bought_on) last_on,
           (array_agg(unit_price order by bought_on desc, doc_id))[1] last_unit
      from p group by 1, 2
  ), pvx as (
    select pv.*, round(spend / qty, 4) avg_unit, count(*) over (partition by item_id) n_vendors
      from pv where qty > 0
  ), ranked as (
    select x.*, row_number() over (partition by item_id order by avg_unit, qty desc, vendor_id) rk,
           min(avg_unit) over (partition by item_id) best_unit,
           max(avg_unit) over (partition by item_id) worst_unit,
           sum(qty) over (partition by item_id) tot_qty,
           sum(spend) over (partition by item_id) tot_spend
      from pvx x where n_vendors >= 2
  ), per_item as (
    select r.item_id, max(r.tot_qty) tot_qty, max(r.tot_spend) tot_spend, max(r.best_unit) best_unit, max(r.worst_unit) worst_unit,
           max(r.vendor_id::text) filter (where r.rk = 1) best_vendor_id,
           max(r.qty) filter (where r.rk = 1) best_qty,
           round(max(r.tot_spend) - max(r.tot_qty) * max(r.best_unit), 2) saving,
           round((max(r.worst_unit) - max(r.best_unit)) / nullif(max(r.best_unit), 0) * 100, 1) gap_pct
      from ranked r group by r.item_id
  ), flagged as (
    select pi.*, i.name item_name, i.sku
      from per_item pi left join inventory.items i on i.id = pi.item_id and i.tenant_id = p_tenant
     where pi.best_unit > 0 and pi.gap_pct >= p_min_pct and pi.saving > 0
  ), top as (
    select * from flagged order by saving desc limit 100
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_id', t.item_id, 'item', coalesce(t.item_name, 'Unnamed item'), 'sku', t.sku,
           'best_unit', t.best_unit, 'best_vendor_id', t.best_vendor_id,
           'best_vendor', (select v.name from accounting.vendors v where v.id::text = t.best_vendor_id),
           'best_qty', round(t.best_qty, 4), 'total_qty', round(t.tot_qty, 4), 'spend', round(t.tot_spend, 2),
           'gap_pct', t.gap_pct, 'saving', t.saving,
           'check_units', t.worst_unit > 3 * t.best_unit,
           'small_best', t.best_qty < 0.1 * t.tot_qty,
           'vendors', (select jsonb_agg(jsonb_build_object(
                          'vendor_id', r.vendor_id, 'name', coalesce(v.name, 'Unnamed supplier'),
                          'avg_unit', r.avg_unit, 'last_unit', r.last_unit, 'last_on', r.last_on,
                          'qty', round(r.qty, 4), 'spend', round(r.spend, 2), 'orders', r.docs,
                          'over_best_pct', round((r.avg_unit - r.best_unit) / r.best_unit * 100, 1),
                          'extra', round((r.avg_unit - r.best_unit) * r.qty, 2),
                          'is_best', r.rk = 1, 'risk', p_risk ->> (r.vendor_id::text)) order by r.rk)
                         from ranked r left join accounting.vendors v on v.id = r.vendor_id where r.item_id = t.item_id)
         ) order by t.saving desc), '[]'::jsonb)
    into v_items from top t;

  select count(distinct item_id) into v_compared from (
    select item_id from procure._purchase_prices(p_tenant) pp
     where pp.bought_on >= v_from and pp.bought_on <= current_date and pp.vendor_id is not null
     group by item_id having count(distinct pp.vendor_id) >= 2) c;

  return jsonb_build_object(
    'currency', v_cur, 'from', v_from, 'min_pct', p_min_pct, 'items', v_items,
    'summary', jsonb_build_object(
      'items_compared', v_compared,
      'items_flagged', jsonb_array_length(v_items),
      'saving', (select coalesce(sum((e->>'saving')::numeric), 0) from jsonb_array_elements(v_items) e where not (e->>'check_units')::boolean),
      'spend_flagged', (select coalesce(sum((e->>'spend')::numeric), 0) from jsonb_array_elements(v_items) e where not (e->>'check_units')::boolean),
      'check_units', (select count(*) from jsonb_array_elements(v_items) e where (e->>'check_units')::boolean),
      'suppliers', (select count(distinct y->>'vendor_id') from jsonb_array_elements(v_items) e, jsonb_array_elements(e->'vendors') y)));
end $$;

-- What the card calls
create or replace function analytics.buy_price_benchmark(p_tenant uuid, p_min_pct numeric default 2)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_risk jsonb := '{}'::jsonb;
begin
  begin
    select coalesce(jsonb_object_agg(s.vendor_id::text, s.risk_level) filter (where s.risk_level is not null), '{}'::jsonb)
      into v_risk from procure.supplier_scorecard(p_tenant) s;
  exception when others then
    v_risk := '{}'::jsonb; -- the colours are a bonus; the prices stand without them
  end;
  return analytics.bp_build(p_tenant, v_risk, p_min_pct) || jsonb_build_object('role', v_role);
end $$;

-- Weekly: tell each company's owners once a week what the price gaps add up to.
create or replace function analytics.buy_price_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_top text; v_sum jsonb;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.bill_date >= current_date - 365)
         or exists (select 1 from accounting.purchase_orders o where o.tenant_id = m.tenant_id and o.order_date >= current_date - 365))
  loop
    begin
      g := analytics.bp_build(t.tenant_id);
      v_sum := g->'summary';
      if (v_sum->>'saving')::numeric > 0 then
        select string_agg(e->>'item', ', ') into v_top from (
          select e from jsonb_array_elements(g->'items') e where not (e->>'check_units')::boolean limit 3) z;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Buying at the best supplier price would have saved ' || to_char((v_sum->>'saving')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency') || ' in a year',
               (v_sum->>'items_flagged') || ' item' || case when (v_sum->>'items_flagged') = '1' then '' else 's' end
                 || ' cost more from one of your suppliers than another. Biggest gaps: ' || v_top || '.',
               '/dashboard/inventory/price-rises#buy-price', 'buyprice:' || to_char(current_date, 'IYYY-IW'), 'insights'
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

revoke all on function analytics.bp_build(uuid, jsonb, numeric), analytics.buy_price_notify_all() from public, anon, authenticated;
revoke all on function analytics.buy_price_benchmark(uuid, numeric) from public, anon;
grant execute on function analytics.buy_price_benchmark(uuid, numeric) to authenticated;

-- Mondays 08:40 UTC
select cron.schedule('buy-price-weekly', '40 8 * * 1', 'select analytics.buy_price_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'buy-price-weekly');
