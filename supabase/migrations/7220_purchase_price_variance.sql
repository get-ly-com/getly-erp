-- 7220 Purchase Price Variance.
--
-- Every stock purchase line in the last p_days (default 90) compared with the price the company paid for the same item the time
-- before (any supplier, up to 365 days earlier). Where there was no earlier purchase the item's average cost (inventory.items.avg_cost)
-- is the reference; the item table has no separate standard cost column, so average cost stands in for "standard".
--   variance per line = (price paid - reference price) x quantity
--   extra paid        = sum of the positive variances (paid more than before)
--   saved             = sum of the negative variances (paid less than before)
-- Lines that moved less than p_min_pct (default 2%) are treated as no change. A line more than 3x above or below its reference
-- probably uses a different unit (a box against a single piece): it is shown as "check units" and left out of the totals.
-- Prices come from procure._purchase_prices (5330): approved or billed purchase orders plus bills without a PO, in base currency.
-- Reused, not rebuilt:
--   procure.price_creep (5330) / analytics.price_creep (5400)  one supplier's latest price against its own previous price
--   analytics.bp_build (6050)                                  different suppliers for the same item over a year
--   analytics.cd_build (6000)                                  stock average cost against the latest purchase price
-- This one adds up the money effect of every line in the period, up and down, across suppliers, so the variance is one total.
-- Rules only, no AI. Read only, no new tables, no record is changed. Owners, admins and accountants (analytics.ceo_role).
-- Function prefix pv7220_.

-- Every purchase line in the period with its reference price. No role check: callers are the RPC (checks) and the job.
create or replace function analytics.pv7220_lines(p_tenant uuid, p_days int default 90)
returns table (item_id uuid, vendor_id uuid, bought_on date, doc_id uuid, source text, qty numeric, unit_price numeric,
               ref_price numeric, ref_on date, ref_basis text)
language sql stable security definer set search_path to '' as $$
  with p as (
    select pp.*,
           lag(pp.unit_price) over w prev_price,
           lag(pp.bought_on) over w prev_on
      from procure._purchase_prices(p_tenant) pp
     where pp.bought_on between current_date - p_days - 365 and current_date
    window w as (partition by pp.item_id order by pp.bought_on, pp.doc_id, pp.unit_price)
  )
  select p.item_id, p.vendor_id, p.bought_on, p.doc_id, p.source, p.qty, p.unit_price,
         case when p.prev_on >= p.bought_on - 365 then p.prev_price else nullif(i.avg_cost, 0) end,
         case when p.prev_on >= p.bought_on - 365 then p.prev_on end,
         case when p.prev_on >= p.bought_on - 365 then 'last_price' when i.avg_cost > 0 then 'average_cost' end
    from p
    join inventory.items i on i.id = p.item_id and i.tenant_id = p_tenant
   where p.bought_on >= current_date - p_days
$$;

-- The whole report for one company
create or replace function analytics.pv7220_build(p_tenant uuid, p_days int default 90, p_min_pct numeric default 2)
returns jsonb language plpgsql volatile security definer set search_path to '' set client_min_messages to 'warning' as $$
declare v_items jsonb; v_vendors jsonb; v_sum jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
begin
  if p_days is null or p_days not between 7 and 365 then
    raise exception 'Pick a period between 7 and 365 days' using errcode = '22023';
  end if;
  if p_min_pct is null or p_min_pct not between 0 and 100 then
    raise exception 'Pick a price change between 0%% and 100%%' using errcode = '22023';
  end if;

  create temp table if not exists pv7220_tmp (item_id uuid, vendor_id uuid, bought_on date, doc_id uuid, source text, qty numeric,
    unit_price numeric, ref_price numeric, ref_on date, ref_basis text, pct numeric, variance numeric, check_units boolean) on commit drop;
  truncate pg_temp.pv7220_tmp;
  insert into pg_temp.pv7220_tmp
  select l.*, round((l.unit_price - l.ref_price) / l.ref_price * 100, 1),
         round((l.unit_price - l.ref_price) * l.qty, 2),
         l.unit_price > 3 * l.ref_price or l.unit_price * 3 < l.ref_price
    from analytics.pv7220_lines(p_tenant, p_days) l
   where l.ref_price > 0 and abs(l.unit_price - l.ref_price) / l.ref_price * 100 >= p_min_pct;

  select coalesce(jsonb_agg(x order by (x->>'extra')::numeric desc, (x->>'saved')::numeric), '[]'::jsonb) into v_items from (
    select jsonb_build_object(
      'item_id', t.item_id, 'item', coalesce(i.name, 'Unnamed item'), 'sku', i.sku, 'unit', i.unit,
      'lines', count(*), 'qty', round(sum(t.qty), 4),
      'extra', round(coalesce(sum(t.variance) filter (where t.variance > 0 and not t.check_units), 0), 2),
      'saved', round(coalesce(-sum(t.variance) filter (where t.variance < 0 and not t.check_units), 0), 2),
      'net', round(coalesce(sum(t.variance) filter (where not t.check_units), 0), 2),
      'check_units', bool_or(t.check_units),
      'worst', (select jsonb_build_object('vendor', v.name, 'bought_on', w.bought_on, 'paid', w.unit_price, 'ref', w.ref_price,
                         'ref_on', w.ref_on, 'basis', w.ref_basis, 'pct', w.pct, 'variance', w.variance, 'source', w.source)
                  from pg_temp.pv7220_tmp w left join accounting.vendors v on v.id = w.vendor_id
                 where w.item_id = t.item_id order by w.check_units, w.variance desc limit 1)) x
      from pg_temp.pv7220_tmp t left join inventory.items i on i.id = t.item_id
     group by t.item_id, i.name, i.sku, i.unit) z;
  -- keep only the 100 biggest by extra paid
  select coalesce(jsonb_agg(e), '[]'::jsonb) into v_items from (
    select e from jsonb_array_elements(v_items) e order by (e->>'extra')::numeric desc, (e->>'saved')::numeric desc limit 100) q;

  select coalesce(jsonb_agg(jsonb_build_object('vendor_id', s.vendor_id, 'vendor', coalesce(v.name, 'Unnamed supplier'),
           'lines', s.n, 'extra', s.extra) order by s.extra desc), '[]'::jsonb) into v_vendors
    from (select vendor_id, count(*) n, round(sum(variance), 2) extra from pg_temp.pv7220_tmp
           where variance > 0 and not check_units group by vendor_id order by 3 desc limit 5) s
    left join accounting.vendors v on v.id = s.vendor_id;

  select jsonb_build_object(
      'lines_checked', (select count(*) from analytics.pv7220_lines(p_tenant, p_days) l where l.ref_price > 0),
      'lines_up', count(*) filter (where variance > 0 and not check_units),
      'lines_down', count(*) filter (where variance < 0 and not check_units),
      'items_up', count(distinct item_id) filter (where variance > 0 and not check_units),
      'extra', round(coalesce(sum(variance) filter (where variance > 0 and not check_units), 0), 2),
      'saved', round(coalesce(-sum(variance) filter (where variance < 0 and not check_units), 0), 2),
      'net', round(coalesce(sum(variance) filter (where not check_units), 0), 2),
      'check_units', count(*) filter (where check_units))
    into v_sum from pg_temp.pv7220_tmp;

  return jsonb_build_object('currency', v_cur, 'days', p_days, 'min_pct', p_min_pct, 'from', current_date - p_days,
    'summary', v_sum, 'suppliers', v_vendors, 'items', v_items);
end $$;

-- What the card calls
create or replace function analytics.pv7220_variance(p_tenant uuid, p_days int default 90, p_min_pct numeric default 2)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.pv7220_build(p_tenant, p_days, p_min_pct);
end $$;

-- Daily 14:36 UTC: tell owners at most once a week when purchases in the last 30 days cost more than the price before.
create or replace function analytics.pv7220_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; s jsonb; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.bill_date >= current_date - 30)
         or exists (select 1 from accounting.purchase_orders o where o.tenant_id = m.tenant_id and o.order_date >= current_date - 30))
  loop
    begin
      g := analytics.pv7220_build(t.tenant_id, 30, 2);
      s := g->'summary';
      if (s->>'extra')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Paid ' || to_char((s->>'extra')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency') || ' more than the last price in 30 days',
               (s->>'lines_up') || ' purchase line' || case when (s->>'lines_up') = '1' then '' else 's' end || ' on '
                 || (s->>'items_up') || ' item' || case when (s->>'items_up') = '1' then '' else 's' end
                 || ' cost more than the time before. Lower prices saved ' || to_char((s->>'saved')::numeric, 'FM999,999,999,990') || '.',
               '/dashboard/inventory/price-rises#ppv', 'pv7220:' || to_char(current_date, 'IYYY-IW'), 'insights'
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

revoke all on function analytics.pv7220_lines(uuid, int), analytics.pv7220_build(uuid, int, numeric),
  analytics.pv7220_notify_all() from public, anon, authenticated;
revoke all on function analytics.pv7220_variance(uuid, int, numeric) from public, anon;
grant execute on function analytics.pv7220_variance(uuid, int, numeric) to authenticated;

select cron.schedule('pv7220-ppv-daily', '36 14 * * *', 'select analytics.pv7220_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pv7220-ppv-daily');
