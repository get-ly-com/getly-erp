-- 6940 Dead Item Clean-up.
--
-- "Which items are still in my catalogue but have done nothing for a year?" An item is listed when it is at least 12 months
-- old and in the last 12 months it had none of:
--   * a stock movement of any kind (inventory.movements: sales, receipts, counts, transfers, adjustments),
--   * a line on an invoice (accounting.invoices.line_items, any status but void/cancelled/draft),
--   * a line on a supplier bill (accounting.bills.line_items) or a purchase order that was not rejected or cancelled
--     (accounting.purchase_orders.line_items),
--   * a line on a shop or till order (commerce.order_lines via commerce.orders).
-- Items that are a component of a bill of materials (mfg.bom_lines) or of a bundle (commerce.bundle_components), or that a
-- subscription plan bills (billing.plans), are structural and are never listed. Each item is put in one of two groups:
--   empty     nothing on hand: the catalogue line is clutter in pickers, price lists and counts; safe to retire by hand
--   holding   still has stock on hand: the money is tied up; Stock aging (inventory.stock_aging) and Dead stock clearance
--             (6200, build/dead-stock) handle clearing that stock, so this list only counts it and points there.
-- REPORT ONLY: nothing is deactivated, archived or changed. inventory.items has no active flag; the owner decides.
-- Overlap, reused and left alone: Expiry keeper (5331) lists lots by expiry date, not idle items; Stock cover days (6610)
-- measures cover of items that sell; Dead stock clearance (6200) prices out unsold stock on hand. This one is the catalogue
-- hygiene view, mostly of items with no stock at all, which none of them show. Rules only, no AI, no new tables.
-- Owners, admins and staff with inventory read access (procure.require_read, as 6200).

create or replace function inventory.di6940_cfg()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object('idle_days', 365, 'max_items', 200, 'min_tell_items', 5)
$$;

-- One row per idle item. No role check: callers are di6940_dead_items (checks) and the daily job.
create or replace function inventory.di6940_items(p_tenant uuid, p_today date default current_date)
returns table (item_id uuid, sku text, name text, unit text, quantity int, stock_value numeric, created_on date,
               last_activity date, last_kind text, grp text, on_price_book boolean)
language sql stable security definer set search_path to '' as $$
  with c as (select p_today - (inventory.di6940_cfg()->>'idle_days')::int cutoff),
  cand as (
    select i.* from inventory.items i, c
     where i.tenant_id = p_tenant and i.created_at::date <= c.cutoff
       and not exists (select 1 from mfg.bom_lines b where b.tenant_id = p_tenant and b.item_id = i.id)
       and not exists (select 1 from commerce.bundle_components b where b.tenant_id = p_tenant and b.item_id = i.id)
       and not exists (select 1 from billing.plans pl where pl.tenant_id = p_tenant and pl.item_id = i.id and pl.is_active)),
  act as (
    select m.item_id, m.created_at::date d, 'stock movement' k
      from inventory.movements m where m.tenant_id = p_tenant and m.item_id in (select id from cand)
    union all
    select (l->>'item_id')::uuid, coalesce(v.invoice_date, v.created_at::date), 'invoice'
      from accounting.invoices v, jsonb_array_elements(case when jsonb_typeof(v.line_items) = 'array' then v.line_items else '[]' end) l
     where v.tenant_id = p_tenant and v.status not in ('void', 'cancelled', 'draft')
       and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    union all
    select (l->>'item_id')::uuid, coalesce(b.bill_date, b.created_at::date), 'supplier bill'
      from accounting.bills b, jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]' end) l
     where b.tenant_id = p_tenant and b.status not in ('void', 'cancelled', 'draft')
       and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    union all
    select (l->>'item_id')::uuid, coalesce(p.order_date, p.created_at::date), 'purchase order'
      from accounting.purchase_orders p, jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]' end) l
     where p.tenant_id = p_tenant and p.status not in ('rejected', 'cancelled')
       and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    union all
    select ol.item_id, o.created_at::date, 'shop order'
      from commerce.order_lines ol join commerce.orders o on o.id = ol.order_id
     where ol.tenant_id = p_tenant and o.tenant_id = p_tenant and ol.item_id is not null),
  lastact as (
    select distinct on (a.item_id) a.item_id, a.d, a.k from act a
     where a.item_id in (select id from cand) and a.d <= p_today
     order by a.item_id, a.d desc)
  select ca.id, ca.sku, ca.name, ca.unit, coalesce(ca.quantity, 0),
         round(greatest(coalesce(ca.quantity, 0), 0) * coalesce(ca.avg_cost, 0), 2),
         ca.created_at::date, la.d, la.k,
         case when coalesce(ca.quantity, 0) > 0 then 'holding' else 'empty' end,
         exists (select 1 from revenue.price_book_entries e join revenue.price_books pb on pb.id = e.price_book_id
                  where e.item_id = ca.id and pb.tenant_id = p_tenant and pb.is_active)
    from cand ca left join lastact la on la.item_id = ca.id, c
   where la.d is null or la.d < c.cutoff
$$;

-- The whole answer for one company. No role check: callers are di6940_dead_items (checks) and the daily job.
create or replace function inventory.di6940_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cfg jsonb := inventory.di6940_cfg(); v_total int; v_empty int; v_hold int; v_never int; v_value numeric; v_pb int;
  v_items jsonb; v_cur text; v_all int;
begin
  select count(*), count(*) filter (where grp = 'empty'), count(*) filter (where grp = 'holding'),
         count(*) filter (where last_activity is null), coalesce(sum(stock_value), 0), count(*) filter (where on_price_book)
    into v_total, v_empty, v_hold, v_never, v_value, v_pb
    from inventory.di6940_items(p_tenant, p_today);
  select count(*) into v_all from inventory.items where tenant_id = p_tenant;
  select coalesce(jsonb_agg(to_jsonb(t) order by t.grp desc, t.last_activity nulls first, t.name), '[]') into v_items
    from (select * from inventory.di6940_items(p_tenant, p_today)
           order by grp desc, last_activity nulls first, name limit (v_cfg->>'max_items')::int) t;
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'idle_days', (v_cfg->>'idle_days')::int, 'catalogue', v_all,
    'count', v_total, 'empty', v_empty, 'holding', v_hold, 'never_used', v_never, 'holding_value', round(v_value, 2),
    'on_price_book', v_pb, 'items', v_items,
    'sentence', case when v_total = 0 then 'Every item in the catalogue has been bought, sold or moved in the last 12 months.'
      else format('%s of %s item%s had no sale, purchase or stock movement in 12 months: %s with nothing on hand%s.',
        v_total, v_all, case when v_all = 1 then '' else 's' end, v_empty,
        case when v_hold > 0 then format(' and %s still holding stock worth %s at cost', v_hold, to_char(v_value, 'FM999,999,999,990')) else '' end) end);
end $$;

-- What the card calls
create or replace function inventory.di6940_dead_items(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return inventory.di6940_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a month when enough items have gone idle to be worth a tidy-up. Report only.
create or replace function inventory.di6940_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
  v_min int := (inventory.di6940_cfg()->>'min_tell_items')::int;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role in ('owner', 'admin')
       and exists (select 1 from inventory.items i where i.tenant_id = m.tenant_id and i.created_at < current_date - 365)
  loop
    begin
      g := inventory.di6940_build(t.tenant_id, current_date);
      if (g->>'count')::int >= v_min then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (g->>'count') || ' items have done nothing for a year', g->>'sentence',
               '/dashboard/inventory/aging#dead-items', 'dead-items:' || v_key, 'insights'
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

revoke all on function inventory.di6940_cfg(), inventory.di6940_items(uuid, date), inventory.di6940_build(uuid, date),
  inventory.di6940_notify_all() from public, anon, authenticated;
revoke all on function inventory.di6940_dead_items(uuid) from public, anon;
grant execute on function inventory.di6940_dead_items(uuid) to authenticated;

select cron.schedule('dead-item-cleanup-daily', '12 13 * * *', 'select inventory.di6940_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'dead-item-cleanup-daily');
