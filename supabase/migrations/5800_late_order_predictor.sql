-- 5800 Late order predictor.
--
-- Tells the owner which open customer orders and jobs are likely to miss their date, and why, before the customer asks.
-- It reads what is already there and invents no new rules for stock or suppliers:
--   * stock and incoming goods follow the same rule as Supply gaps (1595) and procure.on_order: ordered minus the larger of
--     received and billed, dated by the supplier's promised date, else the PO's expected date, else order date + lead time,
--     pushed back by how late that supplier has usually been (planning.vendor_lateness, 2+ deliveries). Open production
--     orders (mfg.orders, confirmed or in progress) count as incoming on their due date.
--   * lead time of a new order comes from procure.item_plan (the same plan Smart reorder 5341 and Replenishment use).
--   * jobs: field.jobs not yet started, with the date the customer was promised (the same date Promise Keeper 5420 uses:
--     window end, else resolve-by, else scheduled end). Parts still to be used are field.job_parts without a stock movement.
--     Staff time comes from field.technicians (working days and hours), with approved leave (hr.leave_requests) and the
--     published rota (hr.rota_shifts) taking over for any week where that person has rota shifts.
-- Three reasons, worst one shown per order or job:
--   stock_short    on hand plus everything inbound by the due date does not cover this order and the ones due before it;
--                  a new order would land after the due date (days at risk), or still can if placed by the shown date
--   supplier_late  a purchase order or production order does cover it, but is expected after the due date
--   no_staff       the technician (or, if nobody is assigned, the team with the right skills) has less working time before
--                  the due date than the jobs due by then need
--   overdue        promised date passed and still open (only when no other reason is found)
-- Customers' orders and jobs are served earliest due date first, so an order due next week is not blamed for stock an
-- earlier order already needs.
--
-- Sales orders had no promised date, so this adds one nullable column, revenue.orders.promised_date (nothing else about
-- orders changes). Open orders without one are listed, with a date box, so they can be added. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view. Daily job 07:30 UTC.

alter table revenue.orders add column if not exists promised_date date;

-- Who is waiting for what: one row per open order or job and stock item (parts still owed or still to be used)
create or replace function analytics.lo_commitments(p_tenant uuid)
returns table (kind text, ref_id uuid, ref text, customer text, due date, item_id uuid, qty numeric, link text)
language sql stable security definer set search_path to '' as $$
  select 'order', o.id, 'SO-' || lpad(o.number::text, 4, '0'), coalesce(c.name, 'Customer'), o.promised_date, f.item_id,
         sum(greatest(f.ordered - f.delivered, 0)), '/dashboard/revenue/fulfilment'
    from revenue.orders o
    left join accounting.customers c on c.id = o.customer_id
    cross join lateral revenue.fulfil_lines(o) f
   where o.tenant_id = p_tenant and o.status = 'open' and o.invoice_id is null and jsonb_typeof(o.line_items) = 'array'
     and f.item_id is not null and f.ordered > f.delivered
   group by o.id, o.number, c.name, o.promised_date, f.item_id
  union all
  select 'job', j.id, 'Job ' || j.number, coalesce(c.name, j.customer_name, 'Customer'),
         (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date,
         jp.item_id, sum(jp.quantity), '/dashboard/field/jobs/' || j.id
    from field.jobs j
    join field.job_parts jp on jp.job_id = j.id and jp.tenant_id = p_tenant and jp.movement_id is null and jp.item_id is not null
    left join accounting.customers c on c.id = j.customer_id
   where j.tenant_id = p_tenant and j.status in ('new', 'scheduled', 'travelling', 'on_site')
   group by j.id, j.number, c.name, j.customer_name, j.window_end, j.resolve_due, j.scheduled_end, jp.item_id
$$;

-- Goods still to come, by item and date
create or replace function analytics.lo_incoming(p_tenant uuid, p_today date)
returns table (item_id uuid, ref text, vendor text, likely_on date, qty numeric, late_days int)
language sql stable security definer set search_path to '' as $$
  with pol as (
    select p.id po, p.po_number, p.vendor_id, p.order_date, p.expected_date, p.supplier_promised_date,
           (l->>'item_id')::uuid item_id, sum(procure.safe_qty(l->>'quantity')) q
      from accounting.purchase_orders p,
           jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]'::jsonb end) l
     where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved', 'billed') and procure.is_uuid(l->>'item_id')
     group by 1, 2, 3, 4, 5, 6, 7
  ), rec as (
    select rc.po_id po, rl.item_id, sum(rl.quantity - coalesce(rl.rejected, 0)) q
      from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
     where rc.tenant_id = p_tenant group by 1, 2
  ), bil as (
    select b.po_id po, (l->>'item_id')::uuid item_id, sum(procure.safe_qty(l->>'quantity')) q
      from accounting.bills b,
           jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) l
     where b.tenant_id = p_tenant and b.po_id is not null and b.status in ('open', 'partial', 'paid') and procure.is_uuid(l->>'item_id')
     group by 1, 2
  ), late as (
    select vl.vendor_id, ceil(vl.avg_late)::int days from planning.vendor_lateness(p_tenant) vl where vl.deliveries >= 2
  ), open_po as (
    select pol.*, greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0) remaining
      from pol left join rec on rec.po = pol.po and rec.item_id = pol.item_id
               left join bil on bil.po = pol.po and bil.item_id = pol.item_id
  )
  select o.item_id, o.po_number, v.name,
         greatest(coalesce(o.supplier_promised_date, o.expected_date,
                           o.order_date + coalesce(vt.lead_days, (procure.cfg(p_tenant)).default_lead_days)) + coalesce(lt.days, 0), p_today),
         o.remaining, coalesce(lt.days, 0)
    from open_po o
    left join accounting.vendors v on v.id = o.vendor_id and v.tenant_id = p_tenant
    left join procure.vendor_terms vt on vt.vendor_id = o.vendor_id and vt.tenant_id = p_tenant
    left join late lt on lt.vendor_id = o.vendor_id
   where o.remaining > 0
  union all
  select m.item_id, 'MO-' || m.number, 'In-house production', greatest(coalesce(m.due_date, p_today), p_today),
         greatest(m.quantity - m.produced, 0), 0
    from mfg.orders m
   where m.tenant_id = p_tenant and m.status in ('confirmed', 'in_progress') and m.quantity > m.produced
$$;

-- Working minutes per technician per day (hours and days, then leave, then the rota for weeks that have one)
create or replace function analytics.lo_tech_days(p_tenant uuid, p_from date, p_to date)
returns table (tech_id uuid, day date, minutes int)
language sql stable security definer set search_path to '' as $$
  select x.tech_id, x.day,
         case when x.half then (x.mins / 2) else x.mins end
    from (
      select t.id tech_id, g.d as day, e.id emp,
             exists (select 1 from hr.leave_requests lr where lr.tenant_id = p_tenant and lr.employee_id = e.id and lr.status = 'approved'
                        and g.d between lr.start_date and lr.end_date and coalesce(lr.half_day, false) and lr.start_date = lr.end_date) half,
             case
               when exists (select 1 from hr.leave_requests lr where lr.tenant_id = p_tenant and lr.employee_id = e.id and lr.status = 'approved'
                              and g.d between lr.start_date and lr.end_date and not (coalesce(lr.half_day, false) and lr.start_date = lr.end_date)) then 0
               when e.id is not null and exists (select 1 from hr.rota_shifts r where r.tenant_id = p_tenant and r.employee_id = e.id
                              and r.shift_date between date_trunc('week', g.d::timestamp)::date and date_trunc('week', g.d::timestamp)::date + 6) then
                 coalesce((select round(sum(greatest(coalesce(r.hours, extract(epoch from r.ends_at - r.starts_at) / 3600.0
                                                            - coalesce(r.break_minutes, 0) / 60.0), 0)) * 60)::int
                             from hr.rota_shifts r where r.tenant_id = p_tenant and r.employee_id = e.id and r.shift_date = g.d), 0)
               when extract(isodow from g.d)::int = any (t.work_days) then greatest(round(extract(epoch from t.work_end - t.work_start) / 60)::int, 0)
               else 0 end mins
        from field.technicians t
        left join lateral (select e2.id from hr.employees e2 where e2.tenant_id = p_tenant and e2.user_id = t.user_id
                            order by e2.created_at limit 1) e on true
        cross join generate_series(0, p_to - p_from) gs(n)
        cross join lateral (select p_from + gs.n as d) g
       where t.tenant_id = p_tenant and t.active
    ) x
$$;

-- Stock reasons: stock_short and supplier_late
create or replace function analytics.lo_stock_risks(p_tenant uuid, p_today date, p_days int)
returns table (kind text, ref_id uuid, ref text, customer text, due date, link text, item text, unit text, short numeric,
               reason text, days_at_risk int, arrive_on date, order_by date, source_ref text, supplier text, late_days int)
language plpgsql stable security definer set search_path to '' as $$
#variable_conflict use_column
declare v_default_lead int := (procure.cfg(p_tenant)).default_lead_days;
begin
  return query
  with inc as (select * from analytics.lo_incoming(p_tenant, p_today)),
  com as (   -- served earliest due date first; orders with no date come last and still use up stock
    select c.*, sum(c.qty) over (partition by c.item_id order by (c.due is null), c.due, c.kind, c.ref) cum
      from analytics.lo_commitments(p_tenant) c
  ), calc as (
    select c.*, it.name item_name, it.unit item_unit, greatest(it.quantity, 0)::numeric on_hand,
           greatest(it.quantity, 0) + coalesce((select sum(i.qty) from inc i where i.item_id = c.item_id and i.likely_on <= c.due), 0) supply_by_due
      from com c join inventory.items it on it.id = c.item_id and it.tenant_id = p_tenant
     where c.due between p_today - 30 and p_today + p_days
  ), short as (
    select * from calc where cum > supply_by_due
  ), cover as (   -- the first inbound arrival that makes up the gap
    select s.*, cv.likely_on cover_on, cv.ref cover_ref, cv.vendor cover_vendor, cv.late_days cover_late
      from short s
      left join lateral (
        select x.likely_on, x.ref, x.vendor, x.late_days
          from (select i.likely_on, i.ref, i.vendor, i.late_days, sum(i.qty) over (order by i.likely_on, i.ref) cq
                  from inc i where i.item_id = s.item_id) x
         where s.on_hand + x.cq >= s.cum
         order by x.likely_on, x.ref limit 1) cv on true
  ), leads as (
    select z.item_id, coalesce((p.pl->>'lead_days')::int, v_default_lead) lead_days, p.pl->>'vendor' vendor
      from (select distinct item_id from cover where cover_on is null) z
      left join lateral (select procure.item_plan(p_tenant, z.item_id) pl) p on true
  )
  select c.kind, c.ref_id, c.ref, c.customer, c.due, c.link, c.item_name, c.item_unit,
         least(c.qty, c.cum - c.supply_by_due),
         case when c.cover_on is not null then 'supplier_late' else 'stock_short' end,
         case when c.cover_on is not null then (c.cover_on - c.due)
              else greatest(p_today + l.lead_days - c.due, 0) end,
         coalesce(c.cover_on, p_today + l.lead_days),
         case when c.cover_on is null then c.due - l.lead_days end,
         c.cover_ref, coalesce(c.cover_vendor, l.vendor), c.cover_late
    from cover c left join leads l on l.item_id = c.item_id
   where c.cover_on is not null                                   -- supplier_late: always worth knowing
      or p_today + l.lead_days > c.due                            -- a new order would land after the due date
      or c.due - l.lead_days <= p_today + 7;                      -- still fine, but the order must go this week
end $$;

-- Staff reason: no_staff
create or replace function analytics.lo_staff_risks(p_tenant uuid, p_today date, p_days int)
returns table (ref_id uuid, tech text, assigned boolean, need_min int, cap_min int, free_on date, days_at_risk int)
language sql stable security definer set search_path to '' as $$
  with techs as (
    select t.id, t.display_name, coalesce(t.skills, '{}') skills from field.technicians t where t.tenant_id = p_tenant and t.active
  ), days as (
    select * from analytics.lo_tech_days(p_tenant, p_today, p_today + 120)
  ), jb as (
    select j.id, j.number, j.technician_id, coalesce(j.required_skills, '{}') req, t.id is not null as assigned, t.display_name tech,
           (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date due,
           coalesce(j.estimated_minutes, jt.duration_minutes, 60) mins
      from field.jobs j
      left join field.job_types jt on jt.id = j.job_type_id
      left join techs t on t.id = j.technician_id
     where j.tenant_id = p_tenant and j.status in ('new', 'scheduled')
       and coalesce(j.window_end, j.resolve_due, j.scheduled_end) is not null
  )
  select j.id, j.tech, j.assigned, d.need::int, c.cap::int, f.free_on, coalesce(f.free_on, p_today + 121) - j.due
    from jb j
    cross join lateral (
      select coalesce(sum(k.mins), 0) need from jb k
       where (k.due, k.number) <= (j.due, j.number)
         and case when j.assigned then k.technician_id = j.technician_id
                  else (k.assigned and exists (select 1 from techs q where q.id = k.technician_id and q.skills @> j.req))
                    or (not k.assigned and k.req = j.req) end) d
    cross join lateral (
      select coalesce(sum(td.minutes), 0) cap from days td join techs q on q.id = td.tech_id
       where td.day <= j.due and case when j.assigned then q.id = j.technician_id else q.skills @> j.req end) c
    cross join lateral (
      select min(x.day) free_on
        from (select td.day, sum(sum(td.minutes)) over (order by td.day) cum
                from days td join techs q on q.id = td.tech_id
               where case when j.assigned then q.id = j.technician_id else q.skills @> j.req end
               group by td.day) x
       where x.cum >= d.need) f
   where j.due between p_today and p_today + p_days and c.cap < d.need
$$;

-- The whole answer for one company. No role check: callers are late_orders (checks) and the daily job.
create or replace function analytics.lo_build(p_tenant uuid, p_today date default current_date, p_days int default 60)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_undated jsonb; v_undated_n int;
begin
  with stock as (
    select s.kind, s.ref_id, s.ref, s.customer, s.due, s.link, s.reason, s.days_at_risk, s.item, s.short, s.arrive_on,
           s.order_by, s.supplier, s.source_ref, s.late_days, null::text as tech, null::int as need_min, null::int as cap_min,
           null::boolean as assigned, null::date as free_on, s.unit
      from analytics.lo_stock_risks(p_tenant, p_today, p_days) s
  ), staff as (
    select 'job'::text, f.ref_id, 'Job ' || j.number, coalesce(c.name, j.customer_name, 'Customer'),
           (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date,
           '/dashboard/field/jobs/' || j.id, 'no_staff'::text, f.days_at_risk, null::text, null::numeric, null::date, null::date,
           null::text, null::text, null::int, f.tech, f.need_min, f.cap_min, f.assigned, f.free_on, null::text
      from analytics.lo_staff_risks(p_tenant, p_today, p_days) f
      join field.jobs j on j.id = f.ref_id
      left join accounting.customers c on c.id = j.customer_id
  ), hits as (
    select * from stock union all select * from staff
  ), late as (   -- open and past their promised date, where nothing above explains it
    select o.kind, o.ref_id, o.ref, o.customer, o.due, o.link, 'overdue'::text, (p_today - o.due)::int, null::text, null::numeric,
           null::date, null::date, null::text, null::text, null::int, null::text, null::int, null::int, null::boolean, null::date, null::text
      from (select distinct c.kind, c.ref_id, c.ref, c.customer, c.due, c.link from analytics.lo_commitments(p_tenant) c where c.kind = 'order') o
     where o.due between p_today - 30 and p_today - 1
       and not exists (select 1 from hits f where f.kind = o.kind and f.ref_id = o.ref_id)
    union
    select 'job', j.id, 'Job ' || j.number, coalesce(c.name, j.customer_name, 'Customer'),
           (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date,
           '/dashboard/field/jobs/' || j.id, 'overdue', (p_today - (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date)::int,
           null, null, null, null, null, null, null, null, null, null, null, null, null
      from field.jobs j left join accounting.customers c on c.id = j.customer_id
     where j.tenant_id = p_tenant and j.status in ('new', 'scheduled')
       and (coalesce(j.window_end, j.resolve_due, j.scheduled_end) at time zone coalesce(scheduler.tz(p_tenant), 'UTC'))::date between p_today - 30 and p_today - 1
       and not exists (select 1 from hits f where f.kind = 'job' and f.ref_id = j.id)
  ), pick as (
    select distinct on (x.kind, x.ref_id) x.*
      from (select * from hits union all select * from late) x
     order by x.kind, x.ref_id, x.days_at_risk desc, (x.reason = 'overdue')
  ), shaped as (
    select p.*, (p.due - p_today) days_left,
      case p.reason
        when 'supplier_late' then format('%s of %s short on hand. %s is expected %s%s, %s day%s after the due date.',
             rtrim(to_char(p.short, 'FM999,999,990.##'), '.'), p.item, coalesce(p.supplier, 'The supplier'), to_char(p.arrive_on, 'FMDD Mon'),
             case when p.source_ref is not null then ' (' || p.source_ref || ')' else '' end, p.days_at_risk, case when p.days_at_risk = 1 then '' else 's' end)
             || case when coalesce(p.late_days, 0) > 0 then format(' They are usually %s day%s late.', p.late_days, case when p.late_days = 1 then '' else 's' end) else '' end
        when 'stock_short' then
          case when p.days_at_risk > 0 then format('%s of %s short and nothing on order covers it. A new order takes about %s days, so it lands %s day%s after the due date.',
                 rtrim(to_char(p.short, 'FM999,999,990.##'), '.'), p.item, (p.arrive_on - p_today), p.days_at_risk, case when p.days_at_risk = 1 then '' else 's' end)
               else format('%s of %s short and nothing on order covers it. Order by %s to make the date.',
                 rtrim(to_char(p.short, 'FM999,999,990.##'), '.'), p.item, to_char(p.order_by, 'FMDD Mon')) end
        when 'no_staff' then
          case when p.assigned then format('%s has %s of work due by then and only %s of working time before the due date (leave, rota and hours counted).%s',
                 p.tech, rtrim(to_char(p.need_min / 60.0, 'FM990.#'), '.') || ' h', rtrim(to_char(p.cap_min / 60.0, 'FM990.#'), '.') || ' h',
                 case when p.free_on is not null then ' Free from ' || to_char(p.free_on, 'FMDD Mon') || '.' else ' No free time in the next 120 days.' end)
               else format('Nobody is assigned. The team with the right skills needs %s for work due by then and has %s before the due date.%s',
                 rtrim(to_char(p.need_min / 60.0, 'FM990.#'), '.') || ' h', rtrim(to_char(p.cap_min / 60.0, 'FM990.#'), '.') || ' h',
                 case when p.free_on is not null then ' Free from ' || to_char(p.free_on, 'FMDD Mon') || '.' else ' No free time in the next 120 days.' end) end
        else format('Promised %s day%s ago and still open.', p.days_at_risk, case when p.days_at_risk = 1 then '' else 's' end) end detail
      from pick p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', s.kind, 'id', s.ref_id, 'ref', s.ref, 'customer', s.customer, 'due', s.due, 'days_left', s.days_left,
           'status', case when s.days_at_risk > 0 then 'late' else 'order_by' end,
           'reason', s.reason, 'days_at_risk', s.days_at_risk, 'detail', s.detail, 'item', s.item, 'short', s.short,
           'order_by', s.order_by, 'link', s.link)
         order by s.days_at_risk desc, s.due, s.ref), '[]'::jsonb)
    into v_rows from shaped s;

  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'ref', u.ref, 'customer', u.customer, 'order_date', u.order_date, 'total', u.total,
                                                          'currency', u.currency) order by u.order_date desc) filter (where u.rk <= 8), '[]'::jsonb)
    into v_undated_n, v_undated
    from (select o.id, 'SO-' || lpad(o.number::text, 4, '0') ref, coalesce(c.name, 'Customer') customer, o.order_date, o.total, o.currency,
                 row_number() over (order by o.order_date desc) rk
            from revenue.orders o left join accounting.customers c on c.id = o.customer_id
           where o.tenant_id = p_tenant and o.status = 'open' and o.invoice_id is null and o.promised_date is null and jsonb_typeof(o.line_items) = 'array'
             and exists (select 1 from revenue.fulfil_lines(o) f where f.item_id is not null and f.ordered > f.delivered)) u;

  return jsonb_build_object(
    'as_of', p_today, 'look_ahead_days', p_days,
    'late', (select count(*) from jsonb_array_elements(v_rows) r where r->>'status' = 'late' and r->>'reason' <> 'overdue'),
    'overdue', (select count(*) from jsonb_array_elements(v_rows) r where r->>'reason' = 'overdue'),
    'order_by', (select count(*) from jsonb_array_elements(v_rows) r where r->>'status' = 'order_by'),
    'rows', v_rows,
    'undated_count', v_undated_n, 'undated', v_undated);
end $$;

-- What the card calls
create or replace function analytics.late_orders(p_tenant uuid, p_days int default 60)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_days is null or p_days not between 7 and 120 then
    raise exception 'Look ahead between 7 and 120 days' using errcode = '22023';
  end if;
  return analytics.lo_build(p_tenant, current_date, p_days);
end $$;

-- Give an open order its promised date (or clear it)
create or replace function analytics.late_order_set_promise(p_tenant uuid, p_order uuid, p_date date)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_order date;
begin
  perform analytics.ceo_role(p_tenant);
  select o.order_date into v_order from revenue.orders o where o.id = p_order and o.tenant_id = p_tenant and o.status = 'open';
  if not found then raise exception 'Not found' using errcode = 'P0002'; end if;
  if p_date is not null and (p_date < v_order or p_date > current_date + 730) then
    raise exception 'Pick a date between the order date and two years from now' using errcode = '22023';
  end if;
  update revenue.orders set promised_date = p_date where id = p_order and tenant_id = p_tenant;
end $$;

-- Tell the owners once about each order or job that is now likely to be late (the five worst for one company)
create or replace function analytics.late_orders_notify(p_tenant uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare g jsonb := analytics.lo_build(p_tenant, current_date, 60); r jsonb; n int := 0;
begin
  for r in
    select x from jsonb_array_elements(g->'rows') x where x->>'status' = 'late' and x->>'reason' <> 'overdue' limit 5
  loop
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    select p_tenant, o.user_id,
           (r->>'ref') || ' for ' || (r->>'customer') || ' is likely late (' || (r->>'days_at_risk') || ' day' ||
             case when (r->>'days_at_risk') = '1' then '' else 's' end || ')',
           r->>'detail', '/dashboard/revenue/fulfilment#late-orders',
           'late-orders:' || (r->>'kind') || ':' || (r->>'id') || ':' || (r->>'due'), 'insights'
      from public.tenant_members o where o.tenant_id = p_tenant and o.role = 'owner'
    on conflict do nothing;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Daily, for companies that have an order or job due in the window
create or replace function analytics.late_orders_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from revenue.orders o where o.tenant_id = m.tenant_id and o.status = 'open' and o.invoice_id is null
                       and o.promised_date between current_date - 30 and current_date + 60)
         or exists (select 1 from field.jobs j where j.tenant_id = m.tenant_id and j.status in ('new', 'scheduled')
                       and coalesce(j.window_end, j.resolve_due, j.scheduled_end) between now() - interval '31 days' and now() + interval '62 days'))
  loop
    begin
      n := n + analytics.late_orders_notify(t.tenant_id);
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.lo_commitments(uuid), analytics.lo_incoming(uuid, date), analytics.lo_tech_days(uuid, date, date),
  analytics.lo_stock_risks(uuid, date, int), analytics.lo_staff_risks(uuid, date, int), analytics.lo_build(uuid, date, int),
  analytics.late_orders_notify(uuid), analytics.late_orders_notify_all() from public, anon, authenticated;
revoke all on function analytics.late_orders(uuid, int), analytics.late_order_set_promise(uuid, uuid, date) from public, anon;
grant execute on function analytics.late_orders(uuid, int), analytics.late_order_set_promise(uuid, uuid, date) to authenticated;

select cron.schedule('late-orders-daily', '30 7 * * *', 'select analytics.late_orders_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'late-orders-daily');

notify pgrst, 'reload schema';
