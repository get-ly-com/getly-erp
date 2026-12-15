-- 7080 Bank fee watch.
--
-- Bank charges creep up quietly: a new monthly account fee, a wire fee that doubles, an overdraft fee nobody noticed. This
-- shows bank charges by bank account and month (this month and the last 6 full months) and flags a month whose charges jump
-- well above the average of the 3 months before it.
--
-- Where the charges come from (each charge counted once):
--   ledger     posted journal lines on an expense account named like a bank charge (accounting.bf7080_is_fee_account).
--              The bank account is the cash account (accounts.is_cash) credited in the same entry; none = 'Not linked'.
--   statement  accounting.bank_lines money out whose description reads like a bank charge (bf7080_is_fee_text), that are
--              not ignored and not already counted from the ledger (matched to an entry that has a bank charge line).
--   feed       accounting.feed_transactions money out, fee description, still in review and not copied to a bank line or
--              posted (a feed line already copied or posted is counted through the statement line or the ledger).
-- Card, merchant, gateway and marketplace fees are left out: Payment Method Cost (7060) covers those. Loan interest is left
-- out too: it is the price of borrowing, not a bank charge.
--
-- A jump: a month whose charges are more than 1.5 times the average of the 3 months before it AND at least 25 (base
-- currency) more. A new charge: at least 50 in a month after 3 months with none. Rules only, no AI. Read only: no new
-- tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
--
-- Reused: the waiting-line definitions of bank reconciliation lag (6830) for statement and feed lines, and the Banking
-- page (106) for the card. Recurring spend audit (5640) looks at supplier bills and idle cash (6060) at balances; neither
-- reads bank charges.

create or replace function accounting.bf7080_is_fee_account(p_name text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_name ~* '(bank (charges?|fees?|service)|banking (fees?|charges?)|account (fees?|maintenance)|wire (fees?|charges?)|transfer (fees?|charges?)|overdraft fees?)'
     and p_name !~* '(card|merchant|gateway|processing|marketplace|stripe|paypal|interest)', false)
$$;

create or replace function accounting.bf7080_is_fee_text(p_text text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_text ~* '(bank (charges?|fees?)|\mfees?\M|service charge|maintenance|swift|telex|wire charge|transfer charge|overdraft|cheque book|chequebook|commission|charges?\M)'
     and p_text !~* '(card|merchant|gateway|stripe|paypal|square|sumup|marketplace|amazon|interest|loan|refund|reversal|salary|invoice|\minv[- ]?[0-9])', false)
$$;

-- Every bank charge from p_from on: bank account, date, amount (positive = charged), source
create or replace function accounting.bf7080_lines(p_tenant uuid, p_from date)
returns table (account_id uuid, line_date date, amount numeric, source text)
language sql stable security definer set search_path to '' as $$
  select (select c.account_id from accounting.journal_lines c join accounting.accounts ca on ca.id = c.account_id
           where c.entry_id = e.id and c.tenant_id = p_tenant and ca.is_cash and c.credit > 0
           order by c.credit desc limit 1),
         e.entry_date, jl.debit - jl.credit, 'ledger'
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date >= p_from
     and e.source_type <> 'closing' and a.type = 'expense' and accounting.bf7080_is_fee_account(a.name)
     and jl.debit - jl.credit <> 0
  union all
  select b.account_id, b.line_date, -b.amount, 'statement'
    from accounting.bank_lines b
   where b.tenant_id = p_tenant and b.line_date >= p_from and b.amount < 0 and b.status <> 'ignored'
     and accounting.bf7080_is_fee_text(b.description)
     and not exists (select 1 from accounting.journal_lines m
                       join accounting.journal_lines o on o.entry_id = m.entry_id
                       join accounting.accounts oa on oa.id = o.account_id
                      where m.id = b.journal_line_id and oa.type = 'expense' and accounting.bf7080_is_fee_account(oa.name))
  union all
  select f.account_id, f.txn_date, -f.amount, 'feed'
    from accounting.feed_transactions f
   where f.tenant_id = p_tenant and f.txn_date >= p_from and f.amount < 0 and f.status = 'review'
     and f.bank_line_id is null and f.entry_id is null
     and accounting.bf7080_is_fee_text(f.description || ' ' || coalesce(f.counterparty, ''))
$$;

-- One row per bank account and month (from 9 months back): charges, lines, average of the 3 months before, flag
create or replace function accounting.bf7080_months(p_tenant uuid, p_today date)
returns table (account_id uuid, m date, fees numeric, n int, avg3 numeric, kind text)
language sql stable security definer set search_path to '' as $$
  with b as (select date_trunc('month', p_today)::date this_m, (date_trunc('month', p_today) - interval '9 months')::date from_m),
  l as (select x.* from b, accounting.bf7080_lines(p_tenant, b.from_m) x),
  accs as (select distinct l.account_id from l),
  months as (select generate_series(b.from_m, b.this_m, interval '1 month')::date m from b),
  g as (
    select a.account_id, mo.m, coalesce(sum(l.amount), 0) fees, count(l.line_date)::int n
      from accs a cross join months mo
      left join l on l.account_id is not distinct from a.account_id and date_trunc('month', l.line_date)::date = mo.m
     group by a.account_id, mo.m),
  w as (select g.*, avg(g.fees) over (partition by g.account_id order by g.m rows between 3 preceding and 1 preceding) a3,
               count(*) over (partition by g.account_id order by g.m rows between 3 preceding and 1 preceding) k
          from g)
  select w.account_id, w.m, w.fees, w.n, case when w.k = 3 then w.a3 end,
         case when w.k < 3 then null
              when w.a3 > 0 and w.fees > 1.5 * w.a3 and w.fees - w.a3 >= 25 then 'jump'
              when w.a3 = 0 and w.fees >= 50 then 'new' end
    from w, b where w.m >= (b.this_m - interval '6 months')::date
$$;

-- The whole answer for one company. No role check: callers are bf7080_bank_fees (checks) and the daily job.
create or replace function accounting.bf7080_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_this date := date_trunc('month', p_today)::date;
  v_acc jsonb; v_flags jsonb; v_cur text; v_sentence text; v_total numeric; v_last numeric;
begin
  with x as (select * from accounting.bf7080_months(p_tenant, p_today)),
  s as (
    select x.account_id,
           jsonb_agg(jsonb_build_object('month', x.m, 'fees', round(x.fees, 2), 'lines', x.n,
                     'avg_before', round(x.avg3, 2), 'flag', x.kind) order by x.m) months,
           round(coalesce(sum(x.fees) filter (where x.m < v_this), 0), 2) tot,
           round(coalesce(sum(x.fees) filter (where x.m = (v_this - interval '1 month')::date), 0), 2) last_fees,
           round(coalesce(sum(x.fees) filter (where x.m = v_this), 0), 2) this_fees
      from x group by x.account_id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'account_id', s.account_id, 'code', a.code, 'name', coalesce(a.name, 'Not linked to a bank account'),
           'months', s.months, 'six_month_total', s.tot, 'last_month', s.last_fees, 'this_month', s.this_fees)
           order by s.tot desc), '[]'::jsonb),
         coalesce(sum(s.tot), 0), coalesce(sum(s.last_fees), 0)
    into v_acc, v_total, v_last
    from s left join accounting.accounts a on a.id = s.account_id and a.tenant_id = p_tenant
   where s.tot > 0 or s.this_fees > 0;

  select coalesce(jsonb_agg(jsonb_build_object(
           'account_id', x.account_id, 'name', coalesce(a.name, 'Not linked to a bank account'), 'month', x.m,
           'fees', round(x.fees, 2), 'avg_before', round(coalesce(x.avg3, 0), 2), 'kind', x.kind,
           'extra', round(x.fees - coalesce(x.avg3, 0), 2)) order by x.m desc, x.fees - coalesce(x.avg3, 0) desc), '[]'::jsonb)
    into v_flags
    from accounting.bf7080_months(p_tenant, p_today) x
    left join accounting.accounts a on a.id = x.account_id and a.tenant_id = p_tenant
   where x.kind is not null;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sentence := case
    when jsonb_array_length(v_acc) = 0 then 'No bank charges found in the last 6 months.'
    else format('Bank charges were %s %s over the last 6 full months (%s %s last month).', v_cur,
           to_char(v_total, 'FM999,999,999,990'), v_cur, to_char(v_last, 'FM999,999,999,990'))
      || case when jsonb_array_length(v_flags) > 0 then format(' %s jump%s flagged; the latest: %s in %s, %s %s against about %s %s before.',
           jsonb_array_length(v_flags), case when jsonb_array_length(v_flags) = 1 then '' else 's' end,
           v_flags->0->>'name', to_char((v_flags->0->>'month')::date, 'FMMon YYYY'),
           v_cur, to_char((v_flags->0->>'fees')::numeric, 'FM999,999,990'),
           v_cur, to_char((v_flags->0->>'avg_before')::numeric, 'FM999,999,990'))
         else ' No sudden jumps.' end
  end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'accounts', v_acc, 'flags', v_flags,
    'six_month_total', round(v_total, 2), 'last_month_total', round(v_last, 2), 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function accounting.bf7080_bank_fees(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return accounting.bf7080_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once per flagged account and month.
create or replace function accounting.bf7080_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; f jsonb; n int := 0;
begin
  for t in
    select distinct x.tenant_id from (
      select e.tenant_id from accounting.journal_lines jl
        join accounting.journal_entries e on e.id = jl.entry_id
        join accounting.accounts a on a.id = jl.account_id
       where e.entry_date >= current_date - 70 and a.type = 'expense' and accounting.bf7080_is_fee_account(a.name)
      union
      select b.tenant_id from accounting.bank_lines b
       where b.line_date >= current_date - 70 and b.amount < 0 and accounting.bf7080_is_fee_text(b.description)
      union
      select f2.tenant_id from accounting.feed_transactions f2
       where f2.txn_date >= current_date - 70 and f2.amount < 0 and accounting.bf7080_is_fee_text(f2.description)) x
     where exists (select 1 from public.tenant_members o where o.tenant_id = x.tenant_id and o.role = 'owner')
  loop
    begin
      g := accounting.bf7080_build(t.tenant_id, current_date);
      for f in select * from jsonb_array_elements(g->'flags')
                where (value->>'month')::date >= (date_trunc('month', current_date) - interval '1 month')::date
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case f->>'kind' when 'new' then 'New bank charges on ' else 'Bank charges jumped on ' end || (f->>'name'),
               format('%s %s in %s, against about %s %s a month before.', g->>'currency',
                      to_char((f->>'fees')::numeric, 'FM999,999,990'), to_char((f->>'month')::date, 'FMMon YYYY'),
                      g->>'currency', to_char((f->>'avg_before')::numeric, 'FM999,999,990')),
               '/dashboard/accounting/banking#bank-fees',
               'bankfees:' || coalesce(f->>'account_id', 'none') || ':' || to_char((f->>'month')::date, 'YYYY-MM'), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function accounting.bf7080_is_fee_account(text), accounting.bf7080_is_fee_text(text),
  accounting.bf7080_lines(uuid, date), accounting.bf7080_months(uuid, date), accounting.bf7080_build(uuid, date),
  accounting.bf7080_notify_all() from public, anon, authenticated;
revoke all on function accounting.bf7080_bank_fees(uuid) from public, anon;
grant execute on function accounting.bf7080_bank_fees(uuid) to authenticated;

select cron.schedule('bank-fee-watch-daily', '54 13 * * *', 'select accounting.bf7080_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bank-fee-watch-daily');
