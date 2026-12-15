-- 5780 Tax set-aside jar.
--
-- "How much of the money in the bank is really the tax man's, and how much should I keep back each day so payment day
-- is not a shock?" Nothing here is new data; it joins pieces that already exist:
--   VAT / sales tax owed   accounting.vat_return (generic layout, boxes 5 output, 8 input, 9 net), the same figures the VAT
--                          return and the VAT proof (5340) use, counted from the day after the last FILED return
--                          (einvoice.tax_returns). If nothing was ever filed, from the first VAT entry in the last 12 months.
--   Income / corporate tax accounting.profit_before_tax (ledger, income tax account 8000 left out) from the start of the
--                          fiscal year (home country pack) x the company's own corporate rate (accounting.tax_settings,
--                          filled from the country pack by the installer 3050), less unused tax losses and less income tax
--                          already paid this year (accounting.tax_payments). No rate set = no estimate, and the card says so.
--   Next due date          the earliest open tax deadline in the Never-Fined Shield (5310, grc.key_dates kind 'tax').
--   Cash                   balance of the accounts marked as cash, up to today.
-- Put aside per day = the tax that built up per day over the last 30 days (net VAT plus income tax on profit).
-- Catch-up per day   = cash shortfall against what is owed now, spread over the days left to the due date.
-- Fines are not estimated (no verified penalty data). Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.tj_fiscal_start(p_tenant uuid, p_today date)
returns date language plpgsql stable security definer set search_path to '' as $$
declare v_md text; v_start date;
begin
  select coalesce(p.fiscal_year_start, '01-01') into v_md
    from core.tenant_countries tc join core.country_packs p on p.code = tc.country
   where tc.tenant_id = p_tenant order by coalesce(tc.is_home, false) desc, tc.country limit 1;
  begin
    v_md := coalesce(v_md, '01-01');
    v_start := make_date(extract(year from p_today)::int, substr(v_md, 1, 2)::int, substr(v_md, 4, 2)::int);
  exception when others then
    v_start := make_date(extract(year from p_today)::int, 1, 1);
  end;
  if v_start > p_today then v_start := (v_start - interval '1 year')::date; end if;
  return v_start;
end $$;

-- Net VAT (output less input, box 9) and its two halves for a date range. Null when the return cannot be built.
create or replace function analytics.tj_vat(p_tenant uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  if p_from > p_to then return jsonb_build_object('output', 0, 'input', 0, 'net', 0); end if;
  r := accounting.vat_return(p_tenant, p_from, p_to, 'generic', 0, 0);
  return jsonb_build_object(
    'output', coalesce((select (x->>'vat')::numeric from jsonb_array_elements(r->'boxes') x where x->>'box' = '5'), 0),
    'input',  coalesce((select (x->>'vat')::numeric from jsonb_array_elements(r->'boxes') x where x->>'box' = '8'), 0),
    'net',    coalesce((select (x->>'vat')::numeric from jsonb_array_elements(r->'boxes') x where x->>'box' = '9'), 0));
exception when others then
  return null;
end $$;

-- The whole answer for one company. No role check: callers are tax_jar (checks) and the daily job.
create or replace function analytics.tj_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_name text; v_last_to date; v_from date; v_first date; v_vat jsonb; v_vat30 jsonb;
  v_out numeric := 0; v_in numeric := 0; v_net numeric := 0; v_vat_owed numeric := 0; v_vat_active boolean;
  v_rate numeric; v_fy date; v_profit numeric := 0; v_losses numeric := 0; v_taxable numeric := 0;
  v_est numeric := 0; v_paid numeric := 0; v_it_owed numeric := 0; v_profit30 numeric := 0;
  v_owed numeric; v_cash numeric; v_gap numeric; v_keep numeric;
  v_due record; v_left int; v_catch numeric; v_status text; v_sentence text; v_label text; v_money text;
begin
  select p.tax_name into v_name
    from core.tenant_countries tc join core.country_packs p on p.code = tc.country
   where tc.tenant_id = p_tenant order by coalesce(tc.is_home, false) desc, tc.country limit 1;
  v_label := coalesce(v_name, 'VAT');

  -- VAT since the last filed return
  select max(r.period_to) into v_last_to from einvoice.tax_returns r where r.tenant_id = p_tenant and r.status = 'filed';
  if v_last_to is not null then
    v_from := v_last_to + 1;
  else
    select min(e.entry_date) into v_first
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and a.code = '2100' and e.entry_date >= p_today - 365 and e.entry_date <= p_today;
    v_from := coalesce(v_first, p_today);
  end if;
  v_vat := analytics.tj_vat(p_tenant, v_from, p_today);
  v_vat30 := analytics.tj_vat(p_tenant, p_today - 29, p_today);
  if v_vat is not null then
    v_out := (v_vat->>'output')::numeric; v_in := (v_vat->>'input')::numeric; v_net := (v_vat->>'net')::numeric;
  end if;
  v_vat_owed := greatest(v_net, 0);
  v_vat_active := v_vat is not null and (v_out <> 0 or v_in <> 0);

  -- income tax estimate
  select t.corporate_rate into v_rate from accounting.tax_settings t where t.tenant_id = p_tenant;
  v_fy := analytics.tj_fiscal_start(p_tenant, p_today);
  if v_rate is not null then
    v_profit := accounting.profit_before_tax(p_tenant, v_fy, p_today);
    v_losses := case when v_profit > 0 then accounting.tax_losses_unused(p_tenant, p_today) else 0 end;
    v_taxable := greatest(v_profit - v_losses, 0);
    v_est := round(v_taxable * v_rate / 100, 2);
    select coalesce(sum(x.amount), 0) into v_paid from accounting.tax_payments x
     where x.tenant_id = p_tenant and x.paid_on between v_fy and p_today;
    v_it_owed := greatest(v_est - v_paid, 0);
    v_profit30 := accounting.profit_before_tax(p_tenant, p_today - 29, p_today);
  end if;

  v_owed := v_vat_owed + v_it_owed;
  select coalesce(sum(jl.debit - jl.credit), 0) into v_cash
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and a.is_cash and e.entry_date <= p_today;
  v_gap := greatest(v_owed - v_cash, 0);
  v_keep := round((greatest(coalesce((v_vat30->>'net')::numeric, 0), 0)
                   + case when v_rate is not null then greatest(v_profit30, 0) * v_rate / 100 else 0 end) / 30, 2);

  -- next open tax deadline from the Never-Fined Shield
  select k.title, k.due_on into v_due from grc.key_dates k
   where k.tenant_id = p_tenant and k.kind = 'tax' and k.done_on is null order by k.due_on limit 1;
  v_left := case when v_due.due_on is not null then v_due.due_on - p_today end;
  v_catch := case when v_gap > 0 and v_left is not null then round(v_gap / greatest(v_left, 1), 2) end;

  v_status := case
    when not v_vat_active and v_rate is null then 'none'
    when v_owed <= 0 then 'nothing_owed'
    when v_cash < v_owed then 'short'
    else 'covered' end;

  v_money := to_char(v_owed, 'FM999,999,999,990');
  v_sentence := case v_status
    when 'none' then 'No ' || v_label || ' entries and no corporate tax rate are set up yet, so there is nothing to put aside.'
    when 'nothing_owed' then 'Nothing is owed in tax right now.'
    when 'short' then format('You owe about %s in tax but hold %s in cash. You are %s short.',
        v_money, to_char(v_cash, 'FM999,999,999,990'), to_char(v_gap, 'FM999,999,999,990'))
    else format('You owe about %s in tax and hold %s in cash, so the bill is covered.', v_money, to_char(v_cash, 'FM999,999,999,990')) end
    || case when v_status in ('short', 'covered', 'nothing_owed') and v_keep > 0
         then format(' Keep back about %s of every day''s takings.', to_char(v_keep, 'FM999,999,999,990.00')) else '' end
    || case when v_due.due_on is not null and v_owed > 0 and v_left >= 0
         then format(' Next date: %s on %s (%s day%s).', v_due.title, to_char(v_due.due_on, 'FMDD Mon'), v_left, case when v_left = 1 then '' else 's' end)
         when v_due.due_on is not null and v_owed > 0 then format(' %s was due on %s, %s day%s ago.', v_due.title, to_char(v_due.due_on, 'FMDD Mon'), -v_left, case when v_left = -1 then '' else 's' end)
         else '' end
    || case when v_catch is not null and v_left > 0 then format(' To be ready by then, add %s a day on top.', to_char(v_catch, 'FM999,999,999,990.00')) else '' end
    || case when v_rate is null and v_vat_active then ' Set the corporate tax rate to include income tax.' else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'tax_name', v_label, 'status', v_status, 'sentence', v_sentence,
    'vat', jsonb_build_object('from', v_from, 'last_filed_to', v_last_to, 'never_filed', v_last_to is null,
        'output', v_out, 'input', v_in, 'net', v_net, 'owed', v_vat_owed, 'active', v_vat_active, 'available', v_vat is not null),
    'income_tax', jsonb_build_object('rate', v_rate, 'fiscal_year_start', v_fy, 'profit', v_profit, 'losses_used', least(v_losses, greatest(v_profit, 0)),
        'taxable', v_taxable, 'estimate', v_est, 'paid', v_paid, 'owed', v_it_owed),
    'total_owed', v_owed, 'cash', v_cash, 'shortfall', v_gap,
    'cash_cover_pct', case when v_owed > 0 then round(least(100, greatest(0, 100 * v_cash / v_owed)), 0) end,
    'per_day_keep', v_keep, 'catch_up_per_day', v_catch,
    'next_due', case when v_due.due_on is not null then jsonb_build_object('title', v_due.title, 'due_on', v_due.due_on, 'days_left', v_left) end);
end $$;

-- What the card calls
create or replace function analytics.tax_jar(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.tj_build(p_tenant, current_date);
end $$;

-- Daily: once per due date, tell the owners when cash is below the tax owed and the date is within 14 days (or already past).
create or replace function analytics.tax_jar_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from grc.key_dates k where k.tenant_id = m.tenant_id and k.kind = 'tax' and k.done_on is null
                    and k.due_on <= current_date + 14)
  loop
    begin
      g := analytics.tj_build(t.tenant_id, current_date);
      if g->>'status' = 'short' and g#>>'{next_due,due_on}' is not null then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Cash is below the tax you owe', g->>'sentence',
               '/dashboard/accounting/tax-deadlines#tax-jar', 'taxjar:short:' || (g#>>'{next_due,due_on}'), 'insights'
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

revoke all on function analytics.tj_fiscal_start(uuid, date), analytics.tj_vat(uuid, date, date),
  analytics.tj_build(uuid, date), analytics.tax_jar_notify_all() from public, anon, authenticated;
revoke all on function analytics.tax_jar(uuid) from public, anon;
grant execute on function analytics.tax_jar(uuid) to authenticated;

select cron.schedule('tax-jar-daily', '45 6 * * *', 'select analytics.tax_jar_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'tax-jar-daily');
