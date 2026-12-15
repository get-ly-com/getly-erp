-- 8210 Carrier rate shopping.
--
-- Keep each carrier's rate card (lane, minimum, base, per kg, fuel surcharge, transit days) and price a shipment
-- against every card at once, cheapest first, with a plain Why? for each price. Rules only, no AI.
--
--   lane match      origin and destination zone match the card (case-insensitive) or the card says '*' (any).
--                   An exact zone beats a wildcard for the same carrier and service.
--   chargeable kg   the larger of the real weight and the volume weight (volume m3 x 333 kg, the road freight norm,
--                   or the card's own divisor when set).
--   price           greatest(minimum, base + per kg x chargeable kg) x (1 + fuel % / 100).
--   best value      cheapest gets "Cheapest"; fastest gets "Fastest"; a card that is within 10% of the cheapest and
--                   at least a day quicker gets "Best value".
--
-- Reused: field.require_member / field.require_editor for access. Tables are read through RPCs; RLS lets members read.

create table if not exists field.lg_carriers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 120),
  contact text,
  account_no text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, name)
);

create table if not exists field.lg_carrier_rates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  carrier_id uuid not null references field.lg_carriers(id) on delete cascade,
  service text not null default 'Standard',
  origin_zone text not null default '*',
  dest_zone text not null default '*',
  min_charge numeric(14,2) not null default 0 check (min_charge >= 0),
  base_charge numeric(14,2) not null default 0 check (base_charge >= 0),
  per_kg numeric(12,4) not null default 0 check (per_kg >= 0),
  fuel_pct numeric(6,2) not null default 0 check (fuel_pct between 0 and 100),
  volume_divisor numeric(8,2) not null default 333 check (volume_divisor > 0),
  transit_days int not null default 1 check (transit_days between 0 and 90),
  valid_from date,
  valid_to date,
  created_at timestamptz not null default now(),
  check (valid_to is null or valid_from is null or valid_to >= valid_from)
);
create index if not exists lg_carrier_rates_tenant_idx on field.lg_carrier_rates (tenant_id, carrier_id);

alter table field.lg_carriers enable row level security;
alter table field.lg_carrier_rates enable row level security;
drop policy if exists lg_carriers_read on field.lg_carriers;
create policy lg_carriers_read on field.lg_carriers for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = lg_carriers.tenant_id and m.user_id = auth.uid()));
drop policy if exists lg_carrier_rates_read on field.lg_carrier_rates;
create policy lg_carrier_rates_read on field.lg_carrier_rates for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = lg_carrier_rates.tenant_id and m.user_id = auth.uid()));
revoke all on field.lg_carriers, field.lg_carrier_rates from anon;
grant select on field.lg_carriers, field.lg_carrier_rates to authenticated;

-- Price one shipment against every live card. No access check (callers do it).
create or replace function field.lg_quote(p_tenant uuid, p_origin text, p_dest text, p_weight numeric, p_volume numeric, p_on date default current_date)
returns table (rate_id uuid, carrier_id uuid, carrier text, service text, chargeable_kg numeric, price numeric,
               transit_days int, why text)
language sql stable security definer set search_path = '' as $$
  with m as (
    select r.*, c.name cname,
           (case when r.origin_zone = '*' then 0 else 1 end + case when r.dest_zone = '*' then 0 else 1 end) exact,
           greatest(coalesce(p_weight, 0), coalesce(p_volume, 0) * r.volume_divisor) ckg
      from field.lg_carrier_rates r join field.lg_carriers c on c.id = r.carrier_id and c.active
     where r.tenant_id = p_tenant
       and (r.origin_zone = '*' or lower(trim(r.origin_zone)) = lower(trim(coalesce(p_origin, ''))))
       and (r.dest_zone = '*' or lower(trim(r.dest_zone)) = lower(trim(coalesce(p_dest, ''))))
       and (r.valid_from is null or r.valid_from <= p_on) and (r.valid_to is null or r.valid_to >= p_on)),
  best as (
    select distinct on (m.carrier_id, m.service) m.* from m order by m.carrier_id, m.service, m.exact desc, m.created_at desc)
  select b.id, b.carrier_id, b.cname, b.service, round(b.ckg, 1),
         round(greatest(b.min_charge, b.base_charge + b.per_kg * b.ckg) * (1 + b.fuel_pct / 100), 2),
         b.transit_days,
         'Chargeable ' || round(b.ckg, 1) || ' kg'
           || case when coalesce(p_volume, 0) * b.volume_divisor > coalesce(p_weight, 0) then ' (volume weight is higher than real weight)' else '' end
           || case when b.min_charge > b.base_charge + b.per_kg * b.ckg then '; minimum charge ' || b.min_charge || ' applies'
                   else '; ' || b.base_charge || ' base + ' || b.per_kg || ' per kg' end
           || case when b.fuel_pct > 0 then '; plus ' || b.fuel_pct || '% fuel' else '' end
           || '; lane ' || b.origin_zone || ' to ' || b.dest_zone
    from best b;
$$;

create or replace function field.lg_rate_shop(p_tenant uuid, p_origin text, p_dest text, p_weight numeric, p_volume numeric default 0)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb; v_min numeric; v_fast int;
begin
  perform field.require_member(p_tenant);
  if coalesce(p_weight, 0) < 0 or coalesce(p_volume, 0) < 0 then raise exception 'Weight and volume cannot be negative'; end if;
  if coalesce(p_weight, 0) = 0 and coalesce(p_volume, 0) = 0 then raise exception 'Enter a weight or a volume'; end if;
  select min(q.price), min(q.transit_days) into v_min, v_fast from field.lg_quote(p_tenant, p_origin, p_dest, p_weight, p_volume) q;
  select coalesce(jsonb_agg(jsonb_build_object('rate_id', q.rate_id, 'carrier', q.carrier, 'service', q.service,
           'chargeable_kg', q.chargeable_kg, 'price', q.price, 'transit_days', q.transit_days, 'why', q.why,
           'tags', to_jsonb(array_remove(array[
              case when q.price = v_min then 'Cheapest' end,
              case when q.transit_days = v_fast then 'Fastest' end,
              case when q.price > v_min and q.price <= v_min * 1.10 and q.transit_days < (select max(x.transit_days) from field.lg_quote(p_tenant, p_origin, p_dest, p_weight, p_volume) x where x.price = v_min) then 'Best value' end], null)))
           order by q.price, q.transit_days), '[]'::jsonb)
    into v from field.lg_quote(p_tenant, p_origin, p_dest, p_weight, p_volume) q;
  return jsonb_build_object('quotes', v, 'cheapest', v_min);
end $$;

create or replace function field.lg_carriers_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform field.require_member(p_tenant);
  return jsonb_build_object(
    'carriers', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'contact', c.contact, 'account_no', c.account_no,
        'active', c.active, 'rates', (select count(*) from field.lg_carrier_rates r where r.carrier_id = c.id)) order by c.name)
      from field.lg_carriers c where c.tenant_id = p_tenant), '[]'::jsonb),
    'rates', coalesce((select jsonb_agg(to_jsonb(r) || jsonb_build_object('carrier', c.name) order by c.name, r.service, r.origin_zone, r.dest_zone)
      from field.lg_carrier_rates r join field.lg_carriers c on c.id = r.carrier_id where r.tenant_id = p_tenant), '[]'::jsonb));
end $$;

create or replace function field.lg_save_carrier(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := trim(coalesce(p_data->>'name', ''));
begin
  perform field.require_editor(p_tenant);
  if v_name = '' then raise exception 'Enter the carrier name'; end if;
  if p_id is null then
    insert into field.lg_carriers (tenant_id, name, contact, account_no, active)
    values (p_tenant, v_name, nullif(p_data->>'contact', ''), nullif(p_data->>'account_no', ''), coalesce((p_data->>'active')::boolean, true))
    returning id into v_id;
  else
    update field.lg_carriers set name = v_name, contact = nullif(p_data->>'contact', ''), account_no = nullif(p_data->>'account_no', ''),
           active = coalesce((p_data->>'active')::boolean, active)
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Carrier not found'; end if;
  end if;
  return v_id;
exception when unique_violation then raise exception 'A carrier with that name already exists';
end $$;

create or replace function field.lg_save_rate(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_carrier uuid := nullif(p_data->>'carrier_id', '')::uuid;
begin
  perform field.require_editor(p_tenant);
  if not exists (select 1 from field.lg_carriers where id = v_carrier and tenant_id = p_tenant) then raise exception 'Choose a carrier'; end if;
  if p_id is not null then
    delete from field.lg_carrier_rates where id = p_id and tenant_id = p_tenant;
    if not found then raise exception 'Rate not found'; end if;
  end if;
  insert into field.lg_carrier_rates (id, tenant_id, carrier_id, service, origin_zone, dest_zone, min_charge, base_charge, per_kg, fuel_pct,
                                      volume_divisor, transit_days, valid_from, valid_to)
  values (coalesce(p_id, gen_random_uuid()), p_tenant, v_carrier, coalesce(nullif(trim(p_data->>'service'), ''), 'Standard'),
          coalesce(nullif(trim(p_data->>'origin_zone'), ''), '*'), coalesce(nullif(trim(p_data->>'dest_zone'), ''), '*'),
          coalesce(nullif(p_data->>'min_charge', '')::numeric, 0), coalesce(nullif(p_data->>'base_charge', '')::numeric, 0),
          coalesce(nullif(p_data->>'per_kg', '')::numeric, 0), coalesce(nullif(p_data->>'fuel_pct', '')::numeric, 0),
          coalesce(nullif(p_data->>'volume_divisor', '')::numeric, 333), coalesce(nullif(p_data->>'transit_days', '')::int, 1),
          nullif(p_data->>'valid_from', '')::date, nullif(p_data->>'valid_to', '')::date)
  returning id into v_id;
  return v_id;
end $$;

create or replace function field.lg_delete_rate(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform field.require_editor(p_tenant);
  delete from field.lg_carrier_rates where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Rate not found'; end if;
end $$;

revoke all on function field.lg_quote(uuid, text, text, numeric, numeric, date) from public, anon, authenticated;
revoke all on function field.lg_rate_shop(uuid, text, text, numeric, numeric) from public, anon;
revoke all on function field.lg_carriers_overview(uuid) from public, anon;
revoke all on function field.lg_save_carrier(uuid, uuid, jsonb) from public, anon;
revoke all on function field.lg_save_rate(uuid, uuid, jsonb) from public, anon;
revoke all on function field.lg_delete_rate(uuid, uuid) from public, anon;
grant execute on function field.lg_rate_shop(uuid, text, text, numeric, numeric) to authenticated;
grant execute on function field.lg_carriers_overview(uuid) to authenticated;
grant execute on function field.lg_save_carrier(uuid, uuid, jsonb) to authenticated;
grant execute on function field.lg_save_rate(uuid, uuid, jsonb) to authenticated;
grant execute on function field.lg_delete_rate(uuid, uuid) to authenticated;
