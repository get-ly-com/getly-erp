-- 6430 PO-to-bill price match: money overpaid to suppliers against the purchase order.
-- WHAT ALREADY EXISTS (1645 procure.bill_match, 098 accounting.ap_match_result, procure.match_rows / procure.cfg):
--   a three-way match of ONE bill at a time: bill lines vs order vs goods received, with the company's own tolerances,
--   for bills that are still unpaid (draft/open/partial with a balance). It says "matched / price variance / quantity
--   variance / not received", per line, and it never says how much money is involved, never looks at bills that are
--   already paid, and never adds up by supplier.
-- WHAT THIS ADDS (reusing procure.match_rows and the same tolerances, no new matching rules):
--   analytics.pom_report(tenant, days)   by purchase order and by supplier: money charged above the agreed order price or
--     quantity (price, extra quantity), how much of that has already been paid (recover) and how much is still to pay (stop),
--     paid and unpaid bills alike, plus money billed ahead of goods received (shown separately, not counted as overpaid)
--   analytics.pom_agree / pom_unagree    "the supplier agreed this" (kept in analytics.pom_agreed; shows again if it grows)
--   daily job po-bill-match-daily        warns owners once per order and amount
-- Tolerances (named in the report): procure.cfg price % and quantity % (Procurement settings), and the minimum amount
--   accounting.ap_settings.match_tolerance_amount. Lines inside tolerance are not counted.
-- Quantity vs received is only checked when the order has at least one goods receipt. Orders whose bills are in a different
--   currency from the order are left out (counted as skipped). Amounts are line amounts before tax.
-- Money: overcharge = price part (bill price - order price) x quantity up to the order, plus extra quantity x bill price.
--   already paid = the part of what was paid that is more than the justified bill total (at least that much; paid bills are
--   not tied to lines). Rules only, read-only on bills and payments: it does not hold or block a payment.

create table if not exists analytics.pom_agreed (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  po_id uuid not null references accounting.purchase_orders(id) on delete cascade,
  overcharge numeric not null,
  note text,
  agreed_by uuid not null,
  agreed_at timestamptz not null default now(),
  primary key (tenant_id, po_id)
);
alter table analytics.pom_agreed enable row level security;
revoke all on analytics.pom_agreed from public, anon, authenticated;

create or replace function analytics.pom_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see supplier overcharges' using errcode = '42501';
  end if;
  return r;
end $$;

-- One row per flagged order line (money already worked out). p_po limits to one order.
create or replace function analytics.pom_lines(p_tenant uuid, p_days int, p_po uuid default null)
returns table (po_id uuid, description text, stock boolean, ordered numeric, received numeric, billed numeric,
               po_price numeric, bill_price numeric, price_money numeric, qty_money numeric, ahead_money numeric)
language sql stable security definer set search_path to '' as $$
  with tol as (select coalesce((select a.match_tolerance_amount from accounting.ap_settings a where a.tenant_id = p_tenant), 0) amt),
  cand as (
    select distinct b.po_id from accounting.bills b
     where b.tenant_id = p_tenant and b.po_id is not null and b.status in ('open', 'partial', 'paid')
       and b.bill_date >= current_date - p_days and (p_po is null or b.po_id = p_po)
  ), po as (
    select p.id from accounting.purchase_orders p join cand c on c.po_id = p.id
     where p.tenant_id = p_tenant and p.status not in ('cancelled', 'rejected')
     limit 300
  ), m as (
    select po.id pid, x.*, exists (select 1 from procure.receipts r where r.po_id = po.id and r.tenant_id = p_tenant) has_rec
      from po cross join lateral procure.match_rows(p_tenant, po.id, null::uuid, '[]'::jsonb) x
  ), j as (
    select m.pid, m.description, m.stock, m.ordered, m.received, m.billed, m.po_price, m.bill_price,
           case when m.price_over then round(case when m.stock then (m.bill_price - m.po_price) * least(m.billed, m.ordered)
                                                  else m.billed_amount - m.po_amount end, 2) else 0 end pm,
           case when m.stock and m.over_ordered then round((m.billed - m.ordered) * coalesce(m.bill_price, m.po_price), 2) else 0 end qm,
           case when m.has_rec and m.stock and m.over_received and not m.over_ordered
                then round((m.billed - m.received) * coalesce(m.bill_price, m.po_price), 2) else 0 end am
      from m
  )
  select j.pid, j.description, j.stock, j.ordered, j.received, j.billed, j.po_price, j.bill_price,
         case when greatest(j.pm, 0) + greatest(j.qm, 0) > (select amt from tol) then greatest(j.pm, 0) else 0 end,
         case when greatest(j.pm, 0) + greatest(j.qm, 0) > (select amt from tol) then greatest(j.qm, 0) else 0 end,
         greatest(j.am, 0)
    from j
   where (greatest(j.pm, 0) + greatest(j.qm, 0) > (select amt from tol)) or j.am > 0
$$;

-- One row per order with something to see. approved = a person already accepted it (an override on a bill, a released
-- hold from the three-way match, or "supplier agreed" here, as long as the overcharge has not grown since).
create or replace function analytics.pom_pos(p_tenant uuid, p_days int, p_po uuid default null)
returns table (po_id uuid, po_number text, vendor_id uuid, vendor text, currency text, order_amount numeric, billed numeric, paid numeric,
               bill_count int, last_bill date, overcharge numeric, overpaid numeric, to_stop numeric, ahead numeric,
               approved text, lines jsonb)
language sql stable security definer set search_path to '' as $$
  with l as (
    select x.po_id pid, sum(x.price_money + x.qty_money) oc, sum(x.ahead_money) ah,
           jsonb_agg(jsonb_build_object('description', x.description, 'ordered', x.ordered, 'received', x.received, 'billed', x.billed,
                                        'po_price', x.po_price, 'bill_price', x.bill_price,
                                        'price_money', x.price_money, 'qty_money', x.qty_money, 'ahead_money', x.ahead_money)
                     order by x.price_money + x.qty_money desc) lines
      from analytics.pom_lines(p_tenant, p_days, p_po) x group by 1
  ), bl as (
    select b.po_id pid, count(*)::int n, sum(b.amount) tot, sum(b.amount_paid) pd, max(b.bill_date) last_bill,
           bool_and(b.currency = p.currency) same_cur
      from accounting.bills b join accounting.purchase_orders p on p.id = b.po_id
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.po_id in (select pid from l)
     group by 1
  ), f as (
    select p.id, p.po_number, p.vendor_id, v.name vendor, p.currency, p.amount order_amount, bl.tot, bl.pd, bl.n, bl.last_bill,
           round(l.oc, 2) oc, round(l.ah, 2) ah, l.lines,
           least(round(l.oc, 2), greatest(0, bl.pd - (bl.tot - round(l.oc, 2)))) op
      from l join bl on bl.pid = l.pid and bl.same_cur
      join accounting.purchase_orders p on p.id = l.pid
      join accounting.vendors v on v.id = p.vendor_id
  )
  select f.id, f.po_number, f.vendor_id, f.vendor, f.currency, f.order_amount, f.tot, f.pd, f.n, f.last_bill,
         f.oc, f.op, f.oc - f.op, f.ah,
         case when f.oc > 0 and exists (select 1 from analytics.pom_agreed g where g.tenant_id = p_tenant and g.po_id = f.id and g.overcharge >= f.oc - 0.005)
                then 'supplier_agreed'
              when f.oc > 0 and exists (select 1 from accounting.bills b2 join accounting.ap_bill_approvals a on a.bill_id = b2.id
                                         where b2.po_id = f.id and b2.tenant_id = p_tenant and a.override_at is not null)
                then 'override'
              when f.oc > 0 and exists (select 1 from accounting.bills b3 join procure.bill_holds h on h.bill_id = b3.id
                                         where b3.po_id = f.id and b3.tenant_id = p_tenant and h.released_at is not null
                                           and h.lines_hash = md5(b3.line_items::text))
                then 'released' end,
         f.lines
    from f
$$;

create or replace function analytics.pom_report(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
        s procure.settings; v_amt numeric;
begin
  perform analytics.pom_role(p_tenant);
  s := procure.cfg(p_tenant);
  select coalesce((select a.match_tolerance_amount from accounting.ap_settings a where a.tenant_id = p_tenant), 0) into v_amt;

  return (
    with p as materialized (select * from analytics.pom_pos(p_tenant, v_days)),
    open_ as (select * from p where approved is null)
    select jsonb_build_object(
      'days', v_days,
      'tolerance', jsonb_build_object('price_pct', s.price_tolerance_pct, 'qty_pct', s.qty_tolerance_pct, 'amount', v_amt),
      'pos', (select coalesce(jsonb_agg(to_jsonb(q)), '[]'::jsonb)
                from (select * from open_ order by (overpaid > 0) desc, overpaid desc, to_stop desc, ahead desc limit 200) q),
      'agreed', (select coalesce(jsonb_agg(to_jsonb(q)), '[]'::jsonb)
                   from (select * from p where approved is not null order by overcharge desc limit 50) q),
      'skipped_currency', (select count(distinct b.po_id)::int
                             from accounting.bills b join accounting.purchase_orders po on po.id = b.po_id
                            where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid')
                              and b.bill_date >= current_date - v_days and b.currency <> po.currency),
      'by_supplier', (select coalesce(jsonb_agg(jsonb_build_object('vendor_id', vendor_id, 'vendor', vendor, 'currency', currency,
                                'orders', n, 'overcharge', oc, 'overpaid', op, 'to_stop', ts, 'ahead', ah) order by op desc, ts desc, ah desc), '[]'::jsonb)
                        from (select vendor_id, vendor, currency, count(*)::int n, sum(overcharge) oc, sum(overpaid) op, sum(to_stop) ts, sum(ahead) ah
                                from open_ group by 1, 2, 3) z),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', currency, 'orders', n, 'overcharge', oc, 'overpaid', op,
                                'to_stop', ts, 'ahead', ah)), '[]'::jsonb)
                   from (select currency, count(*)::int n, sum(overcharge) oc, sum(overpaid) op, sum(to_stop) ts, sum(ahead) ah
                           from open_ group by 1) z)));
end $$;

create or replace function analytics.pom_agree(p_tenant uuid, p_po uuid, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare oc numeric;
begin
  perform analytics.pom_role(p_tenant);
  if not exists (select 1 from accounting.purchase_orders where id = p_po and tenant_id = p_tenant) then
    raise exception 'Not found' using errcode = 'P0002';
  end if;
  select x.overcharge into oc from analytics.pom_pos(p_tenant, 365, p_po) x;
  if oc is null then raise exception 'Nothing to agree on this order' using errcode = '22023'; end if;
  insert into analytics.pom_agreed (tenant_id, po_id, overcharge, note, agreed_by)
  values (p_tenant, p_po, oc, left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict (tenant_id, po_id) do update set overcharge = excluded.overcharge, note = excluded.note,
    agreed_by = excluded.agreed_by, agreed_at = now();
  return analytics.pom_report(p_tenant);
end $$;

create or replace function analytics.pom_unagree(p_tenant uuid, p_po uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.pom_role(p_tenant);
  delete from analytics.pom_agreed where tenant_id = p_tenant and po_id = p_po;
  return analytics.pom_report(p_tenant);
end $$;

-- Daily (returns how many notifications were new): each owner hears once per order and overcharge amount.
create or replace function analytics.pom_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r record; n int := 0; k int;
begin
  for t in select distinct b.tenant_id from accounting.bills b
            where b.po_id is not null and b.bill_date >= current_date - 30 and b.status in ('open', 'partial', 'paid') loop
    begin
      for r in
        select x.po_id, x.po_number, x.vendor, x.currency, x.overcharge, x.overpaid, x.to_stop
          from analytics.pom_pos(t.tenant_id, 30) x where x.approved is null and x.overcharge > 0
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               left('Supplier billed above the order: ' || r.vendor || ' ' || r.po_number, 250),
               case when r.overpaid > 0 then 'Already paid ' || r.overpaid || ' ' || r.currency || ' more than the order allows. Ask the supplier for a credit or refund.'
                                        else 'Still to pay: ' || r.to_stop || ' ' || r.currency || ' above the order. Check before paying, or mark it agreed.' end,
               '/dashboard/accounting/bills#po-match',
               'pom:' || r.po_id || ':' || (r.overcharge * 100)::bigint, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.pom_lines(uuid, int, uuid), analytics.pom_pos(uuid, int, uuid), analytics.pom_warn_all() from public, anon, authenticated;
revoke all on function analytics.pom_role(uuid) from public, anon, authenticated;
revoke all on function analytics.pom_report(uuid, int), analytics.pom_agree(uuid, uuid, text), analytics.pom_unagree(uuid, uuid) from public, anon;
grant execute on function analytics.pom_report(uuid, int), analytics.pom_agree(uuid, uuid, text), analytics.pom_unagree(uuid, uuid) to authenticated;

select cron.schedule('po-bill-match-daily', '36 10 * * *', 'select analytics.pom_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'po-bill-match-daily');
