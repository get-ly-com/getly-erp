-- 6880 Received Not Billed.
--
-- Goods and services that a supplier has delivered (a goods receipt exists) but has not billed yet. At month end that cost
-- belongs in the books even though no bill has come in.
--
-- WHAT ALREADY EXISTS (reused, not duplicated):
--   procure.sync_grni / procure.grni_moves   stock lines (lines with an item) are already put on account 2150 Goods Received
--     Not Billed at the order price when they arrive, and taken off when the bill comes. Receiving shows that one total.
--   procure.match_rows                       per order line: ordered, received (accepted), billed quantity and billed amount,
--     with the same keys the three-way match uses. This build reads it and adds no new matching rule.
--   Open PO ageing (6770) lists what has NOT arrived yet; PO-to-bill match (6430) lists bills ABOVE the order. This is the third
--   side: arrived, not billed. No overlap in the lines they list.
-- WHAT THIS ADDS: per order line and supplier, the money received but not billed, how old it is, and whether it is already in
-- the books:
--   accrued   stock lines: on account 2150 already (sync_grni), shown so the total is complete
--   missing   lines with no item (services, non-stock goods): nothing is posted until the bill arrives, so the cost is missing
--             from this month's profit. This is the number to accrue at month end.
-- Money per line, in company currency before tax:
--   stock line      (received - billed quantity, at least 0) x order unit price x order exchange rate
--   non-stock line  (received quantity x order unit price - billed amount, at least 0) x order exchange rate
-- "At last month end" = the same money counting only what was received on or before the last day of last month (still unbilled
-- today, so it was unbilled then too).
-- Orders: any order with a receipt that is not draft, pending, rejected or cancelled. Up to 500 orders per company, newest
-- receipt first. Orders or bills whose lines are damaged (not a list) are left out. Rules only, no AI. Read only: no new tables. Owners, admins and accountants only (accounting.view).

create or replace function analytics.gr6880_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see goods received not billed' using errcode = '42501';
  end if;
  return r;
end $$;

-- One row per order line with received money not billed yet
create or replace function analytics.gr6880_lines(p_tenant uuid, p_today date)
returns table (po_id uuid, po_number text, vendor_id uuid, vendor text, description text, stock boolean,
               received numeric, billed numeric, unbilled_qty numeric, value numeric, value_month_end numeric,
               first_received date, days_old int)
language sql stable security definer set search_path to '' as $$
  with me as (select (date_trunc('month', p_today) - interval '1 day')::date d),
  po as (
    select p.id, p.po_number, p.vendor_id, coalesce(nullif(p.exchange_rate, 0), 1) rate
      from accounting.purchase_orders p
     where p.tenant_id = p_tenant and p.status not in ('draft', 'pending', 'rejected', 'cancelled')
       and jsonb_typeof(p.line_items) = 'array'   -- damaged orders or bills (see 4911) would break procure.match_rows: left out
       and not exists (select 1 from accounting.bills b where b.po_id = p.id and b.tenant_id = p_tenant
                        and b.status in ('open', 'partial', 'paid') and jsonb_typeof(b.line_items) is distinct from 'array')
       and exists (select 1 from procure.receipts r where r.po_id = p.id and r.tenant_id = p_tenant and r.received_on <= p_today)
     order by (select max(r.received_on) from procure.receipts r where r.po_id = p.id) desc
     limit 500
  ), rec as (
    -- received per line key up to last month end, and the first date, same key as procure.match_rows
    select rc.po_id, coalesce(rl.item_id::text, 'line:' || lower(btrim(coalesce(rl.description, '')))) k,
           sum(case when rc.received_on <= (select d from me) then rl.quantity - rl.rejected else 0 end) q_me,
           min(rc.received_on) filter (where rl.quantity > rl.rejected) first_on
      from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
     where rc.tenant_id = p_tenant and rc.po_id in (select id from po)
     group by 1, 2
  ), m as (
    select po.*, x.match_key, x.description, x.stock, x.received, x.billed, x.billed_amount, x.po_price
      from po cross join lateral procure.match_rows(p_tenant, po.id, null::uuid, '[]'::jsonb) x
     where x.received > 0
  ), v as (
    select m.*, rec.first_on, coalesce(rec.q_me, 0) q_me,
           case when m.stock then greatest(m.received - m.billed, 0) end uq,
           case when m.stock then greatest(m.received - m.billed, 0) * coalesce(m.po_price, 0)
                else greatest(m.received * coalesce(m.po_price, 0) - m.billed_amount, 0) end * m.rate val,
           case when m.stock then greatest(coalesce(rec.q_me, 0) - m.billed, 0) * coalesce(m.po_price, 0)
                else greatest(coalesce(rec.q_me, 0) * coalesce(m.po_price, 0) - m.billed_amount, 0) end * m.rate val_me
      from m left join rec on rec.po_id = m.id and rec.k = m.match_key
  )
  select v.id, v.po_number, v.vendor_id, ve.name, v.description, v.stock, v.received,
         case when v.stock then v.billed end, v.uq, round(v.val, 2), round(v.val_me, 2),
         v.first_on, (p_today - v.first_on)::int
    from v left join accounting.vendors ve on ve.id = v.vendor_id
   where round(v.val, 2) > 0
$$;

-- The whole answer for one company. No role check: callers are received_not_billed (checks) and the daily job.
create or replace function analytics.gr6880_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_me date := (date_trunc('month', p_today) - interval '1 day')::date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  t record; v_all jsonb; v_sup jsonb; v_lines jsonb; v_ledger numeric; v_sentence text;
begin
  -- read the lines once, then add them up several ways
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_all from analytics.gr6880_lines(p_tenant, p_today) x;

  select coalesce(sum(value), 0) total,
         coalesce(sum(value) filter (where not stock), 0) missing,
         coalesce(sum(value) filter (where stock), 0) accrued,
         coalesce(sum(value_month_end), 0) total_me,
         coalesce(sum(value_month_end) filter (where not stock), 0) missing_me,
         coalesce(sum(value) filter (where days_old <= 30), 0) b30,
         coalesce(sum(value) filter (where days_old between 31 and 60), 0) b60,
         coalesce(sum(value) filter (where days_old > 60), 0) b61,
         count(distinct po_id) orders, count(distinct vendor_id) suppliers, count(*) lines
    into t from jsonb_to_recordset(v_all) as g(po_id uuid, po_number text, vendor_id uuid, vendor text, description text, stock boolean,
      received numeric, billed numeric, unbilled_qty numeric, value numeric, value_month_end numeric, first_received date, days_old int);

  select coalesce(jsonb_agg(s order by s.value desc), '[]'::jsonb) into v_sup from (
    select vendor_id, coalesce(vendor, 'Unknown supplier') vendor, round(sum(value), 2) value,
           round(coalesce(sum(value) filter (where not stock), 0), 2) missing, count(distinct po_id) orders, max(days_old) oldest_days
      from jsonb_to_recordset(v_all) as g(po_id uuid, po_number text, vendor_id uuid, vendor text, description text, stock boolean,
      received numeric, billed numeric, unbilled_qty numeric, value numeric, value_month_end numeric, first_received date, days_old int) group by vendor_id, vendor order by sum(value) desc limit 10) s;

  select coalesce(jsonb_agg(l order by l.value desc), '[]'::jsonb) into v_lines from (
    select po_id, po_number, coalesce(vendor, 'Unknown supplier') vendor, description, stock, received, billed, unbilled_qty,
           value, first_received, days_old
      from jsonb_to_recordset(v_all) as g(po_id uuid, po_number text, vendor_id uuid, vendor text, description text, stock boolean,
      received numeric, billed numeric, unbilled_qty numeric, value numeric, value_month_end numeric, first_received date, days_old int) order by value desc limit 25) l;

  -- what account 2150 says today, to compare with the stock part
  select coalesce(sum(jl.credit - jl.debit), 0) into v_ledger
    from accounting.journal_lines jl join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and a.tenant_id = p_tenant and a.code = '2150';

  v_sentence := case
    when t.total = 0 then 'Everything received from suppliers has been billed.'
    when t.missing > 0 then format('%s received from suppliers has no bill yet. %s of it (services and non-stock lines) is not in the books at all: accrue it at month end.',
        to_char(t.total, 'FM999,999,999,990'), to_char(t.missing, 'FM999,999,999,990'))
    else format('%s received from suppliers has no bill yet. All of it is stock already held on account 2150.', to_char(t.total, 'FM999,999,999,990')) end
    || case when t.b61 > 0 then format(' %s has waited more than 60 days: ask the suppliers for the bills.', to_char(t.b61, 'FM999,999,999,990')) else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'month_end', v_me,
    'total', round(t.total, 2), 'missing', round(t.missing, 2), 'accrued', round(t.accrued, 2),
    'at_month_end', jsonb_build_object('total', round(t.total_me, 2), 'missing', round(t.missing_me, 2)),
    'ages', jsonb_build_object('d0_30', round(t.b30, 2), 'd31_60', round(t.b60, 2), 'd61_plus', round(t.b61, 2)),
    'orders', t.orders, 'suppliers_count', t.suppliers, 'lines_count', t.lines,
    'ledger_2150', round(v_ledger, 2),
    'suppliers', v_sup, 'lines', v_lines, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.received_not_billed(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.gr6880_role(p_tenant);
  return analytics.gr6880_build(p_tenant, current_date);
end $$;

-- Daily: from day 25, tell owners and accountants once a month when costs are missing from the books.
create or replace function analytics.gr6880_notify_all(p_today date default current_date)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(p_today, 'YYYY-MM');
begin
  if extract(day from p_today) < 25 then return 0; end if;
  for t in
    select distinct r.tenant_id from procure.receipts r
     where r.received_on >= p_today - 400
  loop
    begin
      g := analytics.gr6880_build(t.tenant_id, p_today);
      if (g->>'missing')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Received, not billed: ' || to_char((g->>'missing')::numeric, 'FM999,999,999,990') || ' missing from the books',
               g->>'sentence', '/dashboard/inventory/receiving#received-not-billed', 'grni:missing:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'accountant')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.gr6880_role(uuid), analytics.gr6880_lines(uuid, date), analytics.gr6880_build(uuid, date),
  analytics.gr6880_notify_all(date) from public, anon, authenticated;
revoke all on function analytics.received_not_billed(uuid) from public, anon;
grant execute on function analytics.received_not_billed(uuid) to authenticated;

select cron.schedule('received-not-billed-daily', '54 12 * * *', 'select analytics.gr6880_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'received-not-billed-daily');
