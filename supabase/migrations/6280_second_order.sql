-- 6280 First-time customer second order.
--
-- The first order is the hardest to win and the second is the one that tells you whether a customer is real. This
-- looks at customers whose FIRST order (sent, part-paid or paid invoice, not fully credited back) was in the last 12
-- months and answers two questions from invoices already booked (no new inputs, no AI):
--   1. How many of them placed a second order, by month of the first order, by channel and by what they first bought.
--   2. Who is past the company's usual wait for a second order and has not come back. That is today's call list.
--
-- This is NOT the churn radar (5600): the radar needs 4 or more orders to know a customer's own rhythm and flags
-- established customers who slow down. Here a customer has exactly one order, so the yardstick is the company's
-- own median gap between a first and a second order. Customer value (5680) ranks customers who already have history;
-- one-order customers are not in its scope. Nothing here reads or writes those tables.
--
-- Rules (constants in analytics.second_order_rules):
--   an order          one customer on one day (several invoices on a day are one order); fully credited invoices don't count
--   new customer      first order within the last 12 months
--   second order      a later day with an order
--   usual wait        middle number of days between first and second order, among customers whose first order was in the last
--                     2 years and who did come back; needs 5 or more of them, otherwise there is no list yet
--   conversion rate   only customers whose first order is 90 or more days old (younger ones haven't had a fair chance);
--                     a row with fewer than 3 such customers shows no rate
--   past the wait     days since the first order is at least the usual wait (and at least 7 days)
--   first channel     the shop channel of the order when it came through the online shop or till, otherwise the contact's
--                     source in the CRM, otherwise a direct invoice
--   first product     every product on the first order's invoices, so one customer can count under several products

create table if not exists analytics.second_order_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('contacted', 'snoozed', 'ignore')),
  until date,
  note text check (note is null or length(note) <= 500),
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.second_order_marks enable row level security;
revoke all on analytics.second_order_marks from public, anon, authenticated;

create or replace function analytics.second_order_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"months_days":365,"history_days":730,"mature_days":90,"min_repeaters":5,"min_measured":3,"min_days":7,"overdue":2,"top_rows":10}'::jsonb
$$;

-- Every customer whose first order was in the last 2 years (the view narrows to 12 months; the longer span steadies the
-- usual wait). No login check: called by the checked wrappers and by the weekly job.
create or replace function analytics.second_order_scan(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, is_active boolean, first_on date, second_on date,
               orders int, first_value numeric, channel text, products jsonb, owed_late numeric)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.second_order_rules() j),
  inv as (
    select i.id, i.customer_id, i.invoice_date d, i.line_items,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
             * coalesce(nullif(i.subtotal, 0), i.amount) / i.amount net
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
      and i.amount_credited < i.amount and i.invoice_date <= current_date
  ),
  d as (select customer_id, d, sum(net) net from inv group by 1, 2),
  rk as (select customer_id, d, net, row_number() over (partition by customer_id order by d) rn,
                count(*) over (partition by customer_id) n from d),
  f as (select customer_id, d first_on, net first_value, n::int orders from rk where rn = 1),
  s2 as (select customer_id, d second_on from rk where rn = 2),
  fi as (select inv.* from inv join f on f.customer_id = inv.customer_id and inv.d = f.first_on),
  oc as (
    select distinct on (fi.customer_id) fi.customer_id, o.channel
    from fi join commerce.orders o on o.tenant_id = p_tenant and o.invoice_id = fi.id
    order by fi.customer_id, o.created_at, o.id
  ),
  cs as (
    select c.customer_id, min(nullif(btrim(c.source), '')) src
    from crm.contacts c where c.tenant_id = p_tenant and c.customer_id is not null group by c.customer_id
  ),
  pl as (
    select fi.customer_id,
           case when l->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then 'item:' || lower(l->>'item_id')
                else 'text:' || lower(btrim(coalesce(l->>'description', ''))) end k,
           coalesce(it.name, nullif(btrim(l->>'description'), '')) n
    from fi
    cross join lateral jsonb_array_elements(case when jsonb_typeof(fi.line_items) = 'array' then fi.line_items else '[]'::jsonb end) l
    left join inventory.items it on it.tenant_id = p_tenant
         and l->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = (l->>'item_id')::uuid
    where jsonb_typeof(l) = 'object'
  ),
  pp as (
    select customer_id, jsonb_agg(jsonb_build_object('k', k, 'n', left(n, 120)) order by k) products
    from (select customer_id, k, max(n) n from pl where n is not null group by 1, 2) z group by customer_id
  ),
  bal as (
    select i.customer_id, sum(i.base_amount - i.base_settled) filter (where i.due_date < current_date) owed_late
    from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial') group by i.customer_id
  )
  select f.customer_id, c.name, c.email, c.phone, c.is_active, f.first_on, s2.second_on, f.orders, round(f.first_value, 2),
         left(coalesce(case oc.channel when 'online' then 'Online shop' when 'pos' then 'Shop till' else oc.channel end,
                       cs.src, 'Direct invoice'), 60),
         coalesce(pp.products, '[]'::jsonb), round(greatest(coalesce(bal.owed_late, 0), 0), 2)
  from f
  cross join r
  join accounting.customers c on c.id = f.customer_id and c.tenant_id = p_tenant
  left join s2 on s2.customer_id = f.customer_id
  left join oc on oc.customer_id = f.customer_id
  left join cs on cs.customer_id = f.customer_id
  left join pp on pp.customer_id = f.customer_id
  left join bal on bal.customer_id = f.customer_id
  where f.first_on > current_date - (r.j->>'history_days')::int
$$;

-- The usual wait and who is past it today (marks applied). Internal: used by the view, the task button and the weekly job.
create or replace function analytics.second_order_list(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, first_on date, days_since int, first_value numeric,
               channel text, first_product text, owed_late numeric, usual_wait numeric, level text, mark text,
               mark_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.second_order_rules() j),
  s as materialized (select * from analytics.second_order_scan(p_tenant)),
  w as (
    select (percentile_cont(0.5) within group (order by (second_on - first_on)))::numeric med, count(*)::int n
    from s where second_on is not null
  ),
  x as (
    select s.customer_id, s.name, s.email, s.phone, s.first_on, (current_date - s.first_on) days_since, s.first_value,
           s.channel, s.products->0->>'n' first_product, s.owed_late, round(w.med, 1) usual_wait,
           m.state mark, m.marked_at::date mark_on, m.until,
           greatest(w.med, (r.j->>'min_days')::numeric) threshold, (r.j->>'overdue')::numeric overdue_x
    from s cross join w cross join r
    left join analytics.second_order_marks m on m.tenant_id = p_tenant and m.customer_id = s.customer_id
    where s.second_on is null and s.is_active
      and s.first_on > current_date - (r.j->>'months_days')::int
      and w.n >= (r.j->>'min_repeaters')::int
      and (current_date - s.first_on) >= greatest(w.med, (r.j->>'min_days')::numeric)
      and coalesce(m.state, '') <> 'ignore'
      and not coalesce(m.state = 'snoozed' and m.until > current_date, false)
  )
  select x.customer_id, x.name, x.email, x.phone, x.first_on, x.days_since, x.first_value, x.channel, x.first_product,
         x.owed_late, x.usual_wait,
         case when x.days_since >= x.threshold * x.overdue_x then 'overdue' else 'due' end,
         case when x.mark = 'contacted' then x.mark end, case when x.mark = 'contacted' then x.mark_on end,
         case
           when x.owed_late > 0 then 'They have an unpaid invoice past its date. Sort that out kindly first, then ask how the first order went.'
           when x.mark = 'contacted' and x.days_since >= x.threshold * x.overdue_x then 'Already contacted with no second order. Try a different way (call if you wrote), or offer a small reason to order again.'
           when x.mark = 'contacted' then 'Already contacted. Give it a few days, then follow up once.'
           when x.days_since >= x.threshold * x.overdue_x then 'Phone them. Ask how '
                || coalesce('the ' || x.first_product, 'their first order') || ' worked out, and offer a small reason to order again.'
           else 'Send a friendly note: thank them for the first order and ask how it went. Customers like them usually order again within about '
                || round(x.usual_wait) || ' days.'
         end
  from x
$$;

-- What the screen shows: rates by month / channel / first product, the usual wait, and today's list (biggest first order first)
create or replace function analytics.second_order_view(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 50), 1), 200);
  with r as (select analytics.second_order_rules() j),
  s as materialized (select * from analytics.second_order_scan(p_tenant)),
  w as (
    select count(*)::int repeaters,
           (percentile_cont(0.5) within group (order by (second_on - first_on)))::numeric med
    from s where second_on is not null
  ),
  nc as (
    select s.customer_id, s.first_on, s.second_on is not null came, s.channel, s.products,
           s.first_on <= current_date - (r.j->>'mature_days')::int measured
    from s cross join r where s.first_on > current_date - (r.j->>'months_days')::int
  ),
  by_month as (
    select to_char(first_on, 'YYYY-MM') label, count(*) n, count(*) filter (where measured) meas,
           count(*) filter (where measured and came) back from nc group by 1
  ),
  by_channel as (
    select channel label, count(*) n, count(*) filter (where measured) meas,
           count(*) filter (where measured and came) back from nc group by 1
  ),
  by_product as (
    select max(p->>'n') label, count(*) n, count(*) filter (where measured) meas,
           count(*) filter (where measured and came) back
    from nc cross join lateral jsonb_array_elements(nc.products) p group by p->>'k'
  ),
  lst as (select * from analytics.second_order_list(p_tenant))
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant),
    'new_customers', (select count(*) from nc),
    'measured', (select count(*) from nc where measured),
    'came_back', (select count(*) from nc where measured and came),
    'rate', (select case when count(*) filter (where measured) >= (select (j->>'min_measured')::int from r)
                         then round(100.0 * count(*) filter (where measured and came) / count(*) filter (where measured), 1) end from nc),
    'mature_days', (select (j->>'mature_days')::int from r),
    'repeaters', (select repeaters from w),
    'usual_wait', (select case when repeaters >= (select (j->>'min_repeaters')::int from r) then round(med, 1) end from w),
    'min_repeaters', (select (j->>'min_repeaters')::int from r),
    'by_month', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'new', n, 'measured', meas, 'came_back', back,
        'rate', case when meas >= (select (j->>'min_measured')::int from r) then round(100.0 * back / meas, 1) end) order by label)
        from by_month), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'new', n, 'measured', meas, 'came_back', back,
        'rate', case when meas >= (select (j->>'min_measured')::int from r) then round(100.0 * back / meas, 1) end) order by n desc, label)
        from (select * from by_channel order by n desc, label limit 8) c), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'new', n, 'measured', meas, 'came_back', back,
        'rate', case when meas >= (select (j->>'min_measured')::int from r) then round(100.0 * back / meas, 1) end) order by n desc, label)
        from (select * from by_product order by n desc, label limit (select (j->>'top_rows')::int from r)) c), '[]'::jsonb),
    'waiting_total', (select count(*) from lst),
    'waiting_value', coalesce((select sum(first_value) from lst), 0),
    'waiting', coalesce((select jsonb_agg(to_jsonb(t) order by t.first_value desc, t.days_since desc)
                           from (select * from lst order by first_value desc, days_since desc limit p_limit) t), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Mark one: contacted (stays on the list, shown as followed up), snoozed for N days, or never flag
create or replace function analytics.second_order_mark(p_tenant uuid, p_customer uuid, p_state text, p_days int default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_state not in ('contacted', 'snoozed', 'ignore') then raise exception 'Unknown mark' using errcode = '22023'; end if;
  if not exists (select 1 from accounting.customers c where c.id = p_customer and c.tenant_id = p_tenant) then
    raise exception 'Not found' using errcode = 'P0002';
  end if;
  if p_state = 'snoozed' and (p_days is null or p_days not between 1 and 365) then
    raise exception 'Snooze for 1 to 365 days' using errcode = '22023';
  end if;
  insert into analytics.second_order_marks (tenant_id, customer_id, state, until, note, marked_by)
  values (p_tenant, p_customer, p_state, case when p_state = 'snoozed' then current_date + p_days end,
          left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = excluded.state, until = excluded.until, note = excluded.note,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.second_order_view(p_tenant);
end $$;

-- Put the follow-up call on the owner's own activity list
create or replace function analytics.second_order_task(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record;
begin
  perform analytics.ceo_role(p_tenant);
  select * into c from analytics.second_order_list(p_tenant) l where l.customer_id = p_customer;
  if not found then raise exception 'That customer is not on the list' using errcode = 'P0002'; end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', left('Second order: ' || c.name, 200),
          c.action || E'\nFirst order ' || to_char(c.first_on, 'FMDD Mon YYYY') || ' (' || c.days_since
            || E' days ago). Customers here usually order again within about ' || round(c.usual_wait) || E' days.\nFrom the second-order list.',
          current_date + 1, (select auth.uid()), (select auth.uid()));
  return analytics.second_order_mark(p_tenant, p_customer, 'contacted', null, 'Follow-up task created');
end $$;

-- Weekly: tell owners about the three biggest first orders still waiting for a second (never the same customer twice)
create or replace function analytics.second_order_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
            where i.invoice_date > current_date - 400 and i.status in ('sent', 'partial', 'paid') and i.amount > 0 loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t), 'USD');
      for r in select * from analytics.second_order_list(t) l
                where l.mark is null
                  and not exists (select 1 from crm.notifications x where x.tenant_id = t and x.dedupe_key = 'second:' || l.customer_id)
                order by l.first_value desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left(r.name || ' hasn''t ordered a second time', 200),
               left(r.name || ' first ordered ' || r.days_since || ' days ago (' || round(r.first_value) || ' ' || v_base
                    || '). Customers here usually order again within about ' || round(r.usual_wait) || E' days.\n' || r.action, 2000),
               '/dashboard/crm#second-order', 'second:' || r.customer_id, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'second order % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.second_order_rules(), analytics.second_order_scan(uuid), analytics.second_order_list(uuid),
  analytics.second_order_tick() from public, anon, authenticated;
revoke all on function analytics.second_order_view(uuid, int), analytics.second_order_mark(uuid, uuid, text, int, text),
  analytics.second_order_task(uuid, uuid) from public, anon;
grant execute on function analytics.second_order_view(uuid, int), analytics.second_order_mark(uuid, uuid, text, int, text),
  analytics.second_order_task(uuid, uuid) to authenticated;

-- Mondays 09:46 UTC
select cron.schedule('second-order-weekly', '46 9 * * 1', 'select analytics.second_order_tick()')
 where not exists (select 1 from cron.job where jobname = 'second-order-weekly');
