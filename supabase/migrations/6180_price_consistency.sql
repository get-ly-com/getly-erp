-- 6180 Price list consistency.
--
-- The same item can carry several prices at once: the item list price, price lists (revenue.price_books), customer-group
-- lists (5400), the online shop price, and the prices it was actually sold at on POS, online and marketplace channels.
-- Each is set in a different place, so they drift apart. This finds items whose prices differ by more than a named
-- tolerance (default 5%, owners and admins can change it) where no rule explains the difference, and sales made at a
-- price that is on no list at all.
--
-- A difference is EXPLAINED (and left alone, but shown) when:
--   customer group list   a price list tied to a customer group (5400) that is not above the item list price
--   dated list            a price list with its own start or end date that is running today
--   shop sale             the shop product has a sale running, or the shop shows a was-price above its price
--   marketplace           a marketplace channel sells above list by no more than its commission plus the tolerance
-- Other-currency lists, lists that are switched off or outside their dates are not compared (they are not in force today).
-- Not counted as differences at all: order lines with a discount on the line, or orders placed with a discount code
-- (discount doctor 5710 and pricing leakage 1110 already cover those).
--
-- Where the data comes from (nothing is copied): inventory.items.price, revenue.price_books/price_book_entries,
-- commerce.shop_products + commerce.products (sale fields), commerce.order_lines + orders (POS, online) + channel_orders and
-- sales_channels (marketplaces, commission), accounting.invoices lines, analytics.price_changes (the 5203/5450 log: a price
-- the item had in the last 120 days still counts as "on a list" for the off-list check).
-- There is no per-location price table in the ERP (inventory.locations holds stock only), so locations are not compared.
--
-- Rules only, no AI. Read for owner, admin, accountant (analytics.ceo_role); tolerance and "this is on purpose" are owner/admin.
-- Weekly job tells owners once a week. Undo: supabase/rollback/6180_price_consistency_down.sql

create table if not exists analytics.price_consistency_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  tolerance_pct numeric not null default 5 check (tolerance_pct between 0 and 50),
  set_by uuid, set_at timestamptz not null default now()
);
create table if not exists analytics.price_consistency_ack (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_id uuid not null references inventory.items(id) on delete cascade,
  acked_by uuid, acked_at timestamptz not null default now(),
  primary key (tenant_id, item_id)
);
alter table analytics.price_consistency_settings enable row level security;
alter table analytics.price_consistency_ack enable row level security;
revoke all on analytics.price_consistency_settings, analytics.price_consistency_ack from public, anon, authenticated;

-- Every declared price for an item. live = in force today (used for the difference check); not live ones still count as
-- "a price that was on a list" for the off-list check.
create or replace function analytics.pc_lists(p_tenant uuid, p_today date)
returns table (item_id uuid, kind text, label text, price numeric, explained text, live boolean)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c)
  select it.id, 'item', 'Item list price', it.price, null::text, true
    from inventory.items it where it.tenant_id = p_tenant and it.price > 0
  union all
  select e.item_id, case when b.group_id is not null then 'group' else 'book' end, b.name, e.unit_price,
         case when b.group_id is not null then 'Customer group price list'
              when b.valid_from is not null or b.valid_to is not null then 'Dated price list' end,
         b.is_active and (b.valid_from is null or b.valid_from <= p_today) and (b.valid_to is null or b.valid_to >= p_today)
    from revenue.price_book_entries e
    join revenue.price_books b on b.id = e.price_book_id and b.tenant_id = p_tenant
    cross join cur
   where e.tenant_id = p_tenant and e.item_id is not null and e.unit_price > 0 and coalesce(b.currency, cur.c) = cur.c
  union all
  select sp.stock_item_id, 'shop', 'Online shop', sp.price,
         case when pr.sale_kind is not null and coalesce(pr.sale_value, 0) > 0
                   and (pr.sale_starts_at is null or pr.sale_starts_at < p_today + 1) and (pr.sale_ends_at is null or pr.sale_ends_at >= p_today)
                then 'Shop sale running'
              when sp.compare_price is not null and sp.compare_price > sp.price then 'Shown as a sale' end,
         true
    from commerce.shop_products sp
    left join commerce.products pr on pr.item_id = sp.stock_item_id and pr.tenant_id = p_tenant
    cross join cur
   where sp.tenant_id = p_tenant and sp.stock_item_id is not null and sp.price > 0 and coalesce(sp.currency, cur.c) = cur.c
  union all
  select distinct c.item_id, 'history', 'Earlier list price', c.old_price, null::text, false
    from analytics.price_changes c
   where c.tenant_id = p_tenant and c.old_price > 0 and c.changed_at >= p_today - 120
$$;

-- What each channel actually sold an item for, last 90 days (3+ lines needed so a one-off does not make a "channel price").
-- Left out: lines with a discount, orders with a discount code, cancelled/new/refunded orders, other-currency orders.
create or replace function analytics.pc_sold(p_tenant uuid, p_today date)
returns table (item_id uuid, label text, commission_pct numeric, qty numeric, lines int, avg_price numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c)
  select l.item_id,
         coalesce(ch.name, case o.channel when 'pos' then 'POS' when 'online' then 'Online shop' else initcap(o.channel) end),
         coalesce(ch.commission_pct, 0), sum(l.quantity), count(*)::int,
         sum(l.quantity * l.unit_price) / nullif(sum(l.quantity), 0)
    from commerce.order_lines l
    join commerce.orders o on o.id = l.order_id and o.tenant_id = p_tenant
    cross join cur
    left join lateral (select sc.name, sc.commission_pct from commerce.channel_orders co
                         join commerce.sales_channels sc on sc.id = co.channel_id and sc.tenant_id = p_tenant
                        where co.order_id = o.id and co.tenant_id = p_tenant limit 1) ch on true
   where l.tenant_id = p_tenant and l.item_id is not null and l.quantity > 0 and l.unit_price > 0 and coalesce(l.discount, 0) = 0
     and o.discount_code_id is null and o.status in ('paid', 'packed', 'shipped') and coalesce(o.currency, cur.c) = cur.c
     and o.created_at >= p_today - 90 and o.created_at < p_today + 1
   group by 1, 2, 3
$$;

-- Every sale line with a stock item, last 90 days, company currency (orders, and invoices not made from an order)
create or replace function analytics.pc_lines(p_tenant uuid, p_today date)
returns table (item_id uuid, src text, ref text, day date, customer text, qty numeric, unit numeric, commission_pct numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c)
  select l.item_id, 'order', '#' || o.number, o.created_at::date, coalesce(nullif(o.customer_name, ''), 'Walk-in'),
         l.quantity, l.unit_price, coalesce(ch.commission_pct, 0)
    from commerce.order_lines l
    join commerce.orders o on o.id = l.order_id and o.tenant_id = p_tenant
    cross join cur
    left join lateral (select sc.commission_pct from commerce.channel_orders co
                         join commerce.sales_channels sc on sc.id = co.channel_id and sc.tenant_id = p_tenant
                        where co.order_id = o.id and co.tenant_id = p_tenant limit 1) ch on true
   where l.tenant_id = p_tenant and l.item_id is not null and l.quantity > 0 and l.unit_price > 0 and coalesce(l.discount, 0) = 0
     and o.discount_code_id is null and o.status in ('paid', 'packed', 'shipped') and coalesce(o.currency, cur.c) = cur.c
     and o.created_at >= p_today - 90 and o.created_at < p_today + 1
  union all
  select (x->>'item_id')::uuid, 'invoice', i.invoice_number, coalesce(i.invoice_date, i.created_at::date), coalesce(i.customer_name, 'Unnamed customer'),
         coalesce((x->>'quantity')::numeric, 1), (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1), 0::numeric
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and coalesce(i.invoice_date, i.created_at::date) between p_today - 90 and p_today
     and not exists (select 1 from commerce.orders o2 where o2.tenant_id = p_tenant and o2.invoice_id = i.id)
     and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
     and coalesce((x->>'quantity')::numeric, 1) > 0 and (x->>'unit_price')::numeric > 0
$$;

-- The whole answer for one company. No role check: callers are price_consistency (checks) and the weekly job.
create or replace function analytics.pc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_tol numeric; v_cur text; v_diffs jsonb; v_off jsonb; v_n_diff int; v_n_off int; v_money_diff numeric; v_money_off numeric;
  v_checked int; v_explained jsonb; v_acked int;
begin
  select coalesce((select s.tolerance_pct from analytics.price_consistency_settings s where s.tenant_id = p_tenant), 5) into v_tol;
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  create temp table if not exists _pc_pts (item_id uuid, kind text, label text, price numeric, qty numeric, lines int, explained text) on commit drop;
  create temp table if not exists _pc_flag (item_id uuid, lo numeric, hi numeric, spread_pct numeric, amt numeric) on commit drop;
  truncate _pc_pts; truncate _pc_flag;

  -- points in force today: declared prices + what channels sold at, each with the rule that explains it (if any)
  with lists as (select * from analytics.pc_lists(p_tenant, p_today) where live and kind <> 'history'),
  master as (select l.item_id, l.price from lists l where l.kind = 'item')
  insert into _pc_pts
    select l.item_id, l.kind, l.label, l.price, null, null,
           case when l.kind = 'group' then case when m.price is null or l.price <= m.price * (1 + v_tol / 100) then l.explained end
                else l.explained end
      from lists l left join master m on m.item_id = l.item_id
    union all
    select s.item_id, 'sold', s.label, round(s.avg_price, 2), s.qty, s.lines,
           case when s.commission_pct > 0 and m.price is not null and s.avg_price >= m.price
                     and s.avg_price <= m.price * (1 + (s.commission_pct + v_tol) / 100)
                then 'Marketplace price includes the ' || round(s.commission_pct, 2)::float8::text || '% commission' end
      from analytics.pc_sold(p_tenant, p_today) s left join master m on m.item_id = s.item_id
     where s.lines >= 3;

  select count(distinct item_id) into v_checked from _pc_pts;
  select count(*) into v_acked from analytics.price_consistency_ack where tenant_id = p_tenant;
  select coalesce(jsonb_object_agg(e.explained, e.n), '{}'::jsonb) into v_explained
    from (select explained, count(*) n from _pc_pts where explained is not null group by 1) e;

  -- items whose unexplained prices (the item list price plus every unexplained other price) are further apart than the tolerance
  insert into _pc_flag
    select c.item_id, c.lo, c.hi, round((c.hi / c.lo - 1) * 100, 1),
           (select sum(p.qty * (m.price - p.price)) from _pc_pts p join _pc_pts m on m.item_id = p.item_id and m.kind = 'item'
             where p.item_id = c.item_id and p.kind = 'sold' and p.explained is null and p.price < m.price * (1 - v_tol / 100))
      from (select item_id, min(price) lo, max(price) hi, count(*) filter (where kind <> 'item') n_other
              from _pc_pts where explained is null group by item_id) c
     where c.n_other > 0 and c.hi > c.lo * (1 + v_tol / 100)
       and not exists (select 1 from analytics.price_consistency_ack a where a.tenant_id = p_tenant and a.item_id = c.item_id);

  select count(*), coalesce(sum(amt), 0) into v_n_diff, v_money_diff from _pc_flag;

  select coalesce(jsonb_agg(r.j order by r.amt desc nulls last, r.spread_pct desc), '[]'::jsonb) into v_diffs
    from (select f.amt, f.spread_pct, jsonb_build_object(
             'item_id', f.item_id, 'name', it.name, 'sku', it.sku, 'low', f.lo, 'high', f.hi, 'spread_pct', f.spread_pct,
             'money_below_list', round(f.amt, 2),
             'why', 'Unexplained: ' || (select string_agg(p.label || ' ' || to_char(p.price, 'FM999,999,990.00'), ', ' order by p.price)
                                          from _pc_pts p where p.item_id = f.item_id and p.explained is null),
             'points', (select jsonb_agg(jsonb_build_object('kind', p.kind, 'label', p.label, 'price', p.price, 'qty', p.qty,
                          'lines', p.lines, 'explained', p.explained) order by p.price)
                          from _pc_pts p where p.item_id = f.item_id)) j
            from _pc_flag f join inventory.items it on it.id = f.item_id
           order by f.amt desc nulls last, f.spread_pct desc limit 30) r;

  -- sales at a price that is on no list (any list that is or was in force, any customer group, the shop, or the last 120 days of price changes)
  create temp table if not exists _pc_off (item_id uuid, price numeric, lines int, qty numeric, customers int, last_on date, ref text,
                                           nearest numeric, money numeric) on commit drop;
  truncate _pc_off;
  with lists as (select * from analytics.pc_lists(p_tenant, p_today)),
  master as (select l.item_id, l.price from lists l where l.kind = 'item'),
  ln as (
    select n.* from analytics.pc_lines(p_tenant, p_today) n
     where exists (select 1 from lists l where l.item_id = n.item_id)
       and not exists (select 1 from lists l where l.item_id = n.item_id and abs(n.unit - l.price) <= l.price * v_tol / 100)
       and not exists (select 1 from master m where m.item_id = n.item_id and n.commission_pct > 0 and n.unit >= m.price
                          and n.unit <= m.price * (1 + (n.commission_pct + v_tol) / 100))
       and not exists (select 1 from analytics.price_consistency_ack a where a.tenant_id = p_tenant and a.item_id = n.item_id)),
  near as (
    select ln.*, (select l.price from lists l where l.item_id = ln.item_id order by abs(ln.unit - l.price), l.price limit 1) nearest from ln)
  insert into _pc_off
    select item_id, round(unit, 2), count(*)::int, sum(qty), count(distinct customer)::int, max(day), (array_agg(ref order by day desc))[1],
           max(nearest), sum(qty * greatest(nearest - unit, 0))
      from near group by item_id, round(unit, 2);

  select count(*), coalesce(sum(money), 0) into v_n_off, v_money_off from _pc_off;

  select coalesce(jsonb_agg(r.j order by r.money desc, r.lines desc), '[]'::jsonb) into v_off
    from (select o.money, o.lines, jsonb_build_object(
             'item_id', o.item_id, 'name', it.name, 'sku', it.sku, 'price', o.price, 'nearest_list', o.nearest,
             'gap_pct', round((o.price / o.nearest - 1) * 100, 1), 'direction', case when o.price < o.nearest then 'below' else 'above' end,
             'lines', o.lines, 'qty', o.qty, 'customers', o.customers, 'last_on', o.last_on, 'example', o.ref,
             'money_below_list', round(o.money, 2)) j
            from _pc_off o join inventory.items it on it.id = o.item_id
           order by o.money desc, o.lines desc limit 30) r;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'tolerance_pct', v_tol, 'items_checked', v_checked, 'acked', v_acked,
    'differences', v_diffs, 'differences_total', v_n_diff, 'differences_money', round(v_money_diff, 2),
    'off_list', v_off, 'off_list_total', v_n_off, 'off_list_money', round(v_money_off, 2),
    'explained', v_explained,
    'sentence', case
      when v_n_diff = 0 and v_n_off = 0 then format('Prices agree within %s%% wherever no rule explains a difference.', v_tol)
      else format('%s item%s priced differently with no rule behind it, and %s sale price%s that %s on no list (tolerance %s%%).',
             v_n_diff, case when v_n_diff = 1 then '' else 's' end, v_n_off, case when v_n_off = 1 then '' else 's' end,
             case when v_n_off = 1 then 'is' else 'are' end, v_tol) end);
end $$;

-- What the card calls
create or replace function analytics.price_consistency(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := analytics.ceo_role(p_tenant);
begin
  return analytics.pc_build(p_tenant, current_date) || jsonb_build_object('can_edit', r in ('owner', 'admin'));
end $$;

-- Owner or admin: the percentage under which a difference is ignored
create or replace function analytics.price_consistency_set(p_tenant uuid, p_pct numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can change the price tolerance' using errcode = '42501';
  end if;
  if p_pct is null or p_pct < 0 or p_pct > 50 then raise exception 'The tolerance needs to be between 0 and 50 percent' using errcode = '22023'; end if;
  insert into analytics.price_consistency_settings (tenant_id, tolerance_pct, set_by, set_at)
  values (p_tenant, round(p_pct, 1), (select auth.uid()), now())
  on conflict (tenant_id) do update set tolerance_pct = excluded.tolerance_pct, set_by = excluded.set_by, set_at = now();
  return jsonb_build_object('tolerance_pct', round(p_pct, 1));
end $$;

-- Owner or admin: "this item's prices differ on purpose" (hides it from both lists) or take that back
create or replace function analytics.price_consistency_ack(p_tenant uuid, p_item uuid, p_on boolean default true)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can mark price differences as on purpose' using errcode = '42501';
  end if;
  if not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then
    raise exception 'Item not found' using errcode = 'P0002';
  end if;
  if coalesce(p_on, true) then
    insert into analytics.price_consistency_ack (tenant_id, item_id, acked_by) values (p_tenant, p_item, (select auth.uid()))
    on conflict (tenant_id, item_id) do nothing;
  else
    delete from analytics.price_consistency_ack where tenant_id = p_tenant and item_id = p_item;
  end if;
  return jsonb_build_object('item_id', p_item, 'on_purpose', coalesce(p_on, true));
end $$;

-- Weekly (Monday): tell the owners once a week when something is out of line
create or replace function analytics.price_consistency_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from inventory.items it where it.tenant_id = m.tenant_id and it.price > 0)
  loop
    begin
      g := analytics.pc_build(t.tenant_id, current_date);
      if (g->>'differences_total')::int > 0 or (g->>'off_list_total')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Prices that do not agree', g->>'sentence',
               '/dashboard/analytics/pricing#price-consistency', 'price-consistency:' || v_key, 'insights'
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

revoke all on function analytics.pc_lists(uuid, date), analytics.pc_sold(uuid, date), analytics.pc_lines(uuid, date),
  analytics.pc_build(uuid, date), analytics.price_consistency_notify_all() from public, anon, authenticated;
revoke all on function analytics.price_consistency(uuid), analytics.price_consistency_set(uuid, numeric),
  analytics.price_consistency_ack(uuid, uuid, boolean) from public, anon;
grant execute on function analytics.price_consistency(uuid), analytics.price_consistency_set(uuid, numeric),
  analytics.price_consistency_ack(uuid, uuid, boolean) to authenticated;

select cron.schedule('price-consistency-weekly', '16 9 * * 1', 'select analytics.price_consistency_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'price-consistency-weekly');

notify pgrst, 'reload schema';
