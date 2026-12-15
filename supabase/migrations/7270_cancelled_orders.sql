-- 7270 Cancelled orders.
--
-- How many orders get cancelled, why, for which customers and on whose watch, over the last 90 days, against the 90 days before.
--
-- Reuses what is already stored. Nothing new is kept:
--   Sales orders   revenue.orders with status 'cancelled' (revenue.cancel_order). The order has no reason or cancel date of its
--                  own, so who cancelled it and when come from the 'order.cancelled' event that core.ev_orders already writes
--                  to core.events (actor, occurred_at). Salesperson = the person who raised the order (created_by).
--   Shop and POS   commerce.orders with status 'cancelled' (commerce.cancel_order, which requires a reason): cancel_reason and
--                  cancelled_at. Salesperson = the staff member who took the order (created_by); online orders have none.
--                  Refunded orders are not cancellations (they are in Refunds and the leak detector 5332).
--   Both use accounting.customers, so one customer's cancellations add up across both.
-- Free-text reasons are sorted into groups by rules (cn7270_reason_group), no AI. Money is per currency, never added across.
-- A salesperson or customer is flagged when they have 3+ cancellations and a rate at least twice the company rate (and 20%+).
-- The leak detector (5332) lists cancellations as one of several staff money-leak signals; the no-show guard (5351) covers
-- booking cancellations. This report is about orders only and reports, it changes nothing.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Which group a free-text reason falls in
create or replace function analytics.cn7270_reason_group(p_reason text)
returns text language sql immutable set search_path to '' as $$
  select case
    when nullif(btrim(p_reason), '') is null then 'No reason given'
    when p_reason ~* '(out of stock|no stock|not in stock|sold out|unavailable|backorder|shortage)' then 'Out of stock'
    when p_reason ~* '(fraud|suspicious|chargeback|stolen)' then 'Fraud risk'
    when p_reason ~* '(duplicate|twice|mistake|by error|in error|wrong (item|order|product|size|address)|test order|typo)' then 'Mistake or duplicate'
    when p_reason ~* '(payment|unpaid|not paid|declined|card|credit limit|cod\M|cash on delivery)' then 'Payment problem'
    when p_reason ~* '(\mlate\M|\mslow|delay|too long|waiting|delivery (time|date)|took too)' then 'Too slow'
    when p_reason ~* '(price|expensive|cheaper|discount|cost too)' then 'Price'
    when p_reason ~* '(changed? (his |her |their |my )?mind|no longer|not needed|don.?t need|does not need|cancelled by customer|customer (asked|request|cancel))' then 'Customer changed mind'
    else 'Other' end
$$;

-- One row per order (both kinds) raised between p_from and p_to
create or replace function analytics.cn7270_orders(p_tenant uuid, p_from date, p_to date)
returns table (kind text, order_id uuid, ref text, order_date date, customer_id uuid, customer text, seller uuid,
               cancelled boolean, cancelled_at timestamptz, cancelled_by uuid, reason text, reason_group text,
               currency text, total numeric)
language sql stable security definer set search_path to '' as $$
  select 'sales', o.id, 'SO-' || lpad(o.number::text, 4, '0'), o.order_date, o.customer_id, coalesce(c.name, 'Customer'),
         o.created_by, o.status = 'cancelled', ev.occurred_at, ev.actor, null::text,
         case when o.status = 'cancelled' then analytics.cn7270_reason_group(null) end,
         o.currency, coalesce(o.total, 0)
    from revenue.orders o
    left join accounting.customers c on c.id = o.customer_id
    left join lateral (select e.occurred_at, e.actor from core.events e
                        where e.entity_table = 'revenue.orders' and e.entity_id = o.id and e.event_type = 'order.cancelled'
                          and e.tenant_id = p_tenant
                        order by e.occurred_at desc limit 1) ev on o.status = 'cancelled'
   where o.tenant_id = p_tenant and o.order_date between p_from and p_to
  union all
  select 'shop', o.id, '#' || o.number::text, o.created_at::date, o.customer_id,
         coalesce(c.name, nullif(btrim(o.customer_name), ''), o.email, 'Walk-in'),
         o.created_by, o.status = 'cancelled', o.cancelled_at, null::uuid, nullif(btrim(o.cancel_reason), ''),
         case when o.status = 'cancelled' then analytics.cn7270_reason_group(o.cancel_reason) end,
         o.currency, coalesce(o.total, 0)
    from commerce.orders o
    left join accounting.customers c on c.id = o.customer_id
   where o.tenant_id = p_tenant and o.created_at >= p_from and o.created_at < p_to + 1
$$;

-- Money per currency as {"AED": 120.5}
create or replace function analytics.cn7270_money(p_rows jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select coalesce(jsonb_object_agg(cur, round(v, 2)), '{}'::jsonb)
    from (select r->>'currency' cur, sum((r->>'total')::numeric) v from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) r
           group by r->>'currency') z
$$;

-- The whole answer for one company. No role check: callers are cancelled_orders (checks) and the daily job.
create or replace function analytics.cn7270_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 89;
  r jsonb; v_rate numeric; v_prev_rate numeric; v_n int; v_c int;
begin
  select count(*), count(*) filter (where cancelled) into v_n, v_c from analytics.cn7270_orders(p_tenant, v_from, p_today);
  v_rate := case when v_n > 0 then round(100.0 * v_c / v_n, 1) end;
  select case when count(*) > 0 then round(100.0 * count(*) filter (where cancelled) / count(*), 1) end into v_prev_rate
    from analytics.cn7270_orders(p_tenant, v_from - 90, v_from - 1);

  with cn7270_o as materialized (select * from analytics.cn7270_orders(p_tenant, v_from, p_today)),
  people as (
    select o.seller, count(*)::int orders, count(*) filter (where o.cancelled)::int cancelled,
           round(100.0 * count(*) filter (where o.cancelled) / count(*), 1) rate,
           analytics.cn7270_money(jsonb_agg(jsonb_build_object('currency', o.currency, 'total', o.total)) filter (where o.cancelled)) value
      from cn7270_o o where o.seller is not null group by o.seller
  ), named as (
    select p.*, coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
                         nullif(au.raw_user_meta_data->>'full_name', ''), au.email, 'Unknown') name,
           (p.cancelled >= 3 and p.rate >= greatest(20, 2 * coalesce(v_rate, 0))) flagged
      from people p
      left join lateral (select x.first_name, x.last_name from hr.employees x
                          where x.tenant_id = p_tenant and x.user_id = p.seller limit 1) e on true
      left join auth.users au on au.id = p.seller
  ), cust as (
    select o.customer_id, min(o.customer) customer, count(*)::int orders, count(*) filter (where o.cancelled)::int cancelled,
           round(100.0 * count(*) filter (where o.cancelled) / count(*), 1) rate,
           analytics.cn7270_money(jsonb_agg(jsonb_build_object('currency', o.currency, 'total', o.total)) filter (where o.cancelled)) value,
           (select g.reason_group from cn7270_o g where g.customer_id = o.customer_id and g.cancelled
             group by g.reason_group order by count(*) desc, g.reason_group limit 1) top_reason
      from cn7270_o o where o.customer_id is not null group by o.customer_id
  ), reasons as (
    select o.reason_group, count(*)::int cancelled,
           analytics.cn7270_money(jsonb_agg(jsonb_build_object('currency', o.currency, 'total', o.total))) value,
           (select coalesce(jsonb_agg(z.reason), '[]'::jsonb) from (
              select g.reason from cn7270_o g where g.cancelled and g.reason_group = o.reason_group and g.reason is not null
               group by g.reason order by count(*) desc, g.reason limit 3) z) examples
      from cn7270_o o where o.cancelled group by o.reason_group
  ), cancellers as (
    select o.cancelled_by, count(*)::int cancelled,
           coalesce(nullif(au.raw_user_meta_data->>'full_name', ''), au.email, 'Unknown') name
      from cn7270_o o left join auth.users au on au.id = o.cancelled_by
     where o.cancelled and o.cancelled_by is not null group by o.cancelled_by, au.raw_user_meta_data, au.email
  ), kinds as (
    select k.kind, count(o.order_id)::int orders, count(o.order_id) filter (where o.cancelled)::int cancelled,
           case when count(o.order_id) > 0 then round(100.0 * count(o.order_id) filter (where o.cancelled) / count(o.order_id), 1) end rate
      from (values ('sales'), ('shop')) k(kind) left join cn7270_o o on o.kind = k.kind group by k.kind
  )
  select jsonb_build_object(
    'today', p_today, 'from', v_from, 'orders', v_n, 'cancelled', v_c, 'rate', v_rate, 'prev_rate', v_prev_rate,
    'value', (select analytics.cn7270_money(jsonb_agg(jsonb_build_object('currency', currency, 'total', total))) from cn7270_o where cancelled),
    'by_kind', (select jsonb_agg(jsonb_build_object('kind', kind, 'orders', orders, 'cancelled', cancelled, 'rate', rate) order by kind) from kinds),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('reason', reason_group, 'cancelled', cancelled,
                 'share', round(100.0 * cancelled / nullif(v_c, 0), 1), 'value', value, 'examples', examples)
                 order by cancelled desc, reason_group) from reasons), '[]'::jsonb),
    'salespeople', coalesce((select jsonb_agg(jsonb_build_object('user_id', seller, 'name', name, 'orders', orders,
                 'cancelled', cancelled, 'rate', rate, 'value', value, 'flagged', flagged)
                 order by flagged desc, cancelled desc, rate desc) from (select * from named where cancelled > 0
                 order by flagged desc, cancelled desc, rate desc limit 10) s), '[]'::jsonb),
    'customers', coalesce((select jsonb_agg(jsonb_build_object('customer_id', customer_id, 'customer', customer, 'orders', orders,
                 'cancelled', cancelled, 'rate', rate, 'value', value, 'top_reason', top_reason,
                 'flagged', cancelled >= 3 and rate >= greatest(20, 2 * coalesce(v_rate, 0)))
                 order by cancelled desc, rate desc) from (select * from cust where cancelled > 0
                 order by cancelled desc, rate desc limit 10) s), '[]'::jsonb),
    'cancelled_by', coalesce((select jsonb_agg(jsonb_build_object('user_id', cancelled_by, 'name', name, 'cancelled', cancelled)
                 order by cancelled desc) from (select * from cancellers order by cancelled desc limit 5) s), '[]'::jsonb),
    'flagged_people', (select count(*) from named where flagged),
    'flagged_customers', (select count(*) from cust where cancelled >= 3 and rate >= greatest(20, 2 * coalesce(v_rate, 0))))
  into r;

  return r || jsonb_build_object('sentence',
    case when v_n = 0 then 'No orders in the last 90 days.'
         when v_c = 0 then format('None of the %s orders in the last 90 days was cancelled.', v_n)
    else format('%s of %s orders (%s%%) were cancelled in the last 90 days%s.%s', v_c, v_n, v_rate,
           case when v_prev_rate is null then ''
                when v_rate > v_prev_rate then format(', up from %s%% the 90 days before', v_prev_rate)
                when v_rate < v_prev_rate then format(', down from %s%% the 90 days before', v_prev_rate)
                else ', the same as the 90 days before' end,
           case when (r->'reasons'->0) is not null
                then format(' Most common reason: %s (%s).', lower(r->'reasons'->0->>'reason'), r->'reasons'->0->>'cancelled') else '' end)
    end);
end $$;

-- What the card calls
create or replace function analytics.cancelled_orders(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cn7270_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a week when a salesperson or customer cancels far more than the company does.
create or replace function analytics.cn7270_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select x.tenant_id from (
      select o.tenant_id from revenue.orders o where o.status = 'cancelled' and o.order_date >= current_date - 89
      union
      select o.tenant_id from commerce.orders o where o.status = 'cancelled' and o.created_at >= current_date - 89) x
  loop
    begin
      g := analytics.cn7270_build(t.tenant_id, current_date);
      if (g->>'flagged_people')::int > 0 or (g->>'flagged_customers')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               'Cancelled orders: ' || case when (g->>'flagged_people')::int > 0 then (g->>'flagged_people') || ' salesperson(s)'
                                            else (g->>'flagged_customers') || ' customer(s)' end || ' well above normal',
               g->>'sentence', '/dashboard/revenue/orders#cancellations', 'cancelled-orders:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.cn7270_reason_group(text), analytics.cn7270_orders(uuid, date, date),
  analytics.cn7270_money(jsonb), analytics.cn7270_build(uuid, date), analytics.cn7270_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.cancelled_orders(uuid) from public, anon;
grant execute on function analytics.cancelled_orders(uuid) to authenticated;

select cron.schedule('cancelled-orders-daily', '51 14 * * *', 'select analytics.cn7270_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'cancelled-orders-daily');
