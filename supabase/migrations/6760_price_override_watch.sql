-- 6760 Price Override Watch.
--
-- Who sold below the price list, to whom, and how much money that gave away. Looks at the last 90 days of sales lines, each
-- compared with the price it should have been sold at:
--   customer group price   the customer is in a customer group (5400) that has a live price list with this item
--   list price             otherwise, inventory.items.price
-- A line counts as an override when it was sold more than 1% under that price (1% leaves room for rounding). The money given away
-- is (price it should have been - price charged) x quantity, in the company currency.
--
-- Reused, not duplicated:
--   * Discount Doctor (5710) and Pricing leakage (1110) cover the discount field. Lines with a discount on the line and orders
--     placed with a discount code are left out here: those are agreed discounts, this is a price typed over the list.
--   * Price list consistency (6180) finds items whose lists disagree with each other. This looks at the people: same price sources
--     (item list price, customer-group price lists, floor price on a list) but it checks what each user actually charged.
--   * Staff names are read the same way the Leak Detector (5332) does, from the user account.
-- Where the sale lines come from (as Discount Doctor): till/shop orders (paid, packed, shipped) and invoices (sent, part-paid, paid)
-- that no order points at. Lines without a stock item cannot be compared and are counted as "not checked". Zero-price lines are not
-- counted (free samples and bundle parts are not price overrides). Orders in another currency are left out; invoices are converted
-- at their own exchange rate.
-- Who: orders have created_by. Invoices have no creator column, so the user who first saved the invoice comes from the audit log
-- (accounting.audit_log, action insert). If neither is known the line is shown under "Not recorded".
-- Outliers (rules, no AI): a user (5+ lines) or customer (4+ lines) is an outlier when their share of lines sold below price is at
-- least twice the share of everyone else and at least 15 (user) or 25 (customer) points higher. Single lines are outliers when
-- sold 30% or more under, or below the floor price on a price list.
-- Owners, admins and accountants (analytics.ceo_role). Read only, no new tables. Daily job tells owners once a week if an outlier exists.
-- Undo: supabase/rollback/6760_price_override_watch_down.sql

-- Every comparable sales line in a date range (all of them, below price or not, so rates can be worked out)
create or replace function analytics.pow_lines(p_tenant uuid, p_from date, p_to date)
returns table (sale_key text, src text, ref text, d date, customer_id uuid, customer text, usr uuid, item_id uuid, item text,
               qty numeric, sold numeric, listed numeric, basis text, floor_price numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c),
  raw as (
    select 'o:' || o.id::text sale_key, 'order' src, '#' || o.number::text ref, o.created_at::date d, o.customer_id,
           coalesce(nullif(o.customer_name, ''), 'Walk-in') customer, o.created_by usr, l.item_id, l.name item,
           l.quantity::numeric qty, l.unit_price sold
      from commerce.order_lines l
      join commerce.orders o on o.id = l.order_id and o.tenant_id = p_tenant
      cross join cur
     where l.tenant_id = p_tenant and l.item_id is not null and l.quantity > 0 and l.unit_price > 0 and coalesce(l.discount, 0) = 0
       and o.discount_code_id is null and o.status in ('paid', 'packed', 'shipped') and coalesce(o.currency, cur.c) = cur.c
       and o.created_at::date between p_from and p_to
    union all
    select 'i:' || i.id::text, 'invoice', i.invoice_number, coalesce(i.invoice_date, i.created_at::date), i.customer_id,
           coalesce(nullif(i.customer_name, ''), 'Unnamed customer'), au.user_id,
           (x->>'item_id')::uuid, coalesce(nullif(x->>'description', ''), 'Item'),
           coalesce((x->>'quantity')::numeric, 1), (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1)
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
      left join lateral (select a.user_id from accounting.audit_log a
                          where a.tenant_id = p_tenant and a.table_name = 'invoices' and a.action = 'insert'
                            and a.row_id = i.id::text order by a.created_at limit 1) au on true
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and not exists (select 1 from commerce.orders o2 where o2.tenant_id = p_tenant and o2.invoice_id = i.id)
       and coalesce(x->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'unit_price', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
       and coalesce((x->>'quantity')::numeric, 1) > 0 and (x->>'unit_price')::numeric > 0),
  books as (
    select e.item_id, b.group_id, e.unit_price, e.floor_price
      from revenue.price_book_entries e
      join revenue.price_books b on b.id = e.price_book_id and b.tenant_id = p_tenant
      cross join cur
     where e.tenant_id = p_tenant and e.item_id is not null and b.is_active and coalesce(b.currency, cur.c) = cur.c
       and (b.valid_from is null or b.valid_from <= p_to) and (b.valid_to is null or b.valid_to >= p_from))
  select r.sale_key, r.src, r.ref, r.d, r.customer_id, r.customer, r.usr, r.item_id, r.item, r.qty, r.sold,
         coalesce(g.p, it.price), case when g.p is not null then 'group' else 'list' end,
         (select min(b.floor_price) from books b where b.item_id = r.item_id and b.floor_price > 0)
    from raw r
    join inventory.items it on it.id = r.item_id and it.tenant_id = p_tenant and it.price > 0
    left join lateral (select min(b.unit_price) p
                         from revenue.customer_group_members m join books b on b.group_id = m.group_id and b.item_id = r.item_id
                        where m.tenant_id = p_tenant and m.customer_id = r.customer_id and b.unit_price > 0) g on true
$$;

-- The whole answer for one company. No role check: callers are price_override_watch (checks) and the daily job.
create or replace function analytics.pow_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  c_tol constant numeric := 0.01;        -- under 1% below the price is rounding
  c_deep constant numeric := 0.30;       -- a line sold 30% or more under is an outlier on its own
  v_from date := p_today - 90;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_tot jsonb; v_users jsonb; v_custs jsonb; v_lines jsonb; v_items jsonb; v_unchecked int;
  v_n_out int; v_sentence text; v_given numeric; v_below int; v_all int;
begin
  create temp table if not exists _pow_ln (sale_key text, src text, ref text, d date, customer_id uuid, customer text, usr uuid,
    item_id uuid, item text, qty numeric, sold numeric, listed numeric, basis text, floor_price numeric, below boolean,
    given numeric, gap numeric, under_floor boolean) on commit drop;
  truncate _pow_ln;
  insert into _pow_ln
    select l.*, l.sold < l.listed * (1 - c_tol), greatest(l.listed - l.sold, 0) * l.qty * case when l.sold < l.listed * (1 - c_tol) then 1 else 0 end,
           (l.listed - l.sold) / l.listed, l.floor_price is not null and l.sold < l.floor_price
      from analytics.pow_lines(p_tenant, v_from, p_today) l;

  select count(*), count(*) filter (where below), coalesce(sum(given), 0) into v_all, v_below, v_given from _pow_ln;

  -- sale lines with no stock item (or no list price) cannot be compared
  select (select count(*) from commerce.order_lines l join commerce.orders o on o.id = l.order_id and o.tenant_id = p_tenant
           where l.tenant_id = p_tenant and l.item_id is null and l.unit_price > 0 and coalesce(l.discount, 0) = 0
             and o.status in ('paid', 'packed', 'shipped') and o.created_at::date between v_from and p_today)::int into v_unchecked;

  -- per user (leave-one-out: compare with everyone else)
  create temp table if not exists _pow_u (usr uuid, lines int, below int, given numeric, avg_gap numeric, outlier boolean, others_rate numeric)
    on commit drop;
  truncate _pow_u;
  insert into _pow_u
    select u.usr, u.lines, u.below, u.given, u.avg_gap,
           u.lines >= 5 and o.rate is not null and u.below::numeric / u.lines >= 2 * o.rate and u.below::numeric / u.lines - o.rate >= 0.15,
           o.rate
      from (select usr, count(*)::int lines, count(*) filter (where below)::int below, coalesce(sum(given), 0) given,
                   avg(gap) filter (where below) avg_gap from _pow_ln group by usr) u
      cross join lateral (select case when v_all - u.lines > 0 then (v_below - u.below)::numeric / (v_all - u.lines) end rate) o;

  select coalesce(jsonb_agg(j order by (j->>'given')::numeric desc), '[]'::jsonb), count(*) filter (where (j->>'outlier')::boolean)
    into v_users, v_n_out
    from (select jsonb_build_object('user_id', u.usr,
            'name', case when u.usr is null then 'Not recorded' else coalesce(nullif(btrim(au.raw_user_meta_data->>'full_name'), ''), au.email, 'Unknown') end,
            'lines', u.lines, 'below', u.below, 'below_pct', round(100.0 * u.below / u.lines, 1), 'given', round(u.given, 2),
            'avg_gap_pct', round(100 * coalesce(u.avg_gap, 0), 1), 'others_below_pct', round(100 * u.others_rate, 1), 'outlier', u.outlier) j
            from _pow_u u left join auth.users au on au.id = u.usr
           where u.below > 0 order by u.given desc limit 20) t;

  -- per customer
  select coalesce(jsonb_agg(j order by (j->>'given')::numeric desc), '[]'::jsonb) into v_custs
    from (select jsonb_build_object('customer_id', c.customer_id, 'name', c.customer, 'lines', c.lines, 'below', c.below,
            'below_pct', round(100.0 * c.below / c.lines, 1), 'given', round(c.given, 2), 'avg_gap_pct', round(100 * coalesce(c.avg_gap, 0), 1),
            'outlier', c.lines >= 4 and o.rate is not null and c.below::numeric / c.lines >= 2 * o.rate and c.below::numeric / c.lines - o.rate >= 0.25) j
            from (select max(customer_id::text)::uuid customer_id, customer, count(*)::int lines, count(*) filter (where below)::int below,
                         coalesce(sum(given), 0) given, avg(gap) filter (where below) avg_gap
                    from _pow_ln group by customer) c
            cross join lateral (select case when v_all - c.lines > 0 then (v_below - c.below)::numeric / (v_all - c.lines) end rate) o
           where c.below > 0 order by c.given desc limit 20) t;

  -- the biggest single lines
  select coalesce(jsonb_agg(j order by (j->>'given')::numeric desc), '[]'::jsonb) into v_lines
    from (select jsonb_build_object('source', l.src, 'ref', l.ref, 'date', l.d, 'customer', l.customer,
            'user', case when l.usr is null then 'Not recorded' else coalesce(nullif(btrim(au.raw_user_meta_data->>'full_name'), ''), au.email, 'Unknown') end,
            'item', l.item, 'qty', l.qty, 'list_price', round(l.listed, 2), 'basis', l.basis, 'sold_at', round(l.sold, 2),
            'gap_pct', round(100 * l.gap, 1), 'given', round(l.given, 2), 'floor_price', l.floor_price,
            'outlier', l.gap >= c_deep or l.under_floor, 'below_floor', l.under_floor) j
            from _pow_ln l left join auth.users au on au.id = l.usr
           where l.below order by l.given desc limit 15) t;

  -- items most often sold under
  select coalesce(jsonb_agg(j order by (j->>'given')::numeric desc), '[]'::jsonb) into v_items
    from (select jsonb_build_object('item_id', x.item_id, 'name', x.name, 'lines', x.lines, 'given', round(x.given, 2),
                   'avg_gap_pct', round(100 * x.avg_gap, 1)) j
            from (select l.item_id, max(l.item) name, count(*)::int lines, sum(l.given) given, avg(l.gap) avg_gap
                    from _pow_ln l where l.below group by l.item_id order by sum(l.given) desc limit 10) x) t;

  v_sentence := case
    when v_all = 0 then 'No comparable sales lines in the last 90 days.'
    when v_below = 0 then format('All %s sales lines in the last 90 days were sold at or near the price list.', v_all)
    else format('%s of %s sales lines (%s%%) in the last 90 days were sold below the price list, giving away %s.%s',
           v_below, v_all, round(100.0 * v_below / v_all)::text, to_char(v_given, 'FM999,999,999,990'),
           case when v_n_out > 0 then format(' %s user%s stand%s out from the rest.', v_n_out, case when v_n_out = 1 then '' else 's' end,
             case when v_n_out = 1 then 's' else '' end) else '' end) end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'from', v_from, 'days', 90,
    'lines_checked', v_all, 'lines_below', v_below, 'below_pct', case when v_all > 0 then round(100.0 * v_below / v_all, 1) end,
    'given', round(v_given, 2), 'not_checked', v_unchecked, 'outlier_users', v_n_out,
    'by_user', v_users, 'by_customer', v_custs, 'biggest', v_lines, 'by_item', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.price_override_watch(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.pow_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a week while some user stands out
create or replace function analytics.pow_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_names text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.created_at >= current_date - 90)
  loop
    begin
      g := analytics.pow_build(t.tenant_id, current_date);
      if (g->>'outlier_users')::int > 0 then
        select string_agg(u->>'name', ', ') into v_names from jsonb_array_elements(g->'by_user') u where (u->>'outlier')::boolean;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Sales below the price list: ' || v_names,
               g->>'sentence', '/dashboard/analytics/pricing#price-overrides', 'pow:' || v_key, 'insights'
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

revoke all on function analytics.pow_lines(uuid, date, date), analytics.pow_build(uuid, date), analytics.pow_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.price_override_watch(uuid) from public, anon;
grant execute on function analytics.price_override_watch(uuid) to authenticated;

select cron.schedule('pow-price-override-watch-daily', '18 12 * * *', 'select analytics.pow_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pow-price-override-watch-daily');
