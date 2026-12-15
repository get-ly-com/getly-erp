-- 7000 Missed early-pay discounts.
--
-- The early-pay discounts page (accounting.get_early_pay_opportunities) and the payment-run agent (1658) look FORWARD at
-- open bills still inside a discount window. Nobody looks BACK: which supplier discounts were on offer, the bill was paid
-- anyway after the window closed, and how much money that cost. This does, for bills dated in the last 365 days.
--
-- Reused, not rebuilt:
--   discount terms exactly as 1658 reads them: accounting.ap_vendor_terms (discount_pct, discount_days) first, else the
--     supplier's active accounting.payment_terms via accounting.vendor_payment_terms (latest link);
--   accounting.bills (bill_date, due_date, amount, exchange_rate, status) and accounting.payments (bill_id, payment_date,
--     base_amount, voided_at, is_write_off), same filters as supplier 360 (1641);
--   analytics.ceo_role for access (owner, admin, accountant); crm.notifications with dedupe_key for the daily nudge.
--   Supplier payment timing (6660) looks back at paid bills too but counts days early or late against the DUE date and puts
--   in-window payments aside as "discount"; it never prices the discounts that were lost. Cash unlock (5630) and the credit
--   terms advisor (5730) look at open bills and customer terms. Nothing here changes them.
-- No new tables, rules only, no AI. Nothing is written except notifications.
--
-- Rules:
--   in scope   bills not draft or void, bill date in the last 365 days, supplier has a discount (pct > 0 and days > 0).
--   paid on    for paid bills: the last payment that is not voided and not a write-off.
--   taken      paid in full on or before bill date + discount days.
--   missed     paid in full after the window, or still unpaid (open or partial) after the window closed.
--   open       still unpaid and the window is still open (can still be taken: the early-pay discounts page).
--   lost       bill amount x discount %, in company currency (amount x exchange rate).
--   yearly     the discount as a yearly rate: pct / (100 - pct) x 365 / (days from window end to due date), when the due
--              date is after the window. Shown so the owner sees why the discount was worth taking.

-- The bills, one row each, with their discount terms and what happened. No role check: callers do it.
create or replace function analytics.ep7000_bills(p_tenant uuid, p_today date default current_date)
returns table (bill_id uuid, bill_number text, vendor_id uuid, vendor text, bill_date date, due_date date,
               window_end date, disc_pct numeric, base_amt numeric, lost numeric, paid_on date, outcome text, yearly_pct numeric)
language sql stable security definer set search_path to '' as $$
  with b as (
    select x.id, x.bill_number, x.vendor_id, coalesce(v.name, 'Supplier') vendor, x.bill_date, x.due_date, x.status,
           round(x.amount * coalesce(nullif(x.exchange_rate, 0), 1), 2) base_amt,
           coalesce(nullif(t.discount_pct, 0), pt.discount_percent, 0) pct,
           case when coalesce(t.discount_pct, 0) > 0 then t.discount_days else coalesce(pt.discount_days, 0) end dd
      from accounting.bills x
      left join accounting.vendors v on v.id = x.vendor_id and v.tenant_id = p_tenant
      left join accounting.ap_vendor_terms t on t.vendor_id = x.vendor_id and t.tenant_id = p_tenant
      left join lateral (
        select p.discount_percent, p.discount_days from accounting.vendor_payment_terms vt
          join accounting.payment_terms p on p.id = vt.payment_term_id and p.is_active
         where vt.vendor_id = x.vendor_id and vt.tenant_id = p_tenant and vt.is_active
         order by vt.created_at desc limit 1) pt on true
     where x.tenant_id = p_tenant and x.status in ('open', 'partial', 'paid')
       and x.bill_date > p_today - 365 and x.bill_date <= p_today and x.amount > 0
  ), d as (
    select b.*, b.bill_date + b.dd we,
           (select max(p.payment_date) from accounting.payments p
             where p.tenant_id = p_tenant and p.bill_id = b.id and p.voided_at is null and not coalesce(p.is_write_off, false)) last_pay
      from b where b.pct > 0 and b.dd > 0
  )
  select d.id, d.bill_number, d.vendor_id, d.vendor, d.bill_date, d.due_date, d.we, d.pct, d.base_amt,
         round(d.base_amt * d.pct / 100, 2),
         case when d.status = 'paid' then d.last_pay end,
         case when d.status = 'paid' and d.last_pay is not null and d.last_pay <= d.we then 'taken'
              when d.status = 'paid' and d.last_pay is not null then 'missed'
              when d.status = 'paid' then 'unknown'
              when p_today > d.we then 'missed'
              else 'open' end,
         case when d.due_date > d.we then round(d.pct / (100 - d.pct) * 365.0 / (d.due_date - d.we) * 100, 1) end
    from d
$$;

-- The whole answer for one company. No role check.
create or replace function analytics.ep7000_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD'); r jsonb;
begin
  with e as (select * from analytics.ep7000_bills(p_tenant, p_today)),
  s as (
    select e.vendor_id, e.vendor, count(*) filter (where outcome = 'missed') n_missed,
           count(*) filter (where outcome = 'taken') n_taken,
           coalesce(sum(lost) filter (where outcome = 'missed'), 0) lost, max(disc_pct) pct
      from e group by e.vendor_id, e.vendor)
  select jsonb_build_object(
    'currency', v_cur, 'since', p_today - 364,
    'missed_count', (select count(*) from e where outcome = 'missed'),
    'missed_amount', (select coalesce(sum(lost), 0) from e where outcome = 'missed'),
    'missed_90d', (select coalesce(sum(lost), 0) from e where outcome = 'missed' and window_end > p_today - 90),
    'taken_count', (select count(*) from e where outcome = 'taken'),
    'taken_amount', (select coalesce(sum(lost), 0) from e where outcome = 'taken'),
    'open_count', (select count(*) from e where outcome = 'open'),
    'open_amount', (select coalesce(sum(lost), 0) from e where outcome = 'open'),
    'next_window_end', (select min(window_end) from e where outcome = 'open'),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('vendor_id', vendor_id, 'vendor', vendor, 'missed', n_missed,
        'taken', n_taken, 'lost', lost, 'discount_pct', pct) order by lost desc)
        from (select * from s where n_missed > 0 order by lost desc limit 10) s2), '[]'::jsonb),
    'bills', coalesce((select jsonb_agg(jsonb_build_object('bill_id', bill_id, 'bill_number', bill_number, 'vendor', vendor,
        'bill_date', bill_date, 'window_end', window_end, 'paid_on', paid_on, 'discount_pct', disc_pct, 'lost', lost,
        'yearly_pct', yearly_pct, 'days_late', coalesce(paid_on, p_today) - window_end) order by lost desc)
        from (select * from e where outcome = 'missed' order by lost desc limit 20) m), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- What the card calls
create or replace function analytics.missed_early_pay(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ep7000_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month how much was lost in the last 90 days, when it is anything.
create or replace function analytics.ep7000_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'early-pay-missed:' || to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct x.tenant_id from accounting.bills x
     where x.bill_date > current_date - 365 and x.status in ('open', 'partial', 'paid')
       and exists (select 1 from public.tenant_members m where m.tenant_id = x.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.ep7000_build(t.tenant_id, current_date);
      if (g->>'missed_90d')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Supplier discounts missed',
               format('%s %s in early-pay discounts were missed in the last 90 days (%s over the year). %s bills can still get theirs.',
                      g->>'currency', to_char((g->>'missed_90d')::numeric, 'FM999,999,999,990.00'),
                      to_char((g->>'missed_amount')::numeric, 'FM999,999,999,990.00'), g->>'open_count'),
               '/dashboard/accounting/early-pay-discounts#missed', v_key, 'insights'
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

revoke all on function analytics.ep7000_bills(uuid, date), analytics.ep7000_build(uuid, date),
  analytics.ep7000_notify_all() from public, anon, authenticated;
revoke all on function analytics.missed_early_pay(uuid) from public, anon;
grant execute on function analytics.missed_early_pay(uuid) to authenticated;

select cron.schedule('missed-early-pay-daily', '30 13 * * *', 'select analytics.ep7000_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'missed-early-pay-daily');
