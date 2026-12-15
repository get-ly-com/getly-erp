-- 7400 Cash Not Banked.
--
-- Every till close stores the cash counted (commerce.shifts.counted_cash) on top of the float it opened with (opening_float).
-- The cash that should leave the drawer and reach the bank is counted_cash - opening_float. This compares that, day by day
-- and till by till (commerce.shifts.register is the location: shifts carry no other place), against cash deposits that
-- reached the bank, and shows what is still not banked.
--
-- Cash takings  closed shifts with a count; day = the day the shift closed; amount = greatest(counted_cash - opening_float, 0).
-- Deposits      bank side first: accounting.bank_lines (any status) and accounting.feed_transactions not already copied to a
--               bank line (bank_line_id is null), money in (amount > 0), whose description/reference/counterparty reads as a
--               cash deposit (cash, deposit, lodg(e)ment, CDM, counter credit, night safe). Customer transfers, card settlements
--               and other money in are lookalikes and are left out.
--               If the company has no bank statement or feed lines at all in the window, the books are used instead: journal
--               entries that credit the shop cash account (commerce.settings.cash_account_id) and debit a different cash/bank
--               account (is_cash) - the "move cash to bank" entry.
-- Matching      first in, first out: each deposit pays off the oldest takings not yet banked that were taken on or before the
--               deposit date. Takings are "not banked" when nothing covered them within 3 days (grace for weekends).
--               A gap only counts when it is larger than the greater of 50 and 2% of the takings, so rounding never shows.
-- Window        last 30 days (7 to 90 allowed). Deposits in the window that cover takings from before it show as "earlier cash".
--
-- Reused, not duplicated:
--   - commerce.shifts / commerce.close_shift (counts and floats). Drawer Variance (6970, build/drawer-variance) reads the same
--     shifts for over/short at the count; this card starts where that one stops: cash that was counted but never reached the bank.
--   - accounting.bank_lines and accounting.feed_transactions, the same two sources and the same "feed line copied to a bank line
--     is counted once" rule as Bank Reconciliation Lag (6830, build/rec-lag). Rec-lag ages unmatched lines; this one reads
--     deposits whatever their match status.
--   - Safe Box (5362) is sign-in security, not cash; nothing to reuse beyond the card pattern.
--   - analytics.ceo_role for access (owners, admins, accountants), accounting.base_currency, crm.notifications dedupe.
-- Rules only, no AI. Read only: no new tables, no record is changed.

-- Does a bank line read as a cash deposit?
create or replace function commerce.cb7400_is_cash_deposit(p_text text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_text, '') ~* '(\mcash\M|\mdeposit|lodg(e)?ment|\mcdm\M|counter credit|night safe|takings banked)'
     and coalesce(p_text, '') !~* '(withdraw|\matm\M(?! dep)|card settle|merchant settle|refund|transfer from|cashback)'
$$;

-- Cash taken per closed shift in a window
create or replace function commerce.cb7400_takings(p_tenant uuid, p_from date, p_to date)
returns table (d date, till text, amount numeric)
language sql stable security definer set search_path to '' as $$
  select (s.closed_at at time zone 'UTC')::date, coalesce(nullif(trim(s.register), ''), 'Main till'),
         greatest(s.counted_cash - coalesce(s.opening_float, 0), 0)
    from commerce.shifts s
   where s.tenant_id = p_tenant and s.closed_at is not null and s.counted_cash is not null
     and (s.closed_at at time zone 'UTC')::date between p_from and p_to
$$;

-- Cash deposits in a window, and where they were read from
create or replace function commerce.cb7400_deposits(p_tenant uuid, p_from date, p_to date)
returns table (d date, amount numeric, source text, label text)
language plpgsql stable security definer set search_path to '' as $$
declare v_cash uuid;
begin
  if exists (select 1 from accounting.bank_lines b where b.tenant_id = p_tenant and b.line_date between p_from and p_to)
     or exists (select 1 from accounting.feed_transactions f where f.tenant_id = p_tenant and f.txn_date between p_from and p_to) then
    return query
      select b.line_date, b.amount, 'statement'::text, b.description
        from accounting.bank_lines b
       where b.tenant_id = p_tenant and b.line_date between p_from and p_to and b.amount > 0
         and commerce.cb7400_is_cash_deposit(b.description)
      union all
      select f.txn_date, f.amount, 'feed'::text, coalesce(f.description, f.reference)
        from accounting.feed_transactions f
       where f.tenant_id = p_tenant and f.txn_date between p_from and p_to and f.amount > 0 and f.bank_line_id is null
         and commerce.cb7400_is_cash_deposit(concat_ws(' ', f.description, f.reference, f.counterparty));
    return;
  end if;

  select st.cash_account_id into v_cash from commerce.settings st where st.tenant_id = p_tenant;
  if v_cash is null then
    select a.id into v_cash from accounting.accounts a where a.tenant_id = p_tenant and a.code = '1000';
  end if;
  if v_cash is null then return; end if;

  return query
    select e.entry_date, sum(jl.credit - jl.debit), 'ledger'::text, max(e.memo)
      from accounting.journal_entries e
      join accounting.journal_lines jl on jl.entry_id = e.id and jl.tenant_id = p_tenant
     where e.tenant_id = p_tenant and e.entry_date between p_from and p_to and jl.account_id = v_cash
       and jl.credit > 0
       and exists (select 1 from accounting.journal_lines j2 join accounting.accounts a2 on a2.id = j2.account_id
                    where j2.entry_id = e.id and j2.debit > 0 and a2.is_cash and a2.id <> v_cash)
     group by e.id, e.entry_date;
end $$;

-- The whole answer for one company. No role check: callers are cash_not_banked (checks) and the daily job.
create or replace function commerce.cb7400_build(p_tenant uuid, p_today date default current_date, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 90);
  v_from date := p_today - v_days + 1;
  v_grace int := 3;
  t record; dep record;
  v_tk_d date[] := '{}'; v_tk_till text[] := '{}'; v_tk_amt numeric[] := '{}'; v_tk_left numeric[] := '{}';
  v_head int := 1; v_n int; v_take numeric; v_left numeric; v_earlier numeric := 0;
  v_rows jsonb := '[]'; v_taken numeric; v_banked numeric; v_open numeric; v_late numeric; v_tol numeric;
  v_source text; v_cur text; v_days_j jsonb; v_tills jsonb; v_oldest date; v_sentence text;
begin
  for t in select * from commerce.cb7400_takings(p_tenant, v_from, p_today) x where x.amount > 0 order by x.d, x.till loop
    v_tk_d := v_tk_d || t.d; v_tk_till := v_tk_till || t.till; v_tk_amt := v_tk_amt || t.amount; v_tk_left := v_tk_left || t.amount;
  end loop;
  v_n := coalesce(array_length(v_tk_d, 1), 0);

  -- first in, first out: each deposit pays the oldest open takings taken on or before its date
  for dep in select * from commerce.cb7400_deposits(p_tenant, v_from, p_today) x order by x.d loop
    v_source := coalesce(v_source, dep.source);
    v_left := dep.amount;
    while v_left > 0 and v_head <= v_n and v_tk_d[v_head] <= dep.d loop
      v_take := least(v_left, v_tk_left[v_head]);
      v_tk_left[v_head] := v_tk_left[v_head] - v_take;
      v_left := v_left - v_take;
      if v_tk_left[v_head] <= 0 then v_head := v_head + 1; end if;
    end loop;
    v_earlier := v_earlier + v_left; -- nothing open on or before this date: it banked older cash
  end loop;

  for i in 1 .. v_n loop
    v_rows := v_rows || jsonb_build_object('d', v_tk_d[i], 'till', v_tk_till[i], 'taken', v_tk_amt[i], 'open', v_tk_left[i],
                                           'late', v_tk_d[i] < p_today - v_grace);
  end loop;

  select coalesce(sum((r->>'taken')::numeric), 0), coalesce(sum((r->>'open')::numeric), 0),
         coalesce(sum((r->>'open')::numeric) filter (where (r->>'late')::boolean), 0),
         min((r->>'d')::date) filter (where (r->>'late')::boolean and (r->>'open')::numeric > 0)
    into v_taken, v_open, v_late, v_oldest from jsonb_array_elements(v_rows) r;
  v_banked := v_taken - v_open;
  v_tol := greatest(50, 0.02 * v_taken);

  select coalesce(jsonb_agg(jsonb_build_object('date', x.d, 'taken', round(x.tk, 2), 'not_banked', round(x.op, 2), 'late', x.late)
                            order by x.d desc), '[]')
    into v_days_j
    from (select (r->>'d')::date d, sum((r->>'taken')::numeric) tk, sum((r->>'open')::numeric) op, bool_or((r->>'late')::boolean) late
            from jsonb_array_elements(v_rows) r group by 1) x;

  select coalesce(jsonb_agg(jsonb_build_object('till', x.till, 'taken', round(x.tk, 2), 'not_banked', round(x.op, 2),
                            'late_not_banked', round(x.lt, 2), 'days', x.n) order by x.lt desc, x.tk desc), '[]')
    into v_tills
    from (select r->>'till' till, sum((r->>'taken')::numeric) tk, sum((r->>'open')::numeric) op,
                 coalesce(sum((r->>'open')::numeric) filter (where (r->>'late')::boolean), 0) lt, count(distinct r->>'d') n
            from jsonb_array_elements(v_rows) r group by 1) x;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sentence := case
    when v_taken = 0 then 'No cash takings from closed tills in this period.'
    when v_late > v_tol then format('%s %s of cash taken since %s has not reached the bank after %s days.',
                                     v_cur, to_char(v_late, 'FM999,999,999,990'), to_char(v_oldest, 'FMDD Mon'), v_grace)
    else format('All cash taken up to %s days ago has been banked.', v_grace) end;

  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from, 'to', p_today, 'grace_days', v_grace,
    'source', coalesce(v_source, case when exists (select 1 from accounting.bank_lines b where b.tenant_id = p_tenant and b.line_date >= v_from)
                                        or exists (select 1 from accounting.feed_transactions f where f.tenant_id = p_tenant and f.txn_date >= v_from)
                                      then 'statement' else 'ledger' end),
    'taken', round(v_taken, 2), 'banked', round(v_banked, 2), 'not_banked', round(v_open, 2),
    'late_not_banked', round(v_late, 2), 'gap', v_late > v_tol, 'tolerance', round(v_tol, 2),
    'oldest_late_day', v_oldest, 'earlier_cash_banked', round(v_earlier, 2),
    'by_day', v_days_j, 'by_till', v_tills, 'sentence', v_sentence,
    'rule', 'Cash taken = counted at till close minus the opening float. Cash deposits on the bank statement (or, with no '
         || 'statement, cash moved to a bank account in the books) pay off the oldest takings first. Not banked after 3 days counts.');
end $$;

-- What the card calls
create or replace function commerce.cash_not_banked(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return commerce.cb7400_build(p_tenant, current_date, p_days);
end $$;

-- Daily: tell the owners once a week when cash older than 3 days is still not banked.
create or replace function commerce.cb7400_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_week text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct s.tenant_id from commerce.shifts s
     where s.closed_at >= current_date - 30 and s.counted_cash is not null
       and exists (select 1 from public.tenant_members m where m.tenant_id = s.tenant_id and m.role = 'owner')
  loop
    begin
      g := commerce.cb7400_build(t.tenant_id, current_date, 30);
      if (g->>'gap')::boolean then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s %s of cash not banked', g->>'currency', to_char((g->>'late_not_banked')::numeric, 'FM999,999,999,990')),
               g->>'sentence', '/dashboard/shop/shifts#cash-not-banked', 'cashbank:gap:' || v_week, 'insights'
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

revoke all on function commerce.cb7400_is_cash_deposit(text), commerce.cb7400_takings(uuid, date, date),
  commerce.cb7400_deposits(uuid, date, date), commerce.cb7400_build(uuid, date, int), commerce.cb7400_notify_all()
  from public, anon, authenticated;
revoke all on function commerce.cash_not_banked(uuid, int) from public, anon;
grant execute on function commerce.cash_not_banked(uuid, int) to authenticated;

select cron.schedule('cash-not-banked-daily', '30 15 * * *', 'select commerce.cb7400_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'cash-not-banked-daily');
