-- 6550 Idle Asset Finder.
--
-- Which fixed assets are still on the books (and still being depreciated) but nobody is using? The answer is a sell-or-keep
-- list with the book value tied up in each one.
--
-- The fixed asset register (accounting.asset_register) carries no link to what an asset is, so use is read from the places
-- that do track things, matched by name (the same matching rule as Asset Care 5870, with one difference: a registration or
-- serial must stand alone in the asset name, so "AB12 CDE" does not match "AB12 CDEF"):
--   vehicle     field.vehicles whose registration (4+ characters) appears in the asset name. Used = a fuel fill-up
--               (field.fuel_logs), any service, repair or inspection (field.vehicle_services), or a job travelled to, started or
--               completed (field.jobs) by the technician the vehicle is assigned to. Jobs carry no vehicle of their own
--               (workshop_vehicle_id points at customers' vehicles in the workshop), so this is the closest link there is;
--               it can only keep a vehicle off the list, never put one on it.
--   equipment   mfg.equipment whose name equals the asset name, or whose serial (4+ characters) appears in the asset name.
--               Used = a work order finished or running at its work centre (mfg.work_orders), a maintenance request
--               that is not cancelled (mfg.maint_requests), or a maintenance schedule marked done (mfg.maint_schedules).
-- A vehicle with status retired, or a machine marked scrapped, is out of service whatever its history.
-- An asset is idle when it was bought more than N months ago (6, so nothing new is ever flagged) AND every item matched to it
-- is out of service or has not been used for N months (or never, since the asset was bought). Verdicts:
--   sell     out of service but still on the register, or idle for 12 months or more
--   review   idle for N to 12 months
-- Assets that match no vehicle or machine cannot be judged (a building, a laptop, furniture): they are counted and their book
-- value shown, never called idle. Disposed assets are left out. Book value is cost less depreciation less impairment.
-- Monthly depreciation = what the asset still costs the books each month while it sits there.
-- Rules only, no AI. Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.iaf_limits()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object('idle_months', 6, 'sell_months', 12, 'min_token', 4, 'max_list', 20)
$$;

-- Does the needle stand alone inside the text (not glued to letters or digits)? Case ignored, needle at least p_min long.
create or replace function analytics.iaf_has_token(p_text text, p_needle text, p_min int default 4)
returns boolean language sql immutable set search_path to '' as $$
  select length(trim(coalesce(p_needle, ''))) >= p_min
     and lower(coalesce(p_text, '')) ~ ('(^|[^a-z0-9])' || regexp_replace(lower(trim(p_needle)), '([^a-z0-9 ])', '\\\1', 'g') || '($|[^a-z0-9])')
$$;

-- One row per vehicle or machine that matches an active fixed asset: when it was last used, and whether it is out of service
create or replace function analytics.iaf_items(p_tenant uuid, p_today date default current_date)
returns table (asset_id uuid, kind text, label text, last_used date, out_of_service boolean)
language sql stable security definer set search_path to '' as $$
  with reg as (select r.id, r.name, r.start_date from accounting.asset_register(p_tenant) r where r.status = 'active')
  select m.id, 'vehicle', v.registration, u.last_used, v.status = 'retired'
    from field.vehicles v
    cross join lateral (select g.id from reg g where analytics.iaf_has_token(g.name, v.registration)
                         order by g.start_date desc limit 1) m
    cross join lateral (select max(x.d) last_used from (
        select f.fill_date d from field.fuel_logs f where f.vehicle_id = v.id and f.tenant_id = p_tenant
        union all
        select s.service_date from field.vehicle_services s where s.vehicle_id = v.id and s.tenant_id = p_tenant
        union all
        select coalesce(j.completed_at, j.arrived_at, j.travel_at, j.scheduled_start)::date
          from field.jobs j where v.technician_id is not null and j.technician_id = v.technician_id and j.tenant_id = p_tenant
           and j.status in ('travelling', 'on_site', 'completed')
      ) x where x.d is not null) u
   where v.tenant_id = p_tenant
  union all
  select m.id, 'equipment', e.name, u.last_used, e.status = 'scrapped'
    from mfg.equipment e
    cross join lateral (select g.id from reg g
                         where lower(trim(e.name)) = lower(trim(g.name)) or analytics.iaf_has_token(g.name, e.serial)
                         order by g.start_date desc limit 1) m
    cross join lateral (select max(x.d) last_used from (
        select case when w.status = 'running' then p_today else w.finished_at::date end d
          from mfg.work_orders w
         where e.work_centre_id is not null and w.work_centre_id = e.work_centre_id and w.tenant_id = p_tenant
           and (w.status = 'running' or (w.status = 'done' and w.finished_at is not null))
        union all
        select coalesce(r.done_at, r.started_at, r.reported_at)::date
          from mfg.maint_requests r where r.equipment_id = e.id and r.tenant_id = p_tenant and r.status <> 'cancelled'
        union all
        select s.last_done_on from mfg.maint_schedules s where s.equipment_id = e.id and s.tenant_id = p_tenant
      ) x where x.d is not null) u
   where e.tenant_id = p_tenant
$$;

-- The whole answer for one company. No role check: callers are idle_asset_finder (checks) and the daily job.
create or replace function analytics.iaf_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  l jsonb := analytics.iaf_limits();
  v_n int := (l->>'idle_months')::int;
  v_sell int := (l->>'sell_months')::int;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_cutoff date := (p_today - make_interval(months => v_n))::date;
  v_list jsonb; v_idle_n int; v_sell_n int; v_review_n int; v_idle_bv numeric; v_idle_cost numeric; v_dep numeric;
  v_tracked int; v_untracked int; v_untracked_bv numeric; v_sentence text;
begin
  with reg as (select * from accounting.asset_register(p_tenant) r where r.status = 'active'),
  per as (
    select i.asset_id, count(*)::int items, max(i.last_used) last_used, bool_and(i.out_of_service) all_out,
           bool_and(i.out_of_service or coalesce(i.last_used, r.start_date) < v_cutoff) all_idle,
           string_agg(i.label, ', ' order by i.label) labels, string_agg(distinct i.kind, '/') kinds
      from analytics.iaf_items(p_tenant, p_today) i join reg r on r.id = i.asset_id
     group by i.asset_id),
  j as (
    select r.id, r.name, r.cost, r.salvage, r.book_value, r.start_date, r.life_months, per.items, per.labels, per.kinds,
           per.last_used, per.all_out,
           coalesce(per.last_used, r.start_date) idle_since,
           greatest(0, (extract(year from age(p_today, coalesce(per.last_used, r.start_date))) * 12
                       + extract(month from age(p_today, coalesce(per.last_used, r.start_date))))::int) months_idle,
           case when r.life_months > 0 and r.book_value > r.salvage
                then round(least((r.cost - r.salvage) / r.life_months, r.book_value - r.salvage), 2) else 0 end monthly_dep
      from per join reg r on r.id = per.asset_id
     where per.all_idle and r.start_date <= v_cutoff),
  w as (select j.*, case when j.all_out or j.months_idle >= v_sell then 'sell' else 'review' end verdict from j),
  agg as (
    select count(*)::int n, count(*) filter (where verdict = 'sell')::int sell_n, count(*) filter (where verdict = 'review')::int review_n,
           coalesce(sum(book_value), 0) bv, coalesce(sum(cost), 0) cost, coalesce(sum(monthly_dep), 0) dep,
           coalesce((select jsonb_agg(jsonb_build_object(
              'asset_id', t.id, 'name', t.name, 'verdict', t.verdict, 'items', t.labels, 'kind', t.kinds,
              'out_of_service', t.all_out, 'last_used', t.last_used, 'idle_since', t.idle_since, 'months_idle', t.months_idle,
              'book_value', round(t.book_value, 2), 'cost', round(t.cost, 2), 'monthly_depreciation', t.monthly_dep,
              'reason', case when t.all_out then
                    format('%s is marked %s but is still on the asset register with a book value of %s.', t.labels,
                           case when t.kinds = 'vehicle' then 'retired' else 'scrapped' end, to_char(t.book_value, 'FM999,999,999,990'))
                  when t.last_used is null then
                    format('No use, job or maintenance of %s since the asset was bought on %s (%s months). Book value %s.', t.labels,
                           to_char(t.start_date, 'FMDD Mon YYYY'), t.months_idle, to_char(t.book_value, 'FM999,999,999,990'))
                  else
                    format('No use, job or maintenance of %s since %s (%s months). Book value %s.', t.labels,
                           to_char(t.last_used, 'FMDD Mon YYYY'), t.months_idle, to_char(t.book_value, 'FM999,999,999,990')) end)
              order by (t.verdict = 'sell') desc, t.book_value desc)
              from (select * from w order by (verdict = 'sell') desc, book_value desc limit (l->>'max_list')::int) t), '[]'::jsonb) lst
      from w)
  select agg.lst, agg.n, agg.sell_n, agg.review_n, agg.bv, agg.cost, agg.dep
    into v_list, v_idle_n, v_sell_n, v_review_n, v_idle_bv, v_idle_cost, v_dep from agg;

  -- assets nothing is tracked against: counted, never called idle
  select count(*) filter (where p.asset_id is not null)::int, count(*) filter (where p.asset_id is null)::int,
         coalesce(sum(r.book_value) filter (where p.asset_id is null), 0)
    into v_tracked, v_untracked, v_untracked_bv
    from accounting.asset_register(p_tenant) r
    left join (select distinct asset_id from analytics.iaf_items(p_tenant, p_today)) p on p.asset_id = r.id
   where r.status = 'active';

  v_sentence := case
    when v_idle_n = 0 then format('No fixed asset that you track has sat idle for %s months or more.', v_n)
    else format('%s idle asset%s tie%s up %s of book value, costing %s a month in depreciation. %s to sell, %s to review.',
                v_idle_n, case when v_idle_n = 1 then '' else 's' end, case when v_idle_n = 1 then 's' else '' end,
                to_char(v_idle_bv, 'FM999,999,999,990'), to_char(v_dep, 'FM999,999,999,990'), v_sell_n, v_review_n) end
    || case when v_untracked > 0 then format(' %s asset%s (book value %s) cannot be judged because no vehicle or machine is linked to %s.',
                v_untracked, case when v_untracked = 1 then '' else 's' end, to_char(v_untracked_bv, 'FM999,999,999,990'),
                case when v_untracked = 1 then 'it' else 'them' end) else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'limits', l,
    'idle_count', v_idle_n, 'sell_count', v_sell_n, 'review_count', v_review_n,
    'idle_book_value', round(v_idle_bv, 2), 'idle_cost', round(v_idle_cost, 2), 'monthly_depreciation', round(v_dep, 2),
    'tracked_count', v_tracked, 'untracked_count', v_untracked, 'untracked_book_value', round(v_untracked_bv, 2),
    'assets', v_list, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.idle_asset_finder(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.iaf_build(p_tenant, current_date);
end $$;

-- Daily 11:15 UTC: tell the owners, once a year per asset, about the biggest sell candidates (5 largest book values per run).
create or replace function analytics.iaf_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; a jsonb; n int := 0; v_year text := to_char(current_date, 'YYYY');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.fixed_assets f where f.tenant_id = m2.tenant_id and f.status = 'active')
  loop
    begin
      g := analytics.iaf_build(t.tenant_id, current_date);
      for a in select e from jsonb_array_elements(g->'assets') e
                where e->>'verdict' = 'sell' and (e->>'book_value')::numeric > 0 order by (e->>'book_value')::numeric desc limit 5 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Idle asset: ' || (a->>'name'), a->>'reason',
               '/dashboard/accounting/assets#idleassets', 'idleasset:' || (a->>'asset_id') || ':' || v_year, 'insights'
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

revoke all on function analytics.iaf_limits(), analytics.iaf_has_token(text, text, int), analytics.iaf_items(uuid, date),
  analytics.iaf_build(uuid, date), analytics.iaf_notify_all() from public, anon, authenticated;
revoke all on function analytics.idle_asset_finder(uuid) from public, anon;
grant execute on function analytics.idle_asset_finder(uuid) to authenticated;

select cron.schedule('idle-asset-finder-daily', '15 11 * * *', 'select analytics.iaf_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'idle-asset-finder-daily');
