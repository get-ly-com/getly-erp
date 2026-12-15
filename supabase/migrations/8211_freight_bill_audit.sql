-- 8211 Freight bill audit.
--
-- Enter (or paste) each carrier invoice and check it against the agreed rate card from 8210 before paying it.
-- Every bill gets a verdict and a plain Why?:
--
--   duplicate     the same carrier bill number was entered before.
--   no rate       no live rate card for that carrier and lane, so the price cannot be checked.
--   overcharged   billed more than the rate card price plus tolerance (the larger of 2% and 5 in money).
--   weight        the bill is for a trip and charges for 5%+ more weight than the trip's loads add up to.
--   ok            none of the above.
--
-- Overcharge amount = billed - expected (when over). Approve or dispute from the screen; nothing posts to the books.
-- Rules only, no AI. Needs 8210.

create table if not exists field.lg_freight_bills (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  carrier_id uuid not null references field.lg_carriers(id) on delete cascade,
  bill_no text not null check (length(trim(bill_no)) between 1 and 60),
  bill_date date not null default current_date,
  trip_id uuid references field.trips(id) on delete set null,
  origin_zone text, dest_zone text,
  weight_kg numeric(12,1) not null default 0 check (weight_kg >= 0),
  volume_m3 numeric(10,2) not null default 0 check (volume_m3 >= 0),
  billed numeric(14,2) not null check (billed >= 0),
  expected numeric(14,2),
  verdict text not null default 'ok' check (verdict in ('ok','duplicate','no_rate','overcharged','weight')),
  why text,
  status text not null default 'open' check (status in ('open','approved','disputed')),
  status_note text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists lg_freight_bills_tenant_idx on field.lg_freight_bills (tenant_id, bill_date desc);

alter table field.lg_freight_bills enable row level security;
drop policy if exists lg_freight_bills_read on field.lg_freight_bills;
create policy lg_freight_bills_read on field.lg_freight_bills for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = lg_freight_bills.tenant_id and m.user_id = auth.uid()));
revoke all on field.lg_freight_bills from anon;
grant select on field.lg_freight_bills to authenticated;

create or replace function field.lg_save_bill(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_carrier uuid := nullif(p_data->>'carrier_id', '')::uuid;
  v_trip uuid := nullif(p_data->>'trip_id', '')::uuid;
  v_no text := trim(coalesce(p_data->>'bill_no', ''));
  v_date date := coalesce(nullif(p_data->>'bill_date', '')::date, current_date);
  v_w numeric := coalesce(nullif(p_data->>'weight_kg', '')::numeric, 0);
  v_v numeric := coalesce(nullif(p_data->>'volume_m3', '')::numeric, 0);
  v_billed numeric := nullif(p_data->>'billed', '')::numeric;
  v_o text := nullif(trim(p_data->>'origin_zone'), '');
  v_d text := nullif(trim(p_data->>'dest_zone'), '');
  v_exp numeric; v_load numeric; v_verdict text := 'ok'; v_why text; v_tol numeric; v_id uuid;
begin
  perform field.require_editor(p_tenant);
  if not exists (select 1 from field.lg_carriers where id = v_carrier and tenant_id = p_tenant) then raise exception 'Choose a carrier'; end if;
  if v_no = '' then raise exception 'Enter the carrier bill number'; end if;
  if v_billed is null or v_billed < 0 then raise exception 'Enter the amount billed'; end if;
  if v_w < 0 or v_v < 0 then raise exception 'Weight and volume cannot be negative'; end if;
  if v_trip is not null then
    if not exists (select 1 from field.trips where id = v_trip and tenant_id = p_tenant) then raise exception 'Trip not found'; end if;
    select coalesce(sum(l.weight_kg), 0) into v_load from field.trip_loads l where l.trip_id = v_trip and l.tenant_id = p_tenant;
  end if;

  select q.price into v_exp from field.lg_quote(p_tenant, v_o, v_d, v_w, v_v, v_date) q
   where q.carrier_id = v_carrier order by q.price limit 1;
  v_tol := greatest(coalesce(v_exp, 0) * 0.02, 5);

  if exists (select 1 from field.lg_freight_bills b where b.tenant_id = p_tenant and b.carrier_id = v_carrier and lower(b.bill_no) = lower(v_no)) then
    v_verdict := 'duplicate'; v_why := 'Bill ' || v_no || ' from this carrier was already entered. Paying it again would pay twice.';
  elsif v_exp is null then
    v_verdict := 'no_rate'; v_why := 'No live rate card for this carrier on lane ' || coalesce(v_o, '?') || ' to ' || coalesce(v_d, '?') || ', so the price cannot be checked. Add one under Carrier rates.';
  elsif v_billed > v_exp + v_tol then
    v_verdict := 'overcharged'; v_why := 'Billed ' || v_billed || ' but the rate card gives ' || v_exp || ' (allowed up to ' || round(v_exp + v_tol, 2) || '). Over by ' || round(v_billed - v_exp, 2) || '.';
  elsif v_load is not null and v_load > 0 and v_w > v_load * 1.05 then
    v_verdict := 'weight'; v_why := 'Charged for ' || v_w || ' kg but the trip loads add up to ' || v_load || ' kg.';
  else
    v_why := 'Matches the rate card (' || v_exp || ') within tolerance.';
  end if;

  insert into field.lg_freight_bills (tenant_id, carrier_id, bill_no, bill_date, trip_id, origin_zone, dest_zone, weight_kg, volume_m3,
                                      billed, expected, verdict, why, created_by)
  values (p_tenant, v_carrier, v_no, v_date, v_trip, v_o, v_d, v_w, v_v, v_billed, v_exp, v_verdict, v_why, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'verdict', v_verdict, 'why', v_why, 'expected', v_exp);
end $$;

create or replace function field.lg_set_bill_status(p_tenant uuid, p_id uuid, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform field.require_editor(p_tenant);
  if p_status not in ('open', 'approved', 'disputed') then raise exception 'Unknown status'; end if;
  if p_status = 'disputed' and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why you are disputing it'; end if;
  update field.lg_freight_bills set status = p_status, status_note = nullif(trim(coalesce(p_note, '')), '')
   where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Bill not found'; end if;
end $$;

create or replace function field.lg_bills_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform field.require_member(p_tenant);
  return jsonb_build_object(
    'bills', coalesce((select jsonb_agg(to_jsonb(b) || jsonb_build_object('carrier', c.name,
        'over', case when b.verdict = 'overcharged' then round(b.billed - b.expected, 2) else 0 end) order by b.bill_date desc, b.created_at desc)
      from field.lg_freight_bills b join field.lg_carriers c on c.id = b.carrier_id where b.tenant_id = p_tenant), '[]'::jsonb),
    'carriers', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) order by c.name)
      from field.lg_carriers c where c.tenant_id = p_tenant and c.active), '[]'::jsonb),
    'trips', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'label', to_char(t.trip_date, 'DD Mon') || ' ' || coalesce(t.origin, '?') || ' to ' || coalesce(t.destination, '?')) order by t.trip_date desc)
      from (select * from field.trips where tenant_id = p_tenant and status <> 'cancelled' order by trip_date desc limit 200) t), '[]'::jsonb),
    'totals', (select jsonb_build_object('open', count(*) filter (where status = 'open'),
        'flagged', count(*) filter (where status = 'open' and verdict <> 'ok'),
        'at_risk', coalesce(sum(case when verdict = 'overcharged' and status <> 'approved' then billed - expected
                                     when verdict = 'duplicate' and status <> 'approved' then billed else 0 end), 0))
      from field.lg_freight_bills where tenant_id = p_tenant));
end $$;

revoke all on function field.lg_save_bill(uuid, jsonb) from public, anon;
revoke all on function field.lg_set_bill_status(uuid, uuid, text, text) from public, anon;
revoke all on function field.lg_bills_overview(uuid) from public, anon;
grant execute on function field.lg_save_bill(uuid, jsonb) to authenticated;
grant execute on function field.lg_set_bill_status(uuid, uuid, text, text) to authenticated;
grant execute on function field.lg_bills_overview(uuid) to authenticated;
