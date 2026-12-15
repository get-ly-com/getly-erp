-- 6770 Open PO ageing.
--
-- Supplier Lead Time Drift (6530) looks back at orders that already arrived. This looks at the orders that have not: approved
-- purchase orders that are past their date and still not fully received, how much money is still waiting, and how many days late,
-- by supplier. It also lists orders that have been open for over 30 days with no date at all, because nobody can call them late.
--
-- Which orders count as open is exactly what Receiving shows (procure.receiving_overview): status approved or billed, not a drop
-- ship, not already billed in full with nothing received, and at least one line with a quantity still outstanding. A line's
-- outstanding quantity is the one procure.po_lines_json uses: ordered minus received plus rejected. The due date is the date the
-- supplier promised (accounting.purchase_orders.supplier_promised_date) or else the expected date, the same order of preference
-- as the supplier delay impact (1593). An order is
--   late      its due date is before today
--   no_date   it has no due date and the order date is more than 30 days ago
-- Anything else (due today or later, no date but newer than 30 days, drafts, pending, rejected, cancelled) is not listed.
-- Value waiting = outstanding quantity x unit price x exchange rate, in the company currency, before tax.
-- Rules only, no AI. Read only: no new tables. Same access as Receiving (procure.require_read: any member who may see purchasing).
-- Reuses accounting.purchase_orders, procure.receipts, procure.receipt_lines, inventory.drop_ships, procure.safe_qty.
-- The daily job (12:21 UTC) tells each owner once a week when an order is 7+ days late or 30+ days open with no date.

-- One row per open order that is late or undated, with what is still waiting
create or replace function analytics.opa_orders(p_tenant uuid, p_today date)
returns table (po_id uuid, po_number text, vendor_id uuid, status text, order_date date, expected_date date, promised_date date,
               due_date date, kind text, days_late int, days_open int, value_waiting numeric, lines_open int)
language sql stable security definer set search_path to '' as $$
  with o as (
    select p.id, p.po_number, p.vendor_id, p.status, p.order_date, p.expected_date, p.supplier_promised_date,
           coalesce(p.supplier_promised_date, p.expected_date) due,
           coalesce(nullif(p.exchange_rate, 0), 1) rate, p.line_items
      from accounting.purchase_orders p
     where p.tenant_id = p_tenant and p.status in ('approved', 'billed')
       and jsonb_typeof(p.line_items) = 'array'
       and not exists (select 1 from inventory.drop_ships ds where ds.po_id = p.id)
       and not (p.status = 'billed'
                and not exists (select 1 from procure.receipts rc where rc.po_id = p.id)
                and exists (select 1 from accounting.bills b where b.po_id = p.id and b.status in ('open', 'partial', 'paid')))
       and (coalesce(p.supplier_promised_date, p.expected_date) < p_today
            or (coalesce(p.supplier_promised_date, p.expected_date) is null and p.order_date < p_today - 30))
  ), l as (
    select o.id, greatest(coalesce(procure.safe_qty(x.l->>'quantity'), 0) - coalesce(r.q, 0) + coalesce(r.rej, 0), 0) out_qty,
           coalesce(procure.safe_qty(x.l->>'unit_price'), 0) price, o.rate
      from o
      cross join lateral jsonb_array_elements(o.line_items) with ordinality x(l, n)
      left join lateral (
        select sum(rl.quantity) q, sum(rl.rejected) rej
          from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
         where rc.po_id = o.id and rl.po_line = x.n) r on true
  ), s as (
    select l.id, sum(l.out_qty * l.price * l.rate) val, count(*) filter (where l.out_qty > 0)::int open_lines
      from l group by l.id
  )
  select o.id, o.po_number, o.vendor_id, o.status, o.order_date, o.expected_date, o.supplier_promised_date, o.due,
         case when o.due is not null then 'late' else 'no_date' end,
         case when o.due is not null then (p_today - o.due) end,
         (p_today - o.order_date),
         round(s.val, 2), s.open_lines
    from o join s on s.id = o.id
   where s.open_lines > 0
$$;

-- The whole answer for one company. No role check: callers are open_po_ageing (checks) and the daily job.
create or replace function analytics.opa_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD'); v_all jsonb; v_sup jsonb; v_ord jsonb; v_sum jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'po_id', x.po_id, 'po_number', x.po_number, 'vendor_id', x.vendor_id, 'vendor', v.name, 'status', x.status,
           'order_date', x.order_date, 'expected_date', x.expected_date, 'promised_date', x.promised_date, 'due_date', x.due_date,
           'kind', x.kind, 'days_late', x.days_late, 'days_open', x.days_open, 'value', x.value_waiting, 'lines_open', x.lines_open)), '[]'::jsonb)
    into v_all
    from analytics.opa_orders(p_tenant, p_today) x
    left join accounting.vendors v on v.id = x.vendor_id and v.tenant_id = p_tenant;

  -- by supplier: late first, biggest money first
  select coalesce(jsonb_agg(t.e order by (t.e->>'late_value')::numeric desc, (t.e->>'no_date_value')::numeric desc), '[]'::jsonb) into v_sup
    from (select jsonb_build_object(
                   'vendor_id', g.vendor_id, 'name', g.name,
                   'late_orders', count(*) filter (where g.kind = 'late'),
                   'late_value', coalesce(sum(g.val) filter (where g.kind = 'late'), 0),
                   'worst_days_late', max(g.dl) filter (where g.kind = 'late'),
                   'no_date_orders', count(*) filter (where g.kind = 'no_date'),
                   'no_date_value', coalesce(sum(g.val) filter (where g.kind = 'no_date'), 0),
                   'oldest_undated_days', max(g.dopen) filter (where g.kind = 'no_date')) e
            from (select e->>'vendor_id' vendor_id, e->>'vendor' name, e->>'kind' kind, (e->>'value')::numeric val,
                         (e->>'days_late')::int dl, (e->>'days_open')::int dopen
                    from jsonb_array_elements(v_all) e) g
           group by g.vendor_id, g.name
           order by coalesce(sum(g.val) filter (where g.kind = 'late'), 0) desc, coalesce(sum(g.val), 0) desc limit 25) t;

  -- the orders themselves: most days late first, then the undated ones, oldest first
  select coalesce(jsonb_agg(t.e), '[]'::jsonb) into v_ord
    from (select e from jsonb_array_elements(v_all) e
           order by (e->>'kind') = 'late' desc, (e->>'days_late')::int desc nulls last, (e->>'days_open')::int desc limit 30) t;

  select jsonb_build_object(
           'late_orders', count(*) filter (where e->>'kind' = 'late'),
           'late_value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'late'), 0),
           'worst_days_late', max((e->>'days_late')::int),
           'no_date_orders', count(*) filter (where e->>'kind' = 'no_date'),
           'no_date_value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'no_date'), 0),
           'suppliers', count(distinct e->>'vendor_id'),
           'bands', jsonb_build_array(
             jsonb_build_object('label', '1 to 7 days late', 'orders', count(*) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 1 and 7),
               'value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 1 and 7), 0)),
             jsonb_build_object('label', '8 to 30 days late', 'orders', count(*) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 8 and 30),
               'value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 8 and 30), 0)),
             jsonb_build_object('label', '31 to 60 days late', 'orders', count(*) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 31 and 60),
               'value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'late' and (e->>'days_late')::int between 31 and 60), 0)),
             jsonb_build_object('label', 'Over 60 days late', 'orders', count(*) filter (where e->>'kind' = 'late' and (e->>'days_late')::int > 60),
               'value', coalesce(sum((e->>'value')::numeric) filter (where e->>'kind' = 'late' and (e->>'days_late')::int > 60), 0))))
    into v_sum
    from jsonb_array_elements(v_all) e;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'summary', v_sum, 'suppliers', v_sup, 'orders', v_ord);
end $$;

-- What the card calls
create or replace function analytics.open_po_ageing(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return analytics.opa_build(p_tenant, current_date);
end $$;

-- Daily: tell each owner once a week when an order is 7+ days late, or open 30+ days with no date.
create or replace function analytics.opa_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; s jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW'); v_cur text; v_title text; v_body text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.purchase_orders p where p.tenant_id = m.tenant_id and p.status in ('approved', 'billed'))
  loop
    begin
      g := analytics.opa_build(t.tenant_id, current_date);
      s := g->'summary';
      v_cur := g->>'currency';
      if coalesce((s->>'worst_days_late')::int, 0) >= 7
         or exists (select 1 from jsonb_array_elements(g->'orders') e where e->>'kind' = 'no_date' and (e->>'days_open')::int >= 30) then
        v_title := case when (s->>'late_orders')::int > 0
                        then format('%s purchase order%s late', s->>'late_orders', case when (s->>'late_orders')::int = 1 then '' else 's' end)
                        else format('%s purchase order%s open with no date', s->>'no_date_orders', case when (s->>'no_date_orders')::int = 1 then '' else 's' end) end;
        v_body := format('%s %s still waiting on late orders, the longest %s days late.', v_cur, to_char((s->>'late_value')::numeric, 'FM999,999,999,990'), coalesce(s->>'worst_days_late', '0'))
                  || case when (s->>'no_date_orders')::int > 0
                          then format(' %s more %s open for over 30 days with no expected date (%s %s).', s->>'no_date_orders',
                                      case when (s->>'no_date_orders')::int = 1 then 'order is' else 'orders are' end, v_cur,
                                      to_char((s->>'no_date_value')::numeric, 'FM999,999,999,990'))
                          else '' end;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, v_title, v_body, '/dashboard/accounting/purchase-orders#open-po-ageing', 'opa:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.opa_orders(uuid, date), analytics.opa_build(uuid, date),
  analytics.opa_notify_all() from public, anon, authenticated;
revoke all on function analytics.open_po_ageing(uuid) from public, anon;
grant execute on function analytics.open_po_ageing(uuid) to authenticated;

select cron.schedule('open-po-ageing-daily', '21 12 * * *', 'select analytics.opa_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'open-po-ageing-daily');
