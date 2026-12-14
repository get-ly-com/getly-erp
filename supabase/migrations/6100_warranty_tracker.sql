-- 6100 Warranty tracker.
--
-- Answers four questions a seller of products asks about warranties:
--   1. How many units did I sell that are still under warranty?
--   2. What are warranty claims costing me, product by product, and how often does each product come back?
--   3. Which warranties end in the next 30 and 60 days, and for which customer? (a chance to sell an extension)
--   4. Which product has a claim rate high enough to talk to the supplier about?
--
-- Nothing new is stored. Everything comes from tables that already exist:
--   units sold under warranty  inventory.serials (status 'sold', sold_on, warranty_end, customer_id). The warranty length per
--                              item is inventory.serial_items.warranty_months (set on Inventory > Serial numbers, 1590s), and
--                              the end date is stamped on each unit when it is sold. Returned units are not counted.
--   warranty claims            mfg.repairs where under_warranty is true (Repairs screen). Cancelled repairs and quotes that
--                              were never approved are not claims.
--   cost of a claim            parts_cost (stock cost of the parts used, booked when the repair is finished) plus the labour the
--                              company gave away: labour lines on a warranty repair are never invoiced, so their price is
--                              shown as "labour given", valued at the quoted rate. Open claims count as claims but cost 0 until
--                              the repair is finished.
--   claim rate                 claims in the window divided by units whose warranty was running at any time in the window
--                              (sold, not returned, warranty ends on or after the window start). Window = last 12 months.
-- Claims on a product that is not linked to an item are grouped under the product name written on the repair.
-- Rules only, no AI. Read only apart from the notification job. Owners, admins and accountants (analytics.ceo_role).
-- Companies that never record serial numbers or warranty repairs get status 'no_data' and the card stays hidden.

-- Finding the sold, still-counted units quickly
create index if not exists serials_warranty_ending on inventory.serials (tenant_id, warranty_end)
  where status = 'sold' and warranty_end is not null;

-- Warranty claims in a date range, one row per claim, with what each cost
create or replace function analytics.wt_claims(p_tenant uuid, p_from date, p_to date)
returns table (key text, item_id uuid, name text, status text, parts numeric, labour numeric)
language sql stable security definer set search_path to '' as $$
  select coalesce(r.item_id::text, 'n:' || lower(btrim(coalesce(r.product_name, 'Unknown product')))),
         r.item_id, coalesce(i.name, nullif(btrim(r.product_name), ''), 'Unknown product'), r.status,
         case when r.status in ('repaired', 'invoiced', 'done') then r.parts_cost else 0 end,
         case when r.status in ('repaired', 'invoiced', 'done') then
           coalesce((select sum(l.quantity * l.unit_price) from mfg.repair_lines l
                      where l.repair_id = r.id and l.kind = 'labour'), 0) else 0 end
    from mfg.repairs r
    left join inventory.items i on i.id = r.item_id
   where r.tenant_id = p_tenant and r.under_warranty
     and r.status in ('approved', 'in_repair', 'repaired', 'invoiced', 'done')
     and r.created_at::date between p_from and p_to
$$;

create or replace function analytics.wt_build(p_tenant uuid, p_today date, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := (p_today - make_interval(months => greatest(1, least(coalesce(p_months, 12), 36))))::date;
  c_high_rate constant numeric := 10;   -- percent of covered units that came back for a warranty claim
  c_high_min  constant int := 3;        -- and at least this many claims, so one claim on two units is not an alarm
  v_cur text;
  v_units int; v_in_warranty int; v_sold_window int; v_end30 int; v_end60 int;
  v_claims int; v_open int; v_parts numeric; v_labour numeric;
  v_products jsonb; v_expiring jsonb; v_high int; v_tracking int; v_status text; v_sentence text;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  -- Units: sold, kept by the customer, with a warranty end date
  select count(*) filter (where s.warranty_end >= v_from),
         count(*) filter (where s.warranty_end >= p_today),
         count(*) filter (where s.sold_on >= v_from),
         count(*) filter (where s.warranty_end between p_today and p_today + 30),
         count(*) filter (where s.warranty_end between p_today and p_today + 60)
    into v_units, v_in_warranty, v_sold_window, v_end30, v_end60
    from inventory.serials s
   where s.tenant_id = p_tenant and s.status = 'sold' and s.sold_on is not null
     and s.warranty_end is not null and s.sold_on <= p_today;

  select count(*) into v_tracking from inventory.serial_items i where i.tenant_id = p_tenant and i.warranty_months > 0;

  -- Claims in the window with what each cost
  select count(*), count(*) filter (where status in ('approved', 'in_repair')), coalesce(sum(parts), 0), coalesce(sum(labour), 0)
    into v_claims, v_open, v_parts, v_labour from analytics.wt_claims(p_tenant, v_from, p_today);

  -- By product: covered units against claims, cost, and a flag when the rate is high
  with u as (
    select s.item_id::text as key, count(*) as units
      from inventory.serials s
     where s.tenant_id = p_tenant and s.status = 'sold' and s.sold_on is not null and s.warranty_end is not null
       and s.sold_on <= p_today and s.warranty_end >= v_from
     group by s.item_id
  ), c as (
    select key, min(name) as name, min(item_id::text)::uuid as item_id, count(*) as claims,
           count(*) filter (where status in ('approved', 'in_repair')) as open_claims,
           sum(parts) as parts, sum(labour) as labour
      from analytics.wt_claims(p_tenant, v_from, p_today) group by key
  ), j as (
    select coalesce(c.key, u.key) as key, coalesce(c.item_id, u.key::uuid) as item_id,
           coalesce(c.name, i.name, 'Unknown product') as name,
           coalesce(u.units, 0) as units, coalesce(c.claims, 0) as claims, coalesce(c.open_claims, 0) as open_claims,
           coalesce(c.parts, 0) as parts, coalesce(c.labour, 0) as labour
      from c full join u on u.key = c.key
      left join inventory.items i on i.id::text = u.key
  ), r as (
    select j.*, case when j.units > 0 then round(j.claims * 100.0 / j.units, 1) end as rate,
           (j.parts + j.labour) as cost
      from j where j.units > 0 or j.claims > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_id', x.item_id, 'name', x.name, 'units', x.units, 'claims', x.claims, 'open_claims', x.open_claims,
           'claim_rate', x.rate, 'parts_cost', round(x.parts, 2), 'labour_given', round(x.labour, 2),
           'cost', round(x.cost, 2), 'cost_per_claim', case when x.claims - x.open_claims > 0 then round(x.cost / (x.claims - x.open_claims), 2) end,
           'high', x.rate is not null and x.rate >= c_high_rate and x.claims >= c_high_min
         ) order by x.cost desc, x.claims desc, x.name), '[]'::jsonb),
         count(*) filter (where x.rate is not null and x.rate >= c_high_rate and x.claims >= c_high_min)
    into v_products, v_high
    from (select * from r order by r.cost desc, r.claims desc, r.name limit 20) x;

  -- Warranties ending in the next 60 days, soonest first, with who to call
  select coalesce(jsonb_agg(jsonb_build_object(
           'serial_id', e.id, 'item_id', e.item_id, 'item', e.item_name, 'serial', e.serial,
           'customer_id', e.customer_id, 'customer', e.customer_name, 'email', e.email,
           'sold_on', e.sold_on, 'warranty_end', e.warranty_end, 'days_left', e.warranty_end - p_today,
           'window', case when e.warranty_end - p_today <= 30 then 30 else 60 end,
           'claims_on_unit', e.claims,
           'offer', case
             when e.claims >= 2 then 'This unit has needed ' || e.claims || ' warranty repairs. Offer an extension or a service plan before it ends.'
             when e.claims = 1 then 'One warranty repair so far. Offer an extension before it ends.'
             else 'No claims so far. Offer an extended warranty before it ends.' end
         ) order by e.warranty_end, e.item_name, e.serial), '[]'::jsonb)
    into v_expiring
    from (
      select s.id, s.item_id, i.name as item_name, s.serial, s.customer_id, cu.name as customer_name, cu.email,
             s.sold_on, s.warranty_end,
             (select count(*) from mfg.repairs r where r.tenant_id = p_tenant and r.under_warranty
                 and r.status in ('approved', 'in_repair', 'repaired', 'invoiced', 'done')
                 and upper(r.serial) = upper(s.serial)) as claims
        from inventory.serials s
        join inventory.items i on i.id = s.item_id
        left join accounting.customers cu on cu.id = s.customer_id
       where s.tenant_id = p_tenant and s.status = 'sold' and s.warranty_end between p_today and p_today + 60
       order by s.warranty_end, i.name, s.serial limit 50
    ) e;

  v_status := case when v_units = 0 and v_claims = 0 then 'no_data'
                   when v_high > 0 then 'high_claims'
                   when v_end30 > 0 then 'ending_soon'
                   else 'ok' end;

  v_sentence := case v_status
    when 'no_data' then 'No units have been sold with a warranty and no warranty repairs are recorded yet.'
    else format('%s unit%s still under warranty. %s warranty claim%s in the last %s months cost %s%s.%s%s',
           v_in_warranty, case when v_in_warranty = 1 then ' is' else 's are' end,
           v_claims, case when v_claims = 1 then '' else 's' end, greatest(1, least(coalesce(p_months, 12), 36)),
           to_char(round(v_parts + v_labour), 'FM999,999,999,990'), case when v_labour > 0 then ' (parts plus labour given)' else ' in parts' end,
           case when v_end30 > 0 then format(' %s warrant%s end%s within 30 days.', v_end30, case when v_end30 = 1 then 'y' else 'ies' end, case when v_end30 = 1 then 's' else '' end) else '' end,
           case when v_high > 0 then format(' %s product%s need%s a look: claim rate is %s%% or more.', v_high, case when v_high = 1 then '' else 's' end, case when v_high = 1 then 's' else '' end, c_high_rate) else '' end) end;

  return jsonb_build_object(
    'status', v_status, 'currency', v_cur, 'today', p_today, 'window_from', v_from,
    'months', greatest(1, least(coalesce(p_months, 12), 36)),
    'units_covered', v_units, 'units_in_warranty', v_in_warranty, 'units_sold_in_window', v_sold_window,
    'ending_30', v_end30, 'ending_60', v_end60,
    'claims', v_claims, 'open_claims', v_open, 'parts_cost', round(v_parts, 2), 'labour_given', round(v_labour, 2),
    'claim_cost', round(v_parts + v_labour, 2),
    'claim_rate', case when v_units > 0 then round(v_claims * 100.0 / v_units, 1) end,
    'high_rate_products', v_high, 'high_rate_pct', c_high_rate, 'high_rate_min_claims', c_high_min,
    'items_with_warranty_setting', v_tracking,
    'products', v_products, 'expiring', v_expiring, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.warranty_tracker(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.wt_build(p_tenant, current_date, p_months);
end $$;

-- Daily: tell the owners once a week when warranties end within 30 days, and once a month per product with a high claim rate.
create or replace function analytics.warranty_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; p jsonb; n int := 0;
  v_week text := to_char(current_date, 'IYYY-"W"IW'); v_month text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct s.tenant_id from inventory.serials s
     where s.status = 'sold' and s.warranty_end >= current_date - 365
  loop
    begin
      g := analytics.wt_build(t.tenant_id, current_date, 12);
      if g->>'status' = 'no_data' then continue; end if;
      if (g->>'ending_30')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'ending_30') || ' warrant' || case when (g->>'ending_30')::int = 1 then 'y ends' else 'ies end' end || ' within 30 days',
               'Call these customers before the cover ends and offer an extension.',
               '/dashboard/manufacturing/repairs#warranty', 'warranty:ending:' || v_week, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
      for p in select x from jsonb_array_elements(g->'products') x where (x->>'high')::boolean loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (p->>'name') || ' keeps coming back under warranty',
               format('%s warranty claims on %s covered units (%s%%) in the last 12 months. Cost so far %s. Worth raising with the supplier.',
                      p->>'claims', p->>'units', p->>'claim_rate', to_char(round((p->>'cost')::numeric), 'FM999,999,999,990')),
               '/dashboard/manufacturing/repairs#warranty',
               'warranty:rate:' || coalesce(p->>'item_id', p->>'name') || ':' || v_month, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.wt_claims(uuid, date, date), analytics.wt_build(uuid, date, int), analytics.warranty_notify_all() from public, anon, authenticated;
revoke all on function analytics.warranty_tracker(uuid, int) from public, anon;
grant execute on function analytics.warranty_tracker(uuid, int) to authenticated;

select cron.schedule('warranty-tracker-daily', '0 9 * * *', 'select analytics.warranty_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'warranty-tracker-daily');
