-- 5710 Discount Doctor.
--
-- Leak Detector (5332) already compares each till operator's discount rate with the team's middle value and flags the
-- outliers, till orders only. It says nothing about what a discount cost in margin, which customers and products get
-- them, or whether they won anything. This adds, from sales lines already booked (no new tables, no AI):
--   margin given away   every currency of discount is a currency of margin; per staff member (till orders), per customer, per product,
--                       with margin before and after where the product has an average cost, and lines sold below cost because of it
--   did it work         customers who got a discount (first discounted sale in the last 6 months) against customers who bought
--                       at full price over the same months: how much each group spent in the 60 days after their anchor sale
--                       compared with the 60 days before it. Only customers who already bought before are compared.
--   bought nothing      discounted sales (2% or more off) where either the customer was already buying at full price and took a
--                       basket no bigger than usual ('same_basket'), or the customer neither bought in the 60 days before nor in
--                       the 60 days after ('no_return', only for sales old enough to know)
-- Reused, not duplicated: staff discount outliers come from commerce.leak_report (5332) as a flag on each row; the average cost
-- is inventory.items.avg_cost, the same cost the Margin Map and Quote margin (5352) use.
--
-- Sales lines come from two places: till/shop orders (commerce.orders + order_lines; paid, packed or shipped) and invoices
-- (sent, part-paid or paid) that no order points at. A line's discount is its own discount plus its share of any order-level
-- discount that the lines do not already add up to. Invoices have no discount field (accounting.prepare_invoice prices every
-- line at quantity x unit price), so invoice lines count as full-price sales: they matter because a customer's spend before
-- and after a till discount includes what they were invoiced. Invoices do not record who raised them, so the staff view is
-- till orders only. Amounts are taken as the base currency for orders (as the Leak Detector does) and converted by the
-- exchange rate for invoices.
-- Owners, admins and accountants (analytics.ceo_role). Read only.

create or replace function analytics.dd_num(p text)
returns numeric language sql immutable set search_path to '' as $$
  select case when p ~ '^-?[0-9]+(\.[0-9]+)?$' then p::numeric else 0 end
$$;

-- Every sales line in a date range, with its discount and (when known) its cost
create or replace function analytics.dd_lines(p_tenant uuid, p_from date, p_to date)
returns table (sale_key text, source text, sale_ref text, d date, customer_id uuid, customer_name text, staff uuid,
               item_id uuid, item_name text, gross numeric, disc numeric, cost numeric)
language sql stable security definer set search_path to '' as $$
  with o as (
    select o.id, o.number::text num, o.created_at::date d, o.customer_id, o.customer_name, o.created_by, o.subtotal, o.discount,
           o.total, o.tax, o.shipping
      from commerce.orders o
     where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.created_at::date between p_from and p_to),
  agg as (
    select l.order_id, sum(l.quantity * l.unit_price) sg, sum(greatest(l.discount, 0)) sd
      from commerce.order_lines l join o on o.id = l.order_id where l.tenant_id = p_tenant group by l.order_id),
  ord_lines as (
    select 'o:' || o.id, 'order', '#' || o.num, o.d, o.customer_id, o.customer_name, o.created_by,
           l.item_id, l.name,
           l.quantity * l.unit_price,
           least(l.quantity * l.unit_price,
                 greatest(l.discount, 0) + case when a.sg > 0 then greatest(o.discount - a.sd, 0) * (l.quantity * l.unit_price) / a.sg else 0 end),
           case when i.avg_cost > 0 then l.quantity * i.avg_cost end
      from o join agg a on a.order_id = o.id
      join commerce.order_lines l on l.order_id = o.id and l.tenant_id = p_tenant
      left join inventory.items i on i.id = l.item_id and i.tenant_id = p_tenant
     where l.quantity * l.unit_price > 0),
  ord_plain as (
    select 'o:' || o.id, 'order', '#' || o.num, o.d, o.customer_id, o.customer_name, o.created_by,
           null::uuid, null::text,
           x.g, least(x.g, greatest(o.discount, 0)), null::numeric
      from o, lateral (select case when o.subtotal > 0 then o.subtotal
                                   else o.total - o.tax - o.shipping + greatest(o.discount, 0) end g) x
     where not exists (select 1 from agg a where a.order_id = o.id) and x.g > 0),
  inv_lines as (
    select 'i:' || i.id, 'invoice', i.invoice_number, coalesce(i.invoice_date, i.created_at::date), i.customer_id, i.customer_name, null::uuid,
           case when coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$' then (x.l->>'item_id')::uuid end,
           nullif(x.l->>'description', ''),
           analytics.dd_num(x.l->>'quantity') * analytics.dd_num(x.l->>'unit_price') * r.rate,
           0::numeric,
           case when it.avg_cost > 0 then analytics.dd_num(x.l->>'quantity') * it.avg_cost end
      from accounting.invoices i
      cross join lateral (select coalesce(nullif(i.exchange_rate, 0), 1) rate) r
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x(l)
      left join inventory.items it on it.tenant_id = p_tenant
        and it.id = case when coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$' then (x.l->>'item_id')::uuid end
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
       and analytics.dd_num(x.l->>'quantity') * analytics.dd_num(x.l->>'unit_price') > 0)
  select * from ord_lines union all select * from ord_plain union all select * from inv_lines
$$;

-- The whole answer for one company. No role check: callers are discount_doctor (checks) and the monthly job.
create or replace function analytics.dd_build(p_tenant uuid, p_today date default current_date, p_days int default 180)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_pct constant numeric := 0.02;   -- a "real" discount is 2% or more off the list value
  c_after constant int := 60;           -- days looked at before and after a sale
  c_basket constant numeric := 1.10;    -- a discounted basket up to 10% above the customer's usual is "the same basket"
  v_days int := least(greatest(coalesce(p_days, 180), 30), 365);
  v_from date;
  v_load date;
  v_a_to date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_leak jsonb;
  v_flagged_names uuid[] := '{}';
  r jsonb;
begin
  v_from := p_today - v_days;
  v_load := v_from - c_after;
  v_a_to := p_today - c_after;

  -- staff discount outliers already worked out by the Leak Detector (owners and admins only; null for anyone else)
  begin
    v_leak := commerce.leak_report(p_tenant, v_days) -> 'staff';
    select coalesce(array_agg((p->>'user_id')::uuid), '{}') into v_flagged_names
      from jsonb_array_elements(v_leak) p where p->'flags' ? 'discounts';
  exception when others then
    v_leak := null;
  end;

  with ln as (select * from analytics.dd_lines(p_tenant, v_load, p_today)),
  sl as (
    select sale_key, min(source) source, min(sale_ref) ref, min(d) d, (array_agg(customer_id))[1] customer_id,
           (array_agg(customer_name))[1] customer_name, (array_agg(staff))[1] staff,
           sum(gross) gross, sum(disc) disc, sum(gross - disc) net
      from ln group by sale_key),
  win as (select * from sl where d >= v_from),
  wl as (select * from ln where d >= v_from),
  head as (
    select count(*) sales, count(*) filter (where disc > 0) discounted, coalesce(sum(gross), 0) gross, coalesce(sum(disc), 0) disc,
           count(*) filter (where disc >= c_min_pct * gross) real_disc,
           coalesce(sum(gross) filter (where source = 'order'), 0) order_gross, coalesce(sum(disc) filter (where source = 'order'), 0) order_disc
      from win),
  cost as (
    select coalesce(sum(gross - cost) filter (where disc > 0), 0) margin_before,
           coalesce(sum(gross - cost - disc) filter (where disc > 0), 0) margin_after,
           coalesce(sum(disc) filter (where disc > 0), 0) disc_known,
           count(*) filter (where gross >= cost and gross - disc < cost) below_n,
           coalesce(sum(cost - (gross - disc)) filter (where gross >= cost and gross - disc < cost), 0) below_loss
      from wl where cost is not null),
  st as (
    select staff, count(*) sales, count(*) filter (where disc > 0) discounted, sum(gross) gross, sum(disc) disc,
           sum(disc) / nullif(sum(gross), 0) rate
      from win where staff is not null group by staff),
  stmid as (select (percentile_cont(0.5) within group (order by rate))::numeric mid from st where sales >= 5),
  staff_j as (
    select coalesce(jsonb_agg(jsonb_build_object(
             'user_id', s.staff,
             'name', coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
                              nullif(au.raw_user_meta_data->>'full_name', ''), au.email, 'Unknown'),
             'sales', s.sales, 'discounted', s.discounted, 'discount', round(s.disc, 2), 'gross', round(s.gross, 2),
             'rate_pct', round(100 * s.rate, 1), 'team_pct', round(100 * m.mid, 1),
             'leak_flag', case when v_leak is null then null else s.staff = any (v_flagged_names) end)
             order by s.disc desc), '[]'::jsonb) j
      from (select * from st where disc > 0 order by disc desc limit 10) s cross join stmid m
      left join hr.employees e on e.tenant_id = p_tenant and e.user_id = s.staff
      left join auth.users au on au.id = s.staff),
  cu as (
    select customer_id, (array_agg(customer_name order by d desc))[1] name, count(*) sales, count(*) filter (where disc > 0) discounted,
           sum(gross) gross, sum(disc) disc, sum(net) net
      from win where customer_id is not null group by customer_id having sum(disc) > 0),
  cust_j as (
    select coalesce(jsonb_agg(jsonb_build_object('customer_id', customer_id, 'name', coalesce(nullif(btrim(name), ''), 'Unnamed customer'),
             'sales', sales, 'discounted', discounted, 'discount', round(disc, 2), 'rate_pct', round(100 * disc / nullif(gross, 0), 1),
             'net', round(net, 2)) order by disc desc), '[]'::jsonb) j
      from (select * from cu order by disc desc limit 10) x),
  pr as (
    select item_id, (array_agg(item_name))[1] name, count(*) lines, sum(gross) gross, sum(disc) disc,
           sum(gross - cost - disc) filter (where cost is not null) margin_after,
           sum(gross - cost) filter (where cost is not null) margin_before,
           count(*) filter (where cost is not null and gross >= cost and gross - disc < cost) below
      from wl where item_id is not null group by item_id having sum(disc) > 0),
  prod_j as (
    select coalesce(jsonb_agg(jsonb_build_object('item_id', item_id, 'name', coalesce(name, 'Unnamed item'), 'lines', lines,
             'discount', round(disc, 2), 'rate_pct', round(100 * disc / nullif(gross, 0), 1),
             'margin_before', round(margin_before, 2), 'margin_after', round(margin_after, 2), 'below_cost', below)
             order by disc desc), '[]'::jsonb) j
      from (select * from pr order by disc desc limit 10) x),
  -- did it work: anchor sale per customer inside [v_from, v_a_to]
  anc_t as (
    select customer_id, min(d) a from sl
     where customer_id is not null and d between v_from and v_a_to and disc >= c_min_pct * gross group by customer_id),
  anc_c as (
    select s.customer_id, min(s.d) a from sl s
     where s.customer_id is not null and s.d between v_from and v_a_to
       and exists (select 1 from sl p where p.customer_id = s.customer_id and p.d >= s.d - c_after and p.d < s.d)
       and not exists (select 1 from sl z where z.customer_id = s.customer_id and z.disc >= c_min_pct * z.gross)
     group by s.customer_id),
  anc as (select customer_id, a, true treated from anc_t union all select customer_id, a, false from anc_c),
  spend as (
    select a.customer_id, a.treated,
           coalesce(sum(s.net) filter (where s.d >= a.a - c_after and s.d < a.a), 0) before_s,
           coalesce(sum(s.net) filter (where s.d > a.a and s.d <= a.a + c_after), 0) after_s,
           coalesce((select sum(z.disc) from sl z where z.customer_id = a.customer_id and z.d = a.a), 0) disc_given
      from anc a join sl s on s.customer_id = a.customer_id and s.d between a.a - c_after and a.a + c_after
     group by a.customer_id, a.treated, a.a),
  grp as (
    select treated, count(*) n, count(*) filter (where after_s > 0) repeat_n, sum(before_s) b, sum(after_s) af, sum(disc_given) dg
      from spend where before_s > 0 group by treated),
  tg as (select * from grp where treated), cg as (select * from grp where not treated),
  -- bought nothing
  fl as (
    select s.*, 
           (select count(*) from sl z where z.customer_id = s.customer_id and z.d >= s.d - c_after and z.d < s.d and z.disc < c_min_pct * z.gross) prior_full_n,
           (select avg(z.net) from sl z where z.customer_id = s.customer_id and z.d >= s.d - c_after and z.d < s.d and z.disc < c_min_pct * z.gross) prior_full_avg,
           (select count(*) from sl z where z.customer_id = s.customer_id and z.sale_key <> s.sale_key and z.d >= s.d - c_after and z.d <= s.d + c_after) around_n
      from win s where s.customer_id is not null and s.disc >= c_min_pct * s.gross),
  fl2 as (
    select f.*, case
             when f.prior_full_n >= 1 and f.net <= c_basket * f.prior_full_avg then 'same_basket'
             when f.d <= v_a_to and f.around_n = 0 then 'no_return' end kind
      from fl f),
  nothing as (select * from fl2 where kind is not null),
  nothing_j as (
    select coalesce(jsonb_agg(jsonb_build_object('ref', x.ref, 'source', x.source, 'on', x.d, 'customer', coalesce(nullif(btrim(x.customer_name), ''), 'Unnamed customer'),
             'staff', coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''), nullif(au.raw_user_meta_data->>'full_name', ''), au.email),
             'discount', round(x.disc, 2), 'net', round(x.net, 2), 'kind', x.kind,
             'usual_basket', round(x.prior_full_avg, 2), 'full_price_sales_before', x.prior_full_n) order by x.disc desc), '[]'::jsonb) j
      from (select * from nothing order by disc desc limit 10) x
      left join hr.employees e on e.tenant_id = p_tenant and e.user_id = x.staff
      left join auth.users au on au.id = x.staff)
  select jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'days', v_days, 'from', v_from, 'after_days', c_after, 'min_discount_pct', 100 * c_min_pct,
    'sales', h.sales, 'discounted_sales', h.discounted, 'real_discounts', h.real_disc,
    'gross', round(h.gross, 2), 'discount', round(h.disc, 2),
    'discount_pct', case when h.gross > 0 then round(100 * h.disc / h.gross, 1) end,
    'order_discount_pct', case when h.order_gross > 0 then round(100 * h.order_disc / h.order_gross, 1) end,
    'margin_known', jsonb_build_object('discount', round(k.disc_known, 2), 'margin_before', round(k.margin_before, 2),
        'margin_after', round(k.margin_after, 2),
        'given_away_pct', case when k.margin_before > 0 then round(100 * k.disc_known / k.margin_before, 1) end,
        'below_cost_lines', k.below_n, 'below_cost_loss', round(k.below_loss, 2)),
    'staff', sj.j, 'staff_note', case when v_leak is null then 'staff flags need owner or admin access' end,
    'customers', cj.j, 'products', pj.j,
    'effect', jsonb_build_object(
      'treated', case when t.n is not null then jsonb_build_object('customers', t.n, 'repeat_pct', round(100.0 * t.repeat_n / t.n, 1),
                  'before', round(t.b, 2), 'after', round(t.af, 2), 'ratio', case when t.b > 0 then round(t.af / t.b, 2) end,
                  'discount_given', round(t.dg, 2)) end,
      'control', case when ct.n is not null then jsonb_build_object('customers', ct.n, 'repeat_pct', round(100.0 * ct.repeat_n / ct.n, 1),
                  'before', round(ct.b, 2), 'after', round(ct.af, 2), 'ratio', case when ct.b > 0 then round(ct.af / ct.b, 2) end) end,
      'extra_sales', case when t.n >= 5 and ct.n >= 5 and t.b > 0 and ct.b > 0 then round(t.af - t.b * ct.af / ct.b, 2) end,
      'verdict', case when coalesce(t.n, 0) < 5 or coalesce(ct.n, 0) < 5 or coalesce(t.b, 0) <= 0 or coalesce(ct.b, 0) <= 0 then 'too_few'
                      when (t.af / t.b) - (ct.af / ct.b) >= 0.10 then
                        case when t.af - t.b * ct.af / ct.b > t.dg then 'paid_back' else 'not_paid_back' end
                      else 'no_lift' end),
    'bought_nothing', jsonb_build_object(
      'sales', (select count(*) from nothing), 'discount', round((select coalesce(sum(disc), 0) from nothing), 2),
      'same_basket', (select count(*) from nothing where kind = 'same_basket'),
      'no_return', (select count(*) from nothing where kind = 'no_return'),
      'rows', nj.j))
  into r
  from head h, cost k, staff_j sj, cust_j cj, prod_j pj, nothing_j nj
  left join tg t on true left join cg ct on true;

  r := r || jsonb_build_object('sentence',
    case when (r->>'discounted_sales')::int = 0 then 'No discounts were given in this period.'
    else format('%s of %s sales had a discount: %s given away%s.%s%s',
           r->>'discounted_sales', r->>'sales', to_char((r->>'discount')::numeric, 'FM999,999,999,990'),
           case when (r->>'order_discount_pct') is not null then format(' (%s%% of till and shop sales)', r->>'order_discount_pct') else '' end,
           case when (r->'margin_known'->>'given_away_pct') is not null
                then format(' On products with a known cost that is %s%% of the margin they would have earned.', r->'margin_known'->>'given_away_pct') else '' end,
           case r->'effect'->>'verdict'
             when 'paid_back' then ' Customers who got a discount spent more afterwards, enough to cover it.'
             when 'not_paid_back' then ' Customers who got a discount spent more afterwards, but not enough to cover what was given.'
             when 'no_lift' then ' Customers who got a discount did not spend noticeably more afterwards than those who paid full price.'
             else '' end) end);
  return r;
end $$;

-- What the card calls
create or replace function analytics.discount_doctor(p_tenant uuid, p_days int default 180)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.dd_build(p_tenant, current_date, p_days);
end $$;

-- Monthly: tell the owners once a month when 3 or more discounts bought nothing and they add up to a tenth of all discounts or more
create or replace function analytics.discount_doctor_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; k int; v_key text := to_char(current_date, 'YYYY-MM'); v_nothing jsonb;
begin
  for t in
    select distinct o.tenant_id tid from commerce.orders o where o.discount > 0 and o.created_at >= current_date - 100
  loop
    begin
      g := analytics.dd_build(t.tid, current_date, 90);
      v_nothing := g->'bought_nothing';
      if (v_nothing->>'sales')::int >= 3 and (g->>'discount')::numeric > 0
         and (v_nothing->>'discount')::numeric >= 0.10 * (g->>'discount')::numeric then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tid, m.user_id, 'Discounts that bought nothing',
               left(format('%s discounts (%s in total) in the last 90 days went to customers who were already buying, or never came back. %s',
                 v_nothing->>'sales', to_char((v_nothing->>'discount')::numeric, 'FM999,999,999,990'), g->>'sentence'), 2000),
               '/dashboard/analytics/margin-map#discount-doctor', 'discdoc:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tid and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      raise warning 'discount_doctor_notify_all: company % skipped: %', t.tid, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.dd_num(text), analytics.dd_lines(uuid, date, date), analytics.dd_build(uuid, date, int),
  analytics.discount_doctor_notify_all() from public, anon, authenticated;
revoke all on function analytics.discount_doctor(uuid, int) from public, anon;
grant execute on function analytics.discount_doctor(uuid, int) to authenticated;

select cron.schedule('discount-doctor-monthly', '45 6 1 * *', 'select analytics.discount_doctor_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'discount-doctor-monthly');
