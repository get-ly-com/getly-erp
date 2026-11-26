-- 939: Root cause behind every COO/CFO alert, and staged targets in the 90-day plan
--
-- intelligence.cause_pack(recs, dims, names): groups the records behind a number by each dimension (supplier,
--   technician, product, stage, age...), finds where they concentrate and says so in plain words. Shares are by
--   money when the records carry a value, else by count.
-- intelligence.ops_causes(p_tenant, p_metric): the records behind one alert (stuck orders, late production, overdue
--   field jobs, late supplier orders, items to reorder, old tickets, no-shows, slow stock, overdue receivables,
--   overdue bills) with metric-specific checks (out of stock, never confirmed by the supplier, booked after the
--   resolve-by time, short of a component, no reminder sent, waiting on you or on the customer).
-- analytics.ops_cause(p_tenant, p_metric): the same for the CFO and COO views (same access as the CEO view).
-- coo_overview / cfo_overview attention items carry 'metric' so each one can open its root cause.
-- intelligence.plan_stages(...): a far-off target becomes steps (halve the loss, break even, reach 5%; runway 3 then
--   6 months; overdue 50% -> 39% -> 27% -> 15%; a stuck count halved, then cleared), each with a date and met flag.
--   analytics.ceo_plan returns 'stages' on every item.

create or replace function intelligence.cause_pack(recs jsonb, dims text[], names text[])
returns jsonb language plpgsql immutable set search_path = '' as $$
declare i int; rows jsonb; groups jsonb := '[]'::jsonb; finds text[] := '{}'; tot numeric; cnt int; by_value boolean; top jsonb; ng int;
begin
  cnt := coalesce(jsonb_array_length(recs), 0);
  if cnt = 0 then return jsonb_build_object('groups', '[]'::jsonb, 'findings', '[]'::jsonb); end if;
  by_value := exists (select 1 from jsonb_array_elements(recs) e where (e->>'value') is not null);
  tot := case when by_value then (select sum(coalesce((e->>'value')::numeric, 0)) from jsonb_array_elements(recs) e) else cnt end;
  for i in 1 .. coalesce(array_length(dims, 1), 0) loop
    select jsonb_agg(jsonb_build_object('label', k, 'n', n, 'value', v, 'share', case when tot > 0 then round(coalesce(case when by_value then v else n end, 0) / tot * 100) else 0 end)
                     order by case when by_value then v else n end desc nulls last, k), count(*)
      into rows, ng
      from (select coalesce(nullif(e->>dims[i], ''), 'Not set') k, count(*) n, round(sum(coalesce((e->>'value')::numeric, 0)), 2) v
              from jsonb_array_elements(recs) e group by 1) z;
    groups := groups || jsonb_build_object('by', names[i], 'rows', rows);
    top := rows->0;
    if cnt >= 2 and (top->>'share')::numeric >= 50 then
      if top->>'label' = 'Not set' then
        finds := array_append(finds, case when by_value then (top->>'share')||'% of the total has no '||lower(names[i])||' set.'
                                          else (top->>'n')||' of '||cnt||' have no '||lower(names[i])||' set.' end);
      elsif by_value then
        finds := array_append(finds, (top->>'share')||'% of the total sits with one '||lower(names[i])||': '||(top->>'label')||' ('||intelligence.fmt((top->>'value')::numeric)||').');
      elsif ng = 1 then
        finds := array_append(finds, 'All '||cnt||' have the same '||lower(names[i])||': '||(top->>'label')||'.');
      else
        finds := array_append(finds, (top->>'n')||' of '||cnt||' have the same '||lower(names[i])||': '||(top->>'label')||'.');
      end if;
    end if;
  end loop;
  return jsonb_build_object('groups', groups, 'findings', to_jsonb(finds));
end $$;

create or replace function intelligence.ops_causes(p_tenant uuid, p_metric text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare recs jsonb; dims text[]; names text[]; spec text[] := '{}'; steps text[] := '{}'; title text; pack jsonb; n int; k int; base text := accounting.base_currency(p_tenant);
begin
  if p_metric = 'orders_stuck' then
    title := 'Paid orders not shipped';
    select jsonb_agg(jsonb_build_object('label', 'Order #'||o.number||coalesce(' · '||o.customer_name, ''), 'detail', coalesce(ln.names, 'No lines'),
             'age', (current_date - o.paid_at::date), 'value', o.total, 'link', '/saas/shop',
             'stage', case when o.packed_at is not null then 'Packed, not shipped' else 'Not packed yet' end,
             'product', ln.first_name, 'method', coalesce(o.shipping_method, o.channel),
             'stock', case when ln.short > 0 then 'An item is short of stock' else 'All items in stock' end,
             'age_band', case when current_date - o.paid_at::date <= 7 then '2 to 7 days' when current_date - o.paid_at::date <= 30 then '1 to 4 weeks' else 'Over a month' end))
      into recs
      from commerce.orders o
      left join lateral (select string_agg(l.name, ', ' order by l.position) names, (array_agg(l.name order by l.total desc nulls last))[1] first_name,
                                count(*) filter (where i.id is not null and coalesce(i.quantity, 0) < l.quantity) short
                           from commerce.order_lines l left join inventory.items i on i.id = l.item_id where l.order_id = o.id) ln on true
     where o.tenant_id = p_tenant and o.shipped_at is null and o.cancelled_at is null and o.paid_at is not null and o.paid_at < now() - interval '2 days';
    dims := array['stock','stage','product','method','age_band']; names := array['Stock','Stage','Main product','Shipping method','Age'];
    select count(*) filter (where e->>'stock' <> 'All items in stock'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' are waiting on an item you do not have enough stock of: the hold-up is stock, not packing.'); end if;
    steps := array['Restock or substitute the short items first', 'Pack the in-stock orders today, oldest first', 'Tell customers on held orders when to expect them'];

  elsif p_metric = 'production_late' then
    title := 'Late production orders';
    select jsonb_agg(jsonb_build_object('label', 'Order '||mo.number||coalesce(' · '||it.name, ''), 'detail', coalesce(mo.produced, 0)||' of '||mo.quantity||' made',
             'age', current_date - mo.due_date, 'link', '/saas/manufacturing', 'item', it.name, 'status', initcap(replace(coalesce(mo.status, 'none'), '_', ' ')),
             'centre', (select wc.name from mfg.work_orders w join mfg.work_centres wc on wc.id = w.work_centre_id
                         where w.order_id = mo.id and coalesce(w.status, '') not in ('done', 'finished', 'cancelled') order by w.position limit 1),
             'started', case when mo.started_at is null and coalesce(mo.status, '') in ('draft', 'planned', 'confirmed', '') then 'Not started' else 'Started' end,
             'parts', case when exists (select 1 from mfg.order_components c left join inventory.items ci on ci.id = c.item_id
                                        where c.order_id = mo.id and coalesce(c.consumed, 0) < c.required and coalesce(ci.quantity, 0) < c.required - coalesce(c.consumed, 0))
                           then 'Short of a component' else 'Components in stock' end))
      into recs
      from mfg.orders mo left join inventory.items it on it.id = mo.item_id
     where mo.tenant_id = p_tenant and mo.due_date < current_date and mo.done_at is null and coalesce(mo.status, '') not in ('done', 'cancelled');
    dims := array['started','parts','centre','item','status']; names := array['Start','Components','Work centre','Product','Status'];
    select count(*) filter (where e->>'started' = 'Not started'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' have not started: the delay is in planning, not on the line.'); end if;
    select count(*) into k from jsonb_array_elements(coalesce(recs, '[]')) e where e->>'parts' = 'Short of a component';
    if k > 0 then spec := array_append(spec, k||' of '||n||' are short of a component: chase purchasing before the line.'); end if;
    steps := array['Release the orders that have not started, or move their due dates honestly', 'Order the missing components', 'Check the work centre with the most late orders for capacity'];

  elsif p_metric = 'jobs_overdue' then
    title := 'Field jobs past their resolve-by time';
    select jsonb_agg(jsonb_build_object('label', 'Job '||j.number||coalesce(' · '||j.title, ''), 'detail', coalesce(j.customer_name, ''),
             'age', greatest(0, (current_date - j.resolve_due::date)), 'link', '/saas/field', 'tech', t.display_name, 'type', jt.name,
             'priority', initcap(coalesce(j.priority, 'normal')), 'status', initcap(replace(coalesce(j.status, 'none'), '_', ' ')),
             'booking', case when j.scheduled_start is null then 'Not scheduled' when j.scheduled_start > j.resolve_due then 'Booked after the deadline' else 'Booked in time' end))
      into recs
      from field.jobs j left join field.technicians t on t.id = j.technician_id left join field.job_types jt on jt.id = j.job_type_id
     where j.tenant_id = p_tenant and j.completed_at is null and j.cancelled_at is null and j.resolve_due < now();
    dims := array['booking','tech','type','priority','status']; names := array['Booking','Technician','Job type','Priority','Status'];
    select count(*) filter (where e->>'booking' = 'Booked after the deadline'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' were booked in after their resolve-by time: the scheduling made them late, not the work.'); end if;
    select count(*) into k from jsonb_array_elements(coalesce(recs, '[]')) e where e->>'booking' = 'Not scheduled';
    if k > 0 then spec := array_append(spec, k||' of '||n||' were never scheduled.'); end if;
    steps := array['Schedule the unscheduled jobs today', 'Book new jobs inside their resolve-by time', 'Spread work away from the technician with the most overdue jobs'];

  elsif p_metric = 'pos_overdue' then
    title := 'Late supplier orders';
    select jsonb_agg(jsonb_build_object('label', coalesce(po.po_number, 'PO')||coalesce(' · '||v.name, ''), 'detail', 'Due '||to_char(coalesce(po.supplier_promised_date, po.expected_date), 'DD Mon'),
             'age', current_date - coalesce(po.supplier_promised_date, po.expected_date), 'value', po.amount, 'link', '/saas/inventory', 'supplier', v.name,
             'confirmed', case when po.supplier_confirmed_at is null then 'Never confirmed' else 'Confirmed' end,
             'age_band', case when current_date - coalesce(po.supplier_promised_date, po.expected_date) <= 7 then 'Up to a week late' when current_date - coalesce(po.supplier_promised_date, po.expected_date) <= 30 then '1 to 4 weeks late' else 'Over a month late' end))
      into recs
      from accounting.purchase_orders po left join accounting.vendors v on v.id = po.vendor_id
     where po.tenant_id = p_tenant and coalesce(po.supplier_promised_date, po.expected_date) < current_date
       and coalesce(po.status, '') not in ('received', 'closed', 'cancelled', 'rejected', 'draft') and not exists (select 1 from procure.receipts r where r.po_id = po.id);
    dims := array['supplier','confirmed','age_band']; names := array['Supplier','Confirmation','Lateness'];
    select count(*) filter (where e->>'confirmed' = 'Never confirmed'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' were never confirmed by the supplier: chase confirmation, not just delivery.'); end if;
    steps := array['Call the supplier with the most late orders', 'Ask for a confirmed date on every unconfirmed order', 'Line up a second supplier for repeat late items'];

  elsif p_metric = 'reorder_items' then
    title := 'Items at or below their reorder level';
    select jsonb_agg(jsonb_build_object('label', coalesce(i.sku||' · ', '')||i.name, 'detail', coalesce(i.quantity, 0)||' left, reorder at '||i.reorder_level,
             'age', null, 'link', '/saas/inventory', 'supplier', v.name, 'category', c.name,
             'state', case when coalesce(i.quantity, 0) <= 0 then 'Out of stock' else 'Low' end))
      into recs
      from inventory.items i left join accounting.vendors v on v.id = i.vendor_id left join inventory.categories c on c.id = i.category_id
     where i.tenant_id = p_tenant and i.reorder_level > 0 and coalesce(i.quantity, 0) <= i.reorder_level;
    dims := array['state','supplier','category']; names := array['Stock','Supplier','Category'];
    select count(*) filter (where e->>'state' = 'Out of stock'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' are already out of stock.'); end if;
    select count(*) into k from jsonb_array_elements(coalesce(recs, '[]')) e where e->>'supplier' is null;
    if k > 0 then spec := array_append(spec, k||' of '||n||' have no supplier set, so they cannot be reordered in one step.'); end if;
    steps := array['Raise purchase orders for the out-of-stock items first', 'Set a supplier on every item', 'Check reorder levels against how fast each item sells'];

  elsif p_metric = 'tickets_old' then
    title := 'Support tickets open more than a week';
    select jsonb_agg(jsonb_build_object('label', '#'||t.number||' · '||coalesce(t.subject, ''), 'detail', coalesce(t.customer_name, ''),
             'age', current_date - t.created_at::date, 'link', '/saas/chat', 'agent', u.email, 'team', tm.name,
             'priority', initcap(coalesce(t.priority, 'normal')), 'channel', initcap(coalesce(t.channel, 'unknown')),
             'waiting', case when t.last_agent_at is not null and t.last_agent_at > coalesce(t.last_customer_at, t.created_at) then 'Waiting on the customer' else 'Waiting on you' end))
      into recs
      from chat.tickets t left join auth.users u on u.id = t.assigned_to left join chat.teams tm on tm.id = t.team_id
     where t.tenant_id = p_tenant and t.solved_at is null and t.closed_at is null and t.created_at < now() - interval '7 days';
    dims := array['waiting','agent','team','priority','channel']; names := array['Waiting on','Agent','Team','Priority','Channel'];
    select count(*) filter (where e->>'waiting' = 'Waiting on you'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' are waiting on your team, not the customer.'); end if;
    if n - k > 0 then spec := array_append(spec, (n - k)||' are waiting on the customer: close them or send a last reminder.'); end if;
    steps := array['Assign every unassigned ticket', 'Answer the ones waiting on you, oldest first', 'Close tickets the customer has not answered in a week'];

  elsif p_metric = 'noshow_pct_30d' then
    title := 'No-shows in the last 30 days';
    select jsonb_agg(jsonb_build_object('label', coalesce(b.customer_name, 'Booking')||' · '||to_char(b.starts_at, 'DD Mon HH24:MI'), 'detail', coalesce(s.name, ''),
             'age', current_date - b.starts_at::date, 'link', '/saas/scheduler', 'service', s.name, 'staff', st.display_name,
             'reminder', case when b.reminded_at is null then 'No reminder sent' else 'Reminder sent' end, 'day', trim(to_char(b.starts_at, 'Day')),
             'lead', case when b.starts_at - b.created_at < interval '1 day' then 'Booked same day' when b.starts_at - b.created_at < interval '7 days' then 'Booked within a week' else 'Booked further ahead' end))
      into recs
      from scheduler.bookings b left join scheduler.services s on s.id = b.service_id left join scheduler.staff st on st.id = b.staff_id
     where b.tenant_id = p_tenant and b.starts_at between now() - interval '30 days' and now() and b.attendance in ('no_show', 'noshow', 'absent');
    dims := array['reminder','service','staff','day','lead']; names := array['Reminder','Service','Staff','Day','Booked'];
    select count(*) filter (where e->>'reminder' = 'No reminder sent'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' no-shows got no reminder: send reminders the day before.'); end if;
    steps := array['Send a reminder the day before every booking', 'Take a deposit on the service with the most no-shows', 'Charge the no-show fee you have set'];

  elsif p_metric = 'slow_stock_value' then
    title := 'Stock with nothing out in 90 days';
    select jsonb_agg(jsonb_build_object('label', coalesce(i.sku||' · ', '')||i.name, 'detail', coalesce(i.quantity, 0)||' on hand', 'age', null,
             'value', round(coalesce(i.stock_value, i.quantity * coalesce(i.avg_cost, 0)), 2), 'link', '/saas/inventory', 'category', c.name, 'supplier', v.name))
      into recs
      from inventory.items i left join inventory.categories c on c.id = i.category_id left join accounting.vendors v on v.id = i.vendor_id
     where i.tenant_id = p_tenant and coalesce(i.quantity, 0) > 0
       and not exists (select 1 from inventory.movements mv where mv.item_id = i.id and mv.change < 0 and mv.created_at > now() - interval '90 days');
    dims := array['category','supplier']; names := array['Category','Supplier'];
    steps := array['Discount or bundle the biggest slow items', 'Stop reordering them', 'Return what the supplier will take back'];

  elsif p_metric = 'ar_overdue' then
    title := 'Overdue customer invoices';
    select jsonb_agg(jsonb_build_object('label', coalesce(i.invoice_number, 'Invoice')||' · '||coalesce(i.customer_name, ''), 'detail', 'Due '||to_char(i.due_date, 'DD Mon'),
             'age', current_date - i.due_date, 'value', round(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 2), 'link', '/saas/accounting/invoices',
             'customer', i.customer_name,
             'age_band', case when current_date - i.due_date <= 30 then '1 to 30 days' when current_date - i.due_date <= 60 then '31 to 60 days' when current_date - i.due_date <= 90 then '61 to 90 days' else 'Over 90 days' end))
      into recs
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.due_date < current_date and coalesce(i.status, '') not in ('paid', 'void', 'draft', 'cancelled')
       and i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0;
    dims := array['customer','age_band']; names := array['Customer','Overdue by'];
    select count(*) filter (where e->>'age_band' = 'Over 90 days'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' are more than 90 days overdue: the older a debt, the less of it comes back.'); end if;
    steps := array['Call the customer with the most overdue', 'Send statements to everyone else today', 'Hold new work for customers more than 60 days overdue'];

  elsif p_metric = 'ap_overdue' then
    title := 'Supplier bills past due';
    select jsonb_agg(jsonb_build_object('label', coalesce(b.bill_number, 'Bill')||coalesce(' · '||v.name, ''), 'detail', 'Due '||to_char(b.due_date, 'DD Mon'),
             'age', current_date - b.due_date, 'value', round(b.amount - coalesce(b.amount_paid, 0), 2), 'link', '/saas/accounting/bills', 'supplier', v.name,
             'approved', case when b.approved_at is null then 'Not approved' else 'Approved' end,
             'age_band', case when current_date - b.due_date <= 30 then '1 to 30 days' when current_date - b.due_date <= 60 then '31 to 60 days' else 'Over 60 days' end))
      into recs
      from accounting.bills b left join accounting.vendors v on v.id = b.vendor_id
     where b.tenant_id = p_tenant and b.status in ('open', 'partial') and b.due_date < current_date and b.amount - coalesce(b.amount_paid, 0) > 0;
    dims := array['supplier','approved','age_band']; names := array['Supplier','Approval','Overdue by'];
    select count(*) filter (where e->>'approved' = 'Not approved'), count(*) into k, n from jsonb_array_elements(coalesce(recs, '[]')) e;
    if k > 0 then spec := array_append(spec, k||' of '||n||' are still waiting for approval: the hold-up is sign-off, not cash.'); end if;
    steps := array['Approve or dispute the bills waiting for sign-off', 'Agree dates with the suppliers you owe most', 'Pay the oldest first to protect supply'];

  else
    raise exception 'No root cause for this number';
  end if;

  recs := coalesce(recs, '[]'::jsonb);
  pack := intelligence.cause_pack(recs, dims, names);
  return jsonb_build_object('metric', p_metric, 'title', title, 'count', jsonb_array_length(recs), 'base', base,
    'total', (select round(sum((e->>'value')::numeric), 2) from jsonb_array_elements(recs) e),
    'findings', to_jsonb(spec) || coalesce(pack->'findings', '[]'::jsonb),
    'groups', pack->'groups',
    'records', coalesce((select jsonb_agg(e order by (e->>'value')::numeric desc nulls last, (e->>'age')::int desc nulls last) from (select e from jsonb_array_elements(recs) e
                          order by (e->>'value')::numeric desc nulls last, (e->>'age')::int desc nulls last limit 15) z), '[]'::jsonb),
    'steps', to_jsonb(steps));
end $$;

create or replace function analytics.ops_cause(p_tenant uuid, p_metric text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return intelligence.ops_causes(p_tenant, p_metric);
end $$;

-- Attention items carry the metric they are about
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.coo_overview(uuid)'::regprocedure);
  src := regexp_replace(src, $r$\(o->>'(\w+)'\)::(int|numeric) ([<>]) ([0-9]+) then att := att \|\| jsonb_build_object\($r$,
                             $r$(o->>'\1')::\2 \3 \4 then att := att || jsonb_build_object('metric','\1',$r$, 'g');
  if position($a$'metric','orders_stuck'$a$ in src) = 0 then raise exception 'coo metric patch did not apply'; end if;
  execute src;
  src := pg_get_functiondef('analytics.cfo_overview(uuid)'::regprocedure);
  src := replace(src, $a$if (f->>'ar_overdue_pct')::numeric > 30 then att := att || jsonb_build_object($a$, $a$if (f->>'ar_overdue_pct')::numeric > 30 then att := att || jsonb_build_object('metric','ar_overdue',$a$);
  src := replace(src, $a$if (f->>'ap_overdue')::numeric > 0 then att := att || jsonb_build_object($a$, $a$if (f->>'ap_overdue')::numeric > 0 then att := att || jsonb_build_object('metric','ap_overdue',$a$);
  if position($a$'metric','ap_overdue'$a$ in src) = 0 or position($a$'metric','ar_overdue'$a$ in src) = 0 then raise exception 'cfo metric patch did not apply'; end if;
  execute src;
end $mig$;

-- Staged targets
create or replace function intelligence.plan_stages(p_metric text, p_dir text, p_base numeric, p_target numeric, p_created timestamptz, p_due date, p_cur numeric)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare t numeric[]; l text[]; gap numeric; rel numeric; nst int; span int; i int; out jsonb := '[]'::jsonb; r numeric;
begin
  if p_metric is null or p_base is null or p_target is null or p_metric like 'book:%' or p_base = p_target then return '[]'::jsonb; end if;
  gap := p_target - p_base;
  if p_metric = 'net_margin_pct' and p_base < 0 and p_target > 0 then
    t := array[p_base / 2, 0, p_target]; l := array['Halve the loss', 'Break even', 'Reach the target'];
  elsif p_metric = 'cash_runway_months' and p_base < 3 and p_target > 3 then
    t := array[3, p_target]; l := array['Get to 3 months', 'Reach the target'];
  elsif p_metric like 'ops:%' then
    if p_base >= 4 then t := array[floor(p_base / 2), p_target]; l := array['Halve it', 'Clear it']; else return '[]'::jsonb; end if;
  else
    rel := abs(gap) / greatest(abs(p_target), 1);
    if rel > 1 then t := array[p_base + gap / 3, p_base + gap * 2 / 3, p_target]; l := array['First third of the gap', 'Two thirds of the gap', 'Reach the target'];
    elsif rel > 0.3 then t := array[p_base + gap / 2, p_target]; l := array['Halfway', 'Reach the target'];
    else return '[]'::jsonb; end if;
  end if;
  nst := array_length(t, 1);
  span := greatest(coalesce(p_due - p_created::date, 30), 30 * nst);
  for i in 1 .. nst loop
    r := case when abs(t[i]) >= 10 then round(t[i]) else round(t[i], 1) end;
    out := out || jsonb_build_object('n', i, 'label', l[i], 'target', r, 'by', p_created::date + (span * i / nst),
      'met', case when p_cur is null then false when p_dir = 'down' then p_cur <= r else p_cur >= r end);
  end loop;
  return out;
end $$;

do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_plan(uuid)'::regprocedure);
  src := replace(src, $a$        'current', cur.v,$a$, $a$        'current', cur.v, 'stages', intelligence.plan_stages(p.metric, p.direction, p.baseline, p.target, p.created_at, p.due_on, cur.v),$a$);
  if position('plan_stages' in src) = 0 then raise exception 'ceo_plan stages patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.cause_pack(jsonb, text[], text[]), intelligence.ops_causes(uuid, text), intelligence.plan_stages(text, text, numeric, numeric, timestamptz, date, numeric) from public, anon, authenticated;
revoke all on function analytics.ops_cause(uuid, text), analytics.coo_overview(uuid), analytics.cfo_overview(uuid), analytics.ceo_plan(uuid) from public, anon;
grant execute on function analytics.ops_cause(uuid, text), analytics.coo_overview(uuid), analytics.cfo_overview(uuid), analytics.ceo_plan(uuid) to authenticated;

-- 939b (applied): cause_pack(recs, dims, names, base): yes/no check dimensions (Stock, Start, Booking, Confirmation,
-- Waiting on, Reminder, Approval, Status, Components) are grouped but not repeated as findings; age dimensions read
-- "97% of the total is 31 to 60 days"; "None of the 3 has a technician set"; amounts carry the currency. ops_causes
-- rewrites "3 of 3" as "All 3" and "1 of 1 were" as "It was"; the duplicate no-supplier finding is gone.
-- 939c (applied): operations stages are paced by the week (7 days a stage), others by the month; "All of it is ...".
-- 939d (applied): the age dimension of overdue invoices and bills is named 'Days overdue' (heading 'By days overdue').
