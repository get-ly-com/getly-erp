-- 1679: five Brain agents for month-end close, budgets and receivables. Rules only, no AI.
--
--   prepayment_release      prepayment months due (period end on or before today) and not posted. Approving calls
--                           accounting.release_prepayments (balanced entry per month: Dr expense, Cr 1250 Prepayments).
--                           Months already posted are never posted again (release_prepayments only takes unposted ones).
--                           Skipped months are respected by releasing only up to the day before the first skipped month.
--                           Sensitivity owner. (The existing 'prepay' agent is different: it is reminders before
--                           customer invoices fall due, so nothing is duplicated.)
--   period_lock             last month, when accounting.close_checklist (1644) has nothing blocking except the lock and
--                           the ledger is not locked through month end. Approving re-checks the checklist and calls
--                           accounting.set_lock_date(month end). It never locks with blockers and never moves the lock
--                           date backwards. (accounting.close_period_row only reads a close_periods row; it locks nothing.)
--                           Sensitivity owner.
--   budget_overrun          this year's budgets: expense accounts where actual is over 100% of budget, or over 90% while
--                           less than 75% of the period has passed, for the year to date and for the current month.
--                           Each item has a variance note and the three biggest journal lines behind it. Approving adds
--                           a to-do per line (budgets have no owner field, so the to-do goes to the approver).
--   budget_draft_next_year  from 60 days before the year end (budgets are by calendar year, accounting.budgets.fiscal_year)
--                           when no budget exists for next year: one line per revenue/expense account from the trailing 12
--                           full months of actuals, flat (total / 12 per month, rounding on month 12), no growth.
--                           Approving saves it with accounting.save_budget, named "Draft <year> ..." (budgets have no
--                           status column, so the name marks it as a draft). Never saves a second budget for that year.
--   payment_plan            customers with an invoice more than 60 days overdue (not disputed) and no open promise to pay.
--                           Proposes 3 equal instalments (in 7 days, then monthly) of the overdue balance and an email.
--                           Approving records the first instalment as a promise to pay (accounting.coll_promise_add; one
--                           open promise per customer is all that table holds, so the full schedule is in the note) and
--                           queues the email through the messaging hub with the consent check (planning.crm_queue_email,
--                           1668). Invoice amounts are never changed. Sensitivity owner.
--
-- Each agent is a row in planning.agent_registry (planning.run_agent calls planning.scan_<key>); planning.decide_agent
-- (1655) calls planning.approve_<key> after marking the proposal approved. Needs 1644, 1655, 1668. Additive only.
-- Undo: supabase/rollback/1679_close_budget_agents_down.sql

-- shared: load an approved proposal, re-checking role and owner sensitivity
create or replace function planning.cb_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  if planning.agent_sensitivity(p_agent) = 'owner' and v_role <> 'owner' then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;
revoke all on function planning.cb_proposal(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- prepayment_release
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.scan_prepayment_release(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'prepay_rel:' || pp.id, 'period_id', pp.id, 'prepayment_id', pr.id, 'name', pr.name,
      'period_no', pp.period_no, 'months', pr.months, 'date', pp.period_end, 'amount', round(pp.amount, 2),
      'expense_account', (select a.code || ' ' || a.name from accounting.accounts a where a.id = pr.expense_account_id),
      'title', 'Release ' || pr.name || ' month ' || pp.period_no || ' of ' || pr.months,
      'why', 'Month ending ' || to_char(pp.period_end, 'FMDD Mon YYYY') || ' is due and not posted',
      'link', '/saas/accounting/prepayments') order by pp.period_end, pr.name, pp.period_no), '[]'::jsonb),
    coalesce(sum(round(pp.amount, 2)), 0)
    into items, total
  from accounting.prepayment_periods pp join accounting.prepayments pr on pr.id = pp.prepayment_id
  where pp.tenant_id = p_tenant and pr.status = 'active' and pp.entry_id is null and pp.period_end <= current_date;
  n := jsonb_array_length(items);
  title := case when n = 0 then 'No prepayment releases due'
                when n = 1 then '1 prepayment release due' else n || ' prepayment releases due' end;
  summary := 'Prepayment months with a period end on or before today that are not posted. Approving posts each one '
    || '(debit the expense account, credit Prepayments 1250). Months already posted are never posted again.';
  return next;
end;
$function$;
revoke all on function planning.scan_prepayment_release(uuid) from public, anon, authenticated;

create or replace function planning.approve_prepayment_release(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.cb_proposal(p_tenant, p_proposal, 'prepayment_release');
  v_through date; v_first_skip date; v_first date;
  v_before numeric; v_after numeric; n int := 0;
begin
  select max((x->>'date')::date), min((x->>'date')::date) into v_through, v_first
    from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}')));
  select min((x->>'date')::date) into v_first_skip
    from jsonb_array_elements(p.items) x where (x->>'key') = any (coalesce(p.skipped, '{}'));
  if v_first_skip is not null and v_first_skip <= v_through then v_through := v_first_skip - 1; end if;
  v_through := least(v_through, current_date);
  if v_through is null or v_through < v_first then
    return jsonb_build_object('ok', true, 'agent', 'prepayment_release', 'released', 0, 'total', 0,
      'message', 'Nothing released (everything was skipped or is not due)');
  end if;
  select coalesce(sum(pp.amount), 0) into v_before from accounting.prepayment_periods pp
   where pp.tenant_id = p_tenant and pp.entry_id is not null;
  n := accounting.release_prepayments(p_tenant, v_through);
  select coalesce(sum(pp.amount), 0) into v_after from accounting.prepayment_periods pp
   where pp.tenant_id = p_tenant and pp.entry_id is not null;
  return jsonb_build_object('ok', true, 'agent', 'prepayment_release', 'through', v_through, 'released', n,
    'total', round(v_after - v_before, 2),
    'message', case when n = 0 then 'Nothing left to release; it was already posted'
                    else n || ' prepayment month' || case when n = 1 then '' else 's' end || ' posted through '
                      || to_char(v_through, 'FMDD Mon YYYY') end);
end;
$function$;
revoke all on function planning.approve_prepayment_release(uuid, uuid) from public, anon;
grant execute on function planning.approve_prepayment_release(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- period_lock
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.scan_period_lock(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_end date := date_trunc('month', current_date)::date - 1;
  c jsonb := accounting.close_checklist(p_tenant, v_end);
  v_month text := to_char(v_end, 'FMMonth YYYY');
begin
  total := 0;
  if coalesce((c->>'ready_to_lock')::boolean, false) then
    items := jsonb_build_array(jsonb_build_object('key', 'lock:' || to_char(v_end, 'YYYY-MM'), 'date', v_end,
      'current_lock', c->>'lock_date', 'title', 'Lock the ledger through ' || to_char(v_end, 'FMDD Mon YYYY'),
      'why', 'Every check on the ' || v_month || ' close checklist is done except the lock',
      'link', '/saas/accounting/close'));
    title := v_month || ' is ready to lock';
  else
    items := '[]'::jsonb;
    title := case when coalesce((c->>'locked')::boolean, false) then v_month || ' is already locked'
                  else v_month || ' is not ready to lock (' || (c->>'blocking') || ' blocking)' end;
  end if;
  summary := 'Proposed only when the ' || v_month || ' close checklist has nothing blocking but the lock. '
    || 'Approving checks the list again and sets the lock date to ' || to_char(v_end, 'FMDD Mon YYYY')
    || ', so nothing dated on or before it can be posted or changed. It never locks with blockers.';
  return next;
end;
$function$;
revoke all on function planning.scan_period_lock(uuid) from public, anon, authenticated;

create or replace function planning.approve_period_lock(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.cb_proposal(p_tenant, p_proposal, 'period_lock');
  it jsonb; v_end date; c jsonb; v_lock date;
begin
  select x into it from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) limit 1;
  if it is null then
    return jsonb_build_object('ok', true, 'agent', 'period_lock', 'locked', false, 'message', 'Nothing locked (skipped)');
  end if;
  v_end := (it->>'date')::date;
  select s.lock_date into v_lock from accounting.settings s where s.tenant_id = p_tenant;
  if v_lock >= v_end then
    return jsonb_build_object('ok', true, 'agent', 'period_lock', 'locked', false, 'lock_date', v_lock,
      'message', 'Already locked through ' || to_char(v_lock, 'FMDD Mon YYYY'));
  end if;
  c := accounting.close_checklist(p_tenant, v_end);
  if not coalesce((c->>'ready_to_lock')::boolean, false) then
    return jsonb_build_object('ok', false, 'status', 'failed', 'agent', 'period_lock', 'locked', false,
      'blocking', (select jsonb_agg(x->>'label') from jsonb_array_elements(c->'items') x where x->>'status' = 'blocking' and x->>'key' <> 'lock'),
      'message', 'Not locked: the close checklist has items blocking again');
  end if;
  perform accounting.set_lock_date(p_tenant, v_end);
  return jsonb_build_object('ok', true, 'agent', 'period_lock', 'locked', true, 'lock_date', v_end, 'previous_lock', v_lock,
    'message', 'Ledger locked through ' || to_char(v_end, 'FMDD Mon YYYY'));
end;
$function$;
revoke all on function planning.approve_period_lock(uuid, uuid) from public, anon;
grant execute on function planning.approve_period_lock(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- budget_overrun
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.budget_overrun_candidates(p_tenant uuid, p_today date)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with d as (
    select extract(year from p_today)::int as y, extract(month from p_today)::int as m,
      make_date(extract(year from p_today)::int, 1, 1) as ys, date_trunc('month', p_today)::date as ms,
      (p_today - make_date(extract(year from p_today)::int, 1, 1) + 1)::numeric
        / (make_date(extract(year from p_today)::int + 1, 1, 1) - make_date(extract(year from p_today)::int, 1, 1)) as y_el,
      extract(day from p_today)::numeric / extract(day from (date_trunc('month', p_today) + interval '1 month - 1 day')) as m_el
  ), per as (
    select b.id as budget_id, b.name as budget, bl.account_id, 'year' as scope, d.ys as ps, p_today as pe, d.y_el as el,
      sum(bl.amount) as budgeted, to_char(d.ys, 'YYYY') as plabel
    from accounting.budgets b join accounting.budget_lines bl on bl.budget_id = b.id, d
    where b.tenant_id = p_tenant and b.fiscal_year = d.y
    group by b.id, b.name, bl.account_id, d.ys, d.y_el
    union all
    select b.id, b.name, bl.account_id, 'month', d.ms, p_today, d.m_el, sum(bl.amount), to_char(d.ms, 'YYYY-MM')
    from d, accounting.budgets b join accounting.budget_lines bl on bl.budget_id = b.id
    where b.tenant_id = p_tenant and b.fiscal_year = d.y and bl.month = d.m
    group by b.id, b.name, bl.account_id, d.ms, d.m_el
  ), act as (
    select per.*, a.code, a.name as account,
      coalesce((select sum(l.debit - l.credit) from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
                where l.tenant_id = p_tenant and l.account_id = per.account_id and e.source_type <> 'closing'
                  and e.entry_date between per.ps and per.pe), 0) as actual
    from per join accounting.accounts a on a.id = per.account_id and a.type = 'expense'
    where per.budgeted > 0
  ), hit as (
    select act.* from act
    where act.actual > act.budgeted or (act.actual > 0.9 * act.budgeted and act.el < 0.75)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'budget:' || h.budget_id || ':' || h.account_id || ':' || h.plabel,
      'budget_id', h.budget_id, 'budget', h.budget, 'account_id', h.account_id, 'account', h.code || ' ' || h.account,
      'scope', h.scope, 'period', h.plabel, 'budgeted', round(h.budgeted, 2), 'actual', round(h.actual, 2),
      'amount', round(h.actual - h.budgeted, 2), 'pct_used', round(100 * h.actual / h.budgeted, 1),
      'pct_elapsed', round(100 * h.el, 1), 'drivers', dr.lines,
      'title', h.code || ' ' || h.account || ': ' || round(100 * h.actual / h.budgeted) || '% of ' || h.scope || ' budget used',
      'task', left('Budget ' || h.plabel || ': review ' || h.code || ' ' || h.account || ' (' || round(100 * h.actual / h.budgeted) || '% used)', 200),
      'why', 'Spent ' || round(h.actual, 2) || ' against ' || round(h.budgeted, 2) || ' budgeted (' || h.budget || ', '
        || case when h.scope = 'year' then 'year to date' else 'this month' end || ', '
        || round(100 * h.el) || '% of the period gone). '
        || case when h.actual > h.budgeted then 'Over budget by ' || round(h.actual - h.budgeted, 2) || '.'
                else 'Above 90% with under 75% of the period gone.' end
        || coalesce(' Biggest lines: ' || dr.txt || '.', ''),
      'link', '/saas/accounting/budgets', 'due_in_days', 3) order by h.actual - h.budgeted desc), '[]'::jsonb)
  from hit h
  left join lateral (
    select jsonb_agg(jsonb_build_object('entry_id', t.id, 'date', t.entry_date, 'memo', t.memo, 'amount', t.amt)) as lines,
      string_agg(to_char(t.entry_date, 'FMDD Mon') || ' ' || coalesce(nullif(t.memo, ''), 'entry') || ' ' || t.amt, '; ') as txt
    from (select e.id, e.entry_date, e.memo, round(l.debit - l.credit, 2) as amt
          from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
          where l.tenant_id = p_tenant and l.account_id = h.account_id and e.source_type <> 'closing'
            and e.entry_date between h.ps and h.pe and l.debit - l.credit > 0
          order by l.debit - l.credit desc, e.entry_date limit 3) t
  ) dr on true;
$function$;
revoke all on function planning.budget_overrun_candidates(uuid, date) from public, anon, authenticated;

create or replace function planning.scan_budget_overrun(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.budget_overrun_candidates(p_tenant, current_date);
  n := jsonb_array_length(items);
  total := coalesce((select sum(greatest((x->>'amount')::numeric, 0)) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'Spending is within budget'
                when n = 1 then '1 budget line running over' else n || ' budget lines running over' end;
  summary := 'This year''s budgets, expense accounts only: actual over 100% of budget, or over 90% with less than 75% of '
    || 'the period gone, for the year to date and for this month. Each line lists the three biggest journal lines behind it. '
    || 'Approving adds a to-do per line to review it.';
  return next;
end;
$function$;
revoke all on function planning.scan_budget_overrun(uuid) from public, anon, authenticated;

create or replace function planning.approve_budget_overrun(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.cb_proposal(p_tenant, p_proposal, 'budget_overrun');
  r jsonb;
begin
  r := planning.act_registry(p_tenant, p.items, coalesce(p.skipped, '{}'), 'budget_overrun');
  return r || jsonb_build_object('ok', true, 'agent', 'budget_overrun');
end;
$function$;
revoke all on function planning.approve_budget_overrun(uuid, uuid) from public, anon;
grant execute on function planning.approve_budget_overrun(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- budget_draft_next_year
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.budget_draft_candidates(p_tenant uuid, p_today date)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with d as (
    select extract(year from p_today)::int + 1 as ny,
      (date_trunc('month', p_today) - interval '12 months')::date as ts, date_trunc('month', p_today)::date - 1 as te,
      p_today >= make_date(extract(year from p_today)::int, 12, 31) - 60 as due
  ), acts as (
    select a.id, a.code, a.name, a.type,
      sum(case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end) as total
    from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id and a.type in ('revenue', 'expense'), d
    where l.tenant_id = p_tenant and e.source_type <> 'closing' and e.entry_date between d.ts and d.te
    group by a.id, a.code, a.name, a.type
  )
  select jsonb_build_object('year', d.ny, 'from', d.ts, 'to', d.te, 'due', d.due,
    'has_budget', exists (select 1 from accounting.budgets b where b.tenant_id = p_tenant and b.fiscal_year = d.ny),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'key', 'bdraft:' || d.ny || ':' || x.id, 'account_id', x.id, 'account', x.code || ' ' || x.name, 'type', x.type,
        'trailing_12m', round(x.total, 2), 'monthly', round(x.total / 12, 2),
        'month_12', round(x.total, 2) - 11 * round(x.total / 12, 2), 'amount', round(x.total, 2),
        'title', x.code || ' ' || x.name || ': ' || round(x.total, 2) || ' for ' || d.ny,
        'why', 'Trailing 12 months actual ' || round(x.total, 2) || ', spread flat at ' || round(x.total / 12, 2) || ' a month',
        'link', '/saas/accounting/budgets') order by x.code)
      from acts x where round(x.total / 12, 2) > 0 and round(x.total, 2) - 11 * round(x.total / 12, 2) > 0), '[]'::jsonb),
    'left_out', coalesce((select jsonb_agg(x.code || ' ' || x.name) from acts x
      where not (round(x.total / 12, 2) > 0 and round(x.total, 2) - 11 * round(x.total / 12, 2) > 0)), '[]'::jsonb))
  from d;
$function$;
revoke all on function planning.budget_draft_candidates(uuid, date) from public, anon, authenticated;

create or replace function planning.scan_budget_draft_next_year(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare c jsonb := planning.budget_draft_candidates(p_tenant, current_date); n int;
begin
  if not (c->>'due')::boolean or (c->>'has_budget')::boolean then
    items := '[]'::jsonb; total := 0;
    title := case when (c->>'has_budget')::boolean then 'A ' || (c->>'year') || ' budget already exists'
                  else 'Too early to draft the ' || (c->>'year') || ' budget' end;
  else
    items := c->'items'; n := jsonb_array_length(items);
    total := coalesce((select sum(case when x->>'type' = 'revenue' then (x->>'amount')::numeric else 0 end) from jsonb_array_elements(items) x), 0);
    title := case when n = 0 then 'No actuals to draft a ' || (c->>'year') || ' budget from'
                  else 'Draft ' || (c->>'year') || ' budget: ' || n || ' account' || case when n = 1 then '' else 's' end end;
  end if;
  summary := 'From 60 days before year end, when there is no budget for ' || (c->>'year') || ': one line per revenue and expense '
    || 'account from actuals ' || to_char((c->>'from')::date, 'FMDD Mon YYYY') || ' to ' || to_char((c->>'to')::date, 'FMDD Mon YYYY')
    || ', spread flat across 12 months, no growth added. Total shown is revenue. Approving saves it as a budget named Draft '
    || (c->>'year') || ' for you to edit.';
  return next;
end;
$function$;
revoke all on function planning.scan_budget_draft_next_year(uuid) from public, anon, authenticated;

create or replace function planning.approve_budget_draft_next_year(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.cb_proposal(p_tenant, p_proposal, 'budget_draft_next_year');
  v_year int; v_lines jsonb := '[]'::jsonb; it jsonb; m int; v_id uuid; v_existing uuid;
begin
  v_year := (select max(split_part(x->>'key', ':', 2)::int) from jsonb_array_elements(p.items) x);
  if v_year is null then
    return jsonb_build_object('ok', true, 'agent', 'budget_draft_next_year', 'message', 'Nothing to save');
  end if;
  select b.id into v_existing from accounting.budgets b where b.tenant_id = p_tenant and b.fiscal_year = v_year limit 1;
  if v_existing is not null then
    return jsonb_build_object('ok', true, 'agent', 'budget_draft_next_year', 'budget_id', v_existing, 'saved', false,
      'message', 'A ' || v_year || ' budget already exists, so no draft was saved');
  end if;
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    for m in 1..12 loop
      v_lines := v_lines || jsonb_build_object('account_id', it->>'account_id', 'month', m,
        'amount', case when m = 12 then (it->>'month_12')::numeric else (it->>'monthly')::numeric end);
    end loop;
  end loop;
  if jsonb_array_length(v_lines) = 0 then
    return jsonb_build_object('ok', true, 'agent', 'budget_draft_next_year', 'saved', false, 'message', 'Every account was skipped');
  end if;
  v_id := accounting.save_budget(p_tenant, null, 'Draft ' || v_year || ' (trailing 12 months, flat)', v_year, v_lines);
  return jsonb_build_object('ok', true, 'agent', 'budget_draft_next_year', 'saved', true, 'budget_id', v_id, 'year', v_year,
    'lines', (select count(*) from accounting.budget_lines l where l.budget_id = v_id),
    'total', (select coalesce(sum(l.amount), 0) from accounting.budget_lines l where l.budget_id = v_id),
    'message', 'Draft ' || v_year || ' budget saved from the trailing 12 months. Edit it on the Budgets page.');
end;
$function$;
revoke all on function planning.approve_budget_draft_next_year(uuid, uuid) from public, anon;
grant execute on function planning.approve_budget_draft_next_year(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- payment_plan
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.scan_payment_plan(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_cur text := accounting.base_currency(p_tenant);
  v_from text := coalesce((select t.name from public.tenants t where t.id = p_tenant), 'Accounts');
  n int;
begin
  with o as (
    select oi.customer_id, sum(oi.base_balance) filter (where oi.days > 0) as overdue, max(oi.days) as oldest,
      count(*) filter (where oi.days > 0) as invs,
      string_agg(oi.invoice_number, ', ' order by oi.due_date) filter (where oi.days > 0) as numbers
    from accounting.coll_open_items(p_tenant) oi
    where not oi.disputed
    group by oi.customer_id
    having max(oi.days) > 60
  ), s as (
    select o.*, c.name, nullif(btrim(c.email), '') as email, round(o.overdue, 2) as tot,
      round(round(o.overdue, 2) / 3, 2) as i1,
      current_date + 7 as d1, (current_date + 7 + interval '1 month')::date as d2, (current_date + 7 + interval '2 months')::date as d3
    from o join accounting.customers c on c.id = o.customer_id and c.tenant_id = p_tenant
    where not exists (select 1 from accounting.payment_promises pp where pp.tenant_id = p_tenant and pp.customer_id = o.customer_id and pp.status = 'open')
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'plan:' || s.customer_id, 'customer_id', s.customer_id, 'customer', s.name, 'email', s.email,
      'amount', s.tot, 'currency', v_cur, 'oldest_days', s.oldest, 'invoices', s.numbers,
      'instalments', jsonb_build_array(
        jsonb_build_object('no', 1, 'date', s.d1, 'amount', s.i1),
        jsonb_build_object('no', 2, 'date', s.d2, 'amount', s.i1),
        jsonb_build_object('no', 3, 'date', s.d3, 'amount', s.tot - 2 * s.i1)),
      'title', 'Payment plan for ' || s.name || ': 3 x ' || s.i1 || ' ' || v_cur,
      'why', 'Oldest invoice ' || s.oldest || ' days overdue, ' || s.tot || ' ' || v_cur || ' overdue, no promise to pay on record',
      'warning', case when s.email is null then 'No email address, so only the promise is recorded' end,
      'subject', 'Payment plan for your overdue balance of ' || s.tot || ' ' || v_cur,
      'body', 'Hello ' || s.name || ',' || chr(10) || chr(10)
        || 'Your account has ' || s.tot || ' ' || v_cur || ' overdue (invoices ' || s.numbers || '). '
        || 'To make this easier, we can split it into three payments:' || chr(10)
        || '  1. ' || s.i1 || ' ' || v_cur || ' by ' || to_char(s.d1, 'FMDD Mon YYYY') || chr(10)
        || '  2. ' || s.i1 || ' ' || v_cur || ' by ' || to_char(s.d2, 'FMDD Mon YYYY') || chr(10)
        || '  3. ' || (s.tot - 2 * s.i1) || ' ' || v_cur || ' by ' || to_char(s.d3, 'FMDD Mon YYYY') || chr(10) || chr(10)
        || 'Please reply to confirm, or let us know if another schedule works better.' || chr(10) || chr(10)
        || 'Thank you,' || chr(10) || v_from,
      'link', '/saas/accounting/customers') order by s.oldest desc), '[]'::jsonb),
    coalesce(sum(s.tot), 0)
    into items, total
  from s;
  n := jsonb_array_length(items);
  title := case when n = 0 then 'No customers need a payment plan'
                when n = 1 then '1 customer for a payment plan' else n || ' customers for a payment plan' end;
  summary := 'Customers with an invoice more than 60 days overdue (not disputed) and no open promise to pay. '
    || 'Each gets three equal instalments of the overdue balance, the first in 7 days, then monthly, and an email. '
    || 'Approving records the first instalment as a promise to pay (schedule in its note) and queues the email to '
    || 'addresses that have not unsubscribed. Invoices are not changed.';
  return next;
end;
$function$;
revoke all on function planning.scan_payment_plan(uuid) from public, anon, authenticated;

create or replace function planning.approve_payment_plan(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.cb_proposal(p_tenant, p_proposal, 'payment_plan');
  it jsonb; i1 jsonb; v_owed numeric; v_id uuid; m jsonb; v_note text;
  v_made jsonb := '[]'::jsonb; v_left jsonb := '[]'::jsonb; v_queued jsonb := '[]'::jsonb; v_sent int;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if exists (select 1 from accounting.payment_promises pp where pp.tenant_id = p_tenant
                 and pp.customer_id = (it->>'customer_id')::uuid and pp.status = 'open') then
      v_left := v_left || jsonb_build_object('customer', it->>'customer', 'reason', 'already has an open promise to pay'); continue;
    end if;
    select coalesce(sum(oi.base_balance), 0) into v_owed from accounting.coll_open_items(p_tenant) oi
     where oi.customer_id = (it->>'customer_id')::uuid;
    i1 := it->'instalments'->0;
    if round(v_owed, 2) < (i1->>'amount')::numeric or (i1->>'date')::date < current_date then
      v_left := v_left || jsonb_build_object('customer', it->>'customer', 'reason', 'balance or dates changed since'); continue;
    end if;
    select 'Payment plan: ' || string_agg((x->>'amount') || ' by ' || to_char((x->>'date')::date, 'FMDD Mon YYYY'), '; ' order by (x->>'no')::int)
      into v_note from jsonb_array_elements(it->'instalments') x;
    v_id := accounting.coll_promise_add(p_tenant, (it->>'customer_id')::uuid, (i1->>'date')::date, (i1->>'amount')::numeric,
      left(v_note || '. From the payment_plan agent.', 500));
    m := null;
    if it->>'email' is not null then
      m := planning.crm_queue_email(p_tenant, p_proposal, 'payment_plan', it->>'key', it->>'email', it->>'customer',
        it->>'subject', it->>'body');
      v_queued := v_queued || m;
    end if;
    v_made := v_made || jsonb_build_object('customer', it->>'customer', 'promise_id', v_id, 'first_amount', (i1->>'amount')::numeric,
      'first_date', i1->>'date', 'email', coalesce(m->>'status', 'no email address'));
  end loop;
  select count(*) into v_sent from jsonb_array_elements(v_queued) x where x->>'status' = 'queued';
  if jsonb_array_length(v_queued) > 0 then
    perform planning.audit(p_tenant, p_proposal, 'payment_plan', 'queued', jsonb_build_object('emails_queued', v_sent, 'queued', v_queued));
  end if;
  return jsonb_build_object('ok', true, 'agent', 'payment_plan', 'plans', jsonb_array_length(v_made), 'made', v_made, 'left', v_left,
    'emails_queued', v_sent, 'queued', v_queued,
    'message', jsonb_array_length(v_made) || ' payment plan' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' recorded as a promise to pay; ' || v_sent || case when v_sent = 1 then ' email' else ' emails' end || ' queued'
      || case when jsonb_array_length(v_left) > 0 then '; ' || jsonb_array_length(v_left) || ' changed since and left alone' else '' end || '.');
end;
$function$;
revoke all on function planning.approve_payment_plan(uuid, uuid) from public, anon;
grant execute on function planning.approve_payment_plan(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('prepayment_release', 'Accounting', 'Prepayment releases', 'owner'),
  ('period_lock', 'Accounting', 'Period lock', 'owner'),
  ('budget_overrun', 'Accounting', 'Budget overruns', 'normal'),
  ('budget_draft_next_year', 'Accounting', 'Next year''s budget', 'normal'),
  ('payment_plan', 'Accounting', 'Payment plans', 'owner')
on conflict (key) do update set sensitivity = excluded.sensitivity;

notify pgrst, 'reload schema';
