-- 1670: three Brain agents for manufacturing and field service operations. Rules only, no AI.
--
--   mfg_material_shortage  Open manufacturing orders (draft, confirmed, in progress) whose remaining component needs,
--                          added up per component across all open orders, are more than what is on hand plus what is
--                          already on order (draft, pending and approved purchase orders and draft bills, the same
--                          count inventory.reorder_suggestions uses). Proposes the shortfall per component, grouped by
--                          the item's supplier, at the last price paid. Approving re-checks the shortfall and creates
--                          DRAFT purchase orders through inventory.create_reorder_orders, one per supplier, expected
--                          by the earliest due date of the orders that need them. Items without a supplier get a
--                          to-do instead. Because draft orders count as on order, a second approval adds nothing.
--   mfg_reschedule         Open manufacturing orders that will miss their due date:
--                            material: on-hand stock is given to orders by due date; what is still short is matched to
--                            open purchase orders by their promised or expected date. The order is ready when its last
--                            short component arrives. Arriving on the due date counts as in time.
--                            capacity: open work orders (planned minutes less charged) are loaded onto each work centre
--                            by due date against its daily capacity hours on its working days.
--                          Proposes the later of the two dates as the new due date, with the reason. Orders waiting on
--                          material that has no purchase order or no delivery date are left out (no date can be given;
--                          mfg_material_shortage covers them). Approving re-checks and moves the due date of DRAFT
--                          orders through mfg.save_order; confirmed or started orders cannot be edited there, so they
--                          get a to-do with the new date and reason instead. Never moves a date without approval.
--                          decide_agent already requires a manager.
--   job_schedule           Open field jobs with no technician whose customer window, response target or resolve target
--                          falls within the next 3 days. For each it looks over today and the next 3 days in 30-minute
--                          steps for the earliest slot where an active technician with every required skill (job and
--                          job type) has no warning at all from field.conflicts (no overlap or busy time, not away,
--                          within working hours and days, inside the customer window and response target). Ties go to
--                          the technician whose home base is nearest the site, when both have coordinates. Slots given
--                          to earlier jobs in the same run are not reused. Approving calls field.schedule_job without
--                          force, so if anything has changed and the slot now clashes, the job is skipped, never
--                          double-booked. Jobs already assigned are skipped.
--
-- Each agent is a row in planning.agent_registry (scan_<key> finds work, approve_<key> runs after
-- planning.decide_agent has marked the proposal approved; 1655). Additive only.
-- Undo: supabase/rollback/1670_ops_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.ops_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  perform accounting.require_manager(p_tenant);
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;

revoke all on function planning.ops_proposal(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- mfg_material_shortage
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.mfg_shortage_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with o as (
    select o.id, o.number, o.due_date from mfg.orders o
    where o.tenant_id = p_tenant and o.status in ('draft', 'confirmed', 'in_progress') and o.quantity > o.produced
  ), need as (
    select c.item_id, sum(greatest(c.required - c.consumed, 0)) as need, min(o.due_date) as needed_by,
      string_agg(distinct 'MO-' || o.number, ', ') as orders
    from mfg.order_components c join o on o.id = c.order_id
    where c.tenant_id = p_tenant
    group by 1 having sum(greatest(c.required - c.consumed, 0)) > 0
  ), ordered as (
    select (l->>'item_id')::uuid as item_id, (l->>'quantity')::numeric as quantity
    from accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved')
      and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    union all
    select (l->>'item_id')::uuid, (l->>'quantity')::numeric
    from accounting.bills b, jsonb_array_elements(b.line_items) l
    where b.tenant_id = p_tenant and b.status = 'draft'
      and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
  ), on_order as (
    select item_id, sum(quantity) as quantity from ordered group by 1
  ), last_cost as (
    select distinct on (item_id) item_id, round(cost / change, 4) as unit_cost
    from inventory.movements
    where tenant_id = p_tenant and bill_id is not null and change > 0
    order by item_id, created_at desc
  ), s as (
    select i.id as item_id, i.sku, i.name, i.vendor_id, v.name as vendor, n.need, greatest(i.quantity, 0) as on_hand,
      coalesce(oo.quantity, 0) as on_order, ceil(n.need - greatest(i.quantity, 0) - coalesce(oo.quantity, 0))::int as qty,
      round(coalesce(lc.unit_cost, i.avg_cost, 0), 4) as unit_price, n.needed_by, n.orders
    from need n
    join inventory.items i on i.id = n.item_id and i.tenant_id = p_tenant
    left join on_order oo on oo.item_id = n.item_id
    left join last_cost lc on lc.item_id = n.item_id
    left join accounting.vendors v on v.id = i.vendor_id and v.tenant_id = p_tenant
    where n.need - greatest(i.quantity, 0) - coalesce(oo.quantity, 0) > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'short:' || s.item_id, 'item_id', s.item_id, 'sku', s.sku, 'name', s.name,
      'vendor_id', s.vendor_id, 'vendor', s.vendor, 'needed', s.need, 'on_hand', s.on_hand, 'on_order', s.on_order,
      'quantity', s.qty, 'unit_price', s.unit_price, 'amount', round(s.qty * s.unit_price, 2),
      'needed_by', s.needed_by, 'expected', greatest(coalesce(s.needed_by, current_date), current_date), 'orders', s.orders,
      'title', 'Order ' || s.qty || ' ' || s.name || coalesce(' from ' || s.vendor, ''),
      'why', s.orders || ' need ' || s.need || '; ' || s.on_hand || ' on hand and ' || s.on_order || ' already on order, so '
        || s.qty || ' short' || coalesce('. First needed ' || to_char(s.needed_by, 'FMDD Mon'), '') || '.',
      'warning', case when s.vendor_id is null then 'No supplier set on this item, so it can''t be ordered here' end,
      'link', '/dashboard/inventory/items/' || s.item_id) order by s.vendor nulls last, s.name), '[]'::jsonb)
  from s;
$function$;

revoke all on function planning.mfg_shortage_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_mfg_material_shortage(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int; missing int;
begin
  items := planning.mfg_shortage_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x where x->>'vendor_id' is not null), 0);
  missing := (select count(*) from jsonb_array_elements(items) x where x->>'vendor_id' is null);
  title := case when n = 0 then 'Every production order has its materials covered'
                when n = 1 then '1 component short for production'
                else n || ' components short for production' end;
  summary := 'Components that open production orders still need, more than you have on hand and on order. Approving '
    || 'creates draft purchase orders for the shortfall, one per supplier, at the last price paid, for you to check and send.'
    || case when missing > 0 then ' ' || missing || ' need a supplier first and get a to-do instead.' else '' end;
  return next;
end;
$function$;

revoke all on function planning.scan_mfg_material_shortage(uuid) from public, anon, authenticated;

create or replace function planning.approve_mfg_material_shortage(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.ops_proposal(p_tenant, p_proposal, 'mfg_material_shortage');
  c jsonb := planning.mfg_shortage_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb; v_nosup jsonb := '[]'::jsonb;
  v_made jsonb := '[]'::jsonb;
  g record;
  r json; t jsonb := null;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('name', it->>'name', 'reason', 'already on order or no longer needed'); continue;
    end if;
    if cur->>'vendor_id' is null then
      v_nosup := v_nosup || jsonb_build_object('key', cur->>'key',
        'task', left('Set a supplier for ' || (cur->>'name') || coalesce(' (' || (cur->>'sku') || ')', ''), 200),
        'why', 'Production needs ' || (cur->>'quantity') || ' more but no supplier is set on the item.',
        'link', cur->>'link', 'due_in_days', 1);
      continue;
    end if;
    v_lines := v_lines || jsonb_build_object('item_id', cur->>'item_id', 'vendor_id', cur->>'vendor_id',
      'quantity', least((cur->>'quantity')::int, greatest((it->>'quantity')::int, 1)),
      'unit_price', cur->>'unit_price', 'expected', cur->>'expected');
  end loop;

  for g in select l->>'vendor_id' as vendor_id, min((l->>'expected')::date) as expected,
                  jsonb_agg(l - 'expected') as lines
             from jsonb_array_elements(v_lines) l group by 1 loop
    r := inventory.create_reorder_orders(p_tenant, g.lines, g.expected);
    v_made := v_made || (r::jsonb);
  end loop;
  if jsonb_array_length(v_nosup) > 0 then
    t := planning.act_registry(p_tenant, v_nosup, '{}', 'mfg_material_shortage');
  end if;

  return jsonb_build_object('ok', true, 'agent', 'mfg_material_shortage', 'orders', v_made, 'lines', v_lines,
    'skipped', v_skipped, 'need_supplier', jsonb_array_length(v_nosup), 'tasks', t,
    'message', jsonb_array_length(v_made) || ' draft purchase order' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' created. Check and send them from Purchase orders.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' already on order.' else '' end
      || case when jsonb_array_length(v_nosup) > 0 then ' ' || jsonb_array_length(v_nosup) || ' need a supplier (added to your to-do list).' else '' end);
end;
$function$;

revoke all on function planning.approve_mfg_material_shortage(uuid, uuid) from public, anon;
grant execute on function planning.approve_mfg_material_shortage(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- mfg_reschedule
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.mfg_reschedule_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with o as (
    select o.id, o.number, o.due_date, o.status, o.item_id from mfg.orders o
    where o.tenant_id = p_tenant and o.status in ('draft', 'confirmed', 'in_progress') and o.quantity > o.produced
      and o.due_date is not null
  ), comp as (
    select c.order_id, c.item_id, greatest(c.required - c.consumed, 0) as rem, o.due_date, o.number
    from mfg.order_components c join o on o.id = c.order_id
    where c.tenant_id = p_tenant and c.required > c.consumed
  ), alloc as (
    select comp.*, greatest(i.quantity, 0) as on_hand, i.name as item,
      sum(comp.rem) over (partition by comp.item_id order by comp.due_date, comp.number rows unbounded preceding) as cum
    from comp join inventory.items i on i.id = comp.item_id
  ), short as (
    select a.*, a.cum - a.on_hand as gap from alloc a where a.cum > a.on_hand
  ), po as (
    select (l->>'item_id')::uuid as item_id, (l->>'quantity')::numeric as qty, p.po_number,
      coalesce(p.supplier_promised_date, p.expected_date) as arrives,
      sum((l->>'quantity')::numeric) over (partition by (l->>'item_id')::uuid
        order by coalesce(p.supplier_promised_date, p.expected_date) nulls last, p.po_number rows unbounded preceding) as cum
    from accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved')
      and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
  ), ready as (
    select s.order_id, s.item, f.po_number, greatest(f.arrives, current_date) as arrives
    from short s
    left join lateral (select po.po_number, po.arrives from po where po.item_id = s.item_id and po.cum >= s.gap
                       order by po.cum limit 1) f on true
  ), mat as (
    select r.order_id, bool_or(r.arrives is null) as unknown, max(r.arrives) as ready_on,
      (array_agg(r.item || ' (' || r.po_number || ' arrives ' || to_char(r.arrives, 'FMDD Mon') || ')' order by r.arrives desc nulls last))[1] as last_item
    from ready r group by 1
  ), wo as (
    select w.order_id, w.work_centre_id, greatest(w.planned_minutes - coalesce(w.charged_minutes, 0), 0) as mins, o.due_date, o.number
    from mfg.work_orders w join o on o.id = w.order_id
    where w.tenant_id = p_tenant and w.status <> 'done'
  ), wl as (
    select wo.*, sum(wo.mins) over (partition by wo.work_centre_id order by wo.due_date, wo.number rows unbounded preceding) as cum
    from wo where wo.mins > 0
  ), wcap as (
    select wc.id, wc.name, d::date as d,
      sum(wc.capacity_hours * 60) over (partition by wc.id order by d rows unbounded preceding) as cumcap
    from mfg.work_centres wc cross join generate_series(current_date, current_date + 365, interval '1 day') d
    where wc.tenant_id = p_tenant and wc.active and wc.capacity_hours > 0
      and extract(isodow from d)::text = any (wc.working_days::text[])
  ), cap as (
    select wl.order_id, max(f.d) as fin,
      (array_agg(f.name order by f.d desc nulls last))[1] as centre
    from wl
    join lateral (select wcap.d, wcap.name from wcap where wcap.id = wl.work_centre_id and wcap.cumcap >= wl.cum
                  order by wcap.d limit 1) f on true
    group by 1
  ), z as (
    select o.id, o.number, o.due_date, o.status, i.name as item,
      case when m.unknown then null else m.ready_on end as mat_on, m.last_item, c.fin as cap_on, c.centre
    from o
    left join mat m on m.order_id = o.id
    left join cap c on c.order_id = o.id
    left join inventory.items i on i.id = o.item_id
    where not coalesce(m.unknown, false)
  ), late as (
    select z.*, greatest(coalesce(z.mat_on, z.due_date), coalesce(z.cap_on, z.due_date)) as new_date from z
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'mo:' || l.id || ':' || l.new_date, 'order_id', l.id, 'number', l.number, 'item', l.item, 'status', l.status,
      'due_date', l.due_date, 'new_date', l.new_date, 'days_late', l.new_date - l.due_date,
      'material_ready', l.mat_on, 'capacity_ready', l.cap_on,
      'reason', concat_ws('; ',
        case when l.mat_on > l.due_date then 'Waiting on ' || l.last_item end,
        case when l.cap_on > l.due_date then l.centre || ' is booked until ' || to_char(l.cap_on, 'FMDD Mon') end),
      'title', 'Move MO-' || l.number || coalesce(' · ' || l.item, '') || ' to ' || to_char(l.new_date, 'FMDD Mon'),
      'task', left('Move MO-' || l.number || ' due date from ' || to_char(l.due_date, 'FMDD Mon') || ' to ' || to_char(l.new_date, 'FMDD Mon'), 200),
      'why', 'Due ' || to_char(l.due_date, 'FMDD Mon') || ' but can''t be finished before ' || to_char(l.new_date, 'FMDD Mon') || '. '
        || concat_ws('; ',
          case when l.mat_on > l.due_date then 'Waiting on ' || l.last_item end,
          case when l.cap_on > l.due_date then l.centre || ' is booked until ' || to_char(l.cap_on, 'FMDD Mon') end) || '.'
        || case when l.status <> 'draft' then ' The order is ' || replace(l.status, '_', ' ') || ', so set it back to draft to change the date.' else '' end,
      'due_in_days', 1,
      'link', '/dashboard/manufacturing/orders/' || l.id) order by l.due_date, l.number), '[]'::jsonb)
  from late l where l.new_date > l.due_date;
$function$;

revoke all on function planning.mfg_reschedule_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_mfg_reschedule(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.mfg_reschedule_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'Production orders are on track for their dates'
                when n = 1 then '1 production order will miss its date'
                else n || ' production orders will miss their dates' end;
  summary := 'Open production orders that can''t be finished by their due date: components arrive later than that '
    || '(stock goes to the earliest orders first, the rest is matched to purchase orders by delivery date), or a work centre '
    || 'is fully booked until later. Each has a new date and the reason. Approving moves the date on draft orders and adds a '
    || 'to-do for confirmed or started ones. Orders waiting on material with no delivery date are left to the material agent.';
  return next;
end;
$function$;

revoke all on function planning.scan_mfg_reschedule(uuid) from public, anon, authenticated;

create or replace function planning.approve_mfg_reschedule(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.ops_proposal(p_tenant, p_proposal, 'mfg_reschedule');
  c jsonb := planning.mfg_reschedule_candidates(p_tenant);
  it jsonb; cur jsonb;
  o mfg.orders;
  v_moved jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb; v_tasks jsonb := '[]'::jsonb;
  t jsonb := null;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'order_id' = it->>'order_id';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('number', it->>'number', 'reason', 'no longer late'); continue;
    end if;
    select * into o from mfg.orders x where x.id = (cur->>'order_id')::uuid and x.tenant_id = p_tenant for update;
    if o.due_date >= (cur->>'new_date')::date then
      v_skipped := v_skipped || jsonb_build_object('number', it->>'number', 'reason', 'date already moved'); continue;
    end if;
    if o.status = 'draft' then
      perform mfg.save_order(p_tenant, o.id, jsonb_build_object('item_id', o.item_id, 'bom_id', o.bom_id,
        'quantity', o.quantity, 'due_date', cur->>'new_date', 'location_id', o.location_id, 'note', o.note));
      v_moved := v_moved || jsonb_build_object('order_id', o.id, 'number', o.number, 'from', o.due_date,
        'to', (cur->>'new_date')::date, 'reason', cur->>'reason');
    else
      v_tasks := v_tasks || cur;
    end if;
  end loop;
  if jsonb_array_length(v_tasks) > 0 then
    t := planning.act_registry(p_tenant, v_tasks, '{}', 'mfg_reschedule');
  end if;
  return jsonb_build_object('ok', true, 'agent', 'mfg_reschedule', 'moved', v_moved, 'skipped', v_skipped, 'tasks', t,
    'message', jsonb_array_length(v_moved) || ' order date' || case when jsonb_array_length(v_moved) = 1 then '' else 's' end || ' moved.'
      || case when jsonb_array_length(v_tasks) > 0 then ' ' || jsonb_array_length(v_tasks) || ' confirmed or started order'
           || case when jsonb_array_length(v_tasks) = 1 then ' needs' else 's need' end || ' moving by hand: ' || (t->>'message') else '' end
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_mfg_reschedule(uuid, uuid) from public, anon;
grant execute on function planning.approve_mfg_reschedule(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- job_schedule
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.job_schedule_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  zone text := field.zone(p_tenant);
  today date := (now() at time zone field.zone(p_tenant))::date;
  j record; t record;
  d date; s int;
  mins int; st timestamptz; en timestamptz;
  taken jsonb := '[]'::jsonb;
  found_it boolean;
  v_items jsonb := '[]'::jsonb;
  v_none int := 0;
  km numeric;
begin
  for j in
    select x.*, coalesce(x.window_start, x.response_due, x.resolve_due) as due_at,
      array(select distinct u from unnest(x.required_skills || coalesce(jt.skills, '{}')) u) as skills,
      coalesce(x.estimated_minutes, jt.duration_minutes, 60) as est
    from field.jobs x left join field.job_types jt on jt.id = x.job_type_id
    where x.tenant_id = p_tenant and x.status in ('new', 'scheduled') and x.technician_id is null
      and coalesce(x.window_start, x.response_due, x.resolve_due) < now() + interval '3 days'
    order by coalesce(x.window_start, x.response_due, x.resolve_due),
      case x.priority when 'urgent' then 0 when 'high' then 1 when 'normal' then 2 else 3 end, x.number
    limit 100
  loop
    mins := greatest(least(j.est, 1440), 15);
    found_it := false;
    <<days>>
    for d in select generate_series(today, today + 3, interval '1 day')::date loop
      for s in select generate_series(0, 47) loop
        st := (d + make_interval(mins => s * 30)) at time zone zone;
        en := st + make_interval(mins => mins);
        continue when st < now();
        continue when j.window_start is not null and (st < j.window_start or en > coalesce(j.window_end, j.window_start + interval '1 day'));
        for t in
          select x.id, x.display_name,
            case when x.home_lat is not null and j.site_lat is not null then
              round((6371 * 2 * asin(sqrt(power(sin(radians(j.site_lat - x.home_lat) / 2), 2)
                + cos(radians(x.home_lat)) * cos(radians(j.site_lat)) * power(sin(radians(j.site_lng - x.home_lng) / 2), 2))))::numeric, 1) end as km
          from field.technicians x
          where x.tenant_id = p_tenant and x.active and x.skills @> j.skills
            and extract(isodow from d)::smallint = any (x.work_days)
            and (s * 30) >= extract(epoch from x.work_start) / 60 and (s * 30 + mins) <= extract(epoch from x.work_end) / 60
          order by 3 nulls last, x.display_name, x.id
        loop
          continue when exists (select 1 from jsonb_array_elements(taken) k where (k->>'tech')::uuid = t.id
                                  and (k->>'s')::timestamptz < en and (k->>'e')::timestamptz > st);
          continue when jsonb_array_length(field.conflicts(p_tenant, t.id, st, en, j.id)) > 0;
          taken := taken || jsonb_build_object('tech', t.id, 's', st, 'e', en);
          km := t.km;
          v_items := v_items || jsonb_build_object(
            'key', 'job:' || j.id, 'job_id', j.id, 'number', j.number, 'ref', field.label(j.number),
            'customer', j.customer_name, 'technician_id', t.id, 'technician', t.display_name,
            'date', d, 'time', to_char(d + make_interval(mins => s * 30), 'HH24:MI'), 'minutes', mins,
            'starts_at', st, 'skills', to_jsonb(j.skills), 'distance_km', km,
            'title', 'Assign job ' || field.label(j.number) || ' to ' || t.display_name,
            'why', 'No technician yet' || coalesce('; customer window starts ' || to_char(j.window_start at time zone zone, 'FMDD Mon HH24:MI'), '')
              || coalesce('; respond by ' || to_char(j.response_due at time zone zone, 'FMDD Mon HH24:MI'), '')
              || '. ' || t.display_name || ' is free ' || to_char(d, 'FMDy FMDD Mon') || ' at ' || to_char(d + make_interval(mins => s * 30), 'HH24:MI')
              || ' for ' || mins || ' minutes'
              || case when cardinality(j.skills) > 0 then ' and has ' || array_to_string(j.skills, ', ') else '' end
              || coalesce(', ' || km || ' km from home base', '') || '.',
            'link', '/dashboard/field/jobs/' || j.id);
          found_it := true;
          exit days;
        end loop;
      end loop;
    end loop;
    if not found_it then v_none := v_none + 1; end if;
  end loop;
  return jsonb_build_object('items', v_items, 'no_slot', v_none);
end;
$function$;

revoke all on function planning.job_schedule_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_job_schedule(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare r jsonb := planning.job_schedule_candidates(p_tenant); n int; v_none int;
begin
  items := r->'items';
  n := jsonb_array_length(items);
  v_none := (r->>'no_slot')::int;
  total := 0;
  title := case when n = 0 then 'No unassigned jobs to place'
                when n = 1 then '1 unassigned job to assign'
                else n || ' unassigned jobs to assign' end;
  summary := 'Jobs with no technician that are due in the next 3 days, each matched to the earliest free slot of a '
    || 'technician with the skills, within their hours and the customer''s window, nearest first. Approving schedules '
    || 'them; if a slot has been taken since, that job is skipped rather than double-booked.'
    || case when v_none > 0 then ' ' || v_none || ' job' || case when v_none = 1 then ' has' else 's have' end
         || ' no free technician with the skills in the next 3 days.' else '' end;
  return next;
end;
$function$;

revoke all on function planning.scan_job_schedule(uuid) from public, anon, authenticated;

create or replace function planning.approve_job_schedule(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.ops_proposal(p_tenant, p_proposal, 'job_schedule');
  it jsonb;
  r jsonb;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not exists (select 1 from field.jobs j where j.id = (it->>'job_id')::uuid and j.tenant_id = p_tenant
                     and j.technician_id is null and j.status in ('new', 'scheduled')) then
      v_skipped := v_skipped || jsonb_build_object('ref', it->>'ref', 'reason', 'already assigned or closed'); continue;
    end if;
    r := field.schedule_job(p_tenant, (it->>'job_id')::uuid, (it->>'technician_id')::uuid, (it->>'date')::date,
      (it->>'time')::time, (it->>'minutes')::int, false);
    if coalesce((r->>'saved')::boolean, false) then
      v_made := v_made || jsonb_build_object('ref', it->>'ref', 'job_id', it->>'job_id', 'technician', it->>'technician',
        'date', it->>'date', 'time', it->>'time');
    else
      v_skipped := v_skipped || jsonb_build_object('ref', it->>'ref', 'reason',
        coalesce((select string_agg(w->>'message', '; ') from jsonb_array_elements(r->'warnings') w), 'not saved'));
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'job_schedule', 'scheduled', v_made, 'skipped', v_skipped,
    'message', jsonb_array_length(v_made) || ' job' || case when jsonb_array_length(v_made) = 1 then '' else 's' end || ' scheduled.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_job_schedule(uuid, uuid) from public, anon;
grant execute on function planning.approve_job_schedule(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('mfg_material_shortage', 'Manufacturing', 'Material shortages to order', 'normal'),
  ('mfg_reschedule', 'Manufacturing', 'Production orders that will miss their date', 'normal'),
  ('job_schedule', 'Field service', 'Assign unassigned jobs', 'normal')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
