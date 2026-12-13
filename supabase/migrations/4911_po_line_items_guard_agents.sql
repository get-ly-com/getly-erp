-- 4911: the AI staff x 1,350 trades test (local copy carrying live's agent
-- code) found five agent helpers that stop with "cannot extract elements
-- from an object" when a purchase order's or bill's line_items is a JSON
-- object instead of a list. Nothing in the schema stops such a row (imports,
-- API), and one bad row stops that check for the whole company:
--   rfq_draft_candidates      -> rfq_draft            (1,329 of 1,350 companies)
--   late_deliveries           -> chase                (872)
--   mfg_shortage_candidates   -> mfg_material_shortage (801)
--   mfg_reschedule_candidates -> mfg_reschedule       (801)
--   late_shipments            -> ship                 (696)
-- Same guard as 3160: anything that is not a list counts as no lines.
-- Bodies are otherwise unchanged from live; CREATE OR REPLACE keeps grants.
CREATE OR REPLACE FUNCTION planning.rfq_draft_candidates(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with thr as (
    select coalesce((select s.spend_limit from planning.agent_settings s
                      where s.tenant_id = p_tenant and s.agent = 'rfq_draft' and s.spend_limit > 0), 5000) as v
  ), lines as (
    select o.vendor_id, o.status, o.order_date, (l->>'item_id')::uuid as item_id,
      coalesce((l->>'quantity')::numeric, 0) as qty,
      coalesce((l->>'quantity')::numeric, 0) * coalesce((l->>'unit_price')::numeric, 0) * coalesce(nullif(o.exchange_rate, 0), 1) as base
    from accounting.purchase_orders o, jsonb_array_elements(CASE WHEN jsonb_typeof(o.line_items) = 'array' THEN o.line_items ELSE '[]'::jsonb END) l
    where o.tenant_id = p_tenant and o.status <> 'rejected' and o.order_date >= current_date - 365
      and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  ), spend as (
    select item_id, round(sum(base) filter (where status in ('approved', 'billed')), 2) as spend,
      count(*) filter (where status in ('approved', 'billed')) as orders,
      ceil(avg(qty) filter (where status in ('approved', 'billed') and qty > 0)) as avg_qty
    from lines group by item_id
  ), sup as (
    select item_id, array_agg(distinct vendor_id) as vendors
    from (select item_id, vendor_id from lines where vendor_id is not null
          union select i.id, i.vendor_id from inventory.items i where i.tenant_id = p_tenant and i.vendor_id is not null) x
    group by item_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'rfq:' || i.id, 'item_id', i.id, 'sku', i.sku, 'name', i.name,
      'vendor_ids', to_jsonb(s.vendors[1:20]),
      'vendors', (select jsonb_agg(v.name order by v.name) from accounting.vendors v where v.id = any (s.vendors[1:20])),
      'quantity', greatest(coalesce(sp.avg_qty, 1), 1)::int, 'orders_12m', sp.orders, 'threshold', thr.v,
      'amount', sp.spend,
      'title', 'Ask ' || cardinality(s.vendors[1:20]) || ' suppliers to quote for ' || i.name,
      'why', 'Spent ' || sp.spend || ' on ' || i.name || ' in the last 12 months over ' || sp.orders || ' order'
        || case when sp.orders = 1 then '' else 's' end || ', above ' || thr.v || ', with '
        || cardinality(s.vendors) || ' known suppliers and no open request for quotes.',
      'link', '/dashboard/inventory/quotes') order by sp.spend desc), '[]'::jsonb)
  from spend sp
  join sup s on s.item_id = sp.item_id and cardinality(s.vendors) >= 2
  join inventory.items i on i.id = sp.item_id and i.tenant_id = p_tenant
  cross join thr
  where sp.spend > thr.v
    and not exists (select 1 from procure.rfqs r join procure.rfq_lines rl on rl.rfq_id = r.id
                     where r.tenant_id = p_tenant and r.status = 'open' and rl.item_id = i.id);
$function$

;

CREATE OR REPLACE FUNCTION planning.late_deliveries(p_tenant uuid)
 RETURNS TABLE(po_id uuid, po_number text, vendor_id uuid, vendor text, email text, expected_date date, days_late integer, ordered numeric, received numeric, amount numeric, kind text, usual_late numeric, deliveries integer, last_chased date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH po AS (
    SELECT p.*, v.name AS vendor, nullif(btrim(v.email), '') AS email,
      (SELECT coalesce(sum((l->>'quantity')::numeric), 0) FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p.line_items) = 'array' THEN p.line_items ELSE '[]'::jsonb END) l WHERE coalesce(l->>'quantity', '') ~ '^[0-9.]+$') AS ordered,
      (SELECT coalesce(sum(rl.quantity - coalesce(rl.rejected, 0)), 0) FROM procure.receipts r JOIN procure.receipt_lines rl ON rl.receipt_id = r.id WHERE r.po_id = p.id) AS received,
      (SELECT max(c.chased_on) FROM planning.supplier_chases c WHERE c.tenant_id = p_tenant AND c.po_id = p.id) AS last_chased
    FROM accounting.purchase_orders p JOIN accounting.vendors v ON v.id = p.vendor_id
    WHERE p.tenant_id = p_tenant AND p.status = 'approved' AND p.expected_date IS NOT NULL
  )
  SELECT po.id, po.po_number, po.vendor_id, po.vendor, po.email, po.expected_date, (current_date - po.expected_date)::int,
    po.ordered, po.received, po.amount,
    CASE WHEN po.expected_date < current_date THEN 'late' ELSE 'at_risk' END, vl.avg_late, coalesce(vl.deliveries, 0), po.last_chased
  FROM po LEFT JOIN planning.vendor_lateness(p_tenant) vl ON vl.vendor_id = po.vendor_id
  WHERE po.received < po.ordered
    AND (po.last_chased IS NULL OR po.last_chased < current_date - 3)
    AND (po.expected_date < current_date
         OR (po.expected_date <= current_date + 2 AND vl.deliveries >= 2 AND vl.avg_late >= 3))
$function$

;

CREATE OR REPLACE FUNCTION planning.mfg_shortage_candidates(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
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
    from accounting.purchase_orders p, jsonb_array_elements(CASE WHEN jsonb_typeof(p.line_items) = 'array' THEN p.line_items ELSE '[]'::jsonb END) l
    where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved')
      and coalesce(l->>'item_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    union all
    select (l->>'item_id')::uuid, (l->>'quantity')::numeric
    from accounting.bills b, jsonb_array_elements(CASE WHEN jsonb_typeof(b.line_items) = 'array' THEN b.line_items ELSE '[]'::jsonb END) l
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
$function$

;

CREATE OR REPLACE FUNCTION planning.mfg_reschedule_candidates(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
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
    from accounting.purchase_orders p, jsonb_array_elements(CASE WHEN jsonb_typeof(p.line_items) = 'array' THEN p.line_items ELSE '[]'::jsonb END) l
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
$function$

;

CREATE OR REPLACE FUNCTION planning.late_shipments(p_tenant uuid)
 RETURNS TABLE(pick_list_id uuid, number integer, ref text, stage text, customer text, customer_id uuid, email text, invoice_id uuid, waiting integer, usual_days numeric, wait_days integer, short jsonb, ship_by date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH pace AS (SELECT planning.ship_pace(p_tenant) AS med),
  w AS (SELECT greatest(2, ceil(coalesce(med, 2) * 1.5))::int AS wait FROM pace),
  l AS (
    SELECT p.*, (current_date - p.created_at::date) AS age FROM procure.pick_lists p, w
    WHERE p.tenant_id = p_tenant AND p.status IN ('open', 'picked', 'packed')
      AND current_date - p.created_at::date >= w.wait
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals ap CROSS JOIN LATERAL jsonb_array_elements(ap.items) x
            WHERE ap.tenant_id = p_tenant AND ap.agent = 'ship' AND ap.status = 'done' AND ap.executed_at >= now() - interval '3 days'
              AND x->>'pick_list_id' = p.id::text AND NOT (x->>'key' = ANY(coalesce(ap.skipped, '{}'))))
  ), s AS (
    SELECT l.id, jsonb_agg(jsonb_build_object('item', coalesce(i.name, pl.description), 'need', pl.quantity, 'have', coalesce(i.quantity, 0),
             'po', po.po_number, 'arrives', po.expected_date)) AS short,
           max(coalesce(po.expected_date, current_date + 14)) AS arrive
    FROM l JOIN procure.pick_lines pl ON pl.pick_list_id = l.id
    LEFT JOIN inventory.items i ON i.id = pl.item_id
    LEFT JOIN LATERAL (SELECT o.po_number, o.expected_date FROM accounting.purchase_orders o, jsonb_array_elements(CASE WHEN jsonb_typeof(o.line_items) = 'array' THEN o.line_items ELSE '[]'::jsonb END) li
         WHERE o.tenant_id = p_tenant AND o.status IN ('pending', 'approved') AND li->>'item_id' = pl.item_id::text
         ORDER BY o.expected_date NULLS LAST LIMIT 1) po ON true
    WHERE l.status = 'open' AND coalesce(pl.picked, 0) < pl.quantity AND pl.item_id IS NOT NULL AND coalesce(i.quantity, 0) < pl.quantity
    GROUP BY l.id
  )
  SELECT l.id, l.number, coalesce(l.source_ref, 'PL-' || l.number), l.status, coalesce(l.customer, inv.customer_name, c.name), inv.customer_id,
    nullif(btrim(c.email), ''), inv.id, l.age, round((SELECT med FROM pace), 1), (SELECT wait FROM w), s.short,
    CASE WHEN s.short IS NOT NULL THEN greatest(current_date + 1, s.arrive + 1) ELSE current_date + 1 END
  FROM l
  LEFT JOIN accounting.invoices inv ON inv.id = l.source_id
  LEFT JOIN accounting.customers c ON c.id = inv.customer_id
  LEFT JOIN s ON s.id = l.id
  ORDER BY l.age DESC
$function$

;

