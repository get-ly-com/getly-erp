-- 5680 Customer Value Map.
--
-- Profit per customer already exists (analytics.customer_profit, shown in the True Margin Map 5342), but it looks back
-- 12 months only and says nothing about what a customer is worth from here, or what to offer them next. This adds,
-- per customer, from invoices already booked (no new inputs, no AI):
--   lifetime revenue  all sent / part-paid / paid invoices, net of tax and credit notes, in the base currency
--   margin            reused from analytics.customer_profit (the True Margin Map's customer numbers), last 12 months
--   projected value   revenue over the next 1 to 3 years from how often they order and how long they have been a customer
--   tier              by projected lifetime value inside the company: champion (top 10%), core (next 20%), regular (next 40%), light
--   next best offer   products bought by other customers in the same tier that this customer has not bought
-- A daily job keeps one row per customer per day (tier, status, value) so the screen can show moves, and warns the
-- owner when a champion or core customer starts slipping.
--
-- Rules for projected value (all constants are in analytics.cv_compute):
--   orders a year = 365 / average days between orders (capped at 52); one order only = 1 a year
--   still buying?  active: last order within 1.5 gaps; slipping: within 3 gaps (counts half); lapsed: later (counts zero)
--                  (one order only: within 90 days active, within 365 slipping, later lapsed; a gap is never under 30 days)
--   years ahead   3 when they have been a customer a year or more, 2 for 90 days or more, otherwise 1
--   projected next = average order x orders a year x years ahead x (1, 0.5 or 0 by status)
--   projected lifetime value = lifetime revenue + projected next

create table if not exists analytics.customer_value_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  as_of date not null,
  tier text not null check (tier in ('champion', 'core', 'regular', 'light')),
  status text not null check (status in ('active', 'slipping', 'lapsed')),
  revenue numeric not null,
  projected_ltv numeric not null,
  primary key (tenant_id, customer_id, as_of)
);
create index if not exists customer_value_snapshots_day_idx on analytics.customer_value_snapshots (as_of);
alter table analytics.customer_value_snapshots enable row level security;
revoke all on analytics.customer_value_snapshots from public, anon, authenticated;

-- One row per customer with sales: value, status and tier. No role check (callers are the view and the daily job).
create or replace function analytics.cv_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, invoices int, first_on date, last_on date, tenure_days int, revenue numeric,
               avg_order numeric, orders_per_year numeric, status text, years_ahead int, projected_next numeric,
               projected_ltv numeric, tier text)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.id, i.customer_id, coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer') cname,
           coalesce(i.invoice_date, i.created_at::date) d,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) b, i.amount, i.subtotal
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) <= p_today),
  cn as (
    select c.invoice_id, sum(coalesce(nullif(c.base_amount, 0), c.amount)) v
      from accounting.credit_notes c join inv on inv.id = c.invoice_id
     where c.tenant_id = p_tenant and c.voided_at is null group by c.invoice_id),
  per as (
    select inv.customer_id, (array_agg(inv.cname order by inv.d desc))[1] cname, count(*)::int invoices,
           min(inv.d) first_on, max(inv.d) last_on,
           sum(inv.b * coalesce(nullif(inv.subtotal, 0), inv.amount) / inv.amount) - coalesce(sum(cn.v), 0) revenue
      from inv left join cn on cn.invoice_id = inv.id group by inv.customer_id),
  m as (
    select per.*, coalesce(c.name, per.cname) as cust_name, (p_today - per.first_on) as tenure,
           (p_today - per.last_on) as since_last,
           case when per.invoices > 1 then greatest((per.last_on - per.first_on)::numeric / (per.invoices - 1), 30) end as gap
      from per left join accounting.customers c on c.id = per.customer_id and c.tenant_id = p_tenant
     where per.revenue > 0),
  s as (
    select m.*,
           case when gap is null then case when since_last <= 90 then 'active' when since_last <= 365 then 'slipping' else 'lapsed' end
                else case when since_last <= 1.5 * gap then 'active' when since_last <= 3 * gap then 'slipping' else 'lapsed' end end as st,
           case when tenure >= 365 then 3 when tenure >= 90 then 2 else 1 end as yrs
      from m),
  p as (
    select s.*, case when gap is null then 1::numeric else least(365 / gap, 52) end as orders_yr,
           revenue / invoices as aov
      from s),
  q as (
    select p.*, p.aov * p.orders_yr * p.yrs * (case p.st when 'active' then 1 when 'slipping' then 0.5 else 0 end) as nxt
      from p),
  r as (
    select q.*, q.revenue + q.nxt as ltv,
           row_number() over (order by q.revenue + q.nxt desc, q.revenue desc, q.customer_id) as rn,
           count(*) over () as total
      from q)
  select r.customer_id, r.cust_name, r.invoices, r.first_on, r.last_on, r.tenure::int, round(r.revenue, 2),
         round(r.aov, 2), round(r.orders_yr, 2), r.st, r.yrs, round(r.nxt, 2), round(r.ltv, 2),
         case when (r.rn - 1)::numeric / r.total < 0.1 then 'champion'
              when (r.rn - 1)::numeric / r.total < 0.3 then 'core'
              when (r.rn - 1)::numeric / r.total < 0.7 then 'regular' else 'light' end
    from r
$$;

-- What the screen reads. Owners, admins and accountants only (same as the CEO view and the margin map).
create or replace function analytics.customer_value_map(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_today date := current_date;
  v_y0 date := current_date - 365;
  v_profit jsonb;
  v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  -- the True Margin Map's customer numbers (profit after cost of goods, shared costs, credits and late payment)
  v_profit := analytics.customer_profit(p_tenant);

  with cv as (select * from analytics.cv_compute(p_tenant, v_today)),
  -- same naming rule as customer_profit, so each of its rows can be matched back to a customer id
  names as (
    select i.customer_id, min(coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer')) pname
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > v_y0 and i.amount > 0
     group by i.customer_id),
  prof as (
    select x.customer, x.sales, x.profit, x.margin, x.cost_known_pct
      from jsonb_to_recordset(coalesce(v_profit->'customers', '[]'::jsonb))
           as x(customer text, sales numeric, profit numeric, margin numeric, cost_known_pct numeric)),
  mrg as (
    -- a name shared by two customers can't be matched safely, so those get no margin rather than a wrong one
    select n.customer_id, p.profit, p.margin, p.cost_known_pct
      from names n join prof p on p.customer = n.pname
     where (select count(*) from names n2 where n2.pname = n.pname) = 1 and (select count(*) from prof p2 where p2.customer = n.pname) = 1),
  -- products: stock item when the line names one, otherwise the line's own wording
  lines as (
    select i.customer_id,
           case when l->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then 'item:' || lower(l->>'item_id')
                else 'text:' || lower(btrim(coalesce(l->>'description', ''))) end pkey,
           coalesce(it.name, nullif(btrim(l->>'description'), '')) pname,
           coalesce((l->>'unit_price')::numeric, 0) * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) price_b
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
      left join inventory.items it on it.tenant_id = p_tenant
           and l->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and it.id = (l->>'item_id')::uuid
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) <= v_today
       and (l->>'item_id' is not null or length(btrim(coalesce(l->>'description', ''))) > 0)),
  bought as (select customer_id, pkey, max(pname) pname, avg(price_b) price_b from lines group by customer_id, pkey),
  tier_n as (select tier, count(*)::int n from cv group by tier),
  all_n as (select count(*)::int n from cv),
  tier_buy as (select cv.tier, b.pkey, max(b.pname) pname, count(*)::int buyers, avg(b.price_b) price_b
                 from bought b join cv on cv.customer_id = b.customer_id group by cv.tier, b.pkey),
  all_buy as (select b.pkey, max(b.pname) pname, count(*)::int buyers, avg(b.price_b) price_b
                from bought b join cv on cv.customer_id = b.customer_id group by b.pkey),
  -- peers = same tier; a tier with fewer than 2 other customers falls back to every other customer
  cand as (
    select c.customer_id, tb.pkey, tb.pname, tb.buyers, tb.price_b, tn.n - 1 peers, 'tier'::text basis
      from cv c join tier_n tn on tn.tier = c.tier and tn.n - 1 >= 2
      join tier_buy tb on tb.tier = c.tier and tb.buyers >= 2
     where not exists (select 1 from bought b where b.customer_id = c.customer_id and b.pkey = tb.pkey)
    union all
    select c.customer_id, ab.pkey, ab.pname, ab.buyers, ab.price_b, an.n - 1, 'everyone'
      from cv c join tier_n tn on tn.tier = c.tier and tn.n - 1 < 2
      cross join all_n an join all_buy ab on ab.buyers >= 2
     where not exists (select 1 from bought b where b.customer_id = c.customer_id and b.pkey = ab.pkey)),
  ranked as (
    select cand.*, row_number() over (partition by customer_id order by buyers desc, pname, pkey) rk from cand),
  offers as (
    select customer_id, jsonb_agg(jsonb_build_object('product', pname, 'buyers', buyers, 'peers', peers, 'basis', basis,
             'typical_price', round(price_b, 2)) order by rk) o
      from ranked where rk <= 3 group by customer_id),
  -- the tier this customer was in about a month ago, from the daily snapshots
  prev as (
    select distinct on (sn.customer_id) sn.customer_id, sn.tier, sn.status, sn.as_of
      from analytics.customer_value_snapshots sn
     where sn.tenant_id = p_tenant and sn.as_of <= v_today - 28
     order by sn.customer_id, sn.as_of desc),
  rows_ as (
    select cv.*, mrg.margin, mrg.profit, mrg.cost_known_pct, prev.tier prev_tier, prev.status prev_status, prev.as_of prev_on,
           coalesce(offers.o, '[]'::jsonb) offers,
           row_number() over (order by cv.projected_ltv desc, cv.revenue desc, cv.customer_id) rn
      from cv left join mrg on mrg.customer_id = cv.customer_id
      left join prev on prev.customer_id = cv.customer_id
      left join offers on offers.customer_id = cv.customer_id)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', v_today,
    'totals', jsonb_build_object('customers', count(*), 'revenue', coalesce(round(sum(revenue), 2), 0),
        'projected_next', coalesce(round(sum(projected_next), 2), 0), 'projected_ltv', coalesce(round(sum(projected_ltv), 2), 0),
        'slipping', count(*) filter (where status = 'slipping'), 'lapsed', count(*) filter (where status = 'lapsed'),
        'margin_pct', (v_profit->'totals'->>'margin')::numeric, 'cost_known_pct', (v_profit->'totals'->>'cost_known_pct')::numeric),
    'tiers', coalesce((select jsonb_agg(jsonb_build_object('tier', tier, 'customers', n, 'revenue', rev, 'projected_ltv', ltv,
                'share_pct', round(ltv / nullif(tot, 0) * 100, 1)) order by o)
                from (select g.*, sum(ltv) over () tot
                        from (select tier, case tier when 'champion' then 1 when 'core' then 2 when 'regular' then 3 else 4 end o,
                                     count(*) n, round(sum(revenue), 2) rev, round(sum(projected_ltv), 2) ltv from rows_ group by tier) g) z), '[]'::jsonb),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
        'id', customer_id, 'name', name, 'tier', tier, 'status', status, 'invoices', invoices, 'first_on', first_on, 'last_on', last_on,
        'tenure_days', tenure_days, 'revenue', revenue, 'avg_order', avg_order, 'orders_per_year', orders_per_year,
        'years_ahead', years_ahead, 'projected_next', projected_next, 'projected_ltv', projected_ltv,
        'margin_pct', margin, 'profit_12m', profit, 'cost_known_pct', cost_known_pct,
        -- only when most of their sales have a known cost, otherwise the margin is a guess
        'profit_projected', case when margin is not null and coalesce(cost_known_pct, 0) >= 50 then round(projected_next * margin / 100, 2) end,
        'tier_before', prev_tier, 'status_before', prev_status, 'compared_on', prev_on,
        'moved', case when prev_tier is null then null
                      when tier = prev_tier then 'same'
                      when array_position(array['champion','core','regular','light'], tier) < array_position(array['champion','core','regular','light'], prev_tier) then 'up'
                      else 'down' end,
        'offers', offers) order by rn) filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from rows_;
  return v_out;
end $$;

-- Daily: (returns how many warnings were written) write today's snapshot for every company with sales, then warn owners about champion / core customers who
-- have just started slipping or lapsed (compared with the latest earlier snapshot). One warning per customer per status.
create or replace function analytics.customer_value_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
            where i.status in ('sent', 'partial', 'paid') and i.amount > 0 loop
    begin
      insert into analytics.customer_value_snapshots (tenant_id, customer_id, as_of, tier, status, revenue, projected_ltv)
      select t.tenant_id, v.customer_id, current_date, v.tier, v.status, v.revenue, v.projected_ltv
        from analytics.cv_compute(t.tenant_id, current_date) v
      on conflict (tenant_id, customer_id, as_of) do update
        set tier = excluded.tier, status = excluded.status, revenue = excluded.revenue, projected_ltv = excluded.projected_ltv;

      for c in
        select v.customer_id, v.name, v.tier, v.status, v.revenue, v.last_on
          from analytics.cv_compute(t.tenant_id, current_date) v
         where v.tier in ('champion', 'core') and v.status in ('slipping', 'lapsed')
           and coalesce((select p.status from analytics.customer_value_snapshots p
                          where p.tenant_id = t.tenant_id and p.customer_id = v.customer_id and p.as_of < current_date
                          order by p.as_of desc limit 1), 'active') <> v.status
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case c.status when 'lapsed' then 'Top customer gone quiet: ' else 'Top customer slowing down: ' end || left(c.name, 150),
               left(c.name || ' is in your ' || c.tier || ' tier (' || round(c.revenue) || ' in sales so far) and last ordered on '
                    || to_char(c.last_on, 'FMDD Mon YYYY') || '. Call them before they are gone.', 2000),
               '/dashboard/crm#customer-value', 'custval:' || c.customer_id || ':' || c.status, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'customer_value_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  delete from analytics.customer_value_snapshots where as_of < current_date - 400;
  if failed > 0 then raise warning 'customer_value_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.cv_compute(uuid, date), analytics.customer_value_tick() from public, anon, authenticated;
revoke all on function analytics.customer_value_map(uuid, int) from public, anon;
grant execute on function analytics.customer_value_map(uuid, int) to authenticated;

select cron.schedule('customer-value-daily', '30 6 * * *', 'select analytics.customer_value_tick()')
 where not exists (select 1 from cron.job where jobname = 'customer-value-daily');
