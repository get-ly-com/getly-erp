-- 1644: month-end close checklist built from the books, and the Brain "close" agent upgraded to use it.
--
-- accounting.close_checklist(p_tenant, p_period_end) returns one row per check for the month that ends on
-- (or contains) p_period_end. Every number is read from the ledger and the documents; nothing is estimated.
-- Each item: key, label, status (done | blocking | not_applicable), count, amount, detail, link.
--
-- Checks:
--   bank_rec:<account>   each bank account (cash account with bank lines or a past reconciliation) reconciled to period end
--   bank_lines           bank lines dated on or before period end that are still unmatched
--   draft_invoices       draft invoices dated in the period
--   draft_bills          draft bills dated in the period
--   prepayments          prepayment releases due by period end that are not posted
--   accruals             active monthly accrual templates with no accrual posted in the period
--   vat                  VAT on the period's invoices, credit notes and bills = movement on the tax account from them
--   receivables          open invoices at period end = Accounts Receivable control (1200) at period end
--   payables             open bills at period end = Accounts Payable control (2000) at period end
--   lock                 ledger locked through period end (the final step; only blocks once everything else is done)
--
-- The Brain "close" agent is registered in planning.agent_registry, so planning.run_agent uses planning.scan_close:
-- the proposal lists only what is blocking the close. Approving adds a to-do per blocker (planning.act_registry).
-- Additive only: new functions and one registry row. Undo: supabase/rollback/1644_close_checklist_down.sql

create or replace function accounting.close_checklist(p_tenant uuid, p_period_end date)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_start date := date_trunc('month', coalesce(p_period_end, current_date))::date;
  v_end date := (date_trunc('month', coalesce(p_period_end, current_date)) + interval '1 month')::date - 1;
  v_items jsonb := '[]'::jsonb;
  v_lock date;
  v_period accounting.close_periods;
  v_tax uuid;
  n int; amt numeric; a2 numeric; gl numeric; sub numeric;
  r record;
  v_blocking int; v_ready boolean;
begin
  perform accounting.require_member(p_tenant);
  select lock_date into v_lock from accounting.settings where tenant_id = p_tenant;
  select * into v_period from accounting.close_periods where tenant_id = p_tenant and period_month = v_start;

  -- 1. Each bank account reconciled to period end
  for r in
    select a.id, a.code, a.name,
      (select max(x.statement_date) from accounting.reconciliations x where x.tenant_id = p_tenant and x.account_id = a.id) as last_rec,
      (select count(*) from accounting.bank_lines b where b.tenant_id = p_tenant and b.account_id = a.id and b.line_date <= v_end) as lines,
      round(accounting.account_balance_at(p_tenant, a.code, v_end), 2) as book
    from accounting.accounts a
    where a.tenant_id = p_tenant and a.is_cash
      and (exists (select 1 from accounting.bank_lines b where b.tenant_id = p_tenant and b.account_id = a.id)
        or exists (select 1 from accounting.reconciliations x where x.tenant_id = p_tenant and x.account_id = a.id))
    order by a.code
  loop
    v_items := v_items || jsonb_build_object(
      'key', 'bank_rec:' || r.id, 'group', 'bank', 'label', 'Reconcile ' || r.code || ' ' || r.name,
      'status', case when r.lines = 0 and r.last_rec is null then 'not_applicable'
                     when r.last_rec >= v_end then 'done' else 'blocking' end,
      'count', r.lines, 'amount', r.book,
      'detail', case when r.last_rec is null then 'Never reconciled. Book balance at period end ' || r.book
                     when r.last_rec >= v_end then 'Reconciled to ' || to_char(r.last_rec, 'FMDD Mon YYYY')
                     else 'Last reconciled to ' || to_char(r.last_rec, 'FMDD Mon YYYY') || '. Book balance at period end ' || r.book end,
      'last_reconciled', r.last_rec, 'link', '/saas/accounting/banking');
  end loop;

  -- 2. Unmatched bank lines up to period end
  select count(*), coalesce(sum(abs(b.amount)), 0) into n, amt
  from accounting.bank_lines b where b.tenant_id = p_tenant and b.status = 'unmatched' and b.line_date <= v_end;
  v_items := v_items || jsonb_build_object('key', 'bank_lines', 'group', 'bank', 'label', 'Unmatched bank lines',
    'status', case when n > 0 then 'blocking'
                   when exists (select 1 from accounting.bank_lines b where b.tenant_id = p_tenant and b.line_date <= v_end) then 'done'
                   else 'not_applicable' end,
    'count', n, 'amount', amt,
    'detail', case when n > 0 then n || ' bank line' || case when n = 1 then '' else 's' end || ' dated on or before period end not matched to the ledger'
                   else 'Every bank line up to period end is matched' end,
    'link', '/saas/accounting/banking');

  -- 3. Draft invoices dated in the period
  select count(*), coalesce(sum(coalesce(i.base_amount, i.amount)), 0) into n, amt
  from accounting.invoices i where i.tenant_id = p_tenant and i.status = 'draft'
    and coalesce(i.invoice_date, i.created_at::date) between v_start and v_end;
  v_items := v_items || jsonb_build_object('key', 'draft_invoices', 'group', 'documents', 'label', 'Draft invoices dated in the period',
    'status', case when n > 0 then 'blocking' else 'done' end, 'count', n, 'amount', amt,
    'detail', case when n > 0 then n || ' draft invoice' || case when n = 1 then ' is' else 's are' end || ' not in the ledger yet. Send or delete ' || case when n = 1 then 'it' else 'them' end
                   else 'No draft invoices in the period' end,
    'link', '/saas/accounting');

  -- 4. Draft bills dated in the period
  select count(*), coalesce(sum(coalesce(b.base_amount, b.amount)), 0) into n, amt
  from accounting.bills b where b.tenant_id = p_tenant and b.status = 'draft' and b.bill_date between v_start and v_end;
  v_items := v_items || jsonb_build_object('key', 'draft_bills', 'group', 'documents', 'label', 'Draft bills dated in the period',
    'status', case when n > 0 then 'blocking' else 'done' end, 'count', n, 'amount', amt,
    'detail', case when n > 0 then n || ' draft bill' || case when n = 1 then ' is' else 's are' end || ' not in the ledger yet. Approve or delete ' || case when n = 1 then 'it' else 'them' end
                   else 'No draft bills in the period' end,
    'link', '/saas/accounting/bills');

  -- 5. Prepayment releases due by period end and not posted
  select count(*), coalesce(sum(pp.amount), 0) into n, amt
  from accounting.prepayment_periods pp join accounting.prepayments p on p.id = pp.prepayment_id
  where pp.tenant_id = p_tenant and p.status = 'active' and pp.entry_id is null and pp.period_end <= v_end;
  v_items := v_items || jsonb_build_object('key', 'prepayments', 'group', 'adjustments', 'label', 'Prepayment releases due',
    'status', case when n > 0 then 'blocking'
                   when exists (select 1 from accounting.prepayments p where p.tenant_id = p_tenant) then 'done'
                   else 'not_applicable' end,
    'count', n, 'amount', amt,
    'detail', case when n > 0 then n || ' monthly release' || case when n = 1 then '' else 's' end || ' due by period end not posted'
                   else 'Nothing due' end,
    'link', '/saas/accounting/prepayments');

  -- 6. Monthly accruals not posted for the period
  select count(*), coalesce(sum(t.amount), 0) into n, amt
  from accounting.accrual_templates t
  where t.tenant_id = p_tenant and t.active and t.start_month <= v_end
    and not exists (select 1 from accounting.accruals a where a.tenant_id = p_tenant and a.template_id = t.id
                    and a.accrual_date between v_start and v_end);
  v_items := v_items || jsonb_build_object('key', 'accruals', 'group', 'adjustments', 'label', 'Monthly accruals',
    'status', case when n > 0 then 'blocking'
                   when exists (select 1 from accounting.accrual_templates t where t.tenant_id = p_tenant and t.active and t.start_month <= v_end) then 'done'
                   else 'not_applicable' end,
    'count', n, 'amount', amt,
    'detail', case when n > 0 then n || ' active accrual template' || case when n = 1 then ' has' else 's have' end || ' nothing posted for the period'
                   else 'Nothing due' end,
    'link', '/saas/accounting/prepayments');

  -- 7. VAT for the period ties to the ledger (tax account 2100, entries from invoices, credit notes and bills)
  v_tax := accounting.account_by_code(p_tenant, '2100');
  select coalesce(sum(case when v.side = 'sales' then v.vat else -v.vat end), 0), count(distinct v.source_id)
    into amt, n
  from accounting.vat_return_lines(p_tenant, v_start, v_end) v;
  select coalesce(sum(l.credit - l.debit), 0) into gl
  from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
  where l.tenant_id = p_tenant and l.account_id = v_tax and e.entry_date between v_start and v_end
    and e.source_type in ('invoice', 'credit_note', 'bill');
  a2 := round(amt - gl, 2);
  v_items := v_items || jsonb_build_object('key', 'vat', 'group', 'tax', 'label', 'VAT ties to the ledger',
    'status', case when v_tax is null or (amt = 0 and gl = 0) then 'not_applicable' when a2 = 0 then 'done' else 'blocking' end,
    'count', n, 'amount', a2, 'vat_return', round(amt, 2), 'ledger', round(gl, 2),
    'detail', case when v_tax is null then 'No tax account (2100) in the chart of accounts'
                   when amt = 0 and gl = 0 then 'No VAT on the period''s documents'
                   when a2 = 0 then 'Net VAT ' || round(amt, 2) || ' on the return equals the tax account'
                   else 'Return shows net VAT ' || round(amt, 2) || ', the tax account moved ' || round(gl, 2) || ' from the same documents. Difference ' || a2 end,
    'link', '/saas/accounting/tax-returns');

  -- 8. Receivables subledger = AR control at period end
  gl := round(accounting.account_balance_at(p_tenant, '1200', v_end), 2);
  sub := round(
      (select coalesce(sum(coalesce(i.base_amount, i.amount)), 0) from accounting.invoices i
        where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and coalesce(i.invoice_date, i.created_at::date) <= v_end)
    - (select coalesce(sum(coalesce(p.control_amount, p.base_amount, p.amount)), 0) from accounting.payments p
        join accounting.invoices i on i.id = p.invoice_id
        where p.tenant_id = p_tenant and p.voided_at is null and p.payment_date <= v_end and i.status <> 'void')
    - (select coalesce(sum(coalesce(c.base_amount, c.amount)), 0) from accounting.credit_notes c
        where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date <= v_end), 2);
  v_items := v_items || jsonb_build_object('key', 'receivables', 'group', 'subledgers', 'label', 'Receivables match the control account',
    'status', case when gl = 0 and sub = 0 then 'not_applicable' when gl = sub then 'done' else 'blocking' end,
    'count', null, 'amount', gl - sub, 'subledger', sub, 'ledger', gl,
    'detail', case when gl = sub then 'Open invoices ' || sub || ' = Accounts Receivable ' || gl
                   else 'Open invoices ' || sub || ', Accounts Receivable ' || gl || '. Difference ' || (gl - sub) end,
    'link', '/saas/accounting/customers');

  -- 9. Payables subledger = AP control at period end
  gl := round(-accounting.account_balance_at(p_tenant, '2000', v_end), 2);
  sub := round(
      (select coalesce(sum(coalesce(b.base_amount, b.amount)), 0) from accounting.bills b
        where b.tenant_id = p_tenant and b.status not in ('draft', 'void') and b.bill_date <= v_end)
    - (select coalesce(sum(coalesce(p.control_amount, p.base_amount, p.amount)), 0) from accounting.payments p
        where p.tenant_id = p_tenant and p.bill_id is not null and p.voided_at is null and p.payment_date <= v_end)
    - (select coalesce(sum(coalesce(c.base_amount, c.amount)), 0) from accounting.vendor_credits c
        where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date <= v_end), 2);
  v_items := v_items || jsonb_build_object('key', 'payables', 'group', 'subledgers', 'label', 'Payables match the control account',
    'status', case when gl = 0 and sub = 0 then 'not_applicable' when gl = sub then 'done' else 'blocking' end,
    'count', null, 'amount', gl - sub, 'subledger', sub, 'ledger', gl,
    'detail', case when gl = sub then 'Open bills ' || sub || ' = Accounts Payable ' || gl
                   else 'Open bills ' || sub || ', Accounts Payable ' || gl || '. Difference ' || (gl - sub) end,
    'link', '/saas/accounting/vendors');

  -- 10. Period lock (final step)
  select count(*) into v_blocking from jsonb_array_elements(v_items) x where x->>'status' = 'blocking';
  v_ready := v_blocking = 0;
  v_items := v_items || jsonb_build_object('key', 'lock', 'group', 'lock', 'label', 'Lock the period',
    'status', case when v_lock >= v_end then 'done' when v_ready then 'blocking' else 'not_applicable' end,
    'count', null, 'amount', null, 'lock_date', v_lock,
    'detail', case when v_lock >= v_end then 'Ledger locked through ' || to_char(v_lock, 'FMDD Mon YYYY')
                   when v_ready then 'Everything else is done. Lock the ledger through ' || to_char(v_end, 'FMDD Mon YYYY')
                   else 'Locked through ' || coalesce(to_char(v_lock, 'FMDD Mon YYYY'), 'no date yet') || '. Lock once the items above are done' end,
    'link', '/saas/accounting/close');

  select count(*) into v_blocking from jsonb_array_elements(v_items) x where x->>'status' = 'blocking';
  return jsonb_build_object(
    'period_start', v_start, 'period_end', v_end, 'currency', accounting.base_currency(p_tenant),
    'lock_date', v_lock, 'locked', coalesce(v_lock >= v_end, false),
    'close_status', v_period.status,
    'blocking', v_blocking,
    'ready_to_lock', v_ready and not coalesce(v_lock >= v_end, false),
    'items', v_items);
end;
$function$;

revoke all on function accounting.close_checklist(uuid, date) from public, anon;
grant execute on function accounting.close_checklist(uuid, date) to authenticated;

-- Brain "close" agent: what is blocking last month's close
create or replace function planning.scan_close(p_tenant uuid)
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
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'close:' || to_char(v_end, 'YYYY-MM') || ':' || (x->>'key'),
      'kind', x->>'key', 'label', x->>'label', 'detail', x->>'detail', 'date', v_end,
      'amount', (x->>'amount')::numeric, 'count', (x->>'count')::int, 'link', x->>'link',
      'title', (x->>'label') || ' (' || v_month || ')', 'why', x->>'detail',
      'task', left(v_month || ' close: ' || (x->>'label'), 200), 'due_in_days', 1)), '[]'::jsonb),
    count(*)
    into items, total
  from jsonb_array_elements(c->'items') x where x->>'status' = 'blocking';
  title := case when total = 0 then v_month || ' is closed'
                when total = 1 and items->0->>'kind' = 'lock' then v_month || ' is ready to lock'
                when total = 1 then '1 thing blocking the ' || v_month || ' close'
                else total || ' things blocking the ' || v_month || ' close' end;
  summary := 'Checked from the books for the month ending ' || to_char(v_end, 'FMDD Mon YYYY')
    || ': bank accounts reconciled to month end, unmatched bank lines, draft invoices and bills dated in the month, prepayments and accruals due, '
    || 'VAT against the tax account, receivables and payables against their control accounts, and the period lock. '
    || 'Only what is blocking is listed; each opens where it is fixed. Approving adds a to-do for each.';
  return next;
end;
$function$;

revoke all on function planning.scan_close(uuid) from public, anon, authenticated;

insert into planning.agent_registry (key, module, name) values ('close', 'Accounting', 'Month-end close')
on conflict do nothing;

notify pgrst, 'reload schema';
