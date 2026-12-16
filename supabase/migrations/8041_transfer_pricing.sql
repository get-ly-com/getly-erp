-- 8041 Transfer pricing.
--
-- Prices charged between companies in the same group (or other related parties) must sit inside an "arm's length" range.
-- A policy says, for one related party and one kind of deal, which method is used and what profit mark-up range is fair:
--   cost_plus  mark-up on cost      = (price - cost) / cost x 100
--   resale     gross margin         = (price - cost) / price x 100
--   tnmm       net margin           = (price - cost) / price x 100 (cost includes overheads)
--   cup        price vs a comparable third-party price: (price - comparable) / comparable x 100, range around 0
-- Each deal is checked against its policy: inside, below or above the range, with the amount the price would need to move
-- to reach the nearest edge of the range (the adjustment), and a plain reason. Rules only, no AI.
-- Needs 8040 (accounting.tc8040_role). Members can read; owners, admins and accountants can change.

create table if not exists accounting.tp_policies (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  party          text not null check (length(party) between 1 and 160),
  party_country  text check (party_country is null or party_country ~ '^[A-Z]{2}$'),
  deal_type      text not null default 'goods' check (deal_type in ('goods', 'services', 'royalty', 'loan', 'management_fee', 'other')),
  method         text not null default 'cost_plus' check (method in ('cost_plus', 'resale', 'tnmm', 'cup')),
  range_low      numeric not null check (range_low between -100 and 1000),
  range_high     numeric not null check (range_high between -100 and 1000),
  note           text check (note is null or length(note) <= 500),
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  check (range_high >= range_low)
);
create index if not exists ix_tp_policies_tenant on accounting.tp_policies (tenant_id);

create table if not exists accounting.tp_deals (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  policy_id     uuid not null references accounting.tp_policies(id) on delete cascade,
  deal_date     date not null default current_date,
  description   text check (description is null or length(description) <= 300),
  price         numeric not null check (price >= 0),
  cost          numeric not null check (cost >= 0),
  comparable    numeric check (comparable is null or comparable > 0),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now()
);
create index if not exists ix_tp_deals_tenant on accounting.tp_deals (tenant_id, deal_date desc);

alter table accounting.tp_policies enable row level security;
alter table accounting.tp_deals enable row level security;
revoke all on accounting.tp_policies, accounting.tp_deals from public, anon, authenticated;
grant select on accounting.tp_policies, accounting.tp_deals to authenticated;
drop policy if exists tp_policies_read on accounting.tp_policies;
create policy tp_policies_read on accounting.tp_policies for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tp_policies.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists tp_deals_read on accounting.tp_deals;
create policy tp_deals_read on accounting.tp_deals for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tp_deals.tenant_id and m.user_id = (select auth.uid())));

-- One checked row per deal
create or replace function accounting.tp8041_rows(p_tenant uuid)
returns table (id uuid, policy_id uuid, party text, deal_type text, method text, deal_date date, description text,
               price numeric, cost numeric, comparable numeric, measure numeric, range_low numeric, range_high numeric,
               result text, adjustment numeric, why text)
language sql stable security definer set search_path to '' as $$
  with d as (
    select x.*, p.party, p.deal_type, p.method, p.range_low, p.range_high,
           case p.method
             when 'cost_plus' then case when x.cost > 0 then (x.price - x.cost) / x.cost * 100 end
             when 'cup' then case when x.comparable > 0 then (x.price - x.comparable) / x.comparable * 100 end
             else case when x.price > 0 then (x.price - x.cost) / x.price * 100 end
           end m
      from accounting.tp_deals x join accounting.tp_policies p on p.id = x.policy_id and p.tenant_id = p_tenant
     where x.tenant_id = p_tenant),
  r as (
    select d.*, case when d.m is null then 'unknown' when d.m < d.range_low then 'below' when d.m > d.range_high then 'above' else 'inside' end res,
           -- price that hits the nearest edge of the range
           case when d.m is null or d.m between d.range_low and d.range_high then null
                else (select case d.method
                          when 'cost_plus' then d.cost * (1 + e / 100)
                          when 'cup' then d.comparable * (1 + e / 100)
                          else case when e < 100 then d.cost / (1 - e / 100) end end
                        from (select case when d.m < d.range_low then d.range_low else d.range_high end e) z) end target
      from d)
  select r.id, r.policy_id, r.party, r.deal_type, r.method, r.deal_date, r.description, r.price, r.cost, r.comparable,
         round(r.m, 2), r.range_low, r.range_high, r.res, round(r.target - r.price, 2),
         case r.res
           when 'unknown' then case when r.method = 'cup' then 'No comparable price saved, so it cannot be checked'
                                    else 'Cost or price is zero, so the margin cannot be worked out' end
           else (case r.method when 'cost_plus' then 'Mark-up on cost is ' when 'cup' then 'Price differs from the comparable by '
                               else 'Margin on price is ' end)
                || round(r.m, 2) || '%; the fair range is ' || r.range_low || '% to ' || r.range_high || '%'
                || case r.res when 'inside' then ', so this is at arm''s length.'
                              when 'below' then ', so the price is too low. Tax offices may add profit to this company.'
                              else ', so the price is too high. Tax offices may move profit to the other company.' end
         end
    from r
$$;

create or replace function accounting.transfer_pricing_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, false);
  return jsonb_build_object(
    'policies', coalesce((select jsonb_agg(to_jsonb(p) - 'tenant_id' order by p.party) from accounting.tp_policies p where p.tenant_id = p_tenant), '[]'::jsonb),
    'deals', coalesce((select jsonb_agg(to_jsonb(r) order by r.deal_date desc) from (select * from accounting.tp8041_rows(p_tenant) order by deal_date desc limit 300) r), '[]'::jsonb),
    'totals', (select jsonb_build_object('deals', count(*), 'inside', count(*) filter (where result = 'inside'),
                 'outside', count(*) filter (where result in ('below', 'above')), 'unknown', count(*) filter (where result = 'unknown'),
                 'adjustment', coalesce(sum(abs(adjustment)), 0))
                 from accounting.tp8041_rows(p_tenant)));
end $$;

create or replace function accounting.transfer_pricing_save_policy(p_tenant uuid, p_policy jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid := nullif(p_policy->>'id', '')::uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  if v_id is null then
    insert into accounting.tp_policies (tenant_id, party, party_country, deal_type, method, range_low, range_high, note)
    values (p_tenant, trim(p_policy->>'party'), nullif(upper(trim(p_policy->>'party_country')), ''), coalesce(p_policy->>'deal_type', 'goods'),
            coalesce(p_policy->>'method', 'cost_plus'), (p_policy->>'range_low')::numeric, (p_policy->>'range_high')::numeric,
            nullif(trim(p_policy->>'note'), ''))
    returning id into v_id;
  else
    update accounting.tp_policies set party = trim(p_policy->>'party'), party_country = nullif(upper(trim(p_policy->>'party_country')), ''),
           deal_type = coalesce(p_policy->>'deal_type', deal_type), method = coalesce(p_policy->>'method', method),
           range_low = (p_policy->>'range_low')::numeric, range_high = (p_policy->>'range_high')::numeric,
           note = nullif(trim(p_policy->>'note'), ''), is_active = coalesce((p_policy->>'is_active')::boolean, is_active)
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'That policy was not found' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

create or replace function accounting.transfer_pricing_add_deal(p_tenant uuid, p_policy uuid, p_date date, p_description text,
                                                               p_price numeric, p_cost numeric, p_comparable numeric default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  if not exists (select 1 from accounting.tp_policies where id = p_policy and tenant_id = p_tenant) then
    raise exception 'That policy was not found' using errcode = 'P0002';
  end if;
  insert into accounting.tp_deals (tenant_id, policy_id, deal_date, description, price, cost, comparable, created_by)
  values (p_tenant, p_policy, coalesce(p_date, current_date), nullif(trim(p_description), ''), p_price, p_cost, p_comparable, (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.transfer_pricing_delete_deal(p_tenant uuid, p_deal uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, true);
  delete from accounting.tp_deals where id = p_deal and tenant_id = p_tenant;
end $$;

revoke all on function accounting.tp8041_rows(uuid) from public, anon, authenticated;
revoke all on function accounting.transfer_pricing_overview(uuid) from public, anon;
revoke all on function accounting.transfer_pricing_save_policy(uuid, jsonb) from public, anon;
revoke all on function accounting.transfer_pricing_add_deal(uuid, uuid, date, text, numeric, numeric, numeric) from public, anon;
revoke all on function accounting.transfer_pricing_delete_deal(uuid, uuid) from public, anon;
grant execute on function accounting.transfer_pricing_overview(uuid) to authenticated;
grant execute on function accounting.transfer_pricing_save_policy(uuid, jsonb) to authenticated;
grant execute on function accounting.transfer_pricing_add_deal(uuid, uuid, date, text, numeric, numeric, numeric) to authenticated;
grant execute on function accounting.transfer_pricing_delete_deal(uuid, uuid) to authenticated;
