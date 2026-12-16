-- 8212 Driver management.
--
-- One file per driver (drivers are the people in field.technicians): licence number and class, and the expiry
-- dates of the licence, medical and professional certificate (CPC or local equivalent). Each driver gets a
-- 0-100 score for the last 90 days with every point lost explained:
--
--   expired document          -30 each (the driver should not be on the road)
--   document due in 30 days   -5 each
--   no licence on file        -15
--   shift over the legal limit (field.driver_shifts.over_limit set)  -5 each, at most -30
--
-- Bands: 85+ good, 60-84 watch, under 60 act now. Trips, km and revenue for the 90 days are shown alongside from
-- field.trips. Rules only, no AI. Nothing outside this file table is changed.

create table if not exists field.lg_driver_files (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  driver_id uuid not null references field.technicians(id) on delete cascade,
  licence_no text,
  licence_class text,
  licence_expiry date,
  medical_expiry date,
  cpc_expiry date,
  notes text,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, driver_id)
);
alter table field.lg_driver_files enable row level security;
drop policy if exists lg_driver_files_read on field.lg_driver_files;
create policy lg_driver_files_read on field.lg_driver_files for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = lg_driver_files.tenant_id and m.user_id = auth.uid()));
revoke all on field.lg_driver_files from anon;
grant select on field.lg_driver_files to authenticated;

create or replace function field.lg_save_driver_file(p_tenant uuid, p_driver uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform field.require_editor(p_tenant);
  if not exists (select 1 from field.technicians where id = p_driver and tenant_id = p_tenant) then raise exception 'Driver not found'; end if;
  insert into field.lg_driver_files (tenant_id, driver_id, licence_no, licence_class, licence_expiry, medical_expiry, cpc_expiry, notes, updated_at)
  values (p_tenant, p_driver, nullif(trim(p_data->>'licence_no'), ''), nullif(trim(p_data->>'licence_class'), ''),
          nullif(p_data->>'licence_expiry', '')::date, nullif(p_data->>'medical_expiry', '')::date, nullif(p_data->>'cpc_expiry', '')::date,
          nullif(trim(p_data->>'notes'), ''), now())
  on conflict (tenant_id, driver_id) do update set licence_no = excluded.licence_no, licence_class = excluded.licence_class,
     licence_expiry = excluded.licence_expiry, medical_expiry = excluded.medical_expiry, cpc_expiry = excluded.cpc_expiry,
     notes = excluded.notes, updated_at = now();
end $$;

create or replace function field.lg_drivers(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  perform field.require_member(p_tenant);
  with d as (
    select t.id, t.display_name, f.licence_no, f.licence_class, f.licence_expiry, f.medical_expiry, f.cpc_expiry, f.notes
      from field.technicians t left join field.lg_driver_files f on f.tenant_id = t.tenant_id and f.driver_id = t.id
     where t.tenant_id = p_tenant and t.active),
  docs as (
    select d.id, x.label, x.dt from d
     cross join lateral (values ('Licence', d.licence_expiry), ('Medical', d.medical_expiry), ('Professional certificate', d.cpc_expiry)) x(label, dt)
     where x.dt is not null),
  pen as (
    select id, -30 pts, label || ' expired on ' || to_char(dt, 'DD Mon YYYY') reason from docs where dt < p_today
    union all
    select id, -5, label || ' expires on ' || to_char(dt, 'DD Mon YYYY') from docs where dt >= p_today and dt <= p_today + 30
    union all
    select id, -15, 'No driving licence on file' from d where licence_no is null and licence_expiry is null
    union all
    select s.driver_id, greatest(-5 * count(*), -30)::int, count(*) || ' shift(s) over the legal driving limit in 90 days'
      from field.driver_shifts s where s.tenant_id = p_tenant and s.over_limit is not null and s.started_at >= p_today - 90
     group by s.driver_id),
  tr as (
    select t.driver_id, count(*) trips, sum(coalesce(t.end_km - t.start_km, 0)) km, sum(t.revenue) revenue
      from field.trips t where t.tenant_id = p_tenant and t.status in ('done', 'invoiced') and t.trip_date > p_today - 90
     group by t.driver_id)
  select coalesce(jsonb_agg(r order by (r->>'score')::int, r->>'name'), '[]'::jsonb) into v from (
    select jsonb_build_object('id', d.id, 'name', d.display_name, 'licence_no', d.licence_no, 'licence_class', d.licence_class,
             'licence_expiry', d.licence_expiry, 'medical_expiry', d.medical_expiry, 'cpc_expiry', d.cpc_expiry, 'notes', d.notes,
             'score', greatest(0, 100 + coalesce((select sum(p.pts) from pen p where p.id = d.id), 0)),
             'why', coalesce((select jsonb_agg(jsonb_build_object('points', p.pts, 'reason', p.reason)) from pen p where p.id = d.id), '[]'::jsonb),
             'trips', coalesce(tr.trips, 0), 'km', coalesce(tr.km, 0), 'revenue', coalesce(tr.revenue, 0)) r
      from d left join tr on tr.driver_id = d.id) z;
  return jsonb_build_object('drivers', v, 'today', p_today);
end $$;

revoke all on function field.lg_save_driver_file(uuid, uuid, jsonb) from public, anon;
revoke all on function field.lg_drivers(uuid, date) from public, anon;
grant execute on function field.lg_save_driver_file(uuid, uuid, jsonb) to authenticated;
grant execute on function field.lg_drivers(uuid, date) to authenticated;
