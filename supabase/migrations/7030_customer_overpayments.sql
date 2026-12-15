-- 7030 Customer overpayments.
--
-- Customer credit balances the business owes BACK: credit on account that is larger than everything the customer still
-- owes, so there is no invoice to use it on. Left alone it turns into a complaint ("you still have my money"), and in many
-- countries an unclaimed balance must be refunded or reported. Shown by age, before that happens.
--
-- Reused, nothing duplicated (receive payment, 871):
--   credit      accounting.ar_credit_balance(tenant, customer): receipts and credit notes on account, minus refunds of
--               credit and everything applied to invoices. The same number the "Credit on account" tab shows.
--   open due    accounting.invoices in status sent / partial: amount - amount_paid - amount_credited, base currency only.
--   owed back   credit - open due, when above zero. Payments can never exceed an invoice (record_payment refuses it), so
--               this is the only place an overpayment can sit.
-- Age: the on-account items (ar_receipts kind receipt or credit, not voided, not a direct invoice payment) are used up
-- oldest first by what was spent (refunds, applied credit) and then by the open invoices, so what is owed back is the
-- newest money. Age = days since the oldest item that still has something left. Buckets 0-30, 31-60, 61-90, 91-180, 181+.
-- A customer is "quiet" when nothing was invoiced to them in the last 90 days: no new invoice is coming to use the credit,
-- so it should be refunded (Credit on account > Refund).
-- Not the same as 6620 unapplied cash (build/unapplied-cash): that lists payments not yet matched to invoices that may be
-- open; this lists only what is left after every open invoice is paid. Not the same as 6020 deposits (build/deposits),
-- which adds all deposit kinds together: this is just the refundable part of receipt credit. Gift cards and store credit
-- (6420) are not customer overpayments and are left out.
-- Rules only, no AI. Read only, no new tables. Owners, admins and accountants (analytics.ceo_role).
-- Daily job at 13:39 UTC tells owners once a week while any customer has been owed money back for more than 60 days.

-- One row per customer whose credit is larger than what they owe
create or replace function analytics.op7030_customers(p_tenant uuid, p_today date)
returns table (customer_id uuid, credit numeric, open_due numeric, owed_back numeric, oldest date, last_invoice date)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c),
  cand as (
    select distinct r.customer_id from accounting.ar_receipts r
     where r.tenant_id = p_tenant and r.kind in ('receipt', 'credit') and r.voided_at is null and r.direct_payment_id is null
  ), bal as (
    select c.customer_id, accounting.ar_credit_balance(p_tenant, c.customer_id) credit,
           coalesce((select sum(i.amount - i.amount_paid - i.amount_credited) from accounting.invoices i, cur
                      where i.tenant_id = p_tenant and i.customer_id = c.customer_id and i.status in ('sent', 'partial')
                        and coalesce(i.currency, cur.c) = cur.c), 0) open_due,
           (select max(i.invoice_date) from accounting.invoices i
             where i.tenant_id = p_tenant and i.customer_id = c.customer_id and i.status <> 'void') last_invoice
      from cand c
  ), owed as (
    select b.*, b.credit - greatest(b.open_due, 0) ob from bal b where b.credit - greatest(b.open_due, 0) > 0.005
  ), items as (
    -- running total of on-account items, oldest first
    select r.customer_id, r.entry_date,
           sum(r.amount) over (partition by r.customer_id order by r.entry_date, r.created_at, r.id) cum
      from accounting.ar_receipts r join owed o on o.customer_id = r.customer_id
     where r.tenant_id = p_tenant and r.kind in ('receipt', 'credit') and r.voided_at is null and r.direct_payment_id is null
  ), tot as (select customer_id, max(cum) total from items group by customer_id)
  select o.customer_id, round(o.credit, 2), round(greatest(o.open_due, 0), 2), round(o.ob, 2),
         -- the oldest item whose running total goes past what was used up (total - owed back)
         (select min(i.entry_date) from items i where i.customer_id = o.customer_id and i.cum > t.total - o.ob + 0.005),
         o.last_invoice
    from owed o join tot t on t.customer_id = o.customer_id
$$;

create or replace function analytics.op7030_bucket(p_days int)
returns text language sql immutable set search_path to '' as $$
  select case when p_days <= 30 then '0-30' when p_days <= 60 then '31-60' when p_days <= 90 then '61-90'
              when p_days <= 180 then '91-180' else '181+' end
$$;

-- The whole answer for one company. No role check: callers are customer_overpayments (checks) and the daily job.
create or replace function analytics.op7030_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_n int; v_oldest int; v_over60 numeric; v_quiet int; v_quiet_amt numeric;
  v_buckets jsonb; v_list jsonb; v_sentence text;
begin
  with r as (
    select x.customer_id, c.name, x.credit, x.open_due, x.owed_back,
           greatest(p_today - coalesce(x.oldest, p_today), 0) age, x.last_invoice,
           (x.last_invoice is null or x.last_invoice < p_today - 90) quiet
      from analytics.op7030_customers(p_tenant, p_today) x join accounting.customers c on c.id = x.customer_id
  ), rb as (select r.*, analytics.op7030_bucket(r.age) bucket from r)
  select coalesce(sum(owed_back), 0), count(*), max(age), coalesce(sum(owed_back) filter (where age > 60), 0),
         count(*) filter (where quiet), coalesce(sum(owed_back) filter (where quiet), 0),
         (select jsonb_agg(jsonb_build_object('label', b.label, 'amount', round(coalesce(t.amt, 0), 2), 'count', coalesce(t.n, 0)) order by b.ord)
            from (values (1, '0-30'), (2, '31-60'), (3, '61-90'), (4, '91-180'), (5, '181+')) b(ord, label)
            left join (select bucket, sum(owed_back) amt, count(*) n from rb group by bucket) t on t.bucket = b.label),
         (select coalesce(jsonb_agg(jsonb_build_object('id', y.customer_id, 'name', y.name, 'owed_back', y.owed_back, 'credit', y.credit,
                   'open_due', y.open_due, 'days', y.age, 'bucket', y.bucket, 'last_invoice', y.last_invoice, 'quiet', y.quiet)
                   order by y.age desc, y.owed_back desc), '[]'::jsonb)
            from (select * from rb order by age desc, owed_back desc limit 10) y)
    into v_total, v_n, v_oldest, v_over60, v_quiet, v_quiet_amt, v_buckets, v_list
    from rb;

  v_sentence := case when v_n = 0 then 'No customer has paid more than they owe.'
    else format('You owe %s %s back to %s customer%s who paid more than they owe; the oldest has waited %s days.%s%s',
           v_cur, to_char(v_total, 'FM999,999,999,990.00'), v_n, case when v_n = 1 then '' else 's' end, v_oldest,
           case when v_over60 > 0 then format(' %s %s has waited more than 60 days.', v_cur, to_char(v_over60, 'FM999,999,999,990.00')) else '' end,
           case when v_quiet > 0 then format(' %s %s nothing invoiced in 90 days, so refund %s.', v_quiet,
                  case when v_quiet = 1 then 'customer has' else 'customers have' end, case when v_quiet = 1 then 'it' else 'them' end) else '' end) end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'total', round(v_total, 2), 'count', v_n,
    'oldest_days', v_oldest, 'over_60', round(v_over60, 2), 'quiet_count', v_quiet, 'quiet_total', round(v_quiet_amt, 2),
    'buckets', coalesce(v_buckets, '[]'::jsonb), 'customers', v_list, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.customer_overpayments(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.op7030_build(p_tenant, current_date);
end $$;

-- Daily: once a week, tell the owners while any customer has been owed money back for more than 60 days
create or replace function analytics.op7030_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.ar_receipts r where r.tenant_id = m.tenant_id and r.kind in ('receipt', 'credit')
                      and r.direct_payment_id is null and r.voided_at is null and r.entry_date < current_date - 60)
  loop
    begin
      g := analytics.op7030_build(t.tenant_id, current_date);
      if (g->>'over_60')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Customers you owe money back', g->>'sentence',
               '/dashboard/accounting/receive-payment?tab=credit', 'overpayments:' || v_key, 'insights'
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

revoke all on function analytics.op7030_customers(uuid, date), analytics.op7030_bucket(int),
  analytics.op7030_build(uuid, date), analytics.op7030_notify_all() from public, anon, authenticated;
revoke all on function analytics.customer_overpayments(uuid) from public, anon;
grant execute on function analytics.customer_overpayments(uuid) to authenticated;

select cron.schedule('customer-overpayments-daily', '39 13 * * *', 'select analytics.op7030_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'customer-overpayments-daily');
