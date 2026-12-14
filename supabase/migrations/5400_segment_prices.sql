-- 5400: Prices by customer group. Suggested prices (5203) give one price per item. Customers react differently,
-- so this splits the same advice by customer group: groups that kept buying after past price changes can take
-- the rise, groups whose orders fell are held at today's price.
-- Groups: the company's own customer groups (revenue.customer_groups, which already pick their own price book),
-- or two automatic splits from invoices: top customers against the rest, regulars against occasional buyers.
-- Applying writes the group's price into that group's price book (revenue.price_books / price_book_entries,
-- the existing mechanism) and logs it, so Check back (5204) can compare that group before against after.
-- Rules only, no AI. Additive (one nullable column on the 5203 log). Undo: supabase/rollback/5400_segment_prices_down.sql

alter table analytics.price_changes add column if not exists group_id uuid references revenue.customer_groups(id) on delete set null;

-- Invoice lines with the customer, last 12 months, company currency (same filters as analytics.price_lines).
create or replace function analytics.price_lines_c(p_tenant uuid)
returns table (item_id uuid, customer_id uuid, day date, qty numeric, unit numeric)
language sql stable security definer set search_path to '' as $$
  select (x->>'item_id')::uuid, i.customer_id, coalesce(i.invoice_date, i.created_at::date),
         coalesce((x->>'quantity')::numeric, 1), (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1)
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
     and coalesce(i.invoice_date, i.created_at::date) between current_date - 365 and current_date
     and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
     and coalesce((x->>'quantity')::numeric, 1) > 0;
$$;

-- Which group each invoiced customer falls in, for one way of splitting.
create or replace function analytics.seg_members(p_tenant uuid, p_basis text)
returns table (customer_id uuid, seg_key text, seg_name text, group_id uuid)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.customer_id, sum(i.total_c) spend, count(distinct date_trunc('month', i.d)) months
      from (select i.customer_id, coalesce(i.invoice_date, i.created_at::date) d,
                   coalesce(i.amount, 0) * coalesce(nullif(i.exchange_rate, 0), 1) total_c
              from accounting.invoices i
             where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
               and coalesce(i.invoice_date, i.created_at::date) between current_date - 365 and current_date) i
     group by i.customer_id),
  ranked as (select inv.*, percent_rank() over (order by spend desc) pr from inv)
  select r.customer_id,
    case p_basis
      when 'groups' then coalesce(g.id::text, 'none')
      when 'size' then case when r.pr < 0.2 then 'top' else 'rest' end
      else case when r.months >= 6 then 'regular' else 'occasional' end end,
    case p_basis
      when 'groups' then coalesce(g.name, 'Customers in no group')
      when 'size' then case when r.pr < 0.2 then 'Top customers (top 20% by spend)' else 'Other customers' end
      else case when r.months >= 6 then 'Regular customers (6+ months a year)' else 'Occasional customers' end end,
    case when p_basis = 'groups' then g.id end
  from ranked r
  left join revenue.customer_group_members m on m.customer_id = r.customer_id and m.tenant_id = p_tenant
  left join revenue.customer_groups g on g.id = m.group_id and g.tenant_id = p_tenant;
$$;

create or replace function analytics.segment_price_advice(p_tenant uuid, p_basis text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  has_groups boolean; basis text; base jsonb; target numeric; segs jsonb; items jsonb; gain numeric; gain_one numeric;
begin
  perform analytics.ceo_role(p_tenant);
  has_groups := exists (select 1 from revenue.customer_group_members m join accounting.invoices i on i.customer_id = m.customer_id and i.tenant_id = p_tenant
                         where m.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365);
  basis := coalesce(p_basis, case when has_groups then 'groups' else 'frequency' end);
  if basis not in ('groups', 'size', 'frequency') then raise exception 'Split by groups, size or frequency' using errcode = '22023'; end if;
  if basis = 'groups' and not has_groups then
    raise exception 'None of your customer groups bought anything in the last 12 months; split by size or how often they buy instead' using errcode = '22023';
  end if;

  base := analytics.price_advice(p_tenant);
  target := (base->>'target_margin')::numeric;

  create temp table if not exists _sp_mem (customer_id uuid, seg_key text, seg_name text, group_id uuid) on commit drop;
  create temp table if not exists _sp_lines (item_id uuid, customer_id uuid, day date, qty numeric, unit numeric) on commit drop;
  truncate _sp_mem; truncate _sp_lines;
  insert into _sp_mem select * from analytics.seg_members(p_tenant, basis);
  insert into _sp_lines select * from analytics.price_lines_c(p_tenant);

  select coalesce(jsonb_agg(jsonb_build_object('key', s.seg_key, 'name', s.seg_name, 'group_id', s.group_id, 'customers', s.n, 'sales_year', round(s.amt, 2))
           order by s.amt desc), '[]'::jsonb)
    into segs
    from (select m.seg_key, m.seg_name, m.group_id, count(distinct m.customer_id) n, coalesce(sum(l.qty * l.unit), 0) amt
            from _sp_mem m left join _sp_lines l on l.customer_id = m.customer_id group by 1, 2, 3) s;

  with
  overall as (
    -- what the single-price advice wants for each item: cost catch-up or the target margin, uncapped
    select it.id, it.name, it.sku, it.price list, coalesce(c.cost_now, nullif(it.avg_cost, 0)) cost_now, c.cost_then,
           sp.suggested one_price,
           (select sum(l.qty * l.unit) / nullif(sum(l.qty), 0) from _sp_lines l where l.item_id = it.id and l.day < current_date - 182) p1
      from inventory.items it
      left join analytics.price_costs(p_tenant) c on c.item_id = it.id
      left join lateral (select (x->>'suggested')::numeric suggested from jsonb_array_elements(base->'items') x where (x->>'id')::uuid = it.id) sp on true
     where it.tenant_id = p_tenant and it.price > 0),
  want as (
    select o.*, greatest(
             coalesce(case when o.cost_then > 0 and o.cost_now > o.cost_then * 1.03 and o.p1 > o.cost_then
                           then o.cost_now / (1 - (o.p1 - o.cost_then) / o.p1) end, 0),
             coalesce(case when o.cost_now > 0 and (o.list - o.cost_now) / o.list < target - 0.05 then o.cost_now / (1 - target) end, 0)) want
      from overall o),
  seg as (
    select l.item_id, m.seg_key, m.seg_name, m.group_id, sum(l.qty) qty,
           sum(l.qty * l.unit) filter (where l.day < current_date - 182) / nullif(sum(l.qty) filter (where l.day < current_date - 182), 0) p1,
           sum(l.qty * l.unit) filter (where l.day >= current_date - 182) / nullif(sum(l.qty) filter (where l.day >= current_date - 182), 0) p2,
           sum(l.qty) filter (where l.day < current_date - 182) q1, sum(l.qty) filter (where l.day >= current_date - 182) q2
      from _sp_lines l join _sp_mem m on m.customer_id = l.customer_id
     group by 1, 2, 3, 4),
  el as (
    select s.*, case when s.p1 > 0 and s.p2 > 0 and abs(s.p2 / s.p1 - 1) >= 0.03 and s.q1 > 0 and s.q2 > 0
                     then round(((s.q2 / s.q1 - 1) / (s.p2 / s.p1 - 1))::numeric, 2) end elasticity
      from seg s),
  rows as (
    select w.id, w.name, w.sku, w.list, w.cost_now, w.want, w.one_price, e.seg_key, e.seg_name, e.group_id, e.qty, e.elasticity, e.p1 sp1, e.p2 sp2, e.q1, e.q2,
           case when e.elasticity is null then 'unknown' when e.elasticity > -0.5 then 'held' else 'sensitive' end response,
           round(case
             when w.want < w.list * 1.02 then w.list
             when e.elasticity is not null and e.elasticity <= -0.5 and (w.cost_now is null or w.list >= w.cost_now * 1.05) then w.list
             when e.elasticity is not null and e.elasticity > -0.5 then least(w.want, w.list * 1.15)
             else least(w.want, w.list * 1.08) end, 2) price
      from want w join el e on e.item_id = w.id
     where w.want >= w.list * 1.02),
  scored as (
    select r.*, round((r.price / r.list - 1) * 100, 1) change_pct,
           round((r.price - r.list) * r.qty * greatest(0, 1 + coalesce(least(r.elasticity, 0), 0) * (r.price / r.list - 1)), 2) gain_year,
           round(case when r.one_price is not null
                      then (r.one_price - r.list) * r.qty * greatest(0, 1 + coalesce(least(r.elasticity, 0), 0) * (r.one_price / r.list - 1)) else 0 end, 2) gain_one
      from rows r)
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'name', x.name, 'sku', x.sku, 'list', x.list, 'one_price', x.one_price, 'rows', x.rows, 'gain_year', x.gain, 'gain_one_price', x.gain_one)
      order by x.gain - x.gain_one desc, x.name), '[]'::jsonb),
    coalesce(sum(x.gain), 0), coalesce(sum(x.gain_one), 0)
    into items, gain, gain_one
    from (
      select s.id, s.name, s.sku, s.list, s.one_price, sum(s.gain_year) gain, sum(s.gain_one) gain_one,
        jsonb_agg(jsonb_build_object(
          'seg_key', s.seg_key, 'seg_name', s.seg_name, 'group_id', s.group_id, 'qty_year', s.qty, 'elasticity', s.elasticity,
          'response', s.response, 'price', s.price, 'change_pct', s.change_pct, 'gain_year', s.gain_year,
          'why', case s.response
            when 'held' then format('Their price moved %s%% between the two halves of the year and what they bought moved %s%%: they kept buying, so up to 15%% in one step.',
                               round((s.sp2 / s.sp1 - 1) * 100), round((s.q2 / s.q1 - 1) * 100))
            when 'sensitive' then case when s.price = s.list
                               then format('Their price moved %s%% and what they bought moved %s%%: they cut back, so hold their price at %s.',
                                      round((s.sp2 / s.sp1 - 1) * 100), round((s.q2 / s.q1 - 1) * 100), analytics.price_fmt(s.list, cur))
                               else format('They cut back after past rises, but %s is close to the cost of %s, so a small step only.',
                                      analytics.price_fmt(s.list, cur), analytics.price_fmt(s.cost_now, cur)) end
            else 'Their price has not moved enough before to tell how they react, so up to 8% in one step.' end)
          order by s.qty desc) rows
      from scored s
      group by s.id, s.name, s.sku, s.list, s.one_price
      having count(distinct s.price) > 1 or bool_or(s.price <> coalesce(s.one_price, s.list))) x;

  return jsonb_build_object(
    'currency', cur, 'basis', basis, 'has_groups', has_groups, 'can_apply', basis = 'groups',
    'segments', segs, 'items', items, 'gain_year', round(gain, 2), 'gain_one_price', round(gain_one, 2),
    'target_margin', target,
    'assumptions', jsonb_build_array(
      'Groups: ' || case basis when 'groups' then 'your own customer groups; customers in no group are shown together'
        when 'size' then 'the top 20% of customers by what they spent in the last 12 months, against the rest'
        else 'customers who bought in 6 or more of the last 12 months, against the rest' end || '.',
      'How each group reacts compares the earlier and later half of the year, only where the price that group paid moved 3% or more.',
      'Where the advice wants a rise: groups that kept buying take up to 15%, groups with no history up to 8%, groups that cut back are held (unless the price is within 5% of cost).',
      'One price compares the single price from Suggested prices, with each group reacting the way its own history points to.',
      'Applying a group price writes it into that group''s price book, which your quotes and orders for those customers already use.'),
    'note', 'Suggestions from your own invoices, not a guarantee. Prices only change when you apply them.');
end;
$$;

-- Put a group's price for one item into the group's price book (creating the book if there is none). Owner or admin.
create or replace function analytics.segment_price_apply(p_tenant uuid, p_group uuid, p_item uuid, p_price numeric, p_reason text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  g record; it record; book uuid; entry uuid; old numeric;
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can change prices' using errcode = '42501';
  end if;
  if p_price is null or p_price < 0 or p_price > 1e12 then raise exception 'The new price needs to be 0 or more' using errcode = '22023'; end if;
  select * into g from revenue.customer_groups where id = p_group and tenant_id = p_tenant;
  if not found then raise exception 'Customer group not found' using errcode = 'P0002'; end if;
  select id, name, price into it from inventory.items where id = p_item and tenant_id = p_tenant;
  if not found then raise exception 'Item not found' using errcode = 'P0002'; end if;

  select b.id into book from revenue.price_books b
   where b.tenant_id = p_tenant and b.group_id = p_group and b.currency = cur and b.is_active
     and (b.valid_from is null or b.valid_from <= current_date) and (b.valid_to is null or b.valid_to >= current_date)
   order by b.created_at limit 1;
  if book is null then
    insert into revenue.price_books (tenant_id, name, currency, group_id, is_default, is_active, notes)
    values (p_tenant, left(g.name || ' prices', 120), cur, p_group, false, true, 'Created from Prices by customer group')
    returning id into book;
  end if;

  select e.id, e.unit_price into entry, old from revenue.price_book_entries e where e.price_book_id = book and e.item_id = p_item and e.tenant_id = p_tenant limit 1 for update;
  if entry is null then
    old := it.price;
    insert into revenue.price_book_entries (tenant_id, price_book_id, item_id, name, unit_price)
    values (p_tenant, book, p_item, it.name, round(p_price, 2));
  else
    update revenue.price_book_entries set unit_price = round(p_price, 2),
           floor_price = case when floor_price > round(p_price, 2) then null else floor_price end
     where id = entry;
  end if;

  insert into analytics.price_changes (tenant_id, item_id, old_price, new_price, reason, changed_by, group_id)
  values (p_tenant, p_item, old, round(p_price, 2), left(nullif(btrim(coalesce(p_reason, '')), ''), 300), (select auth.uid()), p_group);
  return jsonb_build_object('price_book_id', book, 'old_price', old, 'new_price', round(p_price, 2));
end;
$$;

-- Turn an automatic split into a real customer group. Customers already in a group stay where they are.
create or replace function analytics.segment_group_create(p_tenant uuid, p_basis text, p_seg_key text, p_name text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(p_name, '')); gid uuid; added int; skipped int;
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can create customer groups here' using errcode = '42501';
  end if;
  if p_basis not in ('size', 'frequency') then raise exception 'Only an automatic split can become a group' using errcode = '22023'; end if;
  if length(v_name) < 1 or length(v_name) > 80 then raise exception 'Give the group a name of up to 80 characters' using errcode = '22023'; end if;
  if exists (select 1 from revenue.customer_groups where tenant_id = p_tenant and lower(btrim(name)) = lower(v_name)) then
    raise exception 'There is already a customer group called %', v_name using errcode = '23505';
  end if;
  insert into revenue.customer_groups (tenant_id, name) values (p_tenant, v_name) returning id into gid;
  with m as (select s.customer_id from analytics.seg_members(p_tenant, p_basis) s where s.seg_key = p_seg_key),
  ins as (
    insert into revenue.customer_group_members (customer_id, tenant_id, group_id)
    select m.customer_id, p_tenant, gid from m
     where not exists (select 1 from revenue.customer_group_members x where x.customer_id = m.customer_id)
    on conflict (customer_id) do nothing
    returning 1)
  select (select count(*) from ins), (select count(*) from m) - (select count(*) from ins) into added, skipped;
  if added = 0 then raise exception 'Every customer in this split is already in another group' using errcode = '22023'; end if;
  return jsonb_build_object('group_id', gid, 'added', added, 'skipped', skipped);
end;
$$;

-- Check back (5204) on price changes: a group's change now compares only that group's customers.
create or replace function planning.cb_prices(p_tenant uuid, p_cur text)
returns jsonb language sql stable security definer set search_path to '' as $$
  with ch as (
    select pc.id, pc.item_id, pc.group_id, pc.old_price, pc.new_price, pc.changed_at::date d,
           least(current_date - pc.changed_at::date, 90) after_days
      from analytics.price_changes pc
     where pc.tenant_id = p_tenant and pc.changed_at <= now() - interval '30 days' and pc.changed_at >= now() - interval '365 days'
       and pc.old_price > 0
     order by pc.changed_at desc limit 50),
  l as (select * from analytics.price_lines_c(p_tenant)),
  x as (
    select ch.id, ch.item_id, ch.old_price, ch.new_price, ch.d, ch.after_days, i.name, g.name gname,
           coalesce(sum(l.qty) filter (where l.day >= ch.d - ch.after_days and l.day < ch.d), 0) * 30.0 / ch.after_days q0,
           coalesce(sum(l.qty) filter (where l.day >= ch.d and l.day < ch.d + ch.after_days), 0) * 30.0 / ch.after_days q1,
           coalesce(sum(l.qty * l.unit) filter (where l.day >= ch.d - ch.after_days and l.day < ch.d), 0) * 30.0 / ch.after_days s0,
           coalesce(sum(l.qty * l.unit) filter (where l.day >= ch.d and l.day < ch.d + ch.after_days), 0) * 30.0 / ch.after_days s1
      from ch
      left join inventory.items i on i.id = ch.item_id and i.tenant_id = p_tenant
      left join revenue.customer_groups g on g.id = ch.group_id
      left join l on l.item_id = ch.item_id
        and (ch.group_id is null or exists (select 1 from revenue.customer_group_members m where m.customer_id = l.customer_id and m.group_id = ch.group_id))
     group by ch.id, ch.item_id, ch.old_price, ch.new_price, ch.d, ch.after_days, i.name, g.name)
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'item', coalesce(x.name, 'Removed item') || coalesce(' (' || x.gname || ')', ''), 'group', x.gname,
      'changed_on', x.d, 'old_price', x.old_price, 'new_price', x.new_price,
      'days_compared', x.after_days, 'qty_month_before', round(x.q0, 1), 'qty_month_after', round(x.q1, 1),
      'sales_month_before', round(x.s0, 2), 'sales_month_after', round(x.s1, 2),
      'expected_sales_month', round(x.q0 * x.new_price, 2),
      'say', case when x.q0 = 0 then format('%s to %s on %s. Nothing was sold in the %s days before, so there is nothing to compare.',
                     analytics.price_fmt(x.old_price, p_cur), analytics.price_fmt(x.new_price, p_cur), to_char(x.d, 'FMDD Mon'), x.after_days)
                  else format('%s to %s on %s. You sell %s a month (was %s), for %s a month (was %s; at the old pace the new price would bring %s).',
                     analytics.price_fmt(x.old_price, p_cur), analytics.price_fmt(x.new_price, p_cur), to_char(x.d, 'FMDD Mon'),
                     round(x.q1, 1), round(x.q0, 1), analytics.price_fmt(x.s1, p_cur), analytics.price_fmt(x.s0, p_cur),
                     analytics.price_fmt(x.q0 * x.new_price, p_cur)) end)
      order by x.d desc), '[]'::jsonb)
    from x;
$$;

revoke all on function analytics.price_lines_c(uuid) from public, anon, authenticated;
revoke all on function analytics.seg_members(uuid, text) from public, anon, authenticated;
revoke all on function planning.cb_prices(uuid, text) from public, anon, authenticated;
revoke all on function analytics.segment_price_advice(uuid, text) from public, anon;
revoke all on function analytics.segment_price_apply(uuid, uuid, uuid, numeric, text) from public, anon;
revoke all on function analytics.segment_group_create(uuid, text, text, text) from public, anon;
grant execute on function analytics.segment_price_advice(uuid, text) to authenticated;
grant execute on function analytics.segment_price_apply(uuid, uuid, uuid, numeric, text) to authenticated;
grant execute on function analytics.segment_group_create(uuid, text, text, text) to authenticated;

notify pgrst, 'reload schema';
