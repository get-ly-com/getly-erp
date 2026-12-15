-- 6130 Order Combiner.
--
-- Suppliers set a minimum order or charge for delivery under a free-delivery level, and the buying screens plan one item at a
-- time. This puts the open purchase needs of each supplier together and answers: do the draft orders and reorder suggestions
-- reach the supplier's minimum or free-delivery level, which items due soon could be pulled forward to get there, and is the
-- delivery cost saved worth the extra stock carried?
--
-- Reused, not rebuilt:
--   procure.item_plan (smart reorder engine, 5341 / 1595)  one place that decides if an item needs ordering now, its position
--                                                          (stock + on order + requested), reorder point, daily demand, EOQ, min qty, pack size
--   procure.cfg().holding_rate_pct                         the company's yearly cost of holding stock, used for "extra stock carried"
--   accounting.purchase_orders (status draft)              the draft orders, in base currency via exchange_rate (as 1669 does)
--   procure.vendor_terms (lead days, notes)                gets three small supplier settings below (no new table)
-- New supplier settings on procure.vendor_terms: min_order_value, free_delivery_over, delivery_fee (all in base currency).
--
-- Rules, no AI:
--   Needs per supplier      draft POs (each its own delivery) + items item_plan says to order now (one new order per supplier)
--   Combine saving          one order instead of several: delivery fee of the separate orders minus the fee of the combined one
--   Target                  the larger of minimum order and free-delivery level; gap = target - combined value
--   Pull forward            items not yet at their reorder point that will be within 30 days (position above reorder point,
--                           (position - reorder point) / daily demand <= 30), soonest first, one trigger order each
--                           (EOQ, else order-up-to minus reorder point; min qty and pack size kept), until the gap is closed
--   Extra stock carried     value pulled x holding rate x days earlier than needed / 365
--   Worth it                free-delivery: delivery saved is more than the carrying cost. Minimum order: shown as the cost of being able to order.
-- Read only apart from saving the supplier settings. Owners, admins and accountants (the same people as smart reorder).

alter table procure.vendor_terms
  add column if not exists min_order_value numeric(14, 2) check (min_order_value is null or min_order_value >= 0),
  add column if not exists free_delivery_over numeric(14, 2) check (free_delivery_over is null or free_delivery_over >= 0),
  add column if not exists delivery_fee numeric(14, 2) check (delivery_fee is null or delivery_fee >= 0);

create or replace function procure.oc_role(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members t where t.tenant_id = p_tenant and t.user_id = (select auth.uid())
                 and t.role in ('owner', 'admin', 'accountant')) then
    raise exception 'Only owners, admins and accountants can plan purchases' using errcode = '42501';
  end if;
end $$;

-- Items to order now, and items that will need ordering within 30 days, each with its supplier and value (base currency)
create or replace function procure.oc_items(p_tenant uuid)
returns table (item_id uuid, sku text, name text, vendor_id uuid, kind text, qty numeric, unit_cost numeric, value numeric, days_until numeric)
language sql stable security definer set search_path to '' as $$
  with p as (
    select procure.item_plan(p_tenant, i.id) j
    from inventory.items i
    where i.tenant_id = p_tenant
      and (i.vendor_id is not null or exists (select 1 from procure.item_plans ip where ip.item_id = i.id and ip.vendor_id is not null))
  ), x as (
    select (j->>'item_id')::uuid id, j->>'sku' sku, j->>'name' nm, nullif(j->>'vendor_id', '')::uuid vid, j->>'status' st,
           coalesce((j->>'unit_cost')::numeric, 0) cost, coalesce((j->>'daily_demand')::numeric, 0) daily,
           coalesce((j->>'position')::numeric, 0) pos, coalesce((j->>'reorder_point')::numeric, 0) rop,
           coalesce((j->>'order_up_to')::numeric, 0) upto, nullif(j->>'eoq', '')::numeric eoq, j->>'order_method' method,
           coalesce((j->>'suggested')::numeric, 0) sug, coalesce((j->>'min_order_qty')::numeric, 0) minq,
           greatest(coalesce((j->>'pack_size')::numeric, 1), 1) pack
    from p where j is not null and j->>'status' <> 'no_history'
  ), y as (
    select x.*, case when method = 'eoq' and eoq is not null then eoq else upto - rop end trig from x
    where vid is not null and cost > 0
  )
  select id, sku, nm, vid, 'order', sug, cost, round(sug * cost, 2), 0::numeric
    from y where st = 'order' and sug > 0
  union all
  select id, sku, nm, vid, 'soon', q.qty, cost, round(q.qty * cost, 2), round((pos - rop) / daily, 1)
    from y, lateral (select (ceil(greatest(greatest(trig, 1), minq) / pack) * pack) qty) q
   where st <> 'order' and daily > 0 and pos > rop and (pos - rop) / daily <= 30
$$;

-- The whole answer for one company. No role check: callers are order_combiner (checks) and the daily job.
create or replace function procure.oc_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_hold numeric := (procure.cfg(p_tenant)).holding_rate_pct;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb;
begin
  with it as materialized (select * from procure.oc_items(p_tenant)),
  rules as (
    select vt.vendor_id, vt.min_order_value mn, vt.free_delivery_over fr, vt.delivery_fee fee
    from procure.vendor_terms vt where vt.tenant_id = p_tenant
  ),
  dr as (
    select po.id, po.vendor_id, po.po_number, round(po.amount * coalesce(nullif(po.exchange_rate, 0), 1), 2) base
    from accounting.purchase_orders po
    where po.tenant_id = p_tenant and po.status = 'draft' and po.vendor_id is not null
  ),
  ven as (
    select v.id vid, v.name, r.mn, r.fr, r.fee,
      coalesce((select count(*) from dr where dr.vendor_id = v.id), 0) n_dr,
      coalesce((select sum(base) from dr where dr.vendor_id = v.id), 0) dr_total,
      coalesce((select count(*) from dr where dr.vendor_id = v.id and coalesce(r.fee, 0) > 0 and (r.fr is null or dr.base < r.fr)), 0) dr_paying,
      (select array_agg(dr.po_number order by dr.po_number) from dr where dr.vendor_id = v.id) po_numbers,
      coalesce((select count(*) from it where it.vendor_id = v.id and it.kind = 'order'), 0) n_pl,
      coalesce((select sum(value) from it where it.vendor_id = v.id and it.kind = 'order'), 0) pl_value
    from accounting.vendors v left join rules r on r.vendor_id = v.id
    where v.tenant_id = p_tenant
      and (exists (select 1 from dr where dr.vendor_id = v.id) or exists (select 1 from it where it.vendor_id = v.id and it.kind = 'order'))
  ),
  a as (
    select ven.*, dr_total + pl_value combined, n_dr + (pl_value > 0)::int n_orders,
      greatest(coalesce(mn, 0), coalesce(fr, 0)) target,
      coalesce(fee, 0) * (dr_paying + case when pl_value > 0 and coalesce(fee, 0) > 0 and (fr is null or pl_value < fr) then 1 else 0 end) cost_now,
      case when dr_total + pl_value > 0 and coalesce(fee, 0) > 0 and (fr is null or dr_total + pl_value < fr) then fee else 0 end cost_comb
    from ven
  ),
  b as (
    select a.*, case when n_orders > 1 then cost_now - cost_comb else 0 end combine_saving,
      case when combined > 0 and target > combined then target - combined else 0 end gap
    from a
  ),
  cand as (
    select it.*, b.gap,
      coalesce(sum(it.value) over (partition by it.vendor_id order by it.days_until, it.item_id rows between unbounded preceding and 1 preceding), 0) before_v,
      sum(it.value) over (partition by it.vendor_id) cand_total
    from it join b on b.vid = it.vendor_id
    where it.kind = 'soon' and b.gap > 0
  ),
  pulled as (
    select c.vendor_id, c.cand_total >= c.gap reach, sum(c.value) pull_value, count(*) pull_n,
      sum(round(c.value * v_hold / 100 * c.days_until / 365, 2)) carry,
      jsonb_agg(jsonb_build_object('item_id', c.item_id, 'sku', c.sku, 'name', c.name, 'qty', c.qty, 'value', c.value,
        'days_until', c.days_until, 'carry', round(c.value * v_hold / 100 * c.days_until / 365, 2)) order by c.days_until, c.item_id) pull_items,
      max(c.cand_total) cand_total
    from cand c where c.before_v < c.gap group by c.vendor_id, c.cand_total >= c.gap
  ),
  c as (
    select b.*, coalesce(p.reach, false) reach, case when coalesce(p.reach, false) then p.pull_value else 0 end pull_value,
      case when coalesce(p.reach, false) then p.pull_n else 0 end pull_n,
      case when coalesce(p.reach, false) then p.carry else 0 end carry,
      case when coalesce(p.reach, false) then p.pull_items else '[]'::jsonb end pull_items,
      coalesce(p.cand_total, 0) cand_total,
      -- delivery paid after pulling: nothing once the free-delivery level is passed
      case when coalesce(p.reach, false) and b.gap > 0 and coalesce(b.fee, 0) > 0 and (b.fr is null or b.combined + p.pull_value < b.fr) then b.fee
           when coalesce(p.reach, false) and b.gap > 0 then 0 else b.cost_comb end cost_after,
      (coalesce(b.mn, 0) > b.combined) min_bind
    from b left join pulled p on p.vendor_id = b.vid
  ),
  d as (
    select c.*, c.cost_comb - c.cost_after pull_saving,
      case
        when c.mn is null and c.fr is null and c.fee is null then 'no_rules'
        when c.gap > 0 and c.reach and c.min_bind then 'needed_for_minimum'
        when c.gap > 0 and c.reach and c.cost_comb - c.cost_after > c.carry then 'pull_forward'
        when c.gap > 0 and not c.reach and c.min_bind then 'short'
        when c.combine_saving > 0 then 'combine'
        when c.gap > 0 and c.reach then 'not_worth'
        else 'ok' end status
    from c
  ),
  e as (
    select d.*, case when d.status in ('pull_forward', 'needed_for_minimum') then d.combine_saving + d.pull_saving - d.carry
                     when d.status = 'combine' then d.combine_saving else 0 end net
    from d
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'vendor_id', e.vid, 'vendor', e.name, 'status', e.status,
      'rules', jsonb_build_object('min_order_value', e.mn, 'free_delivery_over', e.fr, 'delivery_fee', e.fee),
      'drafts', jsonb_build_object('count', e.n_dr, 'total', e.dr_total, 'numbers', coalesce(to_jsonb(e.po_numbers), '[]'::jsonb)),
      'planned', jsonb_build_object('items', e.n_pl, 'value', e.pl_value),
      'combined', e.combined, 'orders', e.n_orders, 'target', nullif(e.target, 0), 'gap', e.gap,
      'combine_saving', round(e.combine_saving, 2), 'pull_saving', case when e.status in ('pull_forward', 'needed_for_minimum') then round(e.pull_saving, 2) else 0 end,
      'carry_cost', case when e.status in ('pull_forward', 'needed_for_minimum', 'not_worth') then round(e.carry, 2) else 0 end,
      'net_saving', round(e.net, 2),
      'pull_value', case when e.status in ('pull_forward', 'needed_for_minimum', 'not_worth') then round(e.pull_value, 2) else 0 end,
      'pull_items', case when e.status in ('pull_forward', 'needed_for_minimum', 'not_worth') then e.pull_items else '[]'::jsonb end,
      'short_by', case when e.status = 'short' then round(e.gap - e.cand_total, 2) end,
      'sentence', case e.status
        when 'combine' then format('%s open orders for this supplier each pay delivery. Send them as one order and pay it once: saves %s.',
            e.n_orders, to_char(e.combine_saving, 'FM999,999,999,990.00'))
        when 'pull_forward' then format('Add %s item%s due within 30 days (%s) to reach the free-delivery level of %s. Saves %s delivery, costs about %s extra stock carried, net %s.',
            e.pull_n, case when e.pull_n = 1 then '' else 's' end, to_char(e.pull_value, 'FM999,999,999,990'), to_char(e.fr, 'FM999,999,999,990'),
            to_char(e.combine_saving + e.pull_saving, 'FM999,999,999,990.00'), to_char(e.carry, 'FM999,999,999,990.00'), to_char(e.net, 'FM999,999,999,990.00'))
        when 'needed_for_minimum' then format('The order is %s short of the supplier minimum of %s. Adding %s item%s due within 30 days (%s) lets you place it, at about %s of extra stock carried.',
            to_char(e.gap, 'FM999,999,999,990'), to_char(e.mn, 'FM999,999,999,990'), e.pull_n, case when e.pull_n = 1 then '' else 's' end,
            to_char(e.pull_value, 'FM999,999,999,990'), to_char(e.carry, 'FM999,999,999,990.00'))
        when 'short' then format('The order is %s short of the supplier minimum of %s, and nothing due within 30 days closes the gap (%s short even with all of it).',
            to_char(e.gap, 'FM999,999,999,990'), to_char(e.mn, 'FM999,999,999,990'), to_char(e.gap - e.cand_total, 'FM999,999,999,990'))
        when 'not_worth' then format('Pulling items forward to reach free delivery would cost about %s of extra stock carried, more than the %s delivery it saves. Leave it.',
            to_char(e.carry, 'FM999,999,999,990.00'), to_char(e.cost_comb, 'FM999,999,999,990.00'))
        when 'no_rules' then 'No minimum order or delivery rules set for this supplier.'
        else 'Meets this supplier''s minimum and delivery rules.' end
    ) order by (e.status = 'no_rules'), e.status = 'ok', e.net desc, e.name), '[]'::jsonb)
  into v_rows from e;

  return jsonb_build_object(
    'currency', v_cur, 'holding_rate_pct', v_hold, 'vendors', v_rows,
    'actions', (select count(*) from jsonb_array_elements(v_rows) x where x->>'status' in ('combine', 'pull_forward', 'needed_for_minimum', 'short')),
    'net_saving_total', (select coalesce(sum((x->>'net_saving')::numeric), 0) from jsonb_array_elements(v_rows) x where x->>'status' in ('combine', 'pull_forward')),
    'no_rules_count', (select count(*) from jsonb_array_elements(v_rows) x where x->>'status' = 'no_rules'));
end $$;

-- What the card calls
create or replace function procure.order_combiner(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.oc_role(p_tenant);
  return procure.oc_build(p_tenant);
end $$;

-- Save one supplier's minimum order, free-delivery level and delivery fee (all optional, base currency)
create or replace function procure.save_order_rules(p_tenant uuid, p_vendor uuid, p_min numeric, p_free numeric, p_fee numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform procure.oc_role(p_tenant);
  if not exists (select 1 from accounting.vendors v where v.id = p_vendor and v.tenant_id = p_tenant) then
    raise exception 'Supplier not found' using errcode = 'P0002';
  end if;
  if coalesce(p_min, 0) < 0 or coalesce(p_free, 0) < 0 or coalesce(p_fee, 0) < 0
     or coalesce(p_min, 0) > 1000000000 or coalesce(p_free, 0) > 1000000000 or coalesce(p_fee, 0) > 1000000000 then
    raise exception 'Amounts must be between 0 and 1,000,000,000' using errcode = '22023';
  end if;
  insert into procure.vendor_terms (vendor_id, tenant_id, min_order_value, free_delivery_over, delivery_fee)
  values (p_vendor, p_tenant, p_min, p_free, p_fee)
  on conflict (vendor_id) do update set min_order_value = excluded.min_order_value, free_delivery_over = excluded.free_delivery_over,
    delivery_fee = excluded.delivery_fee, updated_at = now()
  where procure.vendor_terms.tenant_id = p_tenant;
  return procure.oc_build(p_tenant);
end $$;

-- Daily: tell owners once a week per supplier when combining or pulling items forward saves money. Only companies that set rules.
create or replace function procure.order_combiner_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; g jsonb; v jsonb; n int := 0; k int; v_week text := to_char(current_date, 'IYYY-IW');
begin
  for t in select distinct vt.tenant_id from procure.vendor_terms vt
            where vt.min_order_value is not null or vt.free_delivery_over is not null or vt.delivery_fee is not null loop
    begin
      g := procure.oc_build(t);
      k := 0;
      for v in select x from jsonb_array_elements(g->'vendors') x
                where x->>'status' in ('combine', 'pull_forward') and (x->>'net_saving')::numeric > 0
                order by (x->>'net_saving')::numeric desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left('Combine orders with ' || (v->>'vendor'), 200), left(v->>'sentence', 2000),
               '/dashboard/inventory/smart-reorder#order-combiner', 'ordercombiner:' || (v->>'vendor_id') || ':' || v_week, 'insights'
          from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        k := k + 1;
      end loop;
      n := n + k;
    exception when others then
      raise warning 'order combiner % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function procure.oc_role(uuid), procure.oc_items(uuid), procure.oc_build(uuid),
  procure.order_combiner_notify_all() from public, anon, authenticated;
revoke all on function procure.order_combiner(uuid), procure.save_order_rules(uuid, uuid, numeric, numeric, numeric) from public, anon;
grant execute on function procure.order_combiner(uuid), procure.save_order_rules(uuid, uuid, numeric, numeric, numeric) to authenticated;

select cron.schedule('order-combiner-daily', '6 9 * * *', 'select procure.order_combiner_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'order-combiner-daily');
