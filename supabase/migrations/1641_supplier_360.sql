-- 1641: Supplier 360. One read-only view per supplier on the Suppliers page (inventory), pulling together what the
-- company already records about that supplier: the scorecard (1633), money owed and paid, open orders and expected
-- deliveries, items bought with last prices (1594 price_history), supplier returns, blanket orders, the vendor risk
-- profile, file counts and the latest 20 events. Every row carries what the page needs to link to its own screen.
--
-- Rules only, no AI, nothing invented: empty sections come back empty and the page says "not enough data".
-- Access: anyone who can read purchasing (procure.require_read) sees the supplier. Money (bills, payments, early-pay
-- windows, credit amounts, item spend, bill files) is shown only to the owner, admins and accountants who are not
-- denied accounting.view, the same rule as the CEO view (analytics.ceo_role); others get money = null.
--
-- Needs 1633_known_bug_fixes (procure.supplier_scorecard with its new columns, procure.safe_qty).
-- Additive only: one new function. Undo: supabase/rollback/1641_supplier_360_down.sql

create or replace function procure.supplier_360(p_tenant uuid, p_vendor uuid)
  returns jsonb
  language plpgsql
  stable security definer
  set search_path to ''
as $function$
declare
  v_role text := procure.require_read(p_tenant);
  v_money boolean;
  v_vendor accounting.vendors;
  v_since date := current_date - 365;
  v_currency text := accounting.base_currency(p_tenant);
  v_scorecard jsonb;
  v_money_json jsonb;
  v_orders jsonb;
  v_items jsonb;
  v_returns jsonb;
  v_blankets jsonb;
  v_risk jsonb;
  v_quotes jsonb;
  v_files jsonb;
  v_timeline jsonb;
  v_terms record;
  v_ids jsonb;
  v_prices json;
begin
  select * into v_vendor from accounting.vendors v where v.id = p_vendor and v.tenant_id = p_tenant;
  if v_vendor.id is null then
    raise exception 'Not found' using errcode = 'P0002';
  end if;

  -- Same money rule as analytics.ceo_role, without raising.
  v_money := coalesce(access.base_role(p_tenant, (select auth.uid())) in ('owner', 'admin', 'accountant'), false)
    and access.gate(p_tenant, 'accounting.view') <> 'deny';

  -- Scorecard (honest version from 1633). Inactive suppliers are not in it.
  select to_jsonb(s) into v_scorecard from procure.supplier_scorecard(p_tenant) s where s.vendor_id = p_vendor;

  -- Money ------------------------------------------------------------------------------------------------------
  if v_money then
    select pt.term_code, pt.description, pt.discount_percent, pt.discount_days, pt.net_days into v_terms
    from accounting.vendor_payment_terms vpt
    join accounting.payment_terms pt on pt.id = vpt.payment_term_id and pt.is_active
    where vpt.tenant_id = p_tenant and vpt.vendor_id = p_vendor and vpt.is_active
    order by vpt.updated_at desc nulls last, vpt.created_at desc
    limit 1;

    with b as (
      select x.id, x.bill_number, x.bill_date, x.due_date, x.status, x.currency,
        coalesce(nullif(x.exchange_rate, 0), 1) as rate,
        greatest(x.amount - coalesce(x.amount_paid, 0), 0) as open_amt
      from accounting.bills x
      where x.tenant_id = p_tenant and x.vendor_id = p_vendor and x.status in ('open', 'partial', 'paid')
    ), pay as (
      select p.bill_id, p.payment_date, coalesce(p.base_amount, p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) as base_amt
      from accounting.payments p join b on b.id = p.bill_id
      where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
    ), settled as (
      -- Bills paid in full in the last 12 months, with the date the last payment went out.
      select b.id, b.bill_date, b.due_date, max(pay.payment_date) as paid_on
      from b join pay on pay.bill_id = b.id
      where b.status = 'paid'
      group by b.id, b.bill_date, b.due_date
      having max(pay.payment_date) > v_since
    )
    select jsonb_build_object(
      'currency', v_currency,
      'open_bills', (select count(*) from b where b.status in ('open', 'partial') and b.open_amt > 0),
      'open_amount', (select coalesce(round(sum(b.open_amt * b.rate), 2), 0) from b where b.status in ('open', 'partial')),
      'overdue_bills', (select count(*) from b where b.status in ('open', 'partial') and b.open_amt > 0 and b.due_date < current_date),
      'overdue_amount', (select coalesce(round(sum(b.open_amt * b.rate), 2), 0) from b where b.status in ('open', 'partial') and b.due_date < current_date),
      'paid_12m', (select coalesce(round(sum(pay.base_amt), 2), 0) from pay where pay.payment_date > v_since),
      'payments_12m', (select count(*) from pay where pay.payment_date > v_since),
      'bills_settled_12m', (select count(*) from settled),
      'avg_days_to_pay', (select round(avg(settled.paid_on - settled.bill_date), 1) from settled),
      'paid_after_due', (select count(*) from settled where settled.due_date is not null and settled.paid_on > settled.due_date),
      'early_pay', case when v_terms.term_code is null or coalesce(v_terms.discount_percent, 0) <= 0 or coalesce(v_terms.discount_days, 0) <= 0
        then null else jsonb_build_object(
          'terms', v_terms.term_code, 'description', v_terms.description, 'discount_percent', v_terms.discount_percent,
          'discount_days', v_terms.discount_days, 'net_days', v_terms.net_days,
          'paid_in_window', (select count(*) from settled where settled.paid_on <= settled.bill_date + v_terms.discount_days),
          'missed_window', (select count(*) from settled where settled.paid_on > settled.bill_date + v_terms.discount_days),
          'open_in_window', (select count(*) from b where b.status in ('open', 'partial') and b.open_amt > 0
            and current_date <= b.bill_date + v_terms.discount_days),
          'open_in_window_discount', (select coalesce(round(sum(b.open_amt * b.rate * v_terms.discount_percent / 100), 2), 0) from b
            where b.status in ('open', 'partial') and b.open_amt > 0 and current_date <= b.bill_date + v_terms.discount_days)) end,
      'bills', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'bill_number', b.bill_number, 'bill_date', b.bill_date,
          'due_date', b.due_date, 'status', b.status, 'currency', coalesce(b.currency, v_currency), 'open_amount', b.open_amt,
          'overdue', coalesce(b.due_date < current_date, false)) order by b.due_date nulls last, b.bill_number)
        from (select * from b where b.status in ('open', 'partial') and b.open_amt > 0 order by b.due_date nulls last limit 10) b), '[]'::jsonb)
    ) into v_money_json;
  end if;

  -- Open orders and expected deliveries (same rule as receiving: placed, something still to come) ----------------
  with po as (
    select p.id, p.po_number, p.status, p.order_date, p.currency, p.amount, p.line_items,
      coalesce(p.supplier_promised_date, p.expected_date) as expected_on, p.supplier_promised_date is not null as promised
    from accounting.purchase_orders p
    where p.tenant_id = p_tenant and p.vendor_id = p_vendor and p.status in ('approved', 'billed')
      and not exists (select 1 from inventory.drop_ships ds where ds.po_id = p.id)
  ), lines as (
    select po.id, x.n, procure.safe_qty(x.l->>'quantity') as q
    from po, jsonb_array_elements(case when jsonb_typeof(po.line_items) = 'array' then po.line_items else '[]'::jsonb end) with ordinality x(l, n)
  ), got as (
    select rc.po_id, rl.po_line, sum(rl.quantity) as q, sum(rl.rejected) as rej
    from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
    where rc.tenant_id = p_tenant and rc.po_id in (select po.id from po)
    group by 1, 2
  ), outst as (
    select lines.id, sum(greatest(lines.q - coalesce(got.q, 0) + coalesce(got.rej, 0), 0)) as left_qty
    from lines left join got on got.po_id = lines.id and got.po_line = lines.n
    where lines.q > 0
    group by 1
  ), open_po as (
    select po.*, outst.left_qty, exists (select 1 from procure.receipts rc where rc.po_id = po.id) as partly
    from po join outst on outst.id = po.id
    where outst.left_qty > 0
      and not (po.status = 'billed' and not exists (select 1 from procure.receipts rc where rc.po_id = po.id)
        and exists (select 1 from accounting.bills b where b.po_id = po.id and b.status in ('open', 'partial', 'paid')))
  )
  select jsonb_build_object(
    'open', (select count(*) from open_po),
    'late', (select count(*) from open_po where open_po.expected_on < current_date),
    'waiting_approval', (select count(*) from accounting.purchase_orders p where p.tenant_id = p_tenant and p.vendor_id = p_vendor and p.status = 'pending'),
    'next_expected', (select min(open_po.expected_on) from open_po where open_po.expected_on >= current_date),
    'list', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'po_number', o.po_number, 'status', o.status, 'order_date', o.order_date,
        'expected_on', o.expected_on, 'promised', o.promised, 'late', coalesce(o.expected_on < current_date, false),
        'days_late', case when o.expected_on < current_date then current_date - o.expected_on end,
        'partly_received', o.partly, 'units_to_come', o.left_qty, 'currency', o.currency, 'amount', o.amount)
      order by o.expected_on nulls last, o.po_number)
      from (select * from open_po order by open_po.expected_on nulls last limit 10) o), '[]'::jsonb)
  ) into v_orders;

  -- Items bought in the last 12 months, last price from procure.price_history ------------------------------------
  with l as (
    select (x.l->>'item_id')::uuid as item_id, procure.safe_qty(x.l->>'quantity') as q,
      procure.safe_qty(x.l->>'unit_price') * coalesce(nullif(p.exchange_rate, 0), 1) as price
    from accounting.purchase_orders p,
      jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]'::jsonb end) x(l)
    where p.tenant_id = p_tenant and p.vendor_id = p_vendor and p.status in ('approved', 'billed')
      and p.order_date > v_since and procure.is_uuid(x.l->>'item_id')
  ), agg as (
    select l.item_id, sum(l.q) as qty, round(sum(l.q * l.price), 2) as spend, count(*) as lines
    from l where l.q > 0 and l.price > 0
    group by 1
    order by 3 desc, 2 desc
    limit 10
  )
  select coalesce(jsonb_agg(jsonb_build_object('item_id', agg.item_id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
      'quantity', agg.qty, 'spend', agg.spend, 'order_lines', agg.lines) order by agg.spend desc, agg.qty desc), '[]'::jsonb),
    coalesce(jsonb_agg(to_jsonb(agg.item_id::text)), '[]'::jsonb)
  into v_items, v_ids
  from agg join inventory.items i on i.id = agg.item_id and i.tenant_id = p_tenant;

  if jsonb_array_length(v_ids) > 0 then
    v_prices := procure.price_history(p_tenant, v_ids);
    select coalesce(jsonb_agg(it || jsonb_build_object(
        'last_price', (select bv->'price' from json_array_elements(ph->'by_vendor') bv where bv->>'vendor_id' = p_vendor::text limit 1),
        'last_date', (select bv->'date' from json_array_elements(ph->'by_vendor') bv where bv->>'vendor_id' = p_vendor::text limit 1),
        'last_po', (select bv->'po_number' from json_array_elements(ph->'by_vendor') bv where bv->>'vendor_id' = p_vendor::text limit 1),
        'best_12m', case when ph->'year_best' is null or json_typeof(ph->'year_best') = 'null' then null else (ph->'year_best')::jsonb end)
      order by ord), '[]'::jsonb)
    into v_items
    from jsonb_array_elements(v_items) with ordinality e(it, ord)
    left join json_array_elements(v_prices) ph on ph->>'item_id' = it->>'item_id';
  end if;
  if not v_money then
    select coalesce(jsonb_agg(it - 'spend' order by ord), '[]'::jsonb) into v_items from jsonb_array_elements(v_items) with ordinality e(it, ord);
  end if;

  -- Supplier returns ----------------------------------------------------------------------------------------------
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'number', inventory.rtv_ref(r.number), 'status', r.status, 'reason', r.reason,
      'shipped_on', r.shipped_on, 'created_on', r.created_at::date,
      'units', (select coalesce(sum(rl.quantity), 0) from inventory.supplier_return_lines rl where rl.return_id = r.id),
      'credit_amount', case when v_money then r.credit_amount end)
    order by r.created_at desc), '[]'::jsonb)
  into v_returns
  from (select * from inventory.supplier_returns x where x.tenant_id = p_tenant and x.vendor_id = p_vendor order by x.created_at desc limit 10) r;

  -- Blanket orders (contracts with agreed prices) ----------------------------------------------------------------
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'number', procure.ref('BPO', b.number), 'title', b.title,
      'status', procure.blanket_status(b), 'start_date', b.start_date, 'end_date', b.end_date, 'days_left', b.end_date - current_date,
      'lines', (select count(*) from procure.blanket_lines l where l.order_id = b.id))
    order by (procure.blanket_status(b) = 'active') desc, b.end_date desc), '[]'::jsonb)
  into v_blankets
  from procure.blanket_orders b where b.tenant_id = p_tenant and b.vendor_id = p_vendor;

  -- Vendor risk profile (governance) ------------------------------------------------------------------------------
  select jsonb_build_object('id', x.id, 'status', x.status, 'criticality', x.criticality, 'data_access', x.data_access,
      'tier', grc.vendor_tier(x.criticality, x.data_access), 'rating', x.rating,
      'last_reviewed_on', x.last_reviewed_on, 'next_review_on', x.next_review_on,
      'review_overdue', x.status = 'active' and x.next_review_on < current_date,
      'open_findings', (select count(*) from grc.vendor_findings f where f.profile_id = x.id and f.status in ('open', 'in_progress')),
      'late_findings', (select count(*) from grc.vendor_findings f where f.profile_id = x.id and f.status in ('open', 'in_progress') and f.due_on < current_date),
      'latest_assessment', (select jsonb_build_object('title', a.title, 'status', a.status, 'rating', a.rating, 'completed_on', a.completed_on)
        from grc.vendor_assessments a where a.profile_id = x.id and a.status <> 'cancelled' order by a.created_at desc limit 1))
  into v_risk
  from grc.vendor_profiles x where x.tenant_id = p_tenant and x.vendor_id = p_vendor
  order by (x.status = 'active') desc, x.updated_at desc limit 1;

  -- Latest quotes -------------------------------------------------------------------------------------------------
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'rfq_id', q.rfq_id, 'rfq', procure.ref('RFQ', f.number), 'title', f.title,
      'received_on', q.received_on, 'total', q.total, 'won', coalesce(f.awarded_quote_id = q.id, false)) order by q.received_on desc nulls last, q.created_at desc), '[]'::jsonb)
  into v_quotes
  from (select * from procure.quotes x where x.tenant_id = p_tenant and x.vendor_id = p_vendor order by x.received_on desc nulls last, x.created_at desc limit 5) q
  join procure.rfqs f on f.id = q.rfq_id;

  -- Files attached to this supplier's orders, quotes and (money only) bills ----------------------------------------
  select jsonb_build_object(
    'orders', (select count(*) from core.attachments a where a.tenant_id = p_tenant and a.record_type = 'purchase_order'
      and a.record_id in (select p.id from accounting.purchase_orders p where p.tenant_id = p_tenant and p.vendor_id = p_vendor)),
    'quotes', (select count(*) from core.attachments a where a.tenant_id = p_tenant and a.record_type = 'quote'
      and a.record_id in (select q.id from procure.quotes q where q.tenant_id = p_tenant and q.vendor_id = p_vendor)),
    'bills', case when v_money then (select count(*) from core.attachments a where a.tenant_id = p_tenant and a.record_type = 'bill'
      and a.record_id in (select b.id from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = p_vendor)) end)
  into v_files;

  -- Latest 20 events ----------------------------------------------------------------------------------------------
  with ev as (
    select p.created_at::timestamptz as at, 'order' as kind, 'Order ' || p.po_number || ' ' || p.status as label,
      '/dashboard/accounting/purchase-orders?open=' || p.id as href
    from accounting.purchase_orders p where p.tenant_id = p_tenant and p.vendor_id = p_vendor
    union all
    select rc.received_on::timestamptz, 'delivery', 'Goods received ' || procure.ref('GR', rc.number) || ' for ' || p.po_number,
      '/dashboard/inventory/receiving'
    from procure.receipts rc join accounting.purchase_orders p on p.id = rc.po_id
    where rc.tenant_id = p_tenant and p.vendor_id = p_vendor
    union all
    select b.bill_date::timestamptz, 'bill', 'Bill ' || coalesce(b.bill_number, '') || ' ' || b.status,
      '/dashboard/accounting/bills?open=' || b.id
    from accounting.bills b where v_money and b.tenant_id = p_tenant and b.vendor_id = p_vendor and b.status <> 'draft'
    union all
    select pm.payment_date::timestamptz, 'payment', 'Paid ' || round(pm.amount, 2) || ' ' || coalesce(b.currency, v_currency) || ' on bill ' || coalesce(b.bill_number, ''),
      '/dashboard/accounting/bills?open=' || b.id
    from accounting.payments pm join accounting.bills b on b.id = pm.bill_id
    where v_money and pm.tenant_id = p_tenant and b.vendor_id = p_vendor and pm.voided_at is null
    union all
    select r.created_at, 'return', 'Return ' || inventory.rtv_ref(r.number) || ' ' || r.status, '/dashboard/inventory/supplier-returns'
    from inventory.supplier_returns r where r.tenant_id = p_tenant and r.vendor_id = p_vendor
    union all
    select coalesce(q.received_on::timestamptz, q.created_at), 'quote',
      'Quote for ' || procure.ref('RFQ', f.number) || case when f.awarded_quote_id = q.id then ' (won)' else '' end,
      '/dashboard/inventory/quotes?open=' || q.rfq_id
    from procure.quotes q join procure.rfqs f on f.id = q.rfq_id where q.tenant_id = p_tenant and q.vendor_id = p_vendor
    union all
    select b.created_at, 'blanket', 'Blanket order ' || procure.ref('BPO', b.number) || ' ' || coalesce(b.title, ''),
      '/dashboard/inventory/blanket-orders?open=' || b.id
    from procure.blanket_orders b where b.tenant_id = p_tenant and b.vendor_id = p_vendor
    union all
    select coalesce(a.completed_on::timestamptz, a.submitted_at, a.sent_at, a.created_at), 'risk', 'Risk assessment ' || a.status,
      '/dashboard/governance/vendor-risk?id=' || x.id
    from grc.vendor_assessments a join grc.vendor_profiles x on x.id = a.profile_id
    where a.tenant_id = p_tenant and x.vendor_id = p_vendor and a.status <> 'cancelled'
  )
  select coalesce(jsonb_agg(jsonb_build_object('at', e.at, 'kind', e.kind, 'label', e.label, 'href', e.href) order by e.at desc), '[]'::jsonb)
  into v_timeline
  from (select * from ev where ev.at is not null order by ev.at desc limit 20) e;

  return jsonb_build_object(
    'vendor', jsonb_build_object('id', v_vendor.id, 'name', v_vendor.name, 'email', v_vendor.email, 'phone', v_vendor.phone,
      'is_active', coalesce(v_vendor.is_active, true)),
    'can_see_money', v_money,
    'base_currency', v_currency,
    'scorecard', v_scorecard,
    'money', v_money_json,
    'orders', v_orders,
    'items', v_items,
    'returns', v_returns,
    'blankets', v_blankets,
    'risk', v_risk,
    'quotes', v_quotes,
    'files', v_files,
    'timeline', v_timeline
  );
end $function$;

revoke all on function procure.supplier_360(uuid, uuid) from public, anon;
grant execute on function procure.supplier_360(uuid, uuid) to authenticated;
notify pgrst, 'reload schema';
