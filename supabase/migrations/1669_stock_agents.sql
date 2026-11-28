-- 1669: four Brain agents for purchasing and stock. Rules only, no AI.
--
--   po_submit      draft purchase orders created more than 2 days ago and never submitted. Approving submits each
--                  one for approval with accounting.submit_purchase_order (status draft -> pending; the order's
--                  own approval step is unchanged). An order whose total in the home currency is at or above the
--                  company's owner approval level (lowest procure.approval_rules.min_amount with approver 'owner')
--                  can only be submitted by an owner: when a manager or admin approves, those orders are left as
--                  drafts and listed as skipped, the rest are submitted. With no owner rule there is no limit.
--   rfq_draft      stock items bought from 2 or more suppliers (purchase orders in the last 12 months that were not
--                  rejected, plus the item's own supplier) with 12-month spend above a threshold, and no open
--                  request for quotes for the item. Threshold: the agent's spend limit in agent settings if set,
--                  otherwise 5,000 in the home currency. Approving creates one request for quotes per item with
--                  procure.create_rfq, inviting those suppliers, for the average order quantity. Nothing is sent:
--                  suppliers only hear about it through the existing send step on the request for quotes screen.
--   cycle_count    class A items (procure.cycle_plan: the latest ABC run when ABC feeds cycle counts, otherwise
--                  the same 80% of 12-month sales value rule) with stock at a location and not counted there in
--                  30 days, and not already on an open count there. One count sheet per location. Approving opens
--                  a count for each location with just those items (lines through inventory.save_count, counted
--                  left empty). Counts stay open; nothing is adjusted until a person applies the count.
--   expiry_action  lots with stock expiring in the next 30 days. Per lot: if the lot came in on a purchase order
--                  whose bill is still open with that item left to return and the stock is at the lot's location,
--                  a supplier return (draft, inventory.create_supplier_return; shipping it stays a person's step);
--                  otherwise a markdown suggestion (20% off, 30% within 14 days, 50% within 7 days; not below cost
--                  unless 7 days or fewer are left), which approval turns into a to-do. Prices are never changed by
--                  this agent. Get-ly records no supplier return policy and no shelf-life per trade, so "the
--                  supplier allows it" means an open bill with quantity left to return, and the window is 30 days.
--
-- Each agent is a row in planning.agent_registry (scan_<key> finds work, approve_<key> runs after
-- planning.decide_agent has marked the proposal approved; needs 1655). Money sits under "amount"/"total" keys (1648).
-- Every approve re-checks the records, so approving a second proposal for the same work creates nothing.
-- Additive only. Undo: supabase/rollback/1669_stock_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.stock_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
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

revoke all on function planning.stock_proposal(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- po_submit
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.po_owner_limit(p_tenant uuid)
returns numeric
language sql
stable
set search_path to ''
as $function$
  select min(r.min_amount) from procure.approval_rules r where r.tenant_id = p_tenant and r.approver = 'owner';
$function$;

revoke all on function planning.po_owner_limit(uuid) from public, anon, authenticated;

create or replace function planning.po_submit_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with lim as (select planning.po_owner_limit(p_tenant) as v),
  po as (
    select o.*, v.name as vendor, round(o.amount * coalesce(nullif(o.exchange_rate, 0), 1), 2) as base_amount,
      upper(coalesce(nullif(o.currency, ''), accounting.base_currency(p_tenant))) as cur
    from accounting.purchase_orders o
    left join accounting.vendors v on v.id = o.vendor_id
    where o.tenant_id = p_tenant and o.status = 'draft' and o.created_at < now() - interval '2 days'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'po:' || po.id, 'po_id', po.id, 'po_number', po.po_number, 'vendor_id', po.vendor_id, 'vendor', po.vendor,
      'order_date', po.order_date, 'currency', po.cur, 'amount', po.amount, 'base_amount', po.base_amount,
      'days_old', (current_date - po.created_at::date),
      'owner_limit', lim.v, 'needs_owner', (lim.v is not null and po.base_amount >= lim.v),
      'title', 'Submit ' || coalesce(po.po_number, 'purchase order') || coalesce(' to ' || po.vendor, ''),
      'why', 'Draft for ' || (current_date - po.created_at::date) || ' days and never submitted for approval.'
        || case when lim.v is not null and po.base_amount >= lim.v
             then ' At or above your owner approval level of ' || lim.v || ', so only an owner can submit it here.' else '' end,
      'link', '/dashboard/accounting/purchase-orders') order by po.created_at), '[]'::jsonb)
  from po cross join lim;
$function$;

revoke all on function planning.po_submit_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_po_submit(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.po_submit_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'base_amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No purchase orders stuck in draft'
                when n = 1 then '1 purchase order still in draft'
                else n || ' purchase orders still in draft' end;
  summary := 'Draft purchase orders older than 2 days that were never submitted. Approving submits them for approval; '
    || 'nothing is sent to suppliers. Orders at or above your owner approval level are submitted only when an owner approves.';
  return next;
end;
$function$;

revoke all on function planning.scan_po_submit(uuid) from public, anon, authenticated;

create or replace function planning.approve_po_submit(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.stock_proposal(p_tenant, p_proposal, 'po_submit');
  v_role text := accounting.require_manager(p_tenant);
  v_lim numeric := planning.po_owner_limit(p_tenant);
  it jsonb;
  o accounting.purchase_orders;
  v_base numeric;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select * into o from accounting.purchase_orders x where x.id = (it->>'po_id')::uuid and x.tenant_id = p_tenant;
    if not found or o.status <> 'draft' then
      v_skipped := v_skipped || jsonb_build_object('po_number', it->>'po_number', 'reason', 'no longer a draft'); continue;
    end if;
    v_base := round(o.amount * coalesce(nullif(o.exchange_rate, 0), 1), 2);
    if v_lim is not null and v_base >= v_lim and v_role <> 'owner' then
      v_skipped := v_skipped || jsonb_build_object('po_number', o.po_number, 'amount', o.amount,
        'reason', 'at or above the owner approval level of ' || v_lim || '; an owner must approve this one'); continue;
    end if;
    perform accounting.submit_purchase_order(p_tenant, o.id);
    v_made := v_made || jsonb_build_object('po_id', o.id, 'po_number', o.po_number, 'status', 'pending',
      'currency', o.currency, 'amount', o.amount);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'po_submit', 'submitted', v_made, 'skipped', v_skipped,
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_made) x),
    'message', jsonb_array_length(v_made) || ' purchase order' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' submitted for approval.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' left as draft.' else '' end);
end;
$function$;

revoke all on function planning.approve_po_submit(uuid, uuid) from public, anon;
grant execute on function planning.approve_po_submit(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- rfq_draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.rfq_draft_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with thr as (
    select coalesce((select s.spend_limit from planning.agent_settings s
                      where s.tenant_id = p_tenant and s.agent = 'rfq_draft' and s.spend_limit > 0), 5000) as v
  ), lines as (
    select o.vendor_id, o.status, o.order_date, (l->>'item_id')::uuid as item_id,
      coalesce((l->>'quantity')::numeric, 0) as qty,
      coalesce((l->>'quantity')::numeric, 0) * coalesce((l->>'unit_price')::numeric, 0) * coalesce(nullif(o.exchange_rate, 0), 1) as base
    from accounting.purchase_orders o, jsonb_array_elements(coalesce(o.line_items, '[]'::jsonb)) l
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
$function$;

revoke all on function planning.rfq_draft_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_rfq_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.rfq_draft_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No big repeat buys to re-quote'
                when n = 1 then '1 item worth asking for quotes'
                else n || ' items worth asking for quotes' end;
  summary := 'Items bought from 2 or more suppliers with 12-month spend above the threshold and no open request for quotes. '
    || 'The total is that 12-month spend. Approving creates a request for quotes per item inviting those suppliers; '
    || 'nothing is sent until you send it from the request for quotes.';
  return next;
end;
$function$;

revoke all on function planning.scan_rfq_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_rfq_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.stock_proposal(p_tenant, p_proposal, 'rfq_draft');
  it jsonb;
  v_id uuid;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if exists (select 1 from procure.rfqs r join procure.rfq_lines rl on rl.rfq_id = r.id
                where r.tenant_id = p_tenant and r.status = 'open' and rl.item_id = (it->>'item_id')::uuid) then
      v_skipped := v_skipped || jsonb_build_object('name', it->>'name', 'reason', 'already has an open request for quotes'); continue;
    end if;
    v_id := procure.create_rfq(p_tenant, jsonb_build_object(
      'title', left('Quotes for ' || (it->>'name'), 120),
      'due_date', to_char(current_date + 14, 'YYYY-MM-DD'),
      'notes', 'Prepared by the rfq_draft agent: 12-month spend ' || (it->>'amount') || '.',
      'vendors', it->'vendor_ids',
      'lines', jsonb_build_array(jsonb_build_object('item_id', it->>'item_id', 'quantity', (it->>'quantity')::int))));
    v_made := v_made || jsonb_build_object('rfq_id', v_id, 'number', (select r.number from procure.rfqs r where r.id = v_id),
      'name', it->>'name', 'suppliers', jsonb_array_length(it->'vendor_ids'), 'quantity', (it->>'quantity')::int);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'rfq_draft', 'rfqs', v_made, 'skipped', v_skipped,
    'message', jsonb_array_length(v_made) || ' request' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' for quotes created. Nothing was sent: send each from Requests for quotes.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_rfq_draft(uuid, uuid) from public, anon;
grant execute on function planning.approve_rfq_draft(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- cycle_count
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.cycle_count_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with due as (
    select distinct on (c.location_id, c.item_id) c.location_id, c.location, c.item_id, c.sku, c.name, c.quantity,
      c.last_counted, i.avg_cost
    from procure.cycle_plan(p_tenant) c
    join inventory.items i on i.id = c.item_id
    where c.class = 'A' and c.quantity > 0
      and (c.last_counted is null or c.last_counted < now() - interval '30 days')
      and not exists (select 1 from inventory.counts ct join inventory.count_lines cl on cl.count_id = ct.id
                       where ct.tenant_id = p_tenant and ct.status = 'open' and ct.location_id = c.location_id
                         and cl.item_id = c.item_id)
  )
  select coalesce(jsonb_agg(x order by x->>'location'), '[]'::jsonb) from (
    select jsonb_build_object(
      'key', 'count:' || d.location_id, 'location_id', d.location_id, 'location', min(d.location),
      'item_ids', jsonb_agg(d.item_id order by d.name),
      'lines', jsonb_agg(jsonb_build_object('item_id', d.item_id, 'sku', d.sku, 'name', d.name, 'on_hand', d.quantity,
                 'last_counted', d.last_counted::date) order by d.name),
      'amount', round(sum(d.quantity * coalesce(d.avg_cost, 0)), 2),
      'title', 'Count ' || count(*) || ' class A item' || case when count(*) = 1 then '' else 's' end || ' at ' || min(d.location),
      'why', 'High-value items not counted at ' || min(d.location) || ' in the last 30 days. The amount is their stock value at cost.',
      'link', '/dashboard/inventory/counts') as x
    from due d group by d.location_id
  ) s;
$function$;

revoke all on function planning.cycle_count_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_cycle_count(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int; v_lines int;
begin
  items := planning.cycle_count_candidates(p_tenant);
  n := jsonb_array_length(items);
  v_lines := coalesce((select sum(jsonb_array_length(x->'lines')) from jsonb_array_elements(items) x), 0);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'Class A items are counted'
                else v_lines || ' class A item' || case when v_lines = 1 then '' else 's' end || ' to count at '
                     || n || ' location' || case when n = 1 then '' else 's' end end;
  summary := 'High-value (class A) items with stock that were not counted in the last 30 days. Approving opens one count '
    || 'per location with just those items. Nothing is adjusted until someone enters the counts and applies them.';
  return next;
end;
$function$;

revoke all on function planning.scan_cycle_count(uuid) from public, anon, authenticated;

create or replace function planning.approve_cycle_count(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.stock_proposal(p_tenant, p_proposal, 'cycle_count');
  c jsonb := planning.cycle_count_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_lines jsonb;
  v_number int;
  v_count uuid;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    -- only items proposed and still due (not counted since, not on an open count)
    select coalesce(jsonb_agg(jsonb_build_object('item_id', l->>'item_id')), '[]'::jsonb) into v_lines
      from jsonb_array_elements(coalesce(cur->'lines', '[]'::jsonb)) l
      where l->'item_id' in (select z from jsonb_array_elements(it->'item_ids') z);
    if jsonb_array_length(v_lines) = 0 then
      v_skipped := v_skipped || jsonb_build_object('location', it->>'location', 'reason', 'already counted or on an open count'); continue;
    end if;
    -- same header as inventory.start_count, with only the proposed lines (added through inventory.save_count)
    perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 4302));
    select coalesce(max(x.number), 0) + 1 into v_number from inventory.counts x where x.tenant_id = p_tenant;
    insert into inventory.counts (tenant_id, number, location_id, category_id, note, created_by)
      values (p_tenant, v_number, (it->>'location_id')::uuid, null, 'Cycle count of class A items, from the cycle_count agent', auth.uid())
      returning id into v_count;
    perform inventory.save_count(p_tenant, v_count, v_lines);
    v_made := v_made || jsonb_build_object('count_id', v_count, 'number', v_number, 'location', it->>'location',
      'items', jsonb_array_length(v_lines), 'status', 'open');
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'cycle_count', 'counts', v_made, 'skipped', v_skipped,
    'message', jsonb_array_length(v_made) || ' count sheet' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' opened. Enter what you find and apply each count from Stock counts; nothing has been adjusted.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_cycle_count(uuid, uuid) from public, anon;
grant execute on function planning.approve_cycle_count(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- expiry_action
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.expiry_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with lots as (
    select l.id, l.lot_number, l.expiry_date, l.quantity, l.item_id, l.receipt_id,
      coalesce(l.location_id, inventory.main_location(p_tenant)) as location_id,
      i.name, i.sku, i.price, coalesce(i.avg_cost, 0) as cost, (l.expiry_date - current_date) as days_left
    from inventory.lots l join inventory.items i on i.id = l.item_id
    where l.tenant_id = p_tenant and l.quantity > 0 and l.expiry_date between current_date and current_date + 30
      -- a return already raised for this lot (any status but cancelled) settles it
      and not exists (select 1 from inventory.supplier_returns s join inventory.supplier_return_lines sl on sl.return_id = s.id
                       where s.tenant_id = p_tenant and s.status <> 'cancelled' and sl.item_id = l.item_id
                         and s.reason = left('Lot ' || l.lot_number || ' expires ' || to_char(l.expiry_date, 'YYYY-MM-DD'), 300))
      -- so does an open markdown to-do from an earlier approval
      and not exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null
                       and a.subject = left('Mark down ' || i.name || ' lot ' || l.lot_number || ' (expires ' || to_char(l.expiry_date, 'DD Mon') || ')', 200))
  ), ret as (
    select distinct on (lt.id) lt.id as lot_id, br.bill_id, br.bill_number, br.vendor_id, br.vendor, br.unit_cost,
      least(lt.quantity, (br.billed - br.returned)::int,
            coalesce((select s.quantity from inventory.stock_levels s where s.item_id = lt.item_id and s.location_id = lt.location_id), 0)) as qty
    from lots lt
    join procure.receipts r on r.id = lt.receipt_id and r.tenant_id = p_tenant and r.po_id is not null
    join accounting.bills b on b.po_id = r.po_id and b.tenant_id = p_tenant and b.status in ('open', 'partial')
    join inventory.bill_returnable(p_tenant) br on br.bill_id = b.id and br.item_id = lt.item_id and br.billed > br.returned
    order by lt.id, b.bill_date desc
  ), x as (
    select lt.*, rt.bill_id, rt.bill_number, rt.vendor_id, rt.vendor, rt.unit_cost, rt.qty as return_qty,
      case when lt.days_left <= 7 then 50 when lt.days_left <= 14 then 30 else 20 end as pct,
      (select loc.name from inventory.locations loc where loc.id = lt.location_id) as location
    from lots lt left join ret rt on rt.lot_id = lt.id
  )
  select coalesce(jsonb_agg(case when x.return_qty > 0 then jsonb_build_object(
        'key', 'lot:' || x.id, 'action', 'return', 'lot_id', x.id, 'lot_number', x.lot_number, 'expiry_date', x.expiry_date,
        'days_left', x.days_left, 'item_id', x.item_id, 'sku', x.sku, 'name', x.name, 'location_id', x.location_id,
        'location', x.location, 'bill_id', x.bill_id, 'bill_number', x.bill_number, 'vendor_id', x.vendor_id, 'vendor', x.vendor,
        'quantity', x.return_qty, 'amount', round(x.return_qty * coalesce(x.unit_cost, 0), 2),
        'reason', left('Lot ' || x.lot_number || ' expires ' || to_char(x.expiry_date, 'YYYY-MM-DD'), 300),
        'title', 'Return ' || x.return_qty || ' of ' || x.name || ' (lot ' || x.lot_number || ') to ' || coalesce(x.vendor, 'the supplier'),
        'why', 'Lot ' || x.lot_number || ' expires in ' || x.days_left || ' days with ' || x.quantity || ' in stock. Bill '
          || x.bill_number || ' is still open with this item left to return.',
        'link', '/dashboard/inventory/supplier-returns')
      else jsonb_build_object(
        'key', 'lot:' || x.id, 'action', 'markdown', 'lot_id', x.id, 'lot_number', x.lot_number, 'expiry_date', x.expiry_date,
        'days_left', x.days_left, 'item_id', x.item_id, 'sku', x.sku, 'name', x.name, 'location', x.location,
        'quantity', x.quantity, 'price', x.price, 'markdown_pct', x.pct,
        'new_price', case when x.days_left <= 7 then round(coalesce(x.price, 0) * (100 - x.pct) / 100, 2)
                          else greatest(round(coalesce(x.price, 0) * (100 - x.pct) / 100, 2), least(round(x.cost, 2), coalesce(x.price, 0))) end,
        'amount', round(x.quantity * x.cost, 2),
        'task', left('Mark down ' || x.name || ' lot ' || x.lot_number || ' (expires ' || to_char(x.expiry_date, 'DD Mon') || ')', 200),
        'title', 'Mark down ' || x.name || ' (lot ' || x.lot_number || ')',
        'why', x.quantity || ' in stock expiring in ' || x.days_left || ' days and no open bill to return it against. Suggested: '
          || x.pct || '% off, from ' || coalesce(x.price, 0) || ' to '
          || case when x.days_left <= 7 then round(coalesce(x.price, 0) * (100 - x.pct) / 100, 2)
                  else greatest(round(coalesce(x.price, 0) * (100 - x.pct) / 100, 2), least(round(x.cost, 2), coalesce(x.price, 0))) end
          || case when x.days_left > 7 then ' (not below cost)' else '' end || '. Change the price on the item yourself.',
        'due_in_days', 1,
        'link', '/dashboard/inventory/expiry') end
      order by x.expiry_date, x.name), '[]'::jsonb)
  from x;
$function$;

revoke all on function planning.expiry_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_expiry_action(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.expiry_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No lots expiring in 30 days'
                when n = 1 then '1 lot expiring within 30 days'
                else n || ' lots expiring within 30 days' end;
  summary := 'Lots with stock expiring in the next 30 days. Where the bill is still open, a supplier return is prepared; '
    || 'otherwise a markdown is suggested. The total is the stock at cost. Approving creates draft supplier returns '
    || '(you ship them) and a to-do for each markdown; prices are not changed.';
  return next;
end;
$function$;

revoke all on function planning.scan_expiry_action(uuid) from public, anon, authenticated;

create or replace function planning.approve_expiry_action(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.stock_proposal(p_tenant, p_proposal, 'expiry_action');
  c jsonb := planning.expiry_candidates(p_tenant);
  it jsonb; cur jsonb;
  r json;
  v_md jsonb := '[]'::jsonb;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  t jsonb := '{}'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('lot', it->>'lot_number', 'reason', 'no longer in stock or not expiring'); continue;
    end if;
    if cur->>'action' = 'return' then
      if exists (select 1 from inventory.supplier_returns s where s.tenant_id = p_tenant and s.bill_id = (cur->>'bill_id')::uuid
                   and s.status <> 'cancelled' and s.reason = cur->>'reason') then
        v_skipped := v_skipped || jsonb_build_object('lot', cur->>'lot_number', 'reason', 'a return for this lot already exists'); continue;
      end if;
      r := inventory.create_supplier_return(p_tenant, jsonb_build_object('bill_id', cur->>'bill_id',
        'location_id', cur->>'location_id', 'reason', cur->>'reason',
        'lines', jsonb_build_array(jsonb_build_object('item_id', cur->>'item_id', 'quantity', (cur->>'quantity')::int))));
      v_made := v_made || jsonb_build_object('return_id', r->>'id', 'number', r->>'number', 'lot', cur->>'lot_number',
        'vendor', cur->>'vendor', 'quantity', (cur->>'quantity')::int, 'amount', (cur->>'amount')::numeric, 'status', 'draft');
    else
      v_md := v_md || jsonb_build_array(cur);
    end if;
  end loop;
  if jsonb_array_length(v_md) > 0 then t := planning.act_registry(p_tenant, v_md, '{}', 'expiry_action'); end if;
  return jsonb_build_object('ok', true, 'agent', 'expiry_action', 'returns', v_made, 'skipped', v_skipped,
    'markdowns', (select coalesce(jsonb_agg(jsonb_build_object('lot', m->>'lot_number', 'name', m->>'name',
        'price', m->'price', 'new_price', m->'new_price', 'markdown_pct', m->'markdown_pct')), '[]'::jsonb) from jsonb_array_elements(v_md) m),
    'tasks', coalesce((t->>'tasks')::int, 0),
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_made) x),
    'message', jsonb_array_length(v_made) || ' draft supplier return' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' created; ship them from Supplier returns. '
      || coalesce(t->>'message', 'No markdowns.') || ' Prices were not changed.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_expiry_action(uuid, uuid) from public, anon;
grant execute on function planning.approve_expiry_action(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('po_submit', 'Purchasing', 'Draft purchase orders to submit', 'normal'),
  ('rfq_draft', 'Purchasing', 'Requests for quotes on big repeat buys', 'normal'),
  ('cycle_count', 'Inventory', 'Cycle counts for class A items', 'normal'),
  ('expiry_action', 'Inventory', 'Expiring lots: return or mark down', 'normal')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
