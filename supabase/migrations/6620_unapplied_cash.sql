-- 6620 Unapplied cash.
--
-- Customer payments that are in the bank but not (fully) matched to any invoice, by age and by customer, with the total
-- waiting. Customers who paid on account and have not been matched sit on "Customer credit on account" (receive payment, 871),
-- so the money is on the books but no invoice shows it as paid and the customer still looks like they owe it.
--
-- Reused, nothing duplicated: accounting.ar_receipts / ar_allocations / payments (871) and the same credit maths as
-- accounting.ar_credit_balance. A receipt on account is an ar_receipts row with no direct_payment_id (a payment that fully
-- paid one invoice is never "unapplied"). What is left of it = amount - allocations tied to that receipt. Credit that was
-- spent later (ar_apply_credit, no receipt link) and refunds of credit are taken off the OLDEST items first, so what still
-- waits is the newest money. Per customer the leftovers add up to ar_credit_balance (receipts plus credit notes on account).
-- Only kind 'receipt' (cash) counts as unapplied cash; credit notes on account are reported on their own line.
-- Also listed, separately: bank feed deposits still in "review" (money in the bank, not matched to a customer yet).
-- Age buckets: 0-7, 8-30, 31-60, 61-90, 91+ days since the payment date. Rules only, no AI. Read only, no new tables.
-- Owners, admins and accountants (analytics.ceo_role). Daily job at 11:36 UTC tells owners once a week while any
-- payment has waited more than 30 days.

-- One row per on-account receipt or credit note that still has something left
create or replace function analytics.uac_items(p_tenant uuid)
returns table (customer_id uuid, receipt_id uuid, kind text, number text, entry_date date, amount numeric, left_amount numeric)
language sql stable security definer set search_path to '' as $$
  with direct as (
    select a.receipt_id rid, coalesce(sum(p.amount), 0) used
      from accounting.ar_allocations a
      join accounting.payments p on p.id = a.payment_id and p.voided_at is null
     where a.tenant_id = p_tenant and a.receipt_id is not null
     group by a.receipt_id
  ), pool as (
    select c.customer_id,
           coalesce((select sum(r.amount) from accounting.ar_receipts r
                      where r.tenant_id = p_tenant and r.customer_id = c.customer_id and r.kind = 'refund' and r.voided_at is null), 0)
         + coalesce((select sum(p.amount) from accounting.ar_allocations a
                       join accounting.payments p on p.id = a.payment_id and p.voided_at is null
                      where a.tenant_id = p_tenant and a.customer_id = c.customer_id and a.receipt_id is null), 0) spent
      from (select distinct r.customer_id from accounting.ar_receipts r where r.tenant_id = p_tenant) c
  ), items as (
    select r.customer_id, r.id rid, r.kind, r.number, r.entry_date, r.amount,
           greatest(r.amount - coalesce(d.used, 0), 0) rem,
           coalesce(sum(greatest(r.amount - coalesce(d.used, 0), 0)) over (
             partition by r.customer_id order by r.entry_date, r.created_at, r.id
             rows between unbounded preceding and 1 preceding), 0) before_rem
      from accounting.ar_receipts r
      left join direct d on d.rid = r.id
     where r.tenant_id = p_tenant and r.kind in ('receipt', 'credit') and r.voided_at is null and r.direct_payment_id is null
  )
  select i.customer_id, i.rid, i.kind, i.number, i.entry_date, i.amount,
         i.rem - least(i.rem, greatest(coalesce(pl.spent, 0) - i.before_rem, 0))
    from items i left join pool pl on pl.customer_id = i.customer_id
   where i.rem - least(i.rem, greatest(coalesce(pl.spent, 0) - i.before_rem, 0)) > 0
$$;

create or replace function analytics.uac_bucket(p_days int)
returns text language sql immutable set search_path to '' as $$
  select case when p_days <= 7 then '0-7' when p_days <= 30 then '8-30' when p_days <= 60 then '31-60'
              when p_days <= 90 then '61-90' else '91+' end
$$;

-- Same rows with age in days and bucket
create or replace function analytics.uac_aged(p_tenant uuid, p_today date)
returns table (customer_id uuid, receipt_id uuid, kind text, number text, entry_date date, amount numeric, left_amount numeric, age int, bucket text)
language sql stable security definer set search_path to '' as $$
  select i.*, greatest(p_today - i.entry_date, 0), analytics.uac_bucket(greatest(p_today - i.entry_date, 0))
    from analytics.uac_items(p_tenant) i
$$;

-- The whole answer for one company. No role check: callers are unapplied_cash (checks) and the daily job.
create or replace function analytics.uac_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_n int; v_oldest int; v_over30 numeric;
  v_credit numeric; v_buckets jsonb; v_customers jsonb; v_ncust int; v_items jsonb;
  v_bank jsonb; v_sentence text;
begin
  select coalesce(sum(left_amount), 0), count(*), max(age), coalesce(sum(left_amount) filter (where age > 30), 0)
    into v_total, v_n, v_oldest, v_over30 from analytics.uac_aged(p_tenant, p_today) where kind = 'receipt';
  select coalesce(sum(left_amount), 0) into v_credit from analytics.uac_aged(p_tenant, p_today) where kind = 'credit';

  select jsonb_agg(jsonb_build_object('label', b.label, 'amount', round(coalesce(t.amt, 0), 2), 'count', coalesce(t.n, 0)) order by b.ord) into v_buckets
    from (values (1, '0-7'), (2, '8-30'), (3, '31-60'), (4, '61-90'), (5, '91+')) b(ord, label)
    left join (select bucket, sum(left_amount) amt, count(*) n from analytics.uac_aged(p_tenant, p_today) where kind = 'receipt' group by bucket) t on t.bucket = b.label;

  select count(distinct customer_id) into v_ncust from analytics.uac_aged(p_tenant, p_today) where kind = 'receipt';
  select coalesce(jsonb_agg(x.j order by x.total desc), '[]'::jsonb) into v_customers
    from (select sum(t.left_amount) total,
                 jsonb_build_object('id', t.customer_id, 'name', c.name, 'total', round(sum(t.left_amount), 2), 'payments', count(*),
                   'oldest_days', max(t.age), 'bucket', analytics.uac_bucket(max(t.age)),
                   'open_invoices', coalesce((select sum(i.amount - i.amount_paid - i.amount_credited) from accounting.invoices i
                      where i.tenant_id = p_tenant and i.customer_id = t.customer_id and i.status in ('sent', 'partial') and i.currency = v_cur), 0)) j
            from analytics.uac_aged(p_tenant, p_today) t join accounting.customers c on c.id = t.customer_id
           where t.kind = 'receipt' group by t.customer_id, c.name order by sum(t.left_amount) desc limit 10) x;

  select coalesce(jsonb_agg(jsonb_build_object('receipt_id', y.receipt_id, 'number', y.number, 'customer', y.cname, 'date', y.entry_date,
           'amount', y.amount, 'left', round(y.left_amount, 2), 'days', y.age) order by y.age desc, y.left_amount desc), '[]'::jsonb) into v_items
    from (select t.*, c.name cname from analytics.uac_aged(p_tenant, p_today) t join accounting.customers c on c.id = t.customer_id
           where t.kind = 'receipt' order by t.age desc, t.left_amount desc limit 8) y;

  -- bank deposits not matched to anything yet (same filter as the receive-payment page: status review, money in)
  select jsonb_build_object('total', round(coalesce(sum(f.amount), 0), 2), 'count', count(*),
           'oldest_days', max(greatest(p_today - f.txn_date, 0)),
           'lines', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'date', z.txn_date, 'amount', z.amount,
                      'description', z.description, 'counterparty', z.counterparty, 'days', greatest(p_today - z.txn_date, 0)) order by z.txn_date)
                   from (select * from accounting.feed_transactions q where q.tenant_id = p_tenant and q.status = 'review' and q.amount > 0
                            and (q.currency is null or q.currency = v_cur) order by q.txn_date limit 5) z), '[]'::jsonb))
    into v_bank
    from accounting.feed_transactions f
   where f.tenant_id = p_tenant and f.status = 'review' and f.amount > 0 and (f.currency is null or f.currency = v_cur);

  v_sentence := case
    when v_n = 0 and coalesce((v_bank->>'count')::int, 0) = 0 then 'Every payment received is matched to an invoice.'
    when v_n = 0 then 'Every recorded payment is matched to an invoice.'
    else format('%s %s of customer payments (%s payment%s from %s customer%s) are not matched to any invoice yet; the oldest has waited %s days.%s',
           v_cur, to_char(v_total, 'FM999,999,999,990'), v_n, case when v_n = 1 then '' else 's' end,
           v_ncust, case when v_ncust = 1 then '' else 's' end, v_oldest,
           case when v_over30 > 0 then format(' %s %s has waited more than 30 days.', v_cur, to_char(v_over30, 'FM999,999,999,990')) else '' end) end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'total', round(v_total, 2), 'count', v_n, 'customers_count', v_ncust,
    'oldest_days', v_oldest, 'over_30', round(v_over30, 2), 'credit_notes', round(v_credit, 2),
    'buckets', coalesce(v_buckets, '[]'::jsonb), 'customers', v_customers, 'items', v_items,
    'bank_waiting', v_bank, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.unapplied_cash(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.uac_build(p_tenant, current_date);
end $$;

-- Daily: once a week, tell the owners while any customer payment has waited more than 30 days
create or replace function analytics.uac_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.ar_receipts r where r.tenant_id = m.tenant_id and r.kind = 'receipt'
                      and r.direct_payment_id is null and r.voided_at is null and r.entry_date < current_date - 30)
  loop
    begin
      g := analytics.uac_build(t.tenant_id, current_date);
      if (g->>'over_30')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Customer payments waiting to be matched', g->>'sentence',
               '/dashboard/accounting/receive-payment?tab=credit', 'unapplied-cash:' || v_key, 'insights'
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

revoke all on function analytics.uac_items(uuid), analytics.uac_bucket(int), analytics.uac_aged(uuid, date), analytics.uac_build(uuid, date),
  analytics.uac_notify_all() from public, anon, authenticated;
revoke all on function analytics.unapplied_cash(uuid) from public, anon;
grant execute on function analytics.unapplied_cash(uuid) to authenticated;

select cron.schedule('unapplied-cash-daily', '36 11 * * *', 'select analytics.uac_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'unapplied-cash-daily');
