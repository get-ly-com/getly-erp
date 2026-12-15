-- 6560 Customer Price Erosion.
--
-- Discount Doctor (5710) shows what a discount cost on one sale and Price Creep (5330) watches what SUPPLIERS charge. Nothing
-- watches the slow slide on the selling side: a customer who paid 10.00 an item in January, 9.60 in April and 9.10 in
-- September, one small concession at a time, each of which looked harmless. This finds those customer-and-item pairs and adds
-- up the revenue (which is margin, because the cost of the goods did not fall with the price) given up. Rules only, no AI,
-- read only, no new tables.
--
-- Sales lines come from two places, the same two the Discount Doctor uses: till/shop orders (commerce.orders + order_lines;
-- paid, packed or shipped; only orders in the company's base currency, because an order carries no exchange rate) and invoices
-- (sent, part-paid or paid) that no order points at, converted by the invoice's exchange rate. A line's realised price is its
-- price after its own discount and its share of any order-level discount. Lines with a realised price of zero are giveaways,
-- not prices, so they are left to the free-goods checks. Walk-in orders with no customer cannot be followed and are skipped.
--
-- The rule (constants are at the top of analytics.cpe_build), per customer and item over the last 12 months (90 to 730 allowed):
--   enough history   at least 4 different days on which the customer bought the item
--   how it is read   one price per day (quantity-weighted). The earlier half of the days is the baseline, the later half is
--                    "now" (the middle day of an odd count is left out)
--   keeps falling    now is at least 3% under the baseline AND the price stepped down on at least 2 consecutive days, more
--                    often than it stepped up (a step is a move of more than 0.5%). One cheap day that recovers is not erosion.
--   not just a list-price cut   if every other customer's price for the item fell by 70% or more of this customer's fall
--                    (3 or more lines from others in each half of the year), it is the company's own price change, so it is
--                    set aside as 'list_price'
--   bigger orders    if the customer now buys 25% or more per day than before, the lower price is a volume price: shown, labelled
--                    'bigger_orders', and left out of the money total and the alerts
--   cause shown      'discounts' when the price before discount held (till/shop orders) but the price paid fell, otherwise 'price_drift'
-- Money lost = quantity bought in the "now" half x (baseline price - now price). Where the item has an average cost
-- (inventory.items.avg_cost, the same cost the Margin Map uses) the margin before and after, and whether it is now below cost, are shown.
-- Owners, admins and accountants only (analytics.ceo_role), like the CEO view.

-- Text to number, for invoice line json
create or replace function analytics.cpe_num(p text)
returns numeric language sql immutable set search_path to '' as $$
  select case when p ~ '^-?[0-9]+(\.[0-9]+)?$' then p::numeric else 0 end
$$;

-- Every sales line with a price in a date range (base currency)
create or replace function analytics.cpe_lines(p_tenant uuid, p_from date, p_to date)
returns table (customer_id uuid, customer_name text, d date, item_key text, item_id uuid, item_name text,
               qty numeric, price numeric, list_price numeric)
language sql stable security definer set search_path to '' as $$
  with base as (select coalesce(accounting.base_currency(p_tenant), 'USD') cur),
  o as (
    select o.id, o.customer_id, o.customer_name, o.created_at::date d, o.discount
      from commerce.orders o, base
     where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.customer_id is not null
       and o.created_at::date between p_from and p_to and o.currency = base.cur),
  agg as (
    select l.order_id, sum(l.quantity * l.unit_price) sg, sum(l.discount) sd
      from commerce.order_lines l join o on o.id = l.order_id where l.tenant_id = p_tenant group by l.order_id),
  ord as (
    select o.customer_id, o.customer_name, o.d,
           case when l.item_id is not null then 'item:' || l.item_id else 'text:' || lower(btrim(l.name)) end k,
           l.item_id, l.name nm, l.quantity::numeric q,
           (l.quantity * l.unit_price - l.discount
            - case when a.sg > 0 then greatest(o.discount - a.sd, 0) * (l.quantity * l.unit_price) / a.sg else 0 end) / l.quantity p,
           l.unit_price lp
      from o join agg a on a.order_id = o.id
      join commerce.order_lines l on l.order_id = o.id and l.tenant_id = p_tenant
     where l.unit_price > 0),
  inv as (
    select i.customer_id, i.customer_name, coalesce(i.invoice_date, i.created_at::date) d,
           case when coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$' then 'item:' || lower(x.l->>'item_id')
                else 'text:' || lower(btrim(coalesce(x.l->>'description', ''))) end k,
           case when coalesce(x.l->>'item_id', '') ~ '^[0-9a-f-]{36}$' then (x.l->>'item_id')::uuid end item_id,
           nullif(btrim(coalesce(x.l->>'description', '')), '') nm,
           analytics.cpe_num(x.l->>'quantity') q,
           analytics.cpe_num(x.l->>'unit_price') * coalesce(nullif(i.exchange_rate, 0), 1) p,
           analytics.cpe_num(x.l->>'unit_price') * coalesce(nullif(i.exchange_rate, 0), 1) lp
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x(l)
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0 and i.customer_id is not null
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
       and (coalesce(x.l->>'item_id', '') <> '' or length(btrim(coalesce(x.l->>'description', ''))) > 0))
  select * from ord where p > 0 and q > 0
  union all
  select * from inv where p > 0 and q > 0
$$;

-- The whole answer for one company. No role check: callers are customer_price_erosion (checks) and the daily job.
create or replace function analytics.cpe_build(p_tenant uuid, p_today date default current_date, p_days int default 365, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_days constant int := 4;            -- different days the customer bought the item
  c_min_drop constant numeric := 0.03;     -- "now" at least 3% under the baseline
  c_flat constant numeric := 0.005;        -- a day-to-day move under 0.5% is not a step
  c_bigger constant numeric := 1.25;       -- 25% more bought per day = a volume price
  c_market constant numeric := 0.7;        -- others fell by 70% or more of this fall = a list-price change
  c_market_lines constant int := 3;        -- lines from other customers needed in each half to say so
  v_days int := least(greatest(coalesce(p_days, 365), 90), 730);
  v_limit int := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_from date;
  v_mid date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_foreign int;
  v_out jsonb;
begin
  v_from := p_today - v_days;
  v_mid := v_from + v_days / 2;
  select count(*)::int into v_foreign
    from commerce.orders o
   where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.customer_id is not null
     and o.created_at::date between v_from and p_today and o.currency <> v_cur;

  with ln as (select * from analytics.cpe_lines(p_tenant, v_from, p_today)),
  dayp as (
    select l.customer_id, l.item_key, l.d, sum(l.qty) q, sum(l.qty * l.price) / sum(l.qty) p, sum(l.qty * l.list_price) / sum(l.qty) lp
      from ln l group by l.customer_id, l.item_key, l.d),
  rk as (
    select dp.*, row_number() over w rn, count(*) over (partition by dp.customer_id, dp.item_key) n, lag(dp.p) over w prev
      from dayp dp window w as (partition by dp.customer_id, dp.item_key order by dp.d)),
  agg as (
    select r.customer_id, r.item_key, r.n, r.n / 2 h, min(r.d) first_on, max(r.d) last_on,
           sum(r.q) filter (where r.rn <= r.n / 2) bq, sum(r.q * r.p) filter (where r.rn <= r.n / 2) bv,
           sum(r.q * r.lp) filter (where r.rn <= r.n / 2) bl,
           sum(r.q) filter (where r.rn > r.n - r.n / 2) rq, sum(r.q * r.p) filter (where r.rn > r.n - r.n / 2) rv,
           sum(r.q * r.lp) filter (where r.rn > r.n - r.n / 2) rl,
           count(*) filter (where r.prev is not null and r.p < r.prev * (1 - c_flat)) downs,
           count(*) filter (where r.prev is not null and r.p > r.prev * (1 + c_flat)) ups
      from rk r where r.n >= c_min_days group by r.customer_id, r.item_key, r.n),
  ihalf as (
    select l.item_key,
           sum(l.qty) filter (where l.d < v_mid) eq, sum(l.qty * l.price) filter (where l.d < v_mid) ev, count(*) filter (where l.d < v_mid) en,
           sum(l.qty) filter (where l.d >= v_mid) lq, sum(l.qty * l.price) filter (where l.d >= v_mid) lv, count(*) filter (where l.d >= v_mid) ln_
      from ln l group by l.item_key),
  chalf as (
    select l.customer_id, l.item_key,
           sum(l.qty) filter (where l.d < v_mid) eq, sum(l.qty * l.price) filter (where l.d < v_mid) ev, count(*) filter (where l.d < v_mid) en,
           sum(l.qty) filter (where l.d >= v_mid) lq, sum(l.qty * l.price) filter (where l.d >= v_mid) lv, count(*) filter (where l.d >= v_mid) ln_
      from ln l group by l.customer_id, l.item_key),
  info as (
    select distinct on (l.customer_id, l.item_key) l.customer_id, l.item_key, l.item_id, l.item_name, l.customer_name
      from ln l order by l.customer_id, l.item_key, l.d desc),
  sc as (
    select a.*, a.bv / a.bq bp, a.rv / a.rq rp, a.bl / a.bq blp, a.rl / a.rq rlp,
           (a.rq / a.h) / nullif(a.bq / a.h, 0) qty_ratio,
           1 - (a.rv / a.rq) / (a.bv / a.bq) drop_pct,
           -- what every other customer paid for the same item, early half and late half of the year
           case when h.en - coalesce(c.en, 0) >= c_market_lines and h.ln_ - coalesce(c.ln_, 0) >= c_market_lines
                     and h.eq - coalesce(c.eq, 0) > 0 and h.lq - coalesce(c.lq, 0) > 0
                then 1 - ((h.lv - coalesce(c.lv, 0)) / (h.lq - coalesce(c.lq, 0))) / ((h.ev - coalesce(c.ev, 0)) / (h.eq - coalesce(c.eq, 0))) end others_drop
      from agg a
      join ihalf h on h.item_key = a.item_key
      left join chalf c on c.customer_id = a.customer_id and c.item_key = a.item_key
     where a.bq > 0 and a.rq > 0 and a.bv > 0 and a.rv > 0),
  flagged as (
    select s.*,
           case when s.others_drop is not null and s.others_drop >= c_market * s.drop_pct then 'list_price'
                when s.qty_ratio >= c_bigger then 'bigger_orders'
                when s.rlp >= s.blp * 0.99 then 'discounts'
                else 'price_drift' end cause
      from sc s
     where s.downs >= 2 and s.downs > s.ups and s.drop_pct >= c_min_drop),
  rows_ as (
    select f.customer_id, f.item_key, f.cause, f.n, f.first_on, f.last_on, f.bp, f.rp, f.drop_pct,
           f.rq * (f.bp - f.rp) lost, f.rq, i.item_name, i.customer_name, i.item_id,
           nullif(it.avg_cost, 0) cost,
           (select coalesce(jsonb_agg(jsonb_build_object('on', z.d, 'price', round(z.p, 2)) order by z.d), '[]'::jsonb)
              from (select r.d, r.p from rk r where r.customer_id = f.customer_id and r.item_key = f.item_key order by r.d desc limit 8) z) series
      from flagged f
      join info i on i.customer_id = f.customer_id and i.item_key = f.item_key
      left join inventory.items it on it.tenant_id = p_tenant and it.id = i.item_id
     where f.cause <> 'list_price'),
  counted as (select * from rows_ where cause in ('discounts', 'price_drift')),
  cust as (
    select r.customer_id, coalesce(c.name, max(r.customer_name), 'Unnamed customer') cname,
           sum(r.lost) filter (where r.cause in ('discounts', 'price_drift')) lost,
           count(*) filter (where r.cause in ('discounts', 'price_drift'))::int n_items
      from rows_ r left join accounting.customers c on c.id = r.customer_id and c.tenant_id = p_tenant
     group by r.customer_id, c.name
    having count(*) filter (where r.cause in ('discounts', 'price_drift')) > 0),
  top as (select * from cust order by lost desc, customer_id limit v_limit)
  select jsonb_build_object(
    'base', v_cur, 'as_of', p_today, 'days', v_days, 'foreign_orders_skipped', v_foreign,
    'checked', (select count(*)::int from agg),
    'customers_flagged', (select count(*)::int from cust),
    'items_flagged', (select count(*)::int from counted),
    'lost', coalesce((select round(sum(lost), 2) from counted), 0),
    'set_aside', jsonb_build_object(
       'list_price', (select count(*)::int from flagged where cause = 'list_price'),
       'bigger_orders', (select count(*)::int from flagged where cause = 'bigger_orders')),
    'sentence',
      case when not exists (select 1 from cust) then null
           else format('%s customer%s paying less per item than before, for %s item%s. Over the last %s days that gave up about %s of revenue; the goods cost the same, so it came straight off margin.',
                  (select count(*) from cust), case when (select count(*) from cust) = 1 then ' is' else 's are' end,
                  (select count(*) from counted), case when (select count(*) from counted) = 1 then '' else 's' end,
                  v_days, to_char((select round(sum(lost)) from counted), 'FM999,999,999,990')) end,
    'customers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'customer_id', t.customer_id, 'name', t.cname, 'lost', round(t.lost, 2), 'items_count', t.n_items,
        'items', (select jsonb_agg(jsonb_build_object(
            'item', coalesce(r.item_name, 'Item'), 'cause', r.cause, 'days_bought', r.n, 'first_on', r.first_on, 'last_on', r.last_on,
            'was', round(r.bp, 2), 'now', round(r.rp, 2), 'drop_pct', round(100 * r.drop_pct, 1), 'lost', round(r.lost, 2),
            'cost', round(r.cost, 2),
            'margin_was_pct', case when r.cost is not null then round(100 * (r.bp - r.cost) / r.bp, 1) end,
            'margin_now_pct', case when r.cost is not null then round(100 * (r.rp - r.cost) / r.rp, 1) end,
            'below_cost', coalesce(r.rp < r.cost, false), 'series', r.series) order by r.lost desc)
          from (select * from rows_ x where x.customer_id = t.customer_id order by x.lost desc limit 5) r))
        order by t.lost desc, t.customer_id)
      from top t), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.customer_price_erosion(p_tenant uuid, p_days int default 365, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cpe_build(p_tenant, current_date, p_days, p_limit);
end $$;

-- Daily: tell the owners once a month when customers are paying less per item than before.
create or replace function analytics.cpe_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from commerce.orders o where o.tenant_id = m.tenant_id and o.created_at >= current_date - 400)
         or exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.invoice_date >= current_date - 400))
  loop
    begin
      g := analytics.cpe_build(t.tenant_id, current_date, 365, 3);
      if coalesce((g->>'customers_flagged')::int, 0) > 0 and coalesce((g->>'lost')::numeric, 0) > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'customers_flagged') || case when (g->>'customers_flagged')::int = 1 then ' customer is' else ' customers are' end || ' paying less per item than before',
               g->>'sentence', '/dashboard/analytics/customer-profit#price-erosion', 'price-erosion:' || v_key, 'insights'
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

revoke all on function analytics.cpe_num(text), analytics.cpe_lines(uuid, date, date), analytics.cpe_build(uuid, date, int, int),
  analytics.cpe_notify_all() from public, anon, authenticated;
revoke all on function analytics.customer_price_erosion(uuid, int, int) from public, anon;
grant execute on function analytics.customer_price_erosion(uuid, int, int) to authenticated;

select cron.schedule('price-erosion-daily', '18 11 * * *', 'select analytics.cpe_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'price-erosion-daily');
