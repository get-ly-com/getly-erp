-- 8213 Logistics analytics.
--
-- One report over a date range from data the fleet pages already keep: completed trips (field.trips), fuel bought
-- (field.fuel_logs) and carrier bills (field.lg_freight_bills from 8211). Report only, nothing is written.
--
--   km             end_km - start_km on trips with both readings.
--   own cost       toll + driver + other cost on the trips, plus fuel bought in the range for the vehicles used.
--   carrier spend  carrier bills dated in the range (approved and open; disputed ones listed apart).
--   margin         trip revenue - own cost.  Cost per km = own cost / km.
--   by vehicle, by customer, by lane (origin to destination), by carrier.
--   flags          a lane or vehicle with negative margin, or cost per km 25%+ above the fleet average, gets a Why?.

create or replace function field.lg_analytics(p_tenant uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_res jsonb;
begin
  perform field.require_member(p_tenant);
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range'; end if;
  if p_to - p_from > 731 then raise exception 'Choose a range of two years or less'; end if;

  with lg_t as (
    select t.vehicle_id, v.registration reg, coalesce(c.name, 'No customer') customer,
           coalesce(t.origin, '?') || ' to ' || coalesce(t.destination, '?') lane,
           t.revenue, t.toll_cost + t.driver_cost + t.other_cost cost,
           case when t.end_km is not null and t.start_km is not null then t.end_km - t.start_km else 0 end km
      from field.trips t join field.vehicles v on v.id = t.vehicle_id left join accounting.customers c on c.id = t.customer_id
     where t.tenant_id = p_tenant and t.status in ('done', 'invoiced') and t.trip_date between p_from and p_to),
  -- fuel bought in the range for the vehicles used, added to each vehicle's cost
  lg_f as (
    select f.vehicle_id, sum(f.cost) fuel from field.fuel_logs f
     where f.tenant_id = p_tenant and f.fill_date between p_from and p_to and f.vehicle_id in (select vehicle_id from lg_t)
     group by f.vehicle_id),
  av as (
    select case when sum(km) > 0 then (sum(cost) + (select coalesce(sum(fuel), 0) from lg_f)) / sum(km) end v_avg from lg_t)
  select jsonb_build_object(
    'totals', (select jsonb_build_object('trips', count(*), 'revenue', coalesce(sum(revenue), 0), 'km', coalesce(sum(km), 0),
                 'fuel', (select coalesce(sum(fuel), 0) from lg_f),
                 'own_cost', coalesce(sum(cost), 0) + (select coalesce(sum(fuel), 0) from lg_f),
                 'margin', coalesce(sum(revenue), 0) - coalesce(sum(cost), 0) - (select coalesce(sum(fuel), 0) from lg_f),
                 'cost_per_km', round((select v_avg from av), 3)) from lg_t),
    'vehicles', coalesce((select jsonb_agg(x order by (x->>'margin')::numeric) from (
       select jsonb_build_object('name', a.reg, 'trips', a.n, 'revenue', a.rev, 'km', a.km, 'cost', a.cost + coalesce(f.fuel, 0),
              'margin', a.rev - a.cost - coalesce(f.fuel, 0),
              'cost_per_km', case when a.km > 0 then round((a.cost + coalesce(f.fuel, 0)) / a.km, 3) end,
              'why', case when a.rev - a.cost - coalesce(f.fuel, 0) < 0 then 'Costs more to run than it earned in this range'
                          when a.km > 0 and av.v_avg > 0 and (a.cost + coalesce(f.fuel, 0)) / a.km > av.v_avg * 1.25
                            then 'Cost per km is ' || round(((a.cost + coalesce(f.fuel, 0)) / a.km / av.v_avg - 1) * 100) || '% above the fleet average' end) x
         from (select vehicle_id, min(reg) reg, count(*) n, sum(revenue) rev, sum(km) km, sum(cost) cost from lg_t group by vehicle_id) a
         left join lg_f f on f.vehicle_id = a.vehicle_id cross join av) q), '[]'::jsonb),
    'lanes', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
       select jsonb_build_object('name', lane, 'trips', count(*), 'revenue', sum(revenue), 'km', sum(km), 'cost', sum(cost), 'margin', sum(revenue) - sum(cost),
              'why', case when sum(revenue) - sum(cost) < 0 then 'Trip costs (before fuel) are more than the freight charged on this lane' end) x
         from lg_t group by lane) q), '[]'::jsonb),
    'customers', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
       select jsonb_build_object('name', customer, 'trips', count(*), 'revenue', sum(revenue), 'margin', sum(revenue) - sum(cost)) x
         from lg_t group by customer) q), '[]'::jsonb),
    'carriers', coalesce((select jsonb_agg(jsonb_build_object('name', c.name, 'bills', b.n, 'spend', b.spend, 'disputed', b.disp, 'flagged', b.flag) order by b.spend desc)
       from (select carrier_id, count(*) n, sum(billed) filter (where status <> 'disputed') spend, sum(billed) filter (where status = 'disputed') disp,
                    count(*) filter (where verdict <> 'ok') flag
               from field.lg_freight_bills where tenant_id = p_tenant and bill_date between p_from and p_to group by carrier_id) b
       join field.lg_carriers c on c.id = b.carrier_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke all on function field.lg_analytics(uuid, date, date) from public, anon;
grant execute on function field.lg_analytics(uuid, date, date) to authenticated;
