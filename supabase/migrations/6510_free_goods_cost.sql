-- 6510 Free goods and samples cost.
--
-- Every till or shop line that went out for nothing (a zero price, or a discount that takes the line to zero) is stock given
-- away. This puts a number on it: what it cost (average stock cost x units kept), what it would have sold for, who handed it
-- out and who received it, against the period before.
--
-- Reads commerce.order_lines (net = quantity x unit_price - discount; discount is an amount) and commerce.orders. Nothing is
-- invented and there are no new tables.
--   free line   order not cancelled, line net <= 0.005, units kept (quantity - returned) > 0
--   retail      units kept x unit_price, or x the item's list price when the line was rung at 0
--   cost        units kept x inventory.items.avg_cost (lines with no item or no cost are counted as "cost unknown")
--   staff       commerce.orders.created_by (null = online checkout, shown as "Online checkout")
--   customer    commerce.orders.customer_id (name from accounting.customers), else the typed name; orders with neither
--               are "Walk-in" and are never flagged
-- Flags (rules, no AI):
--   staff     3+ free lines, and free retail is 10%+ of what they handled (free + paid), or 2%+ and at least 3x everyone else's share
--   customer  2+ free lines and more free retail than they paid for in the period
-- Owners, admins and accountants only (analytics.ceo_role), like the CEO view. Function names start fgs_ (the main one is
-- analytics.free_goods_cost); none existed before. Reuses nothing from the pain waves: none of them looks at free lines.

-- Every line in the window, with what it cost if it was free
create or replace function analytics.fgs_lines(p_tenant uuid, p_from timestamptz, p_to timestamptz)
returns table (line_id uuid, order_id uuid, created_by uuid, customer_key text, customer_name text, item_id uuid, item_name text,
               units numeric, retail numeric, cost numeric, cost_known boolean, is_free boolean, paid numeric, order_free boolean)
language sql stable security definer set search_path to '' as $$
  with l as (
    select ol.id, ol.order_id, o.created_by, o.customer_id, coalesce(c.name, nullif(btrim(o.customer_name), '')) cname,
           ol.item_id, ol.name,
           greatest(ol.quantity - coalesce(ol.returned, 0), 0)::numeric units,
           ol.unit_price, ol.net, i.price list_price, coalesce(i.avg_cost, 0) avg_cost
      from commerce.order_lines ol
      join commerce.orders o on o.id = ol.order_id
      left join accounting.customers c on c.id = o.customer_id and c.tenant_id = p_tenant
      left join inventory.items i on i.id = ol.item_id and i.tenant_id = p_tenant
     where ol.tenant_id = p_tenant and o.tenant_id = p_tenant
       and o.created_at >= p_from and o.created_at < p_to and o.status <> 'cancelled'
  ), f as (
    select l.*, (l.net <= 0.005 and l.units > 0) as free from l
  )
  select f.id, f.order_id, f.created_by,
         case when f.customer_id is not null then f.customer_id::text
              when f.cname is not null then 'n:' || lower(f.cname) end,
         f.cname, f.item_id, f.name, f.units,
         case when f.free then round(f.units * case when f.unit_price > 0 then f.unit_price else coalesce(f.list_price, 0) end, 2) else 0 end,
         case when f.free then round(f.units * f.avg_cost, 2) else 0 end,
         f.item_id is not null and f.avg_cost > 0,
         f.free,
         case when f.free then 0 else greatest(f.net, 0) end,
         count(*) filter (where not f.free) over (partition by f.order_id) = 0
    from f
$$;

-- The whole answer for one company. No role check: callers are free_goods_cost (checks) and the daily job.
create or replace function analytics.fgs_build(p_tenant uuid, p_days int default 30, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 365);
  v_from timestamptz := p_now - make_interval(days => v_days);
  v_prev timestamptz := p_now - make_interval(days => 2 * v_days);
  v_out jsonb; v_t jsonb; v_p jsonb; v_sentence text; v_change numeric; v_top jsonb; v_cur text;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  with cur as materialized (select * from analytics.fgs_lines(p_tenant, v_from, p_now)),
  prev as materialized (select * from analytics.fgs_lines(p_tenant, v_prev, v_from)),
  tot as (
    select count(*) filter (where is_free) lines, coalesce(sum(units) filter (where is_free), 0) units,
           round(coalesce(sum(retail), 0), 2) retail, round(coalesce(sum(cost), 0), 2) cost,
           count(*) filter (where is_free and not cost_known) unknown,
           count(distinct order_id) filter (where order_free and is_free) whole_orders,
           round(coalesce(sum(paid), 0), 2) paid
      from cur),
  ptot as (
    select count(*) filter (where is_free) lines, round(coalesce(sum(retail), 0), 2) retail, round(coalesce(sum(cost), 0), 2) cost from prev),
  st as (
    select created_by, count(*) filter (where is_free) lines, coalesce(sum(units) filter (where is_free), 0) units,
           coalesce(sum(retail), 0) retail, coalesce(sum(cost), 0) cost, coalesce(sum(paid), 0) paid
      from cur group by created_by having count(*) filter (where is_free) > 0),
  st_all as (select coalesce(sum(retail), 0) fr, coalesce(sum(paid), 0) pd from cur),
  staff as (
    select s.*,
           case when s.retail + s.paid > 0 then round(100 * s.retail / (s.retail + s.paid), 1) end share_pct,
           (s.lines >= 3 and s.retail + s.paid > 0 and (
              s.retail / (s.retail + s.paid) >= 0.10
              or (s.retail / (s.retail + s.paid) >= 0.02
                  and (a.fr - s.retail + a.pd - s.paid) > 0
                  and s.retail / (s.retail + s.paid) >= 3 * (a.fr - s.retail) / (a.fr - s.retail + a.pd - s.paid)))) flagged,
           coalesce((select coalesce(u.raw_user_meta_data->>'full_name', u.email)
                       from auth.users u join public.tenant_members m on m.user_id = u.id and m.tenant_id = p_tenant
                      where u.id = s.created_by),
                    case when s.created_by is null then 'Online checkout' else 'Former staff' end) name
      from st s cross join st_all a),
  cust as (
    select c.customer_key, coalesce(c.cname, 'Walk-in') label, c.lines, c.retail, c.cost, c.paid,
           (c.customer_key is not null and c.lines >= 2 and c.retail > c.paid) flagged
      from (
        select customer_key, max(customer_name) cname, count(*) filter (where is_free) lines,
               coalesce(sum(retail), 0) retail, coalesce(sum(cost), 0) cost, coalesce(sum(paid), 0) paid
          from cur group by customer_key having count(*) filter (where is_free) > 0) c),
  it as (
    select coalesce(item_id::text, item_name) k, max(item_name) name, sum(units) units, sum(retail) retail, sum(cost) cost
      from cur where is_free group by 1 order by sum(cost) desc, sum(retail) desc limit 5)
  select jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from::date, 'to', p_now::date,
    'totals', (select to_jsonb(tot) from tot), 'previous', (select to_jsonb(ptot) from ptot),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('user_id', created_by, 'name', name, 'free_lines', lines, 'units', units,
                'retail', round(retail, 2), 'cost', round(cost, 2), 'share_pct', share_pct, 'flagged', flagged)
                order by flagged desc, cost desc, retail desc)
              from (select * from staff order by flagged desc, cost desc, retail desc limit 8) x), '[]'::jsonb),
    'customers', coalesce((select jsonb_agg(jsonb_build_object('customer', label, 'free_lines', lines, 'retail', round(retail, 2),
                'cost', round(cost, 2), 'paid', round(paid, 2), 'flagged', flagged) order by flagged desc, cost desc, retail desc)
              from (select * from cust order by flagged desc, cost desc, retail desc limit 8) y), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'units', units, 'retail', round(retail, 2), 'cost', round(cost, 2)))
              from it), '[]'::jsonb),
    'flagged_staff', (select count(*) from staff where flagged), 'flagged_customers', (select count(*) from cust where flagged))
    into v_out;

  v_t := v_out->'totals'; v_p := v_out->'previous';
  v_change := case when (v_p->>'cost')::numeric > 0
                   then round(100 * ((v_t->>'cost')::numeric - (v_p->>'cost')::numeric) / (v_p->>'cost')::numeric) end;
  v_top := v_out->'items'->0;
  v_sentence := case
    when (v_t->>'lines')::int = 0 then format('Nothing was given away in the last %s days.', v_days)
    else format('In the last %s days %s free line%s (%s unit%s) cost you %s in stock, worth %s at list price%s.',
           v_days, v_t->>'lines', case when (v_t->>'lines')::int = 1 then '' else 's' end,
           (v_t->>'units')::numeric::bigint, case when (v_t->>'units')::numeric = 1 then '' else 's' end,
           to_char((v_t->>'cost')::numeric, 'FM999,999,999,990'), to_char((v_t->>'retail')::numeric, 'FM999,999,999,990'),
           case when v_change is null then ''
                when v_change > 0 then format(', %s%% more than the %s days before', v_change, v_days)
                when v_change < 0 then format(', %s%% less than the %s days before', -v_change, v_days)
                else ', the same as the days before' end)
      || case when (v_t->>'unknown')::int > 0
              then format(' %s line%s had no stock cost on file, so the real cost is higher.', v_t->>'unknown',
                          case when (v_t->>'unknown')::int = 1 then '' else 's' end) else '' end
      || case when v_top is not null then format(' Most given away: %s.', v_top->>'name') else '' end
    end;
  return v_out || jsonb_build_object('sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.free_goods_cost(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.fgs_build(p_tenant, p_days, now());
end $$;

-- Daily: tell the owners once a week when a staff member or customer is getting an unusual amount for free.
create or replace function analytics.fgs_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from commerce.orders o join commerce.order_lines ol on ol.order_id = o.id
                    where o.tenant_id = m.tenant_id and ol.tenant_id = m.tenant_id
                      and o.created_at >= now() - interval '30 days' and ol.net <= 0.005 and o.status <> 'cancelled')
  loop
    begin
      g := analytics.fgs_build(t.tenant_id, 30, now());
      if (g->>'flagged_staff')::int + (g->>'flagged_customers')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Free goods need a look', g->>'sentence', '/dashboard/shop#free-goods', 'fgs:' || v_key, 'insights'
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

revoke all on function analytics.fgs_lines(uuid, timestamptz, timestamptz), analytics.fgs_build(uuid, int, timestamptz),
  analytics.fgs_notify_all() from public, anon, authenticated;
revoke all on function analytics.free_goods_cost(uuid, int) from public, anon;
grant execute on function analytics.free_goods_cost(uuid, int) to authenticated;

select cron.schedule('free-goods-daily', '3 11 * * *', 'select analytics.fgs_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'free-goods-daily');
