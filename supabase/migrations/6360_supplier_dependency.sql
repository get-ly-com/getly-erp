-- 6360 Supplier dependency map.
--
-- What the company would lose if one supplier, one country or one city stopped supplying it. Three views, last 12 months:
--   * Single-source items: stock items bought from exactly one supplier (on 2 or more purchase documents), with the sales
--     value that rides on them and the supplier's risk colour.
--   * Spend share per supplier, and spend by country and by city.
--   * Warnings when sales depend on a red-rated supplier, on too many single-source items, or on one place.
--
-- Nothing is re-worked, nothing is stored. What is reused:
--   * Supplier score and risk colour, and each supplier's 12-month billed spend: procure.supplier_scorecard (1633, 5610).
--     No second score is made, and the spend share is that spend over the total of all suppliers.
--   * What was bought, from whom, in base currency: procure._purchase_prices (5330, also used by the Buy price benchmark 6050).
--   * Units sold: the same stock-out rule as "What if this supplier is late?" (1593): stock movements out, not transfers,
--     not stock counts, not the transit location. Sales value is those units at the item's current price.
-- What is NOT repeated: the Supplier scorecard (5610) lists backups per supplier, and the Concentration alarm (5760) already warns
-- when one supplier is over 40% of buying and counts single-supplier items by spend. This adds the per-item list with sales
-- value at risk, the place view, and a monthly warning on those; it sends no "top supplier share" warning of its own (5760 does)
-- and only marks the share in the table with the same 40% limit.
--
-- Places. accounting.vendors has no country or city column, so none is invented:
--   * country is the one on the supplier's tax profile (accounting.wht_vendor_profiles.country), when filled in;
--   * city is read from the supplier's address: the second comma-separated part ("12 Dock Rd, Oakland, CA" gives Oakland),
--     left out when that part is empty or starts with a digit. Spend with no place on file is shown as its own line, and the
--     place warning is measured against ALL spend, so missing data can never make a place look more concentrated than it is.
-- Rules only, no AI. Owners, admins and accountants only (analytics.ceo_role), like the CEO view.

-- The named constants
create or replace function analytics.sd_limits()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object(
    'min_item_docs', 2,          -- purchase documents needed before an item counts as single-source (one-off buys are not a pattern)
    'top_supplier_pct', 40,      -- same limit as the Concentration alarm (5760); only marks the table here
    'single_sales_pct', 25,      -- warn when single-source items carry more than this share of sales value
    'place_pct', 60,             -- warn when one country or city holds more than this share of all spend
    'min_place_suppliers', 2,    -- a place with one supplier is that supplier's concentration, not a place concentration
    'min_bills', 3,              -- bills needed in the year before a share limit can fire
    'item_rows', 50, 'supplier_rows', 50, 'place_rows', 8)
$$;

-- Country and city per supplier (see the note on places above)
create or replace function analytics.sd_vendor_place(p_tenant uuid)
returns table (vendor_id uuid, country text, city text)
language sql stable security definer set search_path to '' as $$
  select v.id,
         nullif(upper(btrim(w.country)), ''),
         (select case when z.s is null or z.s = '' or z.s ~ '^[0-9]' then null else initcap(lower(z.s)) end
            from (select btrim((string_to_array(v.address, ','))[2]) s) z)
    from accounting.vendors v
    left join accounting.wht_vendor_profiles w on w.vendor_id = v.id and w.tenant_id = p_tenant
   where v.tenant_id = p_tenant
$$;

-- Units sold and their value, per item, over the last 12 months (stock-out rule of 1593)
create or replace function analytics.sd_item_sales(p_tenant uuid, p_today date)
returns table (item_id uuid, units numeric, value numeric)
language sql stable security definer set search_path to '' as $$
  select m.item_id, sum(-m.change)::numeric, round(sum(-m.change) * coalesce(i.price, 0), 2)
    from inventory.movements m
    join inventory.items i on i.id = m.item_id and i.tenant_id = p_tenant
   where m.tenant_id = p_tenant and m.change < 0 and m.transfer_id is null and m.count_id is null
     and m.location_id is distinct from coalesce((select l.id from inventory.locations l where l.tenant_id = p_tenant and l.kind = 'transit' limit 1),
                                                 '00000000-0000-0000-0000-000000000000'::uuid)
     and m.created_at > p_today - 365 and m.created_at < p_today + 1
   group by m.item_id, i.price
$$;

-- Every stock item bought in the last 12 months: how many suppliers, how many documents, what was spent, and the latest supplier
create or replace function analytics.sd_item_sources(p_tenant uuid, p_today date)
returns table (item_id uuid, vendors int, docs int, spend numeric, last_bought date, vendor_id uuid)
language sql stable security definer set search_path to '' as $$
  select pp.item_id, count(distinct pp.vendor_id)::int, count(distinct pp.doc_id)::int,
         round(sum(pp.qty * pp.unit_price), 2), max(pp.bought_on),
         (array_agg(pp.vendor_id order by pp.bought_on desc, pp.doc_id))[1]
    from procure._purchase_prices(p_tenant) pp
   where pp.bought_on > p_today - 365 and pp.bought_on <= p_today and pp.vendor_id is not null
   group by pp.item_id
$$;

-- The whole answer for one company. No role check: callers are supplier_dependency (checks) and the monthly job, which
-- runs as the owner because the supplier scorecard checks the caller.
create or replace function analytics.sd_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  lim jsonb := analytics.sd_limits();
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_bills int; v_out jsonb; v_warn jsonb := '[]'::jsonb; v_sum jsonb; p jsonb; v_names text; v_seen numeric[] := '{}';
begin
  select count(*) into v_bills from accounting.bills b
   where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > p_today - 365 and b.bill_date <= p_today;

  with s as (
    select sc.vendor_id, sc.name, sc.score, sc.risk_level risk, coalesce(sc.spend, 0) spend, pl.country, pl.city
      from procure.supplier_scorecard(p_tenant) sc
      left join analytics.sd_vendor_place(p_tenant) pl on pl.vendor_id = sc.vendor_id
  ), tot as (
    select coalesce(sum(spend), 0) spend from s
  ), src as (
    select x.* from analytics.sd_item_sources(p_tenant, p_today) x
      join inventory.items i on i.id = x.item_id and i.tenant_id = p_tenant
  ), sales as (
    select * from analytics.sd_item_sales(p_tenant, p_today)
  ), single as (
    select src.item_id, i.name item_name, i.sku, src.vendor_id, src.docs, src.spend, src.last_bought,
           coalesce(sl.units, 0) units, coalesce(sl.value, 0) sales_value,
           s.name vendor_name, s.score, s.risk
      from src
      join inventory.items i on i.id = src.item_id and i.tenant_id = p_tenant
      left join sales sl on sl.item_id = src.item_id
      left join s on s.vendor_id = src.vendor_id
     where src.vendors = 1 and src.docs >= (lim->>'min_item_docs')::int
  ), per_vendor as (
    select vendor_id, count(*) items, sum(sales_value) sales_value from single group by 1
  ), sup as (
    select s.*, case when t.spend > 0 then round(100 * s.spend / t.spend, 1) end share_pct,
           coalesce(pv.items, 0) single_items, coalesce(pv.sales_value, 0) single_sales
      from s cross join tot t left join per_vendor pv on pv.vendor_id = s.vendor_id
     where s.spend > 0 or pv.items > 0
  ), places as (
    select 'country' kind, s.country place, count(*) n, sum(s.spend) spend, count(*) filter (where s.risk = 'red') reds,
           (array_agg(s.name order by s.spend desc))[1:3] names
      from s where s.spend > 0 and s.country is not null group by s.country
    union all
    select 'city', s.city, count(*), sum(s.spend), count(*) filter (where s.risk = 'red'),
           (array_agg(s.name order by s.spend desc))[1:3]
      from s where s.spend > 0 and s.city is not null group by s.city
  )
  select jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'bills', v_bills,
    'summary', jsonb_build_object(
      'suppliers', (select count(*) from s where spend > 0),
      'spend', round((select spend from tot), 2),
      'items_bought', (select count(*) from src),
      'single_items', (select count(*) from single),
      'single_pct', case when (select count(*) from src) > 0 then round(100.0 * (select count(*) from single) / (select count(*) from src), 1) end,
      'single_spend', round(coalesce((select sum(spend) from single), 0), 2),
      'sales_total', round(coalesce((select sum(value) from sales), 0), 2),
      'sales_at_risk', round(coalesce((select sum(sales_value) from single), 0), 2),
      'sales_at_risk_pct', case when coalesce((select sum(value) from sales), 0) > 0
                            then round(100 * coalesce((select sum(sales_value) from single), 0) / (select sum(value) from sales), 1) end,
      'red_items', (select count(*) from single where risk = 'red'),
      'red_sales', round(coalesce((select sum(sales_value) from single where risk = 'red'), 0), 2),
      'red_suppliers', (select string_agg(distinct vendor_name, ', ') from single where risk = 'red'),
      'unscored_items', (select count(*) from single where risk is null),
      'country_known_pct', case when (select spend from tot) > 0 then round(100 * coalesce((select sum(spend) from s where country is not null), 0) / (select spend from tot), 1) end,
      'city_known_pct', case when (select spend from tot) > 0 then round(100 * coalesce((select sum(spend) from s where city is not null), 0) / (select spend from tot), 1) end),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
        'item_id', z.item_id, 'item', z.item_name, 'sku', z.sku, 'vendor_id', z.vendor_id, 'supplier', z.vendor_name,
        'score', z.score, 'risk', z.risk, 'purchases', z.docs, 'spend', z.spend, 'last_bought', z.last_bought,
        'units_sold', z.units, 'sales_value', z.sales_value)
        order by (z.risk = 'red') desc nulls last, (z.risk = 'yellow') desc nulls last, z.sales_value desc, z.spend desc, z.item_id), '[]'::jsonb)
        from (select * from single order by (risk = 'red') desc nulls last, (risk = 'yellow') desc nulls last, sales_value desc, spend desc, item_id
               limit (lim->>'item_rows')::int) z),
    'suppliers', (select coalesce(jsonb_agg(jsonb_build_object(
        'vendor_id', z.vendor_id, 'name', z.name, 'score', z.score, 'risk', z.risk, 'spend', round(z.spend, 2),
        'share_pct', z.share_pct, 'over_limit', coalesce(z.share_pct > (lim->>'top_supplier_pct')::numeric and v_bills >= (lim->>'min_bills')::int, false),
        'country', z.country, 'city', z.city, 'single_items', z.single_items, 'single_sales', round(z.single_sales, 2))
        order by z.spend desc, z.vendor_id), '[]'::jsonb)
        from (select * from sup order by spend desc, vendor_id limit (lim->>'supplier_rows')::int) z),
    'countries', (select coalesce(jsonb_agg(jsonb_build_object(
        'place', z.place, 'suppliers', z.n, 'spend', round(z.spend, 2), 'share_pct', round(100 * z.spend / nullif((select spend from tot), 0), 1),
        'red_suppliers', z.reds, 'top', to_jsonb(z.names)) order by z.spend desc, z.place), '[]'::jsonb)
        from (select * from places where kind = 'country' order by spend desc, place limit (lim->>'place_rows')::int) z),
    'cities', (select coalesce(jsonb_agg(jsonb_build_object(
        'place', z.place, 'suppliers', z.n, 'spend', round(z.spend, 2), 'share_pct', round(100 * z.spend / nullif((select spend from tot), 0), 1),
        'red_suppliers', z.reds, 'top', to_jsonb(z.names)) order by z.spend desc, z.place), '[]'::jsonb)
        from (select * from places where kind = 'city' order by spend desc, place limit (lim->>'place_rows')::int) z))
    into v_out;

  v_sum := v_out->'summary';

  -- Warning 1: sales that depend on a supplier rated red
  if (v_sum->>'red_items')::int > 0 and (v_sum->>'red_sales')::numeric > 0 then
    v_warn := v_warn || to_jsonb(format('%s item%s with %s of sales over the last 12 months %s bought only from a supplier rated red (%s). Find a second source before that supplier fails you.',
      v_sum->>'red_items', case when (v_sum->>'red_items')::int = 1 then '' else 's' end,
      round((v_sum->>'red_sales')::numeric), case when (v_sum->>'red_items')::int = 1 then 'is' else 'are' end, v_sum->>'red_suppliers'));
  end if;
  -- Warning 2: too much of sales value on single-source items
  if (v_sum->>'sales_at_risk_pct') is not null and (v_sum->>'sales_at_risk_pct')::numeric > (lim->>'single_sales_pct')::numeric then
    v_warn := v_warn || to_jsonb(format('%s of %s items you buy (%s%% of sales value) have only one supplier. If that supplier stops, those sales stop.',
      v_sum->>'single_items', v_sum->>'items_bought', v_sum->>'sales_at_risk_pct'));
  end if;
  -- Warning 3: one country or city holds most of the spend (several suppliers there, so it is a place and not one supplier).
  -- A city that holds exactly the spend of an already-reported country is the same finding, so it is not reported twice.
  if v_bills >= (lim->>'min_bills')::int then
    for p in
      select q.x from (
        select jsonb_set(c, '{kind}', '"country"') x, (c->>'share_pct')::numeric sp, 1 ord from jsonb_array_elements(v_out->'countries') c
        union all
        select jsonb_set(c, '{kind}', '"city"'), (c->>'share_pct')::numeric, 2 from jsonb_array_elements(v_out->'cities') c) q
       where q.sp > (lim->>'place_pct')::numeric and (q.x->>'suppliers')::int >= (lim->>'min_place_suppliers')::int
       order by q.ord, q.sp desc
    loop
      continue when (p->>'spend')::numeric = any (v_seen);
      v_seen := v_seen || (p->>'spend')::numeric;
      v_names := (select string_agg(t, ', ') from jsonb_array_elements_text(p->'top') t);
      v_warn := v_warn || to_jsonb(format('%s%% of your buying is from suppliers in one %s, %s (%s suppliers, led by %s). One strike, storm or border problem there hits most of your supply.',
        p->>'share_pct', p->>'kind', p->>'place', p->>'suppliers', v_names));
    end loop;
  end if;

  return v_out || jsonb_build_object('warnings', v_warn);
end $$;

-- What the card calls
create or replace function analytics.supplier_dependency(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sd_build(p_tenant, current_date);
end $$;

-- One row per company per month, so the monthly job can tell what is NEW (see supplier_dependency_notify_all)
create table if not exists analytics.supplier_dependency_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  snap_month date not null,
  red_items int not null default 0,
  red_sales numeric not null default 0,
  single_pct numeric,
  primary key (tenant_id, snap_month)
);
alter table analytics.supplier_dependency_snapshots enable row level security;
revoke all on analytics.supplier_dependency_snapshots from public, anon, authenticated;

-- Monthly: tell the owners only about what is new since last month's snapshot, never the same standing problem twice:
--   * red exposure: sales on single-source items of a red supplier reach red_notify_sales (1,000 in base currency) when last month
--     they were below it;
--   * the single-source share of sales value crosses 25% when it was at or below 25% last month.
-- A company with no earlier snapshot has nothing to compare with, so it is told only about red exposure of 1,000 or more.
-- Country and city warnings stay on the card; they are not sent.
create or replace function analytics.supplier_dependency_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; v jsonb; sm jsonb; pv record; n int := 0; k int; v_month date := date_trunc('month', current_date)::date;
  v_key text := to_char(current_date, 'YYYY-MM'); v_limit numeric := (analytics.sd_limits()->>'single_sales_pct')::numeric;
  v_red numeric; v_pct numeric; v_msgs text[]; v_new_red boolean; v_new_cross boolean;
begin
  delete from analytics.supplier_dependency_snapshots where snap_month < current_date - 800;
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.bill_date >= current_date - 365)
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      v := analytics.sd_build(t.tenant_id, current_date);
      sm := v->'summary';
      v_red := coalesce((sm->>'red_sales')::numeric, 0);
      v_pct := (sm->>'sales_at_risk_pct')::numeric;
      select p.red_sales, p.single_pct into pv from analytics.supplier_dependency_snapshots p
       where p.tenant_id = t.tenant_id and p.snap_month < v_month order by p.snap_month desc limit 1;

      v_new_red := v_red >= 1000 and (not found or pv.red_sales < 1000);
      v_new_cross := found and v_pct is not null and v_pct > v_limit and coalesce(pv.single_pct, 0) <= v_limit;
      v_msgs := '{}';
      if v_new_red then
        v_msgs := v_msgs || format('%s of sales are on %s item%s bought only from a supplier rated red (%s).',
          round(v_red), sm->>'red_items', case when (sm->>'red_items')::int = 1 then '' else 's' end, sm->>'red_suppliers');
      end if;
      if v_new_cross then
        v_msgs := v_msgs || format('%s%% of your sales value is now on items with only one supplier (it was %s%% last month).',
          v_pct, coalesce(pv.single_pct::text, '0'));
      end if;
      if array_length(v_msgs, 1) > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when v_new_red then 'New supplier dependency: sales on a high-risk supplier' else 'New supplier dependency: one-supplier items passed 25% of sales' end,
               array_to_string(v_msgs, ' '),
               '/dashboard/inventory/supplier-performance#dependency', 'supdep:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
      insert into analytics.supplier_dependency_snapshots (tenant_id, snap_month, red_items, red_sales, single_pct)
      values (t.tenant_id, v_month, coalesce((sm->>'red_items')::int, 0), v_red, v_pct)
      on conflict (tenant_id, snap_month) do update set red_items = excluded.red_items, red_sales = excluded.red_sales, single_pct = excluded.single_pct;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.sd_limits(), analytics.sd_vendor_place(uuid), analytics.sd_item_sales(uuid, date),
  analytics.sd_item_sources(uuid, date), analytics.sd_build(uuid, date), analytics.supplier_dependency_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.supplier_dependency(uuid) from public, anon;
grant execute on function analytics.supplier_dependency(uuid) to authenticated;

-- 10:12 UTC on the 1st of each month
select cron.schedule('supplier-dependency-monthly', '12 10 1 * *', 'select analytics.supplier_dependency_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-dependency-monthly');
