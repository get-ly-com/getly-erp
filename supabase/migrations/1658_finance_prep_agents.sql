-- 1658: three Brain finance agents that prepare month-end and payables work for a person to approve.
--
--   payment_run_prep   bills due in the next 7 days (and overdue ones) that are ready to pay, grouped by supplier,
--                      taking early-pay discounts while the discount window is open, and never proposing more than
--                      the cash above the company's minimum cash. Approving creates DRAFT payment orders
--                      (accounting.save_payment_order). It never pays: decide_payment_order stays with the owner.
--                      Sensitive: only the company owner can approve.
--   accruals_prep      for last month: active accrual templates with nothing posted, and bills dated after month end
--                      for goods received on or before month end. Approving posts each accrual with its automatic
--                      reversal on the 1st (accounting.post_accrual; there is no draft accrual path).
--   depreciation_run   assets with depreciation due through last month end that has not been run, per asset and
--                      month, computed with the same rule as accounting.run_depreciation. Approving runs it for
--                      that period; it skips months already run, so running twice does not double-post.
--
-- Rules only, no AI. Each agent is a row in planning.agent_registry, so planning.run_agent uses planning.scan_<key>
-- and planning.agent_keys picks the key up. planning.approve_<key>(p_tenant, p_proposal) does the work when a
-- person approves (the hook in planning.decide_agent is added separately). Money sits in "amount"/"total" keys.
-- Additive only. Undo: supabase/rollback/1658_finance_prep_agents_down.sql

-- ---------------------------------------------------------------------------------------------------------------
-- payment_run_prep
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.payment_run_candidates(p_tenant uuid, p_days int default 7)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_days int := greatest(coalesce(p_days, 7), 0);
  v_ready jsonb;
  v_match boolean := to_regprocedure('procure.bill_match(uuid,uuid)') is not null;
  v_forecast boolean := to_regprocedure('accounting.cash_forecast_13w_detail(uuid,date)') is not null;
  v_cash numeric; v_min numeric; v_budget numeric; v_used numeric := 0;
  v_groups jsonb := '[]'::jsonb; v_held jsonb := '[]'::jsonb;
  g record;
  fc jsonb;
begin
  if v_match then
    execute 'select procure.bill_match($1, null)->''pay_ready''' into v_ready using p_tenant;
  end if;

  if v_forecast then
    execute 'select accounting.cash_forecast_13w_detail($1, null)' into fc using p_tenant;
    v_cash := (fc->>'opening_cash')::numeric; v_min := (fc->>'min_cash')::numeric;
  else
    select coalesce(sum(accounting.account_balance_at(p_tenant, a.code, current_date)), 0) into v_cash
      from accounting.accounts a where a.tenant_id = p_tenant and a.is_cash;
    select coalesce(s.min_cash, 0) into v_min from treasury.settings s where s.tenant_id = p_tenant;
  end if;
  v_cash := round(coalesce(v_cash, 0), 2); v_min := round(coalesce(v_min, 0), 2);
  v_budget := greatest(v_cash - v_min, 0);

  for g in
    with b as (
      select x.id, x.bill_number, x.vendor_id, coalesce(v.name, 'Supplier') as vendor, x.bill_date, x.due_date,
        coalesce(nullif(x.currency, ''), accounting.base_currency(p_tenant)) as currency,
        round(x.amount - coalesce(x.amount_paid, 0), 2) as balance,
        coalesce(t.discount_pct, pt.discount_percent, 0) as disc_pct,
        coalesce(t.discount_days, pt.discount_days, 0) as disc_days
      from accounting.bills x
      left join accounting.vendors v on v.id = x.vendor_id
      left join accounting.ap_vendor_terms t on t.vendor_id = x.vendor_id and t.tenant_id = p_tenant
      left join lateral (
        select p.discount_percent, p.discount_days from accounting.vendor_payment_terms vt
        join accounting.payment_terms p on p.id = vt.payment_term_id and p.is_active
        where vt.vendor_id = x.vendor_id and vt.tenant_id = p_tenant and vt.is_active
        order by vt.created_at desc limit 1) pt on true
      where x.tenant_id = p_tenant and x.status in ('open', 'partial')
        and x.amount - coalesce(x.amount_paid, 0) > 0
        and case when v_match then coalesce(v_ready ? x.id::text, false) else x.approved_at is not null end
    ), d as (
      select b.*,
        b.disc_pct > 0 and b.disc_days > 0 and current_date <= b.bill_date + b.disc_days as disc_open,
        case when b.disc_pct > 0 and b.disc_days > 0 and current_date <= b.bill_date + b.disc_days
             then round(b.balance * b.disc_pct / 100, 2) else 0 end as discount
      from b
    ), sel as (
      select d.* from d
      where (d.due_date is not null and d.due_date <= current_date + v_days) or d.disc_open
    )
    select sel.vendor_id, min(sel.vendor) as vendor, min(sel.currency) as currency,
      min(coalesce(case when sel.disc_open then sel.bill_date + sel.disc_days end, sel.due_date)) as pay_by,
      sum(sel.balance - sel.discount) as amount, sum(sel.discount) as discount,
      jsonb_agg(jsonb_build_object('bill_id', sel.id, 'bill_number', sel.bill_number, 'due_date', sel.due_date,
        'balance', sel.balance, 'discount', sel.discount, 'amount', sel.balance - sel.discount,
        'overdue', sel.due_date < current_date,
        'discount_until', case when sel.disc_open then sel.bill_date + sel.disc_days end) order by sel.due_date nulls last) as bills,
      (select jsonb_build_object('account_name', t.account_name, 'account', coalesce(nullif(btrim(t.iban), ''), nullif(btrim(t.account_number), '')),
         'swift', nullif(btrim(t.swift), ''), 'routing_code', nullif(btrim(t.routing_code), ''), 'bank_name', t.bank_name)
         from accounting.ap_vendor_terms t where t.vendor_id = sel.vendor_id and t.tenant_id = p_tenant) as bank
    from sel
    group by sel.vendor_id
    order by min(coalesce(case when sel.disc_open then sel.bill_date + sel.disc_days end, sel.due_date)) nulls last, min(sel.vendor)
  loop
    if v_used + g.amount <= v_budget then
      v_used := v_used + g.amount;
      v_groups := v_groups || jsonb_build_object(
        'key', 'payrun:' || g.vendor_id, 'vendor_id', g.vendor_id, 'vendor', g.vendor, 'currency', g.currency,
        'amount', round(g.amount, 2), 'discount', round(g.discount, 2), 'pay_by', g.pay_by,
        'bills', g.bills, 'count', jsonb_array_length(g.bills), 'bank', g.bank,
        'title', 'Pay ' || g.vendor || ' ' || round(g.amount, 2) || ' ' || g.currency,
        'why', jsonb_array_length(g.bills) || ' bill' || case when jsonb_array_length(g.bills) = 1 then '' else 's' end
          || ' ready to pay' || case when g.pay_by < current_date then ', overdue since ' || to_char(g.pay_by, 'FMDD Mon')
                                     else ' by ' || to_char(g.pay_by, 'FMDD Mon') end
          || case when g.discount > 0 then '. Paying now saves ' || round(g.discount, 2) || ' early-pay discount' else '' end,
        'warning', case when g.bank is null or g.bank->>'account' is null
          then 'No bank details for this supplier in Payables settings, so no payment order can be drafted' end,
        'link', '/saas/accounting/bills');
    else
      v_held := v_held || jsonb_build_object('vendor_id', g.vendor_id, 'vendor', g.vendor, 'amount', round(g.amount, 2),
        'pay_by', g.pay_by, 'count', jsonb_array_length(g.bills));
    end if;
  end loop;

  return jsonb_build_object('days', v_days, 'cash', v_cash, 'min_cash', v_min, 'available', v_budget,
    'proposed', round(v_used, 2), 'pay_ready_source', case when v_match then 'bill_match' else 'approved_bills' end,
    'cash_source', case when v_forecast then '13_week_forecast' else 'cash_accounts' end,
    'groups', v_groups, 'held_for_cash', v_held);
end;
$function$;

revoke all on function planning.payment_run_candidates(uuid, int) from public, anon, authenticated;

create or replace function planning.scan_payment_run_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.payment_run_candidates(p_tenant, 7);
  n int; h int;
begin
  items := c->'groups';
  n := jsonb_array_length(items); h := jsonb_array_length(c->'held_for_cash');
  total := coalesce((c->>'proposed')::numeric, 0);
  title := case when n = 0 and h = 0 then 'No bills to pay this week'
                when n = 0 then 'Bills are due but cash is at the minimum'
                when n = 1 then 'Payment run: 1 supplier'
                else 'Payment run: ' || n || ' suppliers' end;
  summary := 'Bills due in the next 7 days or overdue, plus bills still inside an early-pay discount window, that are '
    || case when c->>'pay_ready_source' = 'bill_match' then 'ready to pay on the three-way match' else 'approved' end
    || '. Cash ' || (c->>'cash') || ' less minimum cash ' || (c->>'min_cash') || ' leaves ' || (c->>'available')
    || ' to pay; this run uses ' || (c->>'proposed') || '.'
    || case when h > 0 then ' ' || h || ' supplier' || case when h = 1 then ' is' else 's are' end
         || ' left out to stay above the minimum cash.' else '' end
    || ' Approving drafts one payment order per supplier. Nothing is paid until the owner approves each payment order.';
  return next;
end;
$function$;

revoke all on function planning.scan_payment_run_prep(uuid) from public, anon, authenticated;

-- shared: load a proposal for an approve_ function and check who may act on it
create or replace function planning.finance_prep_proposal(p_tenant uuid, p_proposal uuid, p_agent text, p_owner_only boolean)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  v_role := accounting.require_manager(p_tenant);
  if p_owner_only and v_role <> 'owner' then
    raise exception 'Only the company owner can approve a payment run' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status in ('rejected', 'expired') then raise exception 'This proposal was %', p.status; end if;
  return p;
end;
$function$;

revoke all on function planning.finance_prep_proposal(uuid, uuid, text, boolean) from public, anon, authenticated;

create or replace function planning.approve_payment_run_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.finance_prep_proposal(p_tenant, p_proposal, 'payment_run_prep', true);
  v_acct accounting.deposit_accounts;
  v_tag text := 'Brain ' || left(p_proposal::text, 8);
  it jsonb; bl jsonb;
  v_bank record;
  v_amt numeric; v_nums text; v_purpose text;
  v_id uuid;
  v_orders jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  v_left numeric;
begin
  select * into v_acct from accounting.deposit_accounts a
   where a.tenant_id = p_tenant and a.status = 'open' and a.kind = 'savings'
   order by a.balance desc limit 1;
  if not found then raise exception 'Add an open account to pay from before approving the payment run'; end if;
  v_left := v_acct.balance;

  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}')))
  loop
    -- already drafted for this proposal (approve called twice)
    if exists (select 1 from accounting.fin_payment_orders o where o.tenant_id = p_tenant and o.status <> 'cancelled'
                 and o.purpose like v_tag || ' ' || '%' and o.purpose like '%' || (it->>'vendor_id') || '%') then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'already drafted');
      continue;
    end if;

    -- re-check each bill against the books now: still open, balance unchanged
    v_amt := 0; v_nums := null;
    for bl in select y from jsonb_array_elements(it->'bills') y loop
      if exists (select 1 from accounting.bills b where b.id = (bl->>'bill_id')::uuid and b.tenant_id = p_tenant
                   and b.status in ('open', 'partial') and round(b.amount - coalesce(b.amount_paid, 0), 2) = (bl->>'balance')::numeric) then
        v_amt := v_amt + (bl->>'amount')::numeric;
        v_nums := coalesce(v_nums || ', ', '') || (bl->>'bill_number');
      end if;
    end loop;
    v_amt := round(v_amt, 2);

    select coalesce(nullif(btrim(t.iban), ''), nullif(btrim(t.account_number), '')) as account,
           nullif(upper(btrim(t.swift)), '') as swift, coalesce(nullif(btrim(t.account_name), ''), v.name) as payee
      into v_bank
      from accounting.vendors v left join accounting.ap_vendor_terms t on t.vendor_id = v.id and t.tenant_id = p_tenant
     where v.id = (it->>'vendor_id')::uuid and v.tenant_id = p_tenant;

    if v_amt <= 0 then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'bills changed or already paid');
    elsif v_bank.account is null then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'no bank details');
    elsif v_amt > v_left then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'not enough in the pay-from account', 'amount', v_amt);
    else
      v_purpose := left(v_tag || ' ' || (it->>'vendor_id') || ' ' || v_nums, 140);
      v_id := accounting.save_payment_order(p_tenant, jsonb_build_object(
        'account_id', v_acct.id, 'rail', case when v_bank.swift is not null then 'swift' else 'local' end,
        'beneficiary_name', v_bank.payee, 'beneficiary_account', v_bank.account, 'bank_code', v_bank.swift,
        'amount', v_amt, 'purpose', v_purpose));
      v_left := v_left - v_amt;
      v_orders := v_orders || jsonb_build_object('payment_order_id', v_id, 'vendor', it->>'vendor', 'amount', v_amt,
        'bills', v_nums, 'status', 'draft');
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'agent', 'payment_run_prep', 'orders', v_orders, 'skipped', v_skipped,
    'total', (select coalesce(sum((o->>'amount')::numeric), 0) from jsonb_array_elements(v_orders) o),
    'message', jsonb_array_length(v_orders) || ' draft payment order' || case when jsonb_array_length(v_orders) = 1 then '' else 's' end
      || ' created. Nothing is paid until the owner approves each one.');
end;
$function$;

revoke all on function planning.approve_payment_run_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_payment_run_prep(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- accruals_prep
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.accrual_candidates(p_tenant uuid, p_period_end date)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with per as (
    select date_trunc('month', p_period_end)::date as s, (date_trunc('month', p_period_end) + interval '1 month')::date - 1 as e
  ), fallback as (
    select a.id from accounting.accounts a
     where a.tenant_id = p_tenant and a.type = 'expense' and a.is_active
     order by (a.code = '6000') desc, a.code limit 1
  ), tmpl as (
    select jsonb_build_object('key', 'accrual:tmpl:' || t.id, 'kind', 'template', 'template_id', t.id, 'name', t.name,
      'amount', round(t.amount, 2), 'expense_account_id', t.expense_account_id,
      'expense_account', (select a.code || ' ' || a.name from accounting.accounts a where a.id = t.expense_account_id),
      'date', per.e, 'title', 'Accrue ' || t.name, 'why', 'Monthly accrual template with nothing posted for ' || to_char(per.e, 'FMMonth YYYY'),
      'link', '/saas/accounting/prepayments') as j, t.amount
    from accounting.accrual_templates t, per
    where t.tenant_id = p_tenant and t.active and t.start_month <= per.e
      and not exists (select 1 from accounting.accruals a where a.tenant_id = p_tenant and a.template_id = t.id
                        and a.accrual_date between per.s and per.e)
  ), late as (
    select jsonb_build_object('key', 'accrual:bill:' || b.id, 'kind', 'bill', 'bill_id', b.id,
      'name', 'Bill ' || b.bill_number || coalesce(' from ' || v.name, ''),
      'amount', round(coalesce(nullif(b.subtotal, 0), b.amount), 2),
      'expense_account_id', coalesce(ex.account_id, (select id from fallback)),
      'expense_account', (select a.code || ' ' || a.name from accounting.accounts a where a.id = coalesce(ex.account_id, (select id from fallback))),
      'date', per.e, 'bill_date', b.bill_date, 'received_on', r.received_on,
      'title', 'Accrue bill ' || b.bill_number,
      'why', 'Goods received ' || to_char(r.received_on, 'FMDD Mon') || ', bill dated ' || to_char(b.bill_date, 'FMDD Mon')
        || ', after the ' || to_char(per.e, 'FMMonth') || ' month end',
      'link', '/saas/accounting/bills') as j, coalesce(nullif(b.subtotal, 0), b.amount) as amount
    from accounting.bills b cross join per
    left join accounting.vendors v on v.id = b.vendor_id
    join lateral (select min(x.received_on) as received_on from procure.receipts x
                   where x.tenant_id = p_tenant and x.po_id = b.po_id) r on r.received_on <= per.e
    left join lateral (
      select l.account_id from accounting.journal_entries e join accounting.journal_lines l on l.entry_id = e.id
      join accounting.accounts a on a.id = l.account_id and a.type = 'expense'
      where e.tenant_id = p_tenant and e.source_type = 'bill' and e.source_id = b.id and l.debit > 0
      order by l.debit desc limit 1) ex on true
    where b.tenant_id = p_tenant and b.status <> 'void' and b.po_id is not null and b.bill_date > per.e
      and coalesce(nullif(b.subtotal, 0), b.amount) > 0
      and not exists (select 1 from accounting.accruals a where a.tenant_id = p_tenant and a.note = 'bill:' || b.id
                        and a.accrual_date between per.s and per.e)
  )
  select jsonb_build_object('period_end', (select e from per),
    'items', coalesce((select jsonb_agg(j) from (select j from tmpl union all select j from late) z), '[]'::jsonb),
    'total', round(coalesce((select sum(amount) from tmpl), 0) + coalesce((select sum(amount) from late), 0), 2));
$function$;

revoke all on function planning.accrual_candidates(uuid, date) from public, anon, authenticated;

create or replace function planning.scan_accruals_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_end date := date_trunc('month', current_date)::date - 1;
  c jsonb := planning.accrual_candidates(p_tenant, v_end);
  n int;
begin
  items := c->'items'; total := (c->>'total')::numeric; n := jsonb_array_length(items);
  title := case when n = 0 then 'No accruals due for ' || to_char(v_end, 'FMMonth YYYY')
                when n = 1 then '1 accrual for ' || to_char(v_end, 'FMMonth YYYY')
                else n || ' accruals for ' || to_char(v_end, 'FMMonth YYYY') end;
  summary := 'For the month ending ' || to_char(v_end, 'FMDD Mon YYYY') || ': active accrual templates with nothing posted, '
    || 'and bills dated after month end for goods received on or before it (amount before tax). '
    || 'Approving posts each accrual on the month end with its reversal on the 1st.';
  return next;
end;
$function$;

revoke all on function planning.scan_accruals_prep(uuid) from public, anon, authenticated;

create or replace function planning.approve_accruals_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.finance_prep_proposal(p_tenant, p_proposal, 'accruals_prep', false);
  v_end date;
  c jsonb;
  it jsonb;
  v_id uuid;
  v_done jsonb := '[]'::jsonb;
begin
  v_end := (select max((x->>'date')::date) from jsonb_array_elements(p.items) x);
  if v_end is null then
    return jsonb_build_object('ok', true, 'agent', 'accruals_prep', 'accruals', v_done, 'total', 0, 'message', 'Nothing to accrue');
  end if;
  -- only what is still due now (re-checked), and only items in the proposal that were not skipped
  c := planning.accrual_candidates(p_tenant, v_end);
  for it in
    select x from jsonb_array_elements(c->'items') x
     where (x->>'key') in (select y->>'key' from jsonb_array_elements(p.items) y)
       and not ((x->>'key') = any (coalesce(p.skipped, '{}')))
  loop
    v_id := accounting.post_accrual(p_tenant, nullif(it->>'template_id', '')::uuid, it->>'name', (it->>'amount')::numeric,
      v_end, (it->>'expense_account_id')::uuid, case when it->>'kind' = 'bill' then 'bill:' || (it->>'bill_id') end);
    v_done := v_done || jsonb_build_object('accrual_id', v_id, 'name', it->>'name', 'amount', (it->>'amount')::numeric);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'accruals_prep', 'period_end', v_end, 'accruals', v_done,
    'total', (select coalesce(sum((d->>'amount')::numeric), 0) from jsonb_array_elements(v_done) d),
    'message', jsonb_array_length(v_done) || ' accrual' || case when jsonb_array_length(v_done) = 1 then '' else 's' end
      || ' posted for ' || to_char(v_end, 'FMMonth YYYY') || ', each reversing on the 1st');
end;
$function$;

revoke all on function planning.approve_accruals_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_accruals_prep(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- depreciation_run
-- ---------------------------------------------------------------------------------------------------------------
-- Preview of accounting.run_depreciation(p_tenant, p_through): same months, same per-asset charge rule.
create or replace function planning.depreciation_preview(p_tenant uuid, p_through date)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  a accounting.fixed_assets;
  m date; m_end date;
  booked numeric; done int; base numeric; imp numeric; charge numeric;
  months jsonb; amt numeric;
  v_items jsonb := '[]'::jsonb;
begin
  for a in select * from accounting.fixed_assets x where x.tenant_id = p_tenant and x.status = 'active' order by x.start_date, x.name loop
    select coalesce(sum(d.amount), 0), count(*) into booked, done from accounting.depreciation_lines d where d.asset_id = a.id;
    base := a.cost - a.salvage; imp := accounting.impairment_net(a.id);
    months := '[]'::jsonb; amt := 0;
    m := date_trunc('month', a.start_date)::date;
    loop
      m_end := (m + interval '1 month' - interval '1 day')::date;
      exit when m_end > p_through;
      if not exists (select 1 from accounting.depreciation_lines d where d.asset_id = a.id and d.period = m) then
        if imp = 0 then
          charge := case when done + 1 >= a.life_months then base - booked else least(round(base / a.life_months, 2), base - booked) end;
        else
          charge := case when done + 1 >= a.life_months then greatest(base - booked - imp, 0)
                         else greatest(least(round((base - booked - imp) / (a.life_months - done), 2), base - booked - imp), 0) end;
        end if;
        if charge > 0 then
          months := months || jsonb_build_object('period', m, 'amount', charge);
          amt := amt + charge; booked := booked + charge; done := done + 1;
        end if;
      end if;
      m := (m + interval '1 month')::date;
    end loop;
    if jsonb_array_length(months) > 0 then
      v_items := v_items || jsonb_build_object('key', 'dep:' || a.id || ':' || to_char(p_through, 'YYYY-MM'),
        'asset_id', a.id, 'name', a.name, 'amount', round(amt, 2), 'months', months, 'count', jsonb_array_length(months),
        'cost', a.cost, 'book_value_after', round(a.cost - booked - imp, 2), 'date', p_through,
        'title', 'Depreciate ' || a.name,
        'why', jsonb_array_length(months) || ' month' || case when jsonb_array_length(months) = 1 then '' else 's' end
          || ' not run, straight line over ' || a.life_months || ' months',
        'link', '/saas/accounting/assets');
    end if;
  end loop;
  return jsonb_build_object('through', p_through, 'items', v_items,
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_items) x));
end;
$function$;

revoke all on function planning.depreciation_preview(uuid, date) from public, anon, authenticated;

create or replace function planning.scan_depreciation_run(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_end date := date_trunc('month', current_date)::date - 1;
  c jsonb := planning.depreciation_preview(p_tenant, v_end);
  n int;
begin
  items := c->'items'; total := (c->>'total')::numeric; n := jsonb_array_length(items);
  title := case when n = 0 then 'Depreciation is up to date'
                when n = 1 then 'Depreciation due on 1 asset'
                else 'Depreciation due on ' || n || ' assets' end;
  summary := 'Months up to ' || to_char(v_end, 'FMDD Mon YYYY') || ' with no depreciation posted, per asset, using the same '
    || 'straight-line rule as the asset register. Approving runs depreciation through that date; months already run are skipped.';
  return next;
end;
$function$;

revoke all on function planning.scan_depreciation_run(uuid) from public, anon, authenticated;

create or replace function planning.approve_depreciation_run(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.finance_prep_proposal(p_tenant, p_proposal, 'depreciation_run', false);
  v_through date;
  before_amt numeric; after_amt numeric;
  n int;
begin
  v_through := (select max((x->>'date')::date) from jsonb_array_elements(p.items) x);
  if v_through is null then
    return jsonb_build_object('ok', true, 'agent', 'depreciation_run', 'entries', 0, 'total', 0, 'message', 'Nothing to run');
  end if;
  select coalesce(sum(d.amount), 0) into before_amt from accounting.depreciation_lines d where d.tenant_id = p_tenant;
  n := accounting.run_depreciation(p_tenant, v_through);
  select coalesce(sum(d.amount), 0) into after_amt from accounting.depreciation_lines d where d.tenant_id = p_tenant;
  return jsonb_build_object('ok', true, 'agent', 'depreciation_run', 'through', v_through, 'entries', n,
    'total', round(after_amt - before_amt, 2),
    'message', case when n = 0 then 'Depreciation was already up to date'
                    else n || ' monthly depreciation entr' || case when n = 1 then 'y' else 'ies' end || ' posted through '
                      || to_char(v_through, 'FMDD Mon YYYY') end);
end;
$function$;

revoke all on function planning.approve_depreciation_run(uuid, uuid) from public, anon;
grant execute on function planning.approve_depreciation_run(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name) values
  ('payment_run_prep', 'Accounting', 'Payment run'),
  ('accruals_prep', 'Accounting', 'Month-end accruals'),
  ('depreciation_run', 'Accounting', 'Depreciation run')
on conflict do nothing;

notify pgrst, 'reload schema';
