-- 7330 Discontinued stock.
--
-- Items the business has stopped selling or buying, but that still have stock on the shelf (money tied up) or still sit on
-- purchase orders that have not arrived (money about to be spent on something being dropped).
--
-- There is no "discontinued" flag on inventory.items, and this build does not change item records. An item counts as
-- discontinued when
--   list   a manager put it on inventory.discontinued_items (the card's "Mark discontinued" box, by SKU), or
--   name   its name says so: the words discontinued, obsolete, end of line or phased out.
-- For each such item it shows
--   on hand    inventory.items.quantity, its value (items.stock_value, or quantity x avg_cost when that is 0) and the
--              locations still holding it (inventory.stock_levels)
--   on order   open purchase-order lines for the item: status draft, pending, approved or billed, quantity still outstanding
--              the same way procure.po_lines_json counts it (ordered - received + rejected), valued at the order price x
--              exchange rate in the company currency before tax. Billed orders with nothing received and a bill already
--              entered are left out, the same rule as Receiving and Open PO ageing (6770).
-- Rules only, no AI. Read access is the same as Receiving (procure.require_read). Only owners, admins and managers can add
-- to or take off the list; nothing else is written.
-- Overlap: 6940 Dead Item Clean-up (items with no movement in 12 months) and 6770 Open PO ageing (late orders) were not on the
-- base branch, so their functions are not called; the open-order rule here is copied from 6770 / procure.po_lines_json and
-- the stock value from Stock aging, so the numbers agree.
-- The daily job (15:09 UTC) tells each owner once a week when a discontinued item has stock or is still on order.

create table if not exists inventory.discontinued_items (
  item_id     uuid primary key references inventory.items(id) on delete cascade,
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  reason      text check (reason is null or length(reason) <= 300),
  marked_by   uuid references auth.users(id) on delete set null,
  marked_at   timestamptz not null default now()
);
create index if not exists ix_discontinued_items_tenant on inventory.discontinued_items (tenant_id);
alter table inventory.discontinued_items enable row level security;
revoke all on inventory.discontinued_items from public, anon, authenticated;

-- One row per discontinued item that still has stock or open order lines
create or replace function analytics.dc7330_rows(p_tenant uuid)
returns table (item_id uuid, sku text, name text, source text, reason text, on_hand numeric, stock_value numeric,
               locations jsonb, po_qty numeric, po_value numeric, po_count int, pos jsonb)
language sql stable security definer set search_path to '' as $$
  with d as (
    select i.id, i.sku, i.name, i.quantity, i.stock_value, i.avg_cost,
           case when di.item_id is not null then 'list' else 'name' end src, di.reason
      from inventory.items i
      left join inventory.discontinued_items di on di.item_id = i.id and di.tenant_id = p_tenant
     where i.tenant_id = p_tenant
       and (di.item_id is not null or i.name ~* '\m(discontinued|obsolete|end of line|phased out)\M')
  ), po as (
    select p.id, p.po_number, p.status, coalesce(nullif(p.exchange_rate, 0), 1) rate, p.line_items
      from accounting.purchase_orders p
     where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved', 'billed')
       and jsonb_typeof(p.line_items) = 'array'
       and not (p.status = 'billed'
                and not exists (select 1 from procure.receipts rc where rc.po_id = p.id)
                and exists (select 1 from accounting.bills b where b.po_id = p.id and b.status in ('open', 'partial', 'paid')))
  ), l as (
    select u.item_id, po.id po_id, po.po_number, po.status,
           greatest(coalesce(procure.safe_qty(x.l->>'quantity'), 0) - coalesce(r.q, 0) + coalesce(r.rej, 0), 0) out_qty,
           coalesce(procure.safe_qty(x.l->>'unit_price'), 0) * po.rate price
      from po
      cross join lateral jsonb_array_elements(po.line_items) with ordinality x(l, n)
      cross join lateral (select case when procure.is_uuid(x.l->>'item_id') then (x.l->>'item_id')::uuid end item_id) u
      left join lateral (
        select sum(rl.quantity) q, sum(rl.rejected) rej
          from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
         where rc.po_id = po.id and rl.po_line = x.n) r on true
     where u.item_id in (select d.id from d)
  ), lo as (
    select l.item_id, sum(l.out_qty) qty, round(sum(l.out_qty * l.price), 2) val, count(distinct l.po_id)::int n,
           jsonb_agg(distinct jsonb_build_object('po_id', l.po_id, 'po_number', l.po_number, 'status', l.status)) list
      from l where l.out_qty > 0 group by l.item_id
  ), st as (
    select sl.item_id, jsonb_agg(jsonb_build_object('location', lc.name, 'quantity', sl.quantity) order by sl.quantity desc) locs
      from inventory.stock_levels sl join inventory.locations lc on lc.id = sl.location_id
     where sl.tenant_id = p_tenant and sl.quantity > 0 and sl.item_id in (select d.id from d)
     group by sl.item_id
  )
  select d.id, d.sku, d.name, d.src, d.reason, coalesce(d.quantity, 0)::numeric,
         round(case when coalesce(d.stock_value, 0) > 0 then d.stock_value else coalesce(d.quantity, 0) * coalesce(d.avg_cost, 0) end, 2),
         coalesce(st.locs, '[]'::jsonb), coalesce(lo.qty, 0), coalesce(lo.val, 0), coalesce(lo.n, 0), coalesce(lo.list, '[]'::jsonb)
    from d
    left join lo on lo.item_id = d.id
    left join st on st.item_id = d.id
   where coalesce(d.quantity, 0) > 0 or lo.item_id is not null
$$;

-- The whole answer for one company. No role check: callers are discontinued_stock (checks) and the daily job.
create or replace function analytics.dc7330_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD'); v_items jsonb; v_sum jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(r) order by r.stock_value + r.po_value desc, r.sku), '[]'::jsonb) into v_items
    from analytics.dc7330_rows(p_tenant) r;

  select jsonb_build_object(
           'items', jsonb_array_length(v_items),
           'stock_items', count(*) filter (where (e->>'on_hand')::numeric > 0),
           'stock_value', coalesce(sum((e->>'stock_value')::numeric), 0),
           'po_items', count(*) filter (where (e->>'po_count')::int > 0),
           'po_value', coalesce(sum((e->>'po_value')::numeric), 0),
           'po_orders', (select count(distinct p->>'po_id') from jsonb_array_elements(v_items) e2, jsonb_array_elements(e2->'pos') p),
           'listed', (select count(*) from inventory.discontinued_items di where di.tenant_id = p_tenant))
    into v_sum
    from jsonb_array_elements(v_items) e;

  return jsonb_build_object('currency', v_cur, 'summary', v_sum,
                            'items', (select coalesce(jsonb_agg(e), '[]'::jsonb) from (select e from jsonb_array_elements(v_items) e limit 50) t));
end $$;

-- What the card calls
create or replace function analytics.discontinued_stock(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return analytics.dc7330_build(p_tenant);
end $$;

-- Put an item on, or take it off, the discontinued list, by SKU. Owners, admins and managers only. The item itself is not changed.
create or replace function analytics.dc7330_set(p_tenant uuid, p_sku text, p_discontinued boolean, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_role text := procure.my_role(p_tenant); v_item uuid;
begin
  perform access.check(p_tenant, true, v_role in ('owner', 'admin', 'manager'), 'Only owners, admins and managers can mark items discontinued');
  select i.id into v_item from inventory.items i where i.tenant_id = p_tenant and lower(i.sku) = lower(btrim(coalesce(p_sku, '')));
  if v_item is null then raise exception 'No item with that SKU'; end if;
  if coalesce(p_discontinued, true) then
    insert into inventory.discontinued_items (item_id, tenant_id, reason, marked_by)
    values (v_item, p_tenant, nullif(left(btrim(coalesce(p_reason, '')), 300), ''), auth.uid())
    on conflict (item_id) do update set reason = excluded.reason, marked_by = excluded.marked_by, marked_at = now();
  else
    delete from inventory.discontinued_items where item_id = v_item and tenant_id = p_tenant;
  end if;
  return jsonb_build_object('item_id', v_item, 'discontinued', coalesce(p_discontinued, true));
end $$;

-- Daily: tell each owner once a week when a discontinued item still has stock or is still on an open order.
create or replace function analytics.dc7330_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; s jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW'); v_cur text; v_body text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from inventory.discontinued_items di where di.tenant_id = m.tenant_id)
            or exists (select 1 from inventory.items i where i.tenant_id = m.tenant_id
                         and i.name ~* '\m(discontinued|obsolete|end of line|phased out)\M'))
  loop
    begin
      g := analytics.dc7330_build(t.tenant_id);
      s := g->'summary';
      v_cur := g->>'currency';
      if (s->>'items')::int > 0 then
        v_body := case when (s->>'stock_items')::int > 0
                       then format('%s %s of stock is held on %s discontinued %s.', v_cur, to_char((s->>'stock_value')::numeric, 'FM999,999,999,990'),
                                   s->>'stock_items', case when (s->>'stock_items')::int = 1 then 'item' else 'items' end)
                       else '' end
               || case when (s->>'po_items')::int > 0
                       then format(' %s %s still on %s open purchase %s (%s %s).', s->>'po_items',
                                   case when (s->>'po_items')::int = 1 then 'is' else 'are' end, s->>'po_orders',
                                   case when (s->>'po_orders')::int = 1 then 'order' else 'orders' end, v_cur,
                                   to_char((s->>'po_value')::numeric, 'FM999,999,999,990'))
                       else '' end;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s discontinued %s still in stock or on order', s->>'items', case when (s->>'items')::int = 1 then 'item' else 'items' end),
               btrim(v_body), '/dashboard/inventory/aging#discontinued-stock', 'dc7330:' || v_key, 'insights'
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

revoke all on function analytics.dc7330_rows(uuid), analytics.dc7330_build(uuid), analytics.dc7330_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.discontinued_stock(uuid), analytics.dc7330_set(uuid, text, boolean, text) from public, anon;
grant execute on function analytics.discontinued_stock(uuid), analytics.dc7330_set(uuid, text, boolean, text) to authenticated;

select cron.schedule('discontinued-stock-daily', '9 15 * * *', 'select analytics.dc7330_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'discontinued-stock-daily');
