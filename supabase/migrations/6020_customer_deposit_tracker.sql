-- 6020 Customer deposit tracker.
--
-- Money customers have paid before we have earned it is money the business owes. It sits in five places, none of which
-- shows the whole picture, so this reads them all (read only, no new tables) and adds them up:
--   receipt   unapplied customer payments and credit on account: accounting.ar_credit_balance (871), the same number
--             the Receive a payment screen shows as "Credit on account". Ledger: the "Customer credit on account" liability.
--   booking   deposit invoices (no-show guard 5351 / scheduler.booking_deposit) that were paid for bookings that are
--             still waiting, or were cancelled. Ledger: none, the deposit invoice is booked as sales when it is raised.
--   stay      hospital stay deposits held: receive - apply - refund (scheduler.hosp_deposits). Ledger: 2350.
--   rental    tenant (lease) deposits held (accounting.rental_deposit_moves). Ledger: 2350.
--   proforma  advances taken on a proforma that has not become an invoice and was not matched to a payment
--             (accounting.proforma_advances). Ledger: none until it is converted.
-- Age is days since the money arrived. A deposit is STALE, and needs to be applied or refunded, when:
--   - unapplied receipts and proforma advances: held longer than p_stale_days (default 60 days)
--   - the thing it was for has ended: booking cancelled, or its time passed and nobody marked it; hospital stay
--     discharged; lease ended; proforma cancelled or expired. These go stale p_closed_days (default 14 days) after that.
--   - a booking, stay or lease that is still going is never stale.
-- The reconciliation compares what the sources that post to the ledger add up to (receipt, stay, rental) with the balance
-- of the deposit liability accounts: the customer credit account of ar_settings, account 2350, and any liability account
-- whose name says customer / tenant / guest deposit or advance. The difference is shown, not hidden. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role).

-- Every deposit held, one row each (base currency)
create or replace function analytics.dt_items(p_tenant uuid, p_stale_days int, p_closed_days int)
returns table (source text, party text, ref text, amount numeric, since date, state text, act_after date, action text,
               open_due numeric, in_ledger boolean)
language sql stable security definer set search_path to '' as $$
  -- unapplied receipts and credit: the balance per customer, aged first in first out (newest money is what is left)
  with bal as (
    select c.id, c.name, accounting.ar_credit_balance(p_tenant, c.id) b
      from accounting.customers c
     where c.tenant_id = p_tenant
       and exists (select 1 from accounting.ar_receipts r where r.tenant_id = p_tenant and r.customer_id = c.id
                    and r.voided_at is null and r.direct_payment_id is null)
  ), pos as (
    select r.customer_id, r.entry_date,
           coalesce(sum(r.amount) over (partition by r.customer_id order by r.entry_date desc, r.created_at desc
                                        rows between unbounded preceding and 1 preceding), 0) before_amt
      from accounting.ar_receipts r
     where r.tenant_id = p_tenant and r.voided_at is null and r.direct_payment_id is null and r.kind in ('receipt', 'credit')
  ), rec as (
    select bal.id, bal.name, round(bal.b, 2) b, (select min(p.entry_date) from pos p where p.customer_id = bal.id and p.before_amt < bal.b) since,
           (select coalesce(sum(i.amount - i.amount_paid - i.amount_credited), 0)
              from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = bal.id and i.status in ('sent', 'partial')
               and i.amount - i.amount_paid - i.amount_credited > 0) open_due
      from bal where bal.b > 0.005
  ), booking as (
    select b.customer_name, b.starts_at, b.status, b.cancelled_at, i.invoice_number,
           round(greatest(i.amount_paid - i.amount_credited, 0) * i.exchange_rate, 2) held,
           coalesce((select max(p.payment_date) from accounting.payments p where p.invoice_id = i.id and p.voided_at is null), i.invoice_date) paid_on
      from scheduler.bookings b join accounting.invoices i on i.id = b.deposit_invoice_id and i.tenant_id = b.tenant_id
     where b.tenant_id = p_tenant and i.status <> 'void' and i.amount_paid - i.amount_credited > 0.005
       and (b.status = 'cancelled' or (b.status = 'booked' and b.attendance is null))
  ), stay as (
    select s.number, s.status, s.discharged_at, pt.name,
           round(sum(case d.kind when 'receive' then d.amount else -d.amount end), 2) held,
           min(d.at) filter (where d.kind = 'receive')::date first_in
      from scheduler.hosp_deposits d
      join scheduler.hosp_stays s on s.id = d.stay_id and s.tenant_id = d.tenant_id
      join scheduler.clinic_patients pt on pt.id = s.patient_id
     where d.tenant_id = p_tenant
     group by s.id, s.number, s.status, s.discharged_at, pt.name
    having sum(case d.kind when 'receive' then d.amount else -d.amount end) > 0.005
  ), lease as (
    select l.id, l.status, l.end_date, ct.name, u.name unit,
           round(sum(case m.kind when 'receive' then m.amount else -m.amount end), 2) held,
           min(m.move_date) filter (where m.kind = 'receive') first_in
      from accounting.rental_deposit_moves m
      join accounting.rental_leases l on l.id = m.lease_id and l.tenant_id = m.tenant_id
      join accounting.rental_units u on u.id = l.unit_id
      left join crm.contacts ct on ct.id = l.contact_id
     where m.tenant_id = p_tenant
     group by l.id, l.status, l.end_date, ct.name, u.name
    having sum(case m.kind when 'receive' then m.amount else -m.amount end) > 0.005
  ), pf as (
    select f.number, f.status, f.valid_until, f.customer_name,
           round(sum(a.amount * coalesce(a.exchange_rate, 1)), 2) held, min(a.received_on) first_in
      from accounting.proforma_advances a join accounting.proformas f on f.id = a.proforma_id and f.tenant_id = a.tenant_id
     where a.tenant_id = p_tenant and a.voided_at is null and a.payment_id is null and f.status <> 'converted'
     group by f.id, f.number, f.status, f.valid_until, f.customer_name
  )
  select 'receipt', rec.name, null::text, rec.b, rec.since, 'unapplied',
         rec.since + p_stale_days,
         case when rec.open_due > 0 then 'Apply to their open invoices (' || to_char(rec.open_due, 'FM999,999,999,990') || ' owed) or refund'
              else 'Refund, or hold for the next invoice' end,
         rec.open_due, true from rec
  union all
  select 'booking', customer_name, invoice_number, held, paid_on,
         case when status = 'cancelled' then 'cancelled' else 'waiting' end,
         case when status = 'cancelled' then coalesce(cancelled_at, starts_at)::date + p_closed_days
              when starts_at < now() then starts_at::date + p_closed_days end,
         case when status = 'cancelled' then 'Booking cancelled: refund the deposit or keep it as a fee'
              else 'Booking date passed and not marked: mark attended or no-show, then apply or keep it' end,
         null::numeric, false from booking
  union all
  select 'stay', name, number, held, first_in, status,
         case when status = 'discharged' then coalesce(discharged_at, now())::date + p_closed_days end,
         'Discharged: apply the deposit to the bill or refund it', null::numeric, true from stay
  union all
  select 'rental', name, unit, held, first_in, status,
         case when status = 'ended' then coalesce(end_date, current_date) + p_closed_days end,
         'Lease ended: refund the deposit or keep it for damage', null::numeric, true from lease
  union all
  select 'proforma', customer_name, number, held, first_in, status,
         case when status in ('cancelled', 'expired') then valid_until + p_closed_days else first_in + p_stale_days end,
         case when status in ('cancelled', 'expired') then 'Proforma ' || status || ': refund the advance'
              else 'Not invoiced yet: convert the proforma to an invoice or refund' end,
         null::numeric, false from pf
$$;

-- Balance of the deposit liability accounts
create or replace function analytics.dt_accounts(p_tenant uuid)
returns table (code text, name text, balance numeric)
language sql stable security definer set search_path to '' as $$
  select a.code, a.name, round(coalesce(sum(jl.credit - jl.debit), 0), 2)
    from accounting.accounts a
    left join accounting.journal_lines jl on jl.account_id = a.id and jl.tenant_id = p_tenant
   where a.tenant_id = p_tenant and a.type = 'liability'
     and (a.id = (select s.credit_account_id from accounting.ar_settings s where s.tenant_id = p_tenant)
          or a.code = '2350'
          or a.name ~* '((customer|tenant|guest|client|booking|patient)s?.{0,3}(deposit|advance|credit on account|prepay))|(deposits?|advances?) (held|received|from (customers|clients|tenants|guests))|unapplied')
   group by a.id, a.code, a.name
   order by a.code
$$;

-- The deposits list as a jsonb array, back to rows (a stable function cannot keep a temp table)
create or replace function analytics.dt_unpack(p_items jsonb)
returns table (source text, party text, ref text, amount numeric, since date, state text, act_after date, action text,
               open_due numeric, in_ledger boolean, age int, stale boolean)
language sql immutable set search_path to '' as $$
  select * from jsonb_to_recordset(p_items) as x(source text, party text, ref text, amount numeric, since date, state text,
    act_after date, action text, open_due numeric, in_ledger boolean, age int, stale boolean)
$$;

-- The whole answer for one company. No role check: callers are deposit_tracker (checks) and the daily job.
create or replace function analytics.dt_build(p_tenant uuid, p_stale_days int default 60, p_closed_days int default 14)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_stale int := least(greatest(coalesce(p_stale_days, 60), 14), 365);
  v_closed int := least(greatest(coalesce(p_closed_days, 14), 3), 90);
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_n int; v_tracked numeric; v_ledger numeric; v_diff numeric; v_status text;
  v_stale_amt numeric; v_stale_n int; v_unapplied numeric; v_applicable numeric;
  v_items jsonb; v_sources jsonb; v_buckets jsonb; v_cust jsonb; v_rows jsonb; v_accts jsonb; v_sentence text; v_recon text;
begin
  select coalesce(jsonb_agg(to_jsonb(q)), '[]'::jsonb) into v_items
    from (select i.*, greatest(current_date - coalesce(i.since, current_date), 0) as age,
                 (i.act_after is not null and i.act_after <= current_date) as stale
            from analytics.dt_items(p_tenant, v_stale, v_closed) i) q;

  select coalesce(sum(amount), 0), count(*) into v_total, v_n from analytics.dt_unpack(v_items);
  select coalesce(sum(amount), 0), count(*) into v_stale_amt, v_stale_n from analytics.dt_unpack(v_items) where stale;
  select coalesce(sum(amount) filter (where source = 'receipt'), 0),
         coalesce(sum(least(amount, open_due)) filter (where source = 'receipt'), 0) into v_unapplied, v_applicable from analytics.dt_unpack(v_items);
  select coalesce(sum(amount) filter (where in_ledger), 0) into v_tracked from analytics.dt_unpack(v_items);

  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'balance', balance)), '[]'::jsonb),
         coalesce(sum(balance), 0) into v_accts, v_ledger from analytics.dt_accounts(p_tenant);
  v_diff := round(v_ledger - v_tracked, 2);
  v_status := case when jsonb_array_length(v_accts) = 0 then (case when v_tracked > 0.5 then 'no_account' else 'none' end)
                   when abs(v_diff) <= 1 then 'matches'
                   when v_diff > 0 then 'ledger_higher' else 'deposits_higher' end;
  v_recon := case v_status
    when 'matches' then 'The deposits above match the deposit liability accounts in the books.'
    when 'ledger_higher' then format('The books hold %s more in deposit accounts than the deposits listed here can explain. Look for a journal posted straight to a deposit account.', to_char(v_diff, 'FM999,999,999,990'))
    when 'deposits_higher' then format('The deposits listed here are %s more than the deposit accounts in the books show. A receipt or deposit may be booked to another account.', to_char(-v_diff, 'FM999,999,999,990'))
    when 'no_account' then 'Deposits are held but the books have no deposit liability account to show them in.'
    else 'No deposits are held and no deposit accounts hold a balance.' end;

  select coalesce(jsonb_agg(jsonb_build_object('source', s.source, 'label', s.label, 'count', s.n, 'amount', s.amt, 'stale', s.stale_amt,
           'in_ledger', s.in_ledger) order by s.amt desc), '[]'::jsonb) into v_sources
    from (select x.source, case x.source when 'receipt' then 'Unapplied payments and credit' when 'booking' then 'Booking deposits'
                 when 'stay' then 'Hospital stay deposits' when 'rental' then 'Rental deposits' else 'Proforma advances' end label,
                 count(*) n, round(sum(x.amount), 2) amt, round(coalesce(sum(x.amount) filter (where x.stale), 0), 2) stale_amt, bool_and(x.in_ledger) in_ledger
            from analytics.dt_unpack(v_items) x group by x.source) s;

  select coalesce(jsonb_agg(jsonb_build_object('label', b.label, 'amount', b.amt, 'count', b.n) order by b.o), '[]'::jsonb) into v_buckets
    from (select o, label, round(coalesce(sum(amount), 0), 2) amt, count(x.*) n
            from (values (1, '0-30 days', 0, 30), (2, '31-60 days', 31, 60), (3, '61-90 days', 61, 90), (4, 'Over 90 days', 91, 100000)) g(o, label, lo, hi)
            left join analytics.dt_unpack(v_items) x on x.age between g.lo and g.hi
           group by o, label) b;

  select coalesce(jsonb_agg(c order by (c->>'amount')::numeric desc), '[]'::jsonb) into v_cust
    from (select jsonb_build_object('name', min(party), 'amount', round(sum(amount), 2), 'items', count(*), 'oldest_days', max(age),
                 'stale', round(coalesce(sum(amount) filter (where stale), 0), 2)) c
            from analytics.dt_unpack(v_items) group by lower(btrim(party)) order by sum(amount) desc limit 10) q;

  select coalesce(jsonb_agg(jsonb_build_object('source', source, 'party', party, 'ref', ref, 'amount', round(amount, 2), 'since', since,
           'age_days', age, 'state', state, 'overdue_days', current_date - act_after, 'action', action) order by amount desc), '[]'::jsonb) into v_rows
    from (select * from analytics.dt_unpack(v_items) where stale order by amount desc limit 25) s;

  v_sentence := case when v_n = 0 then 'No customer deposits or advances are being held.'
    else format('%s is held for customers across %s %s%s.', to_char(v_total, 'FM999,999,999,990'), v_n, case when v_n = 1 then 'deposit' else 'deposits' end,
         case when v_stale_n > 0 then format('; %s of it (%s %s) is older than it should be and needs to be applied or refunded',
              to_char(v_stale_amt, 'FM999,999,999,990'), v_stale_n, case when v_stale_n = 1 then 'deposit' else 'deposits' end) else '' end) end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', current_date, 'stale_days', v_stale, 'closed_days', v_closed,
    'total_held', round(v_total, 2), 'deposits', v_n,
    'unapplied', round(v_unapplied, 2), 'applicable_now', round(v_applicable, 2),
    'stale_amount', round(v_stale_amt, 2), 'stale_count', v_stale_n,
    'sources', v_sources, 'age_buckets', v_buckets, 'customers', v_cust, 'stale', v_rows,
    'reconciliation', jsonb_build_object('status', v_status, 'accounts', v_accts, 'ledger_balance', round(v_ledger, 2),
        'tracked_in_ledger', round(v_tracked, 2), 'difference', v_diff, 'sentence', v_recon),
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.deposit_tracker(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.dt_build(p_tenant);
end $$;

-- Weekly: tell the owners about stale deposits, and when the books and the deposits do not match. Each at most once a week.
create or replace function analytics.deposit_tracker_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; r jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.ar_receipts x where x.tenant_id = m.tenant_id and x.direct_payment_id is null and x.voided_at is null)
         or exists (select 1 from scheduler.bookings b where b.tenant_id = m.tenant_id and b.deposit_invoice_id is not null)
         or exists (select 1 from scheduler.hosp_deposits h where h.tenant_id = m.tenant_id)
         or exists (select 1 from accounting.rental_deposit_moves d where d.tenant_id = m.tenant_id)
         or exists (select 1 from accounting.proforma_advances a where a.tenant_id = m.tenant_id and a.voided_at is null and a.payment_id is null))
  loop
    begin
      g := analytics.dt_build(t.tenant_id);
      r := g->'reconciliation';
      if (g->>'stale_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Customer deposits waiting to be applied or refunded', g->>'sentence',
               '/dashboard/accounting/receive-payment#deposits', 'deposits:stale:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
      if r->>'status' in ('ledger_higher', 'deposits_higher', 'no_account') then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Customer deposits do not match the books', r->>'sentence',
               '/dashboard/accounting/receive-payment#deposits', 'deposits:recon:' || v_key, 'insights'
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

revoke all on function analytics.dt_items(uuid, int, int), analytics.dt_unpack(jsonb), analytics.dt_accounts(uuid), analytics.dt_build(uuid, int, int),
  analytics.deposit_tracker_notify_all() from public, anon, authenticated;
revoke all on function analytics.deposit_tracker(uuid) from public, anon;
grant execute on function analytics.deposit_tracker(uuid) to authenticated;

select cron.schedule('deposit-tracker-daily', '34 8 * * *', 'select analytics.deposit_tracker_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'deposit-tracker-daily');
