-- 6380 Cash conversion cycle: how many days does a sale tie up cash, and which step is moving?
--   CCC = days in stock (DIO) + days to get paid (DSO) - days to pay suppliers (DPO), for each of the last 12 months.
-- Every figure is read from the posted ledger, the same accounts the daily rollup (3010) and the business simulator (3030) use:
--   stock           1400 Inventory balance at the end of the day
--   receivables     1200 Accounts Receivable balance; credit sales = invoices debited to 1200, less credit notes
--   payables        2000 Accounts Payable balance; purchases on credit = bills credited to 2000, less vendor credits
--   cost of goods   expense accounts coded 5000 or named cost of goods / cost of sales / COGS (the 3030 rule)
-- Flows are the trailing 90 days (the DSO in collections 20261123000001 and the simulator 3030 use the same owed / sales x 90),
-- so one big week does not swing a month:
--   DIO = stock / cost of goods x days     DSO = receivables / credit sales x days     DPO = payables / purchases x days
-- DPO is measured against purchases on credit, not cost of goods, so each step's balance is exactly (days x daily flow) and
-- "cash per day" is honest: one more day of DSO ties up one day of credit sales.
-- The last point is today (to date); earlier points are month ends. A step is blank when the company has less than 30 days of
-- books at that point, or a balance but no flow to measure it against. A step with no balance and no flow counts as 0 days
-- (a services company has no stock). The cycle is blank when any step is blank.
-- "Which step moved" compares the latest point with the month end before it and picks the biggest change in days;
-- cash effect = change in days x that step's daily flow (positive = more cash tied up). Rules only, no AI.
-- Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.ccc_points(p_tenant uuid, p_today date default current_date)
returns table (n int, as_of date, window_days int, ar numeric, ap numeric, stock numeric,
               credit_sales numeric, purchases numeric, cogs numeric)
language sql stable security definer set search_path to '' as $$
  with hist as (
    select min(e.entry_date) d from accounting.journal_entries e where e.tenant_id = p_tenant and e.source_type <> 'closing'
  ), ends as (
    select g n,
           case when g = 0 then p_today
                else (date_trunc('month', p_today) - g * interval '1 month' + interval '1 month' - interval '1 day')::date end e
      from generate_series(0, 11) g
  ), l as (
    select e.entry_date d, jl.debit, jl.credit, e.source_type st,
           case when a.code = '1200' then 'ar' when a.code = '2000' then 'ap' when a.code = '1400' then 'stock'
                when a.type = 'expense' and (a.code = '5000' or a.name ~* '(cost of (goods|sales)|\mcogs\M)') then 'cogs' end k
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing' and e.entry_date <= p_today
       and (a.code in ('1200', '2000', '1400') or a.type = 'expense')
  )
  select x.n,
         x.e,
         case when f.d is null then 0 else greatest(least(90, x.e - f.d + 1), 0) end,
         coalesce(sum(l.debit - l.credit) filter (where l.k = 'ar' and l.d <= x.e), 0),
         coalesce(sum(l.credit - l.debit) filter (where l.k = 'ap' and l.d <= x.e), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.k = 'stock' and l.d <= x.e), 0),
         coalesce(sum(case when l.st = 'invoice' then l.debit when l.st = 'credit_note' then -l.credit else 0 end)
                    filter (where l.k = 'ar' and l.d between x.e - 89 and x.e), 0),
         coalesce(sum(case when l.st = 'bill' then l.credit when l.st = 'vendor_credit' then -l.debit else 0 end)
                    filter (where l.k = 'ap' and l.d between x.e - 89 and x.e), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.k = 'cogs' and l.d between x.e - 89 and x.e), 0)
    from ends x cross join hist f left join l on l.k is not null
   group by x.n, x.e, f.d
$$;

-- Days for one step: balance / flow x window. Blank when it cannot be measured.
create or replace function analytics.ccc_days(p_balance numeric, p_flow numeric, p_window int)
returns numeric language sql immutable set search_path to '' as $$
  select case
    when p_window < 30 then null
    when p_flow > 0 then round(greatest(p_balance, 0) / p_flow * p_window, 1)
    when p_balance <= 0 then 0
    else null end
$$;

-- The whole answer for one company. No role check: callers are cash_conversion_cycle (checks) and the monthly job.
create or replace function analytics.ccc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_pts jsonb; v_now jsonb; v_prev jsonb;
  v_dio numeric; v_dso numeric; v_dpo numeric;
  v_ddio numeric; v_ddso numeric; v_ddpo numeric; v_dccc numeric;
  v_per_cogs numeric; v_per_sales numeric; v_per_purch numeric;
  v_cash_dio numeric; v_cash_dso numeric; v_cash_dpo numeric; v_cash numeric;
  v_mover text; v_move numeric; v_sentence text; v_win int;
  f text := 'FM999G999G990';
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'as_of', t.as_of, 'window_days', t.window_days,
           'dio', analytics.ccc_days(t.stock, t.cogs, t.window_days),
           'dso', analytics.ccc_days(t.ar, t.credit_sales, t.window_days),
           'dpo', analytics.ccc_days(t.ap, t.purchases, t.window_days),
           'ccc', case when analytics.ccc_days(t.stock, t.cogs, t.window_days) is null
                         or analytics.ccc_days(t.ar, t.credit_sales, t.window_days) is null
                         or analytics.ccc_days(t.ap, t.purchases, t.window_days) is null then null
                  else round(analytics.ccc_days(t.stock, t.cogs, t.window_days) + analytics.ccc_days(t.ar, t.credit_sales, t.window_days)
                           - analytics.ccc_days(t.ap, t.purchases, t.window_days), 1) end,
           'stock', round(t.stock, 2), 'receivables', round(t.ar, 2), 'payables', round(t.ap, 2),
           'cogs_per_day', case when t.window_days > 0 then round(t.cogs / t.window_days, 2) end,
           'sales_per_day', case when t.window_days > 0 then round(t.credit_sales / t.window_days, 2) end,
           'purchases_per_day', case when t.window_days > 0 then round(t.purchases / t.window_days, 2) end
         ) order by t.as_of), '[]'::jsonb)
    into v_pts from analytics.ccc_points(p_tenant, p_today) t;

  v_now := v_pts->(jsonb_array_length(v_pts) - 1);
  v_prev := v_pts->(jsonb_array_length(v_pts) - 2);
  v_win := coalesce((v_now->>'window_days')::int, 0);
  v_dio := (v_now->>'dio')::numeric; v_dso := (v_now->>'dso')::numeric; v_dpo := (v_now->>'dpo')::numeric;
  v_per_cogs := coalesce((v_now->>'cogs_per_day')::numeric, 0);
  v_per_sales := coalesce((v_now->>'sales_per_day')::numeric, 0);
  v_per_purch := coalesce((v_now->>'purchases_per_day')::numeric, 0);

  -- change since the last month end
  v_ddio := (v_now->>'dio')::numeric - (v_prev->>'dio')::numeric;
  v_ddso := (v_now->>'dso')::numeric - (v_prev->>'dso')::numeric;
  v_ddpo := (v_now->>'dpo')::numeric - (v_prev->>'dpo')::numeric;
  v_dccc := (v_now->>'ccc')::numeric - (v_prev->>'ccc')::numeric;
  v_cash_dio := round(v_ddio * v_per_cogs, 2);
  v_cash_dso := round(v_ddso * v_per_sales, 2);
  v_cash_dpo := round(-v_ddpo * v_per_purch, 2);
  v_cash := coalesce(v_cash_dio, 0) + coalesce(v_cash_dso, 0) + coalesce(v_cash_dpo, 0);

  if v_dccc is not null then
    select s.k, s.m into v_mover, v_move
      from (values ('dio', v_ddio), ('dso', v_ddso), ('dpo', -v_ddpo)) s(k, m)
     order by abs(s.m) desc nulls last limit 1;
    if v_move is null or abs(v_move) < 0.5 then v_mover := null; end if;
  end if;

  v_sentence := case
    when v_win < 30 then 'Not enough books yet: the cycle needs at least 30 days of entries.'
    when v_now->>'ccc' is null then 'The cycle cannot be worked out yet: ' ||
         case when v_dio is null then 'stock has no cost of goods sold to measure it against' 
              when v_dso is null then 'there are receivables but no credit sales in the last 90 days'
              else 'there are payables but no bills in the last 90 days' end || '.'
    else (case when (v_now->>'ccc')::numeric >= 0
                 then format('Cash is tied up for %s days between paying suppliers and getting paid', trim(to_char((v_now->>'ccc')::numeric, 'FM990.0')))
                 else format('Customers pay you %s days before you pay suppliers (the cycle is negative)', trim(to_char(-(v_now->>'ccc')::numeric, 'FM990.0'))) end)
      || format(': %s days in stock + %s days to get paid - %s days to pay suppliers.',
                trim(to_char(v_dio, 'FM990.0')), trim(to_char(v_dso, 'FM990.0')), trim(to_char(v_dpo, 'FM990.0')))
      || case
           when v_dccc is null then ''
           when v_mover is null then ' No step moved by half a day or more since last month end.'
           else format(' Since the last month end it %s by %s day%s, mostly %s (%s days).',
                  case when v_dccc > 0 then 'lengthened' when v_dccc < 0 then 'shortened' else 'did not change' end,
                  trim(to_char(abs(v_dccc), 'FM990.0')), case when abs(v_dccc) = 1 then '' else 's' end,
                  case v_mover when 'dio' then 'days in stock' when 'dso' then 'days to get paid' else 'days to pay suppliers' end,
                  (case when v_move > 0 then '+' else '-' end) || trim(to_char(abs(v_move), 'FM990.0')))
              || case when abs(v_cash) >= 1 then format(' That %s about %s %s of cash.', case when v_cash > 0 then 'tied up' else 'freed' end,
                    to_char(abs(v_cash), f), v_cur) else '' end
         end
  end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'enough_data', v_win >= 30,
    'now', v_now, 'previous', v_prev, 'points', v_pts,
    'change', jsonb_build_object('ccc', v_dccc, 'dio', v_ddio, 'dso', v_ddso, 'dpo', v_ddpo, 'mover', v_mover,
       'cash_dio', v_cash_dio, 'cash_dso', v_cash_dso, 'cash_dpo', v_cash_dpo, 'cash', case when v_dccc is null then null else round(v_cash, 2) end),
    'per_day', jsonb_build_object('stock', v_per_cogs, 'receivables', v_per_sales, 'payables', v_per_purch,
       'note', 'Cash freed by shortening that step by one day, or tied up if it lengthens by one day'),
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.cash_conversion_cycle(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ccc_build(p_tenant, current_date);
end $$;

-- Monthly (day 1): tell the owners once if the cycle got 10 days or more longer over the month that just ended, AND at least 25% longer
-- than the month end before (a month end with a zero or negative cycle counts as passing), AND the change tied up 1,000 or more in base currency.
create or replace function analytics.ccc_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0;
  v_end date := (date_trunc('month', current_date) - interval '1 day')::date;
  v_key text := to_char((date_trunc('month', current_date) - interval '1 day')::date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 100)
  loop
    begin
      g := analytics.ccc_build(t.tenant_id, v_end);
      if (g#>>'{change,ccc}') is not null and (g#>>'{change,ccc}')::numeric >= 10
         and ((g#>>'{previous,ccc}')::numeric <= 0 or (g#>>'{change,ccc}')::numeric >= 0.25 * (g#>>'{previous,ccc}')::numeric)
         and coalesce((g#>>'{change,cash}')::numeric, 0) >= 1000
         and (select count(*) from jsonb_array_elements(g->'points') p where p->>'ccc' is not null) >= 2 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Cash is tied up ' || trim(to_char((g#>>'{change,ccc}')::numeric, 'FM990.0')) || ' days longer than a month ago',
               g->>'sentence', '/dashboard/analytics/ceo#ccc', 'ccc:late:' || v_key, 'insights'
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

revoke all on function analytics.ccc_points(uuid, date), analytics.ccc_days(numeric, numeric, int),
  analytics.ccc_build(uuid, date), analytics.ccc_notify_all() from public, anon, authenticated;
revoke all on function analytics.cash_conversion_cycle(uuid) from public, anon;
grant execute on function analytics.cash_conversion_cycle(uuid) to authenticated;

select cron.schedule('cash-conversion-cycle-monthly', '16 10 1 * *', 'select analytics.ccc_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'cash-conversion-cycle-monthly');
