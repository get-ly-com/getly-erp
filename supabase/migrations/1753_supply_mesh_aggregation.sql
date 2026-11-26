-- 1753: Supply Mesh Demand Aggregation
-- Pool orders across 1,350 industries and multiple companies for leverage

create table supply_mesh.demand_pools (
  id uuid primary key default gen_random_uuid(),

  -- What we're pooling
  material_code text not null,
  origin_country text not null,
  destination_country text not null,

  -- Time window
  start_date date not null,
  end_date date not null,

  -- Aggregated demand
  total_quantity numeric(15,3) not null,
  unit_of_measure text,

  -- Participating companies
  company_count int default 0,
  companies uuid[] default array[]::uuid[],

  -- Supplier negotiation leverage
  estimated_volume_discount_percent numeric(5,2),

  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index on supply_mesh.demand_pools(material_code, origin_country, destination_country);

alter table supply_mesh.demand_pools enable row level security;

create or replace function supply_mesh.create_demand_pool(
  p_material_code text,
  p_origin_country text,
  p_destination_country text,
  p_start_date date,
  p_end_date date
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_pool_id uuid;
  v_total_quantity numeric := 0;
  v_company_count int := 0;
  v_companies uuid[];
begin

  -- Find all open auctions matching these criteria across all tenants
  select
    coalesce(sum(a.quantity), 0),
    count(distinct a.tenant_id),
    array_agg(distinct a.tenant_id)
  into v_total_quantity, v_company_count, v_companies
  from supply_mesh.auctions a
  where a.material_code = p_material_code
    and a.origin_country = p_origin_country
    and a.destination_country = p_destination_country
    and a.required_date >= p_start_date
    and a.required_date <= p_end_date
    and a.status = 'open';

  if v_total_quantity = 0 then
    raise exception 'No matching open auctions found for pooling';
  end if;

  -- Create pool
  insert into supply_mesh.demand_pools (
    material_code, origin_country, destination_country,
    start_date, end_date,
    total_quantity, unit_of_measure,
    company_count, companies,
    estimated_volume_discount_percent
  ) values (
    p_material_code, p_origin_country, p_destination_country,
    p_start_date, p_end_date,
    v_total_quantity, 'units',
    v_company_count, v_companies,
    least(15, (v_total_quantity / 100)::numeric) -- Bigger orders = bigger discount
  ) returning id into v_pool_id;

  return v_pool_id;
end $$;

create or replace function supply_mesh.get_demand_aggregation_savings(
  p_material_code text,
  p_quantity numeric,
  p_origin_country text,
  p_destination_country text
)
returns table (
  estimated_unit_price numeric,
  base_unit_price numeric,
  discount_percent numeric,
  total_savings numeric,
  participating_companies int
)
language plpgsql security definer set search_path = ''
as $$
declare
  v_pool record;
  v_base_price numeric := 0;
  v_discount numeric := 0;
  v_new_price numeric := 0;
begin

  -- Find matching demand pool
  select * into v_pool from supply_mesh.demand_pools
  where material_code = p_material_code
    and origin_country = p_origin_country
    and destination_country = p_destination_country
    and start_date <= now()::date
    and end_date >= now()::date
  order by company_count desc
  limit 1;

  if v_pool is null then
    -- No pool, return baseline
    return query select
      100.0::numeric,
      100.0::numeric,
      0.0::numeric,
      0.0::numeric,
      0::int;
  else
    -- Estimate based on typical market prices
    v_base_price := 100.0; -- Placeholder
    v_discount := coalesce(v_pool.estimated_volume_discount_percent, 0);
    v_new_price := v_base_price * (1 - (v_discount / 100));

    return query select
      v_new_price,
      v_base_price,
      v_discount,
      (v_base_price - v_new_price) * p_quantity,
      v_pool.company_count;
  end if;
end $$;

-- Demand aggregation view: show what's available to pool
create or replace view supply_mesh.poolable_demand as
select
  a.material_code,
  a.origin_country,
  a.destination_country,
  count(*) as open_auction_count,
  sum(a.quantity) as total_quantity,
  count(distinct a.tenant_id) as company_count,
  min(a.required_date) as earliest_required_date,
  max(a.required_date) as latest_required_date,
  avg(sb.total_price / a.quantity) as avg_unit_price_bid,
  least(15, (sum(a.quantity) / 100))::numeric as estimated_discount_percent
from supply_mesh.auctions a
left join supply_mesh.supplier_bids sb on sb.auction_id = a.id
where a.status = 'open'
  and exists (select 1 from supply_mesh.suppliers s where s.id = any(a.preferred_suppliers) or a.preferred_suppliers is null)
group by a.material_code, a.origin_country, a.destination_country
having sum(a.quantity) > 100; -- Only show if significant volume

grant select on supply_mesh.poolable_demand to authenticated;
grant execute on function supply_mesh.create_demand_pool to authenticated;
grant execute on function supply_mesh.get_demand_aggregation_savings to authenticated;
