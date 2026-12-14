-- 5870 Asset Care.
--
-- One answer to "what needs looking after, and what is no longer worth repairing" across the things the company owns:
--   1. Maintenance due (overdue, or inside the lead time) for
--        vehicles          field.vehicles: service by months and by km since the last service or inspection (same rule as the
--                          Vehicles screen, field.vehicles_overview), plus the inspection due date. Retired vehicles are left out.
--        plant equipment   mfg.equipment with its mfg.maint_schedules: by days since last done and by running hours. A schedule that
--                          already has an open maintenance request (mfg.maint_requests new / in progress) is left out: it is being handled.
--   2. Repair or replace. Repair spend of the last 12 months against the book value of the matching fixed asset
--      (accounting.asset_register, cost less depreciation less impairment).
--        repairs   field.vehicle_services of kind 'repair' (routine service, inspection and tyres are not repairs), and
--                  corrective mfg.maint_requests that were repaired, are in progress or ended in scrapping.
--        matching  vehicles and plant carry no link to the fixed asset register, so a vehicle matches the asset whose name contains
--                  its registration, plant matches an asset with the same name or whose name contains its serial number (4+ characters,
--                  newest asset wins). What cannot be matched is counted and shown as "cannot be judged", never guessed.
--      Verdict thresholds (analytics.ac_limits, all in one place):
--        replace   spend >= 50% of book value AND 2+ repairs, or spend >= 100% of book value even for one repair
--        watch     spend >= 25% of book value
--        keep      anything lower
--      A nearly written-off asset would give an endless ratio, so book value is never taken below 10% of cost.
--   3. Fixed assets that finish depreciating: active assets whose life ends in the next 12 months, and active assets already down to
--      salvage value (still in use, nothing left to depreciate).
-- Overlap checked: field service equipment (field.equipment, next_service_on) is the CUSTOMER's equipment that the company services,
-- not company assets, so it is not read here. The Vehicles screen already shows each vehicle's next service; this reuses its rule and
-- adds the company-wide list and the money side. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.ac_limits()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object(
    'soon_days', 30,          -- a service, inspection or scheduled job is "due" this many days ahead
    'soon_km', 500,           -- ... or this many km before the service distance
    'soon_hours', 25,         -- ... or this many running hours before the schedule
    'repair_days', 365,       -- repair spend window
    'replace_ratio', 0.50,    -- repair spend / book value to call it replace (with min_repairs)
    'min_repairs', 2,
    'one_off_ratio', 1.00,    -- a single repair this large against book value is enough
    'watch_ratio', 0.25,
    'book_floor_pct', 0.10,   -- book value is never taken below this share of cost
    'ending_days', 365)       -- "finishes depreciating" look-ahead
$$;

-- What is due or overdue, one row per vehicle service, vehicle inspection and equipment schedule
create or replace function analytics.ac_due(p_tenant uuid, p_today date default current_date)
returns table (source text, item_id uuid, name text, what text, due_on date, days_left int, km_left int, hours_left numeric, overdue boolean)
language sql stable security definer set search_path to '' as $$
  with lim as (select analytics.ac_limits() l)
  select 'vehicle', v.id, v.registration || coalesce(' ' || nullif(v.make_model, ''), ''), 'Service'::text,
         d.due_on, (d.due_on - p_today), d.km_left, null::numeric, (d.due_on < p_today or d.km_left < 0)
    from field.vehicles v
    cross join lim
    left join lateral (select s.service_date, s.odometer_km from field.vehicle_services s
                        where s.vehicle_id = v.id and s.tenant_id = p_tenant and s.kind in ('service', 'inspection')
                        order by s.service_date desc limit 1) ls on true
    cross join lateral (select
        case when v.service_every_months between 1 and 600
             then (coalesce(ls.service_date, v.created_at::date) + make_interval(months => v.service_every_months::int))::date end due_on,
        case when v.service_every_km between 1 and 1000000
             then coalesce(ls.odometer_km, 0) + v.service_every_km - coalesce(v.odometer_km, 0) end km_left) d
   where v.tenant_id = p_tenant and v.status <> 'retired'
     and (d.due_on <= p_today + (lim.l->>'soon_days')::int or d.km_left <= (lim.l->>'soon_km')::int)
  union all
  select 'vehicle', v.id, v.registration || coalesce(' ' || nullif(v.make_model, ''), ''), 'Inspection',
         v.inspection_due, (v.inspection_due - p_today), null, null, v.inspection_due < p_today
    from field.vehicles v cross join lim
   where v.tenant_id = p_tenant and v.status <> 'retired' and v.inspection_due is not null
     and v.inspection_due <= p_today + (lim.l->>'soon_days')::int
  union all
  select 'equipment', e.id, e.name, s.name,
         d.due_on, (d.due_on - p_today), null, d.hours_left, (d.due_on < p_today or d.hours_left < 0)
    from mfg.maint_schedules s
    join mfg.equipment e on e.id = s.equipment_id and e.tenant_id = p_tenant
    cross join lim
    cross join lateral (select
        case when s.every_days between 1 and 36500
             then coalesce(s.last_done_on, e.bought_on, e.created_at::date) + s.every_days end due_on,
        case when s.every_hours > 0
             then coalesce(s.last_done_hours, 0) + s.every_hours - coalesce(e.usage_hours, 0) end hours_left) d
   where s.tenant_id = p_tenant and s.active and e.status = 'active'
     and not exists (select 1 from mfg.maint_requests r where r.schedule_id = s.id and r.status in ('new', 'in_progress'))
     and (d.due_on <= p_today + (lim.l->>'soon_days')::int or d.hours_left <= (lim.l->>'soon_hours')::int)
$$;

-- Repair spend of the last 12 months per vehicle / plant item, with the fixed asset it matches (null when it matches none)
create or replace function analytics.ac_repairs(p_tenant uuid, p_today date default current_date)
returns table (asset_id uuid, source text, label text, spend numeric, repairs int)
language sql stable security definer set search_path to '' as $$
  with lim as (select (analytics.ac_limits()->>'repair_days')::int days),
  reg as (select r.id, r.name, r.start_date from accounting.asset_register(p_tenant) r where r.status = 'active')
  select m.id, 'vehicle', v.registration, x.spend, x.n
    from field.vehicles v
    cross join lim
    cross join lateral (select coalesce(sum(s.cost), 0) spend, count(*)::int n from field.vehicle_services s
                         where s.vehicle_id = v.id and s.tenant_id = p_tenant and s.kind = 'repair'
                           and s.service_date > p_today - lim.days and s.service_date <= p_today) x
    left join lateral (select g.id from reg g
                        where length(trim(v.registration)) >= 4 and position(lower(trim(v.registration)) in lower(g.name)) > 0
                        order by g.start_date desc limit 1) m on true
   where v.tenant_id = p_tenant and x.n > 0
  union all
  select m.id, 'equipment', e.name, x.spend, x.n
    from mfg.equipment e
    cross join lim
    cross join lateral (select coalesce(sum(r.cost), 0) spend, count(*)::int n from mfg.maint_requests r
                         where r.equipment_id = e.id and r.tenant_id = p_tenant and r.kind = 'corrective'
                           and r.status in ('repaired', 'in_progress', 'scrapped')
                           and coalesce(r.done_at, r.reported_at)::date > p_today - lim.days
                           and coalesce(r.done_at, r.reported_at)::date <= p_today) x
    left join lateral (select g.id from reg g
                        where lower(trim(e.name)) = lower(trim(g.name))
                           or (length(trim(coalesce(e.serial, ''))) >= 4 and position(lower(trim(e.serial)) in lower(g.name)) > 0)
                        order by g.start_date desc limit 1) m on true
   where e.tenant_id = p_tenant and x.n > 0
$$;

-- The whole answer for one company. No role check: callers are asset_care (checks) and the daily job.
create or replace function analytics.ac_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  l jsonb := analytics.ac_limits();
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_due jsonb; v_due_n int; v_overdue_n int;
  v_ver jsonb; v_replace_n int; v_watch_n int; v_keep_n int;
  v_unl_n int; v_unl_spend numeric;
  v_end jsonb; v_end_soon_n int; v_end_now_n int;
  v_sentence text;
begin
  select count(*)::int, count(*) filter (where overdue)::int into v_due_n, v_overdue_n from analytics.ac_due(p_tenant, p_today);
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) into v_due
    from (select source, item_id, name, what, due_on, days_left, km_left, hours_left, overdue
            from analytics.ac_due(p_tenant, p_today)
           order by overdue desc, days_left nulls last, km_left nulls last limit 12) t;

  -- repair or replace, per fixed asset (several vehicles or machines can sit on one asset)
  with rep as (
    select asset_id, sum(spend) spend, sum(repairs)::int n, string_agg(distinct label, ', ') labels
      from analytics.ac_repairs(p_tenant, p_today) where asset_id is not null group by asset_id),
  j as (
    select g.id, g.name, g.cost, g.book_value, rep.spend, rep.n, rep.labels,
           greatest(g.book_value, g.cost * (l->>'book_floor_pct')::numeric, 0.01) base,
           g.book_value < g.cost * (l->>'book_floor_pct')::numeric floored
      from rep join accounting.asset_register(p_tenant) g on g.id = rep.asset_id),
  w as (
    select j.*, round(100 * j.spend / j.base, 0) ratio_pct,
           case when j.spend / j.base >= (l->>'one_off_ratio')::numeric
                  or (j.spend / j.base >= (l->>'replace_ratio')::numeric and j.n >= (l->>'min_repairs')::int) then 'replace'
                when j.spend / j.base >= (l->>'watch_ratio')::numeric then 'watch'
                else 'keep' end verdict
      from j)
  select count(*) filter (where verdict = 'replace')::int, count(*) filter (where verdict = 'watch')::int,
         count(*) filter (where verdict = 'keep')::int,
         coalesce(jsonb_agg(jsonb_build_object(
           'asset_id', id, 'name', name, 'items', labels, 'verdict', verdict,
           'repairs', n, 'repair_spend', round(spend, 2), 'book_value', round(book_value, 2), 'cost', round(cost, 2),
           'ratio_pct', ratio_pct, 'floored', floored,
           'reason', format('Repairs in the last 12 months cost %s (%s repair%s), %s%% of %s.',
                            to_char(spend, 'FM999,999,999,990'), n, case when n = 1 then '' else 's' end, ratio_pct,
                            case when floored then to_char(base, 'FM999,999,999,990') || ' (10% of its cost, used because its book value is almost nil)'
                                 else 'its book value of ' || to_char(book_value, 'FM999,999,999,990') end))
           order by (verdict = 'replace') desc, ratio_pct desc) filter (where verdict <> 'keep'), '[]'::jsonb)
    into v_replace_n, v_watch_n, v_keep_n, v_ver from w;

  select count(*)::int, coalesce(sum(spend), 0) into v_unl_n, v_unl_spend
    from analytics.ac_repairs(p_tenant, p_today) where asset_id is null;

  -- depreciation finishing
  with reg as (select r.*, case when r.life_months between 1 and 1200
                                then (r.start_date + make_interval(months => r.life_months))::date end end_on
                 from accounting.asset_register(p_tenant) r where r.status = 'active'),
  c as (select reg.*, case when reg.book_value <= reg.salvage + 0.005 then 'at_salvage'
                           when reg.end_on > p_today and reg.end_on <= p_today + (l->>'ending_days')::int then 'ends_soon' end st
          from reg)
  select count(*) filter (where st = 'ends_soon')::int, count(*) filter (where st = 'at_salvage')::int,
         coalesce(jsonb_agg(jsonb_build_object('asset_id', id, 'name', name, 'status', st, 'ends_on', end_on,
                    'book_value', round(book_value, 2), 'cost', round(cost, 2)) order by (st = 'at_salvage') desc, end_on) filter (where st is not null), '[]'::jsonb)
    into v_end_soon_n, v_end_now_n, v_end from c;
  v_end := (select coalesce(jsonb_agg(e), '[]'::jsonb) from (select e from jsonb_array_elements(v_end) e limit 12) q);
  v_ver := (select coalesce(jsonb_agg(e), '[]'::jsonb) from (select e from jsonb_array_elements(v_ver) e limit 12) q);

  v_sentence := concat_ws(' ',
    case when v_due_n > 0 then format('%s item%s need%s maintenance within %s days%s.', v_due_n, case when v_due_n = 1 then '' else 's' end,
        case when v_due_n = 1 then 's' else '' end, l->>'soon_days',
        case when v_overdue_n > 0 then ' (' || v_overdue_n || ' already overdue)' else '' end)
      else 'No maintenance is due in the next ' || (l->>'soon_days') || ' days.' end,
    case when v_replace_n > 0 then format('%s asset%s %s repair bills high enough that replacing %s is the better call.', v_replace_n,
        case when v_replace_n = 1 then '' else 's' end, case when v_replace_n = 1 then 'has' else 'have' end,
        case when v_replace_n = 1 then 'it' else 'them' end) end,
    case when v_watch_n > 0 then format('%s more %s on watch.', v_watch_n, case when v_watch_n = 1 then 'is' else 'are' end) end,
    case when v_end_soon_n > 0 then format('%s asset%s finish%s depreciating within a year.', v_end_soon_n,
        case when v_end_soon_n = 1 then '' else 's' end, case when v_end_soon_n = 1 then 'es' else '' end) end,
    case when v_end_now_n > 0 then format('%s asset%s already at salvage value but still in use.', v_end_now_n,
        case when v_end_now_n = 1 then ' is' else 's are' end) end);

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'limits', l,
    'due_count', v_due_n, 'overdue_count', v_overdue_n, 'due', v_due,
    'replace_count', v_replace_n, 'watch_count', v_watch_n, 'keep_count', v_keep_n, 'verdicts', v_ver,
    'unjudged_items', v_unl_n, 'unjudged_spend', round(v_unl_spend, 2),
    'ending_soon_count', v_end_soon_n, 'at_salvage_count', v_end_now_n, 'ending', v_end,
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.asset_care(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ac_build(p_tenant, current_date);
end $$;

-- Daily 07:44 UTC: tell the owners once a month about overdue maintenance, and once a year per asset that should be replaced.
create or replace function analytics.asset_care_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; a jsonb; n int := 0; v_month text := to_char(current_date, 'YYYY-MM'); v_year text := to_char(current_date, 'YYYY');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and (exists (select 1 from field.vehicles v where v.tenant_id = m2.tenant_id and v.status <> 'retired')
         or exists (select 1 from mfg.equipment e where e.tenant_id = m2.tenant_id and e.status = 'active')
         or exists (select 1 from accounting.fixed_assets f where f.tenant_id = m2.tenant_id and f.status = 'active'))
  loop
    begin
      g := analytics.ac_build(t.tenant_id, current_date);
      if (g->>'overdue_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (g->>'overdue_count') || ' overdue maintenance job' || case when (g->>'overdue_count') = '1' then '' else 's' end,
               g->>'sentence', '/dashboard/accounting/assets#assetcare', 'assetcare:overdue:' || v_month, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
      for a in select e from jsonb_array_elements(g->'verdicts') e where e->>'verdict' = 'replace' loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Consider replacing ' || (a->>'name'), a->>'reason',
               '/dashboard/accounting/assets#assetcare', 'assetcare:replace:' || (a->>'asset_id') || ':' || v_year, 'insights'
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

revoke all on function analytics.ac_limits(), analytics.ac_due(uuid, date), analytics.ac_repairs(uuid, date),
  analytics.ac_build(uuid, date), analytics.asset_care_notify_all() from public, anon, authenticated;
revoke all on function analytics.asset_care(uuid) from public, anon;
grant execute on function analytics.asset_care(uuid) to authenticated;

select cron.schedule('asset-care-daily', '44 7 * * *', 'select analytics.asset_care_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'asset-care-daily');
