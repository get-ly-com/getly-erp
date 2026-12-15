-- 7460 Month-End Cut-off.
--
-- Sales invoices and supplier bills booked in a different month from the delivery they are for. At month end that puts
-- revenue or cost in the wrong month: profit is too high in one month and too low in the next.
--
-- WHAT ALREADY EXISTS (reused, not duplicated):
--   revenue.deliveries (delivered_on, invoice_id)   sales deliveries marked delivered, tied to their invoice
--   procure.pick_lists (shipped_on, source invoice) warehouse shipments made from an invoice
--   procure.receipts (received_on, po_id)           goods received against an order; accounting.bills.po_id ties the bill
--   accounting.settings.lock_date                    a month already locked can only be fixed with an entry in an open month
--   Month-end close page (accounting close, self-closing books 5470): the card sits next to the close checklist, for the month
--   picked there.
--   Received Not Billed (6880, build/grni) lists goods received and NOT billed yet; this lists bills that DO exist but sit in
--   the wrong month, so no line appears in both. Deferred revenue (6790) is about invoices for service periods, with no
--   delivery; this only looks at invoices with a recorded delivery, so the two do not list the same invoice for the same reason.
-- WHAT THIS ADDS, per document (rules, no AI):
--   sale_early   invoice dated in a month, every delivery for it in a LATER month       revenue booked too early
--   sale_late    every delivery in an EARLIER month than the invoice date                revenue booked too late
--   bill_early   bill dated in a month, every receipt of its order in a LATER month      cost booked too early
--   bill_late    every receipt of its order in an EARLIER month than the bill date      cost booked too late
-- Documents whose deliveries fall in more than one month, or in the same month, are not listed (no clear cut-off error).
-- Amount = invoice or bill value before tax, in company currency. Draft, void and cancelled documents are left out.
-- For a chosen month end, "revenue too high" = sale_early dated in that month, "revenue too low" = sale_late delivered in that
-- month, the same for costs; the profit effect is (too low - too high) for revenue, the reverse for costs.
-- Read only: no new tables, never changes an invoice, bill or delivery. Owners, admins and accountants (accounting.view).

create or replace function analytics.co7460_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see month-end cut-off' using errcode = '42501';
  end if;
  return r;
end $$;

-- One row per invoice or bill booked in a different month from its delivery, with the document date between p_from and p_to
-- or its delivery date between them.
create or replace function analytics.co7460_lines(p_tenant uuid, p_from date, p_to date)
returns table (kind text, doc_id uuid, doc_number text, party text, doc_date date, event_first date, event_last date,
               amount numeric, days_apart int)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.id, i.invoice_number, coalesce(c.name, i.customer_name) party, coalesce(i.invoice_date, i.created_at::date) dd,
           coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0), 0) * coalesce(nullif(i.exchange_rate, 0), 1) amt
      from accounting.invoices i
      left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
     where i.tenant_id = p_tenant and i.status not in ('draft', 'void', 'cancelled')
  ), sev as (
    select d.invoice_id id, d.delivered_on ev from revenue.deliveries d
     where d.tenant_id = p_tenant and d.status = 'delivered' and d.invoice_id is not null and d.delivered_on is not null
    union all
    select p.source_id, coalesce(p.shipped_on, p.shipped_at::date) from procure.pick_lists p
     where p.tenant_id = p_tenant and p.source_type = 'invoice' and p.status = 'shipped'
       and coalesce(p.shipped_on, p.shipped_at::date) is not null
  ), s as (
    select inv.*, min(sev.ev) f, max(sev.ev) l
      from inv join sev on sev.id = inv.id
     group by inv.id, inv.invoice_number, inv.party, inv.dd, inv.amt
  ), bil as (
    select b.id, coalesce(b.bill_number, b.vendor_ref) num, v.name party, b.bill_date dd, min(r.received_on) f, max(r.received_on) l,
           coalesce(b.subtotal, b.amount - coalesce(b.tax_amount, 0), 0) * coalesce(nullif(b.exchange_rate, 0), 1) amt
      from accounting.bills b
      join procure.receipts r on r.po_id = b.po_id and r.tenant_id = p_tenant
      left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
     where b.tenant_id = p_tenant and b.po_id is not null and b.bill_date is not null
       and b.status not in ('draft', 'void', 'cancelled')
     group by b.id, b.bill_number, b.vendor_ref, v.name, b.bill_date, b.subtotal, b.amount, b.tax_amount, b.exchange_rate
  ), x as (
    select case when date_trunc('month', s.f) > date_trunc('month', s.dd) then 'sale_early'
                when date_trunc('month', s.l) < date_trunc('month', s.dd) then 'sale_late' end k,
           s.id, s.invoice_number n, s.party, s.dd, s.f, s.l, s.amt
      from s
    union all
    select case when date_trunc('month', bil.f) > date_trunc('month', bil.dd) then 'bill_early'
                when date_trunc('month', bil.l) < date_trunc('month', bil.dd) then 'bill_late' end,
           bil.id, bil.num, bil.party, bil.dd, bil.f, bil.l, bil.amt
      from bil
  )
  select x.k, x.id, x.n, coalesce(x.party, 'Unknown'), x.dd, x.f, x.l, round(x.amt, 2),
         case when x.k like '%early' then x.f - x.dd else x.dd - x.l end
    from x
   where x.k is not null and round(x.amt, 2) > 0
     and (x.dd between p_from and p_to or x.f between p_from and p_to or x.l between p_from and p_to)
$$;

-- The whole answer for one company and one month end. No role check: callers are month_end_cutoff (checks) and the daily job.
create or replace function analytics.co7460_build(p_tenant uuid, p_month date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := date_trunc('month', p_month)::date;
  v_end date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_lock date; v_all jsonb; t record; v_lines jsonb; v_effect numeric; v_sentence text;
begin
  select lock_date into v_lock from accounting.settings where tenant_id = p_tenant;

  -- the month's errors: booked in this month but belongs later (early), or belongs in this month but booked later (late)
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) into v_all
    from analytics.co7460_lines(p_tenant, v_from, v_end + 62) l
   where (l.kind like '%early' and l.doc_date between v_from and v_end)
      or (l.kind like '%late' and l.event_last between v_from and v_end);

  select coalesce(sum(amount) filter (where kind = 'sale_early'), 0) rev_high,
         coalesce(sum(amount) filter (where kind = 'sale_late'), 0) rev_low,
         coalesce(sum(amount) filter (where kind = 'bill_early'), 0) cost_high,
         coalesce(sum(amount) filter (where kind = 'bill_late'), 0) cost_low,
         count(*) filter (where kind like 'sale%') sales, count(*) filter (where kind like 'bill%') bills, count(*) n
    into t from jsonb_to_recordset(v_all) as g(kind text, amount numeric);

  -- what this month's profit should change by if every document sat in the right month
  v_effect := (t.rev_low - t.rev_high) - (t.cost_low - t.cost_high);

  select coalesce(jsonb_agg(l order by l.amount desc), '[]'::jsonb) into v_lines from (
    select * from jsonb_to_recordset(v_all) as g(kind text, doc_id uuid, doc_number text, party text, doc_date date,
      event_first date, event_last date, amount numeric, days_apart int) order by amount desc limit 30) l;

  v_sentence := case when t.n = 0 then format('No invoices or bills are booked in the wrong month for %s.', to_char(v_end, 'FMMon YYYY'))
    else format('%s %s booked in the wrong month for %s: profit should be %s by %s.', t.n,
           case when t.n = 1 then 'document is' else 'documents are' end, to_char(v_end, 'FMMon YYYY'),
           case when v_effect >= 0 then 'higher' else 'lower' end, to_char(abs(v_effect), 'FM999,999,999,990'))
      || case when v_lock >= v_end then ' This month is locked, so fix it with an entry in an open month.' else '' end end;

  return jsonb_build_object(
    'currency', v_cur, 'month_end', v_end, 'locked', coalesce(v_lock >= v_end, false), 'lock_date', v_lock,
    'revenue_too_high', round(t.rev_high, 2), 'revenue_too_low', round(t.rev_low, 2),
    'cost_too_high', round(t.cost_high, 2), 'cost_too_low', round(t.cost_low, 2),
    'profit_effect', round(v_effect, 2), 'sales', t.sales, 'bills', t.bills, 'count', t.n,
    'lines', v_lines, 'sentence', v_sentence);
end $$;

-- What the card calls. p_month: any day in the month; default last month.
create or replace function analytics.month_end_cutoff(p_tenant uuid, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.co7460_role(p_tenant);
  return analytics.co7460_build(p_tenant, coalesce(p_month, (date_trunc('month', current_date) - interval '1 day')::date));
end $$;

-- Daily: in the first 10 days of a month, tell owners and accountants once about last month's cut-off errors.
create or replace function analytics.co7460_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_me date := (date_trunc('month', current_date) - interval '1 day')::date;
begin
  if extract(day from current_date) > 10 then return 0; end if;
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from revenue.deliveries d where d.tenant_id = m.tenant_id and d.delivered_on >= current_date - 70)
         or exists (select 1 from procure.pick_lists p where p.tenant_id = m.tenant_id and p.source_type = 'invoice' and p.shipped_on >= current_date - 70)
         or exists (select 1 from procure.receipts r where r.tenant_id = m.tenant_id and r.received_on >= current_date - 70))
  loop
    begin
      g := analytics.co7460_build(t.tenant_id, v_me);
      if (g->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Invoices or bills in the wrong month', g->>'sentence',
               '/dashboard/accounting/close#cutoff', 'cutoff7460:' || to_char(v_me, 'YYYY-MM'), 'insights'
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

revoke all on function analytics.co7460_role(uuid), analytics.co7460_lines(uuid, date, date), analytics.co7460_build(uuid, date),
  analytics.co7460_notify_all() from public, anon, authenticated;
revoke all on function analytics.month_end_cutoff(uuid, date) from public, anon;
grant execute on function analytics.month_end_cutoff(uuid, date) to authenticated;

select cron.schedule('month-end-cutoff-daily', '48 15 * * *', 'select analytics.co7460_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'month-end-cutoff-daily');
