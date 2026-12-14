-- 5850 Debt payoff planner.
--
-- For every loan and credit line the company owes: balance, rate, monthly payment, payoff date and the interest still to pay.
-- Then the avalanche plan: put an extra monthly amount (the owner types it; RPC parameter p_extra) on the costliest debt first,
-- and when that debt clears the extra moves on to the next costliest. Shows the interest saved and the months saved.
--
-- Where the debts come from (nothing new is stored):
--   1. treasury.facilities (the Treasury > Debt screen, 8k+ rows locally): drawn balance, rate, rate type, maturity. This is
--      what the company OWES. accounting.loans / loan_schedule (loan book, 1670s) are loans the company GIVES (the contact is the
--      borrower) and hr.staff_loans are advances to staff, so they are deliberately not used here.
--   2. Only when a company has no treasury debt at all: liability accounts named loan, credit line, mortgage, overdraft,
--      borrowing or notes payable, with the balance taken from the posted ledger. These have no rate on file, so they are listed
--      with their balance and flagged "no rate": they cannot be planned until the loan is added under Treasury.
-- The facility has no payment column, so the payment is worked out by rule and the plan says which rule it used:
--   scheduled  term loan, note or lease with a future maturity: level payment (annuity) that clears the balance exactly at maturity
--   assumed    credit lines, overdrafts, and anything with no future maturity: interest plus 1% of today's balance a month
--              (a normal minimum payment). Nothing else is invented.
-- A floating rate is the facility's spread plus the SOFR passed in by the page (p_sofr). Without SOFR the spread alone is used and
-- the debt is flagged rate_assumed.
--
-- Baseline = every debt keeps paying its own payment, nothing else. Plan = the same, plus the extra every month, aimed at the
-- highest rate that is still open (smallest balance breaks a tie). Payments freed when a debt clears are NOT recycled, so the
-- saving is the effect of the extra alone and is not inflated by money the owner would have free anyway. With extra = 0 no plan.
-- Extra is capped by safe cash from the 13-week cash forecast (accounting.cash_forecast_13w_detail, the same one Cash weather
-- 5430 reads): lowest forecast balance minus the company's minimum cash. If the forecast cannot be read the cap is left off and
-- the answer says so. Rules only, no AI. Owners, admins and accountants (analytics.ceo_role).

-- Simulate month by month. p_debts: [{id, balance, rate (annual %), payment}]. p_extra applies only when p_plan (no roll-over).
create or replace function analytics.dp_sim(p_debts jsonb, p_extra numeric, p_plan boolean, p_max int default 600)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare
  n int := coalesce(jsonb_array_length(p_debts), 0);
  ids text[]; bal numeric[]; rt numeric[]; pay numeric[]; intr numeric[]; done int[];
  i int; j int; m int := 0; v_int numeric; v_pay numeric; v_pool numeric; v_best int; v_apply numeric; v_open boolean;
  v_total_int numeric := 0; v_paid_total numeric := 0; v_end int := 0;
begin
  if n = 0 then return jsonb_build_object('months', 0, 'interest', 0, 'paid', 0, 'debts', '[]'::jsonb); end if;
  for i in 1..n loop
    ids[i] := p_debts->(i-1)->>'id';
    bal[i] := (p_debts->(i-1)->>'balance')::numeric;
    rt[i] := (p_debts->(i-1)->>'rate')::numeric / 1200;
    pay[i] := (p_debts->(i-1)->>'payment')::numeric;
    intr[i] := 0; done[i] := null;
  end loop;

  while m < p_max loop
    v_open := false;
    for i in 1..n loop if bal[i] > 0.005 then v_open := true; end if; end loop;
    exit when not v_open;
    m := m + 1;
    v_pool := case when p_plan then coalesce(p_extra, 0) else 0 end;

    -- interest, then each open debt's own payment
    for i in 1..n loop
      if bal[i] > 0.005 then
        v_int := round(bal[i] * rt[i], 2);
        bal[i] := bal[i] + v_int; intr[i] := intr[i] + v_int; v_total_int := v_total_int + v_int;
        v_pay := least(pay[i], bal[i]);
        bal[i] := bal[i] - v_pay; v_paid_total := v_paid_total + v_pay;
        if bal[i] <= 0.005 then bal[i] := 0; done[i] := m; end if;
      end if;
    end loop;

    -- the extra goes to the costliest open debt, then the next if that one clears
    while p_plan and v_pool > 0.005 loop
      v_best := null;
      for j in 1..n loop
        if bal[j] > 0.005 and (v_best is null or rt[j] > rt[v_best] or (rt[j] = rt[v_best] and bal[j] < bal[v_best])) then v_best := j; end if;
      end loop;
      exit when v_best is null;
      v_apply := least(v_pool, bal[v_best]);
      bal[v_best] := bal[v_best] - v_apply; v_pool := v_pool - v_apply; v_paid_total := v_paid_total + v_apply;
      if bal[v_best] <= 0.005 then bal[v_best] := 0; done[v_best] := m; end if;
    end loop;
  end loop;

  for i in 1..n loop if done[i] is not null and done[i] > v_end then v_end := done[i]; end if; end loop;
  return jsonb_build_object(
    'months', case when exists (select 1 from unnest(bal) b where b > 0.005) then null else v_end end,
    'interest', round(v_total_int, 2), 'paid', round(v_paid_total, 2),
    'debts', (select jsonb_agg(jsonb_build_object('id', ids[k], 'payoff_month', done[k], 'interest', round(intr[k], 2), 'left', round(bal[k], 2)) order by k)
                from generate_series(1, n) k));
end $$;

-- Every debt the company owes, with the payment rule applied
create or replace function analytics.dp_debts(p_tenant uuid, p_today date, p_sofr numeric)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb;
begin
  select coalesce(jsonb_agg(d order by (d->>'rate')::numeric desc, (d->>'balance')::numeric), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object(
      'id', f.id::text, 'name', f.lender || ' ' || case f.kind when 'term_loan' then 'term loan' when 'revolver' then 'credit line'
                          when 'overdraft' then 'overdraft' when 'note' then 'note' else 'lease' end,
      'kind', f.kind, 'source', 'treasury', 'balance', f.drawn, 'rate', r.eff, 'floating', f.rate_type = 'floating',
      'rate_assumed', f.rate_type = 'floating' and p_sofr is null, 'maturity', f.maturity,
      'payment_basis', case when sched then 'scheduled' else 'assumed' end,
      'payment', round(case
          when sched and r.eff = 0 then f.drawn / mo
          when sched then f.drawn * (r.eff / 1200) / (1 - power(1 + r.eff / 1200, -mo))
          else f.drawn * (r.eff / 1200 + 0.01) end, 2)) d
    from treasury.facilities f
    cross join lateral (select greatest(0, case when f.rate_type = 'floating' then coalesce(p_sofr, 0) + f.rate else f.rate end) eff) r
    cross join lateral (select f.kind in ('term_loan', 'note', 'lease') and f.maturity is not null and f.maturity > p_today sched,
                               greatest(1, round((f.maturity - p_today) / 30.4375))::int mo) s
    where f.tenant_id = p_tenant and f.drawn > 0
  ) q;

  if jsonb_array_length(v_rows) > 0 then return v_rows; end if;

  -- no treasury debt: fall back to liability accounts named like a loan (balance only, no rate on file)
  select coalesce(jsonb_agg(jsonb_build_object('id', 'acct:' || a.code, 'name', a.name, 'kind', 'ledger', 'source', 'ledger',
           'balance', round(b.bal, 2), 'rate', null, 'floating', false, 'rate_assumed', false, 'maturity', null,
           'payment_basis', 'unknown', 'payment', null) order by b.bal desc), '[]'::jsonb) into v_rows
    from accounting.accounts a
    join lateral (select coalesce(sum(jl.credit - jl.debit), 0) bal
                    from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
                   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and jl.account_id = a.id and e.entry_date <= p_today) b on true
   where a.tenant_id = p_tenant and a.type = 'liability' and b.bal > 0.005
     and a.name ~* '(\mloans?\M|credit line|line of credit|overdraft|mortgage|borrowing|notes? payable)'
     and a.name !~* '(interest|accrued|current portion of staff|receivable)';
  return v_rows;
end $$;

-- The whole answer for one company. No role check: callers are debt_plan (checks) and tests.
create or replace function analytics.dp_build(p_tenant uuid, p_extra numeric, p_sofr numeric, p_today date, p_cash jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_all jsonb := analytics.dp_debts(p_tenant, p_today, p_sofr);
  v_plannable jsonb; v_unpriced jsonb;
  v_base jsonb; v_plan jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_extra numeric := greatest(coalesce(p_extra, 0), 0); v_applied numeric; v_safe numeric; v_checked boolean := false; v_capped boolean := false;
  v_out jsonb; v_sentence text; v_notes jsonb := '[]'::jsonb; v_top jsonb;
  v_total_bal numeric; v_total_pay numeric; v_src text;
begin
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_plannable from jsonb_array_elements(v_all) x where x->>'rate' is not null;
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_unpriced from jsonb_array_elements(v_all) x where x->>'rate' is null;
  v_src := case when jsonb_array_length(v_all) = 0 then 'none' else v_all->0->>'source' end;

  -- safe cash: lowest forecast balance minus the minimum cash; only to cap the extra
  if p_cash is not null and p_cash->'lowest'->>'low' is not null then
    v_checked := true;
    v_safe := floor(greatest(0, (p_cash->'lowest'->>'low')::numeric - coalesce((p_cash->>'min_cash')::numeric, 0)));
  end if;
  v_applied := case when v_checked then least(v_extra, v_safe) else v_extra end;
  v_capped := v_checked and v_extra > v_safe;

  v_base := analytics.dp_sim(v_plannable, 0, false);
  v_plan := case when v_applied > 0 and jsonb_array_length(v_plannable) > 0 then analytics.dp_sim(v_plannable, v_applied, true) end;

  select coalesce(sum((x->>'balance')::numeric), 0), coalesce(sum((x->>'payment')::numeric), 0) into v_total_bal, v_total_pay
    from jsonb_array_elements(v_plannable) x;

  select coalesce(jsonb_agg(q.row order by q.pr), '[]'::jsonb) into v_out
    from (select x || jsonb_build_object(
                   'priority', row_number() over (order by (x->>'rate')::numeric desc, (x->>'balance')::numeric),
                   'months_left', b.payoff_month,
                   'payoff_date', case when b.payoff_month is not null then (p_today + make_interval(months => b.payoff_month))::date end,
                   'interest_left', b.interest,
                   'plan_months', p.payoff_month,
                   'plan_payoff_date', case when p.payoff_month is not null then (p_today + make_interval(months => p.payoff_month))::date end,
                   'plan_interest', p.interest) as row,
                 row_number() over (order by (x->>'rate')::numeric desc, (x->>'balance')::numeric) pr
            from jsonb_array_elements(v_plannable) x
            left join lateral (select (d->>'payoff_month')::int payoff_month, (d->>'interest')::numeric interest
                                 from jsonb_array_elements(v_base->'debts') d where d->>'id' = x->>'id') b on true
            left join lateral (select (d->>'payoff_month')::int payoff_month, (d->>'interest')::numeric interest
                                 from jsonb_array_elements(coalesce(v_plan->'debts', '[]'::jsonb)) d where d->>'id' = x->>'id') p on true) q;

  v_top := v_out->0;
  if v_src = 'ledger' then
    v_notes := v_notes || to_jsonb('No loans are recorded under Treasury, so these balances come from liability accounts named like a loan. They have no rate on file: add the loan under Treasury to see payoff dates and interest.'::text);
  end if;
  if exists (select 1 from jsonb_array_elements(v_plannable) x where x->>'payment_basis' = 'assumed') then
    v_notes := v_notes || to_jsonb('Credit lines, overdrafts and loans with no future due date have no payment on file, so the plan assumes interest plus 1% of today''s balance a month.'::text);
  end if;
  if exists (select 1 from jsonb_array_elements(v_plannable) x where (x->>'rate_assumed')::boolean) then
    v_notes := v_notes || to_jsonb('Floating-rate debts use their spread only because today''s SOFR was not available.'::text);
  end if;
  if v_plan is not null then
    v_notes := v_notes || to_jsonb('The extra amount is paid every month for as long as any debt is open. Payments freed when a debt clears are not counted as more extra.'::text);
  end if;
  if not v_checked and v_extra > 0 then
    v_notes := v_notes || to_jsonb('The cash forecast could not be read, so the extra amount was not checked against safe cash.'::text);
  end if;
  if v_base->>'months' is null and jsonb_array_length(v_plannable) > 0 then
    v_notes := v_notes || to_jsonb('At the current payments at least one debt is not cleared within 50 years.'::text);
  end if;

  v_sentence := case
    when v_src = 'none' then 'No loans or credit lines are recorded.'
    when jsonb_array_length(v_plannable) = 0 then 'Loan balances were found in the ledger but none has a rate, so no payoff plan can be worked out yet.'
    when v_plan is not null and v_base->>'months' is not null and v_plan->>'months' is not null then
      format('Paying %s extra a month on %s first clears all debt %s month%s sooner and saves %s in interest.',
        to_char(v_applied, 'FM999,999,999,990'), v_top->>'name',
        (v_base->>'months')::int - (v_plan->>'months')::int, case when (v_base->>'months')::int - (v_plan->>'months')::int = 1 then '' else 's' end,
        to_char((v_base->>'interest')::numeric - (v_plan->>'interest')::numeric, 'FM999,999,999,990'))
    when v_plan is not null then
      format('Paying %s extra a month on %s first saves %s in interest.', to_char(v_applied, 'FM999,999,999,990'), v_top->>'name',
        to_char((v_base->>'interest')::numeric - (v_plan->>'interest')::numeric, 'FM999,999,999,990'))
    when v_base->>'months' is not null then
      format('You owe %s and will pay %s more in interest. Debt free in %s month%s unless you pay extra. The costliest is %s at %s%%.',
        to_char(v_total_bal, 'FM999,999,999,990'), to_char((v_base->>'interest')::numeric, 'FM999,999,999,990'),
        (v_base->>'months')::int, case when (v_base->>'months')::int = 1 then '' else 's' end, v_top->>'name', round((v_top->>'rate')::numeric, 2)::text)
    else format('You owe %s. The costliest is %s at %s%%.', to_char(v_total_bal, 'FM999,999,999,990'), v_top->>'name', round((v_top->>'rate')::numeric, 2)::text) end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'source', v_src,
    'debts', v_out, 'unpriced', v_unpriced,
    'totals', jsonb_build_object('balance', round(v_total_bal, 2), 'monthly_payment', round(v_total_pay, 2),
        'interest_left', (v_base->>'interest')::numeric, 'months_left', (v_base->>'months')::int,
        'debt_free_date', case when v_base->>'months' is not null then (p_today + make_interval(months => (v_base->>'months')::int))::date end),
    'plan', case when jsonb_array_length(v_plannable) = 0 then null else jsonb_build_object(
        'extra_requested', v_extra, 'extra_applied', v_applied, 'capped', v_capped, 'cash_checked', v_checked, 'safe_extra', v_safe,
        'target', v_top->>'name',
        'interest', case when v_plan is not null then (v_plan->>'interest')::numeric end,
        'interest_saved', case when v_plan is not null then (v_base->>'interest')::numeric - (v_plan->>'interest')::numeric end,
        'months', case when v_plan is not null then (v_plan->>'months')::int end,
        'months_saved', case when v_plan is not null and v_base->>'months' is not null and v_plan->>'months' is not null
                             then (v_base->>'months')::int - (v_plan->>'months')::int end,
        'debt_free_date', case when v_plan->>'months' is not null then (p_today + make_interval(months => (v_plan->>'months')::int))::date end) end,
    'sentence', v_sentence, 'notes', v_notes);
end $$;

-- What the card calls. p_extra: the extra amount per month the owner wants to try. p_sofr: today's SOFR in percent, if known.
create or replace function analytics.debt_plan(p_tenant uuid, p_extra numeric default 0, p_sofr numeric default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_cash jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if p_extra is not null and (p_extra < 0 or p_extra > 1000000000000) then raise exception 'Enter an extra amount of zero or more'; end if;
  if p_sofr is not null and (p_sofr < -5 or p_sofr > 50) then raise exception 'SOFR looks wrong'; end if;
  begin
    v_cash := accounting.cash_forecast_13w_detail(p_tenant);
  exception when others then
    v_cash := null; -- the plan still works; the extra is just not checked against cash
  end;
  return analytics.dp_build(p_tenant, coalesce(p_extra, 0), p_sofr, current_date, v_cash);
end $$;

-- Daily: tell owners once when a loan or credit line falls due within 60 days with money still owing.
create or replace function analytics.debt_plan_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare f record; n int := 0; v_days int; v_cur text;
begin
  for f in
    select * from treasury.facilities x
     where x.drawn > 0 and x.maturity is not null and x.maturity between current_date and current_date + 60
  loop
    begin
      v_days := f.maturity - current_date;
      v_cur := coalesce(accounting.base_currency(f.tenant_id), '');
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select f.tenant_id, o.user_id, f.lender || ' falls due in ' || v_days || ' day' || case when v_days = 1 then '' else 's' end,
             to_char(f.drawn, 'FM999,999,999,990') || ' ' || v_cur || ' is still owed at ' || round(f.rate, 2)::text || '% and is due on '
               || to_char(f.maturity, 'FMDD Mon YYYY') || '. See the payoff plan for what paying extra would save.',
             '/dashboard/finance/treasury#debt-plan', 'debtplan:due:' || f.id || ':' || f.maturity, 'insights'
        from public.tenant_members o where o.tenant_id = f.tenant_id and o.role = 'owner'
      on conflict do nothing;
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.dp_sim(jsonb, numeric, boolean, int), analytics.dp_debts(uuid, date, numeric),
  analytics.dp_build(uuid, numeric, numeric, date, jsonb), analytics.debt_plan_notify_all() from public, anon, authenticated;
revoke all on function analytics.debt_plan(uuid, numeric, numeric) from public, anon;
grant execute on function analytics.debt_plan(uuid, numeric, numeric) to authenticated;

select cron.schedule('debt-plan-daily', '40 7 * * *', 'select analytics.debt_plan_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'debt-plan-daily');
