-- 8684 Close autopilot: one list of what still needs a human before a month can close.
-- Read-only. Builds on 5470 (self-closing books, off by default; owners turn it on from the close page).
-- Checks: unmatched bank lines in the period, draft invoices and bills dated in the period,
-- unbalanced journal entries in the period, non-zero suspense balances, and this company's
-- findings from the latest nightly books check (8682).

create or replace function accounting.close_exceptions(p_tenant uuid, p_period_end date)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_end date := coalesce(p_period_end, (date_trunc('month', current_date) - interval '1 day')::date);
  v_start date := date_trunc('month', v_end)::date;
  v_items jsonb := '[]'::jsonb;
  v_n bigint; v_amt numeric; v_run uuid;
begin
  perform accounting.require_member(p_tenant);

  select count(*), coalesce(sum(abs(b.amount)), 0) into v_n, v_amt
  from accounting.bank_lines b
  where b.tenant_id = p_tenant and b.status = 'unmatched' and b.line_date <= v_end;
  select v_n + count(*), v_amt + coalesce(sum(abs(f.amount)), 0) into v_n, v_amt
  from accounting.feed_transactions f
  where f.tenant_id = p_tenant and f.status = 'review' and f.txn_date <= v_end;
  if v_n > 0 then
    v_items := v_items || jsonb_build_object('key', 'bank', 'title', 'Bank lines not matched',
      'detail', v_n || ' bank lines up to month end are not matched yet.', 'count', v_n, 'amount', v_amt,
      'link', '/dashboard/accounting/banking', 'severity', 'high');
  end if;

  select count(*), coalesce(sum(i.amount), 0) into v_n, v_amt
  from accounting.invoices i
  where i.tenant_id = p_tenant and i.status = 'draft'
    and coalesce(i.invoice_date, i.created_at::date) between v_start and v_end;
  if v_n > 0 then
    v_items := v_items || jsonb_build_object('key', 'draft_invoices', 'title', 'Draft invoices in this month',
      'detail', v_n || ' invoices are still drafts. Send or delete them.', 'count', v_n, 'amount', v_amt,
      'link', '/dashboard/accounting', 'severity', 'medium');
  end if;

  select count(*), coalesce(sum(b.amount), 0) into v_n, v_amt
  from accounting.bills b
  where b.tenant_id = p_tenant and b.status = 'draft'
    and coalesce(b.bill_date, b.created_at::date) between v_start and v_end;
  if v_n > 0 then
    v_items := v_items || jsonb_build_object('key', 'draft_bills', 'title', 'Draft bills in this month',
      'detail', v_n || ' bills are still drafts. Approve or delete them.', 'count', v_n, 'amount', v_amt,
      'link', '/dashboard/accounting/bills', 'severity', 'medium');
  end if;

  select count(*), coalesce(sum(abs(d)), 0) into v_n, v_amt from (
    select sum(l.debit) - sum(l.credit) d
    from accounting.journal_entries e
    join accounting.journal_lines l on l.entry_id = e.id and l.tenant_id = p_tenant
    where e.tenant_id = p_tenant and e.entry_date between v_start and v_end
    group by e.id having abs(sum(l.debit) - sum(l.credit)) > 0.005) x;
  if v_n > 0 then
    v_items := v_items || jsonb_build_object('key', 'unbalanced', 'title', 'Journals that do not balance',
      'detail', v_n || ' entries have debits not equal to credits.', 'count', v_n, 'amount', v_amt,
      'link', '/dashboard/accounting/journal', 'severity', 'high');
  end if;

  select count(*), coalesce(sum(abs(bal)), 0) into v_n, v_amt from (
    select sum(l.debit - l.credit) bal
    from accounting.accounts a
    join accounting.journal_lines l on l.account_id = a.id and l.tenant_id = p_tenant
    join accounting.journal_entries e on e.id = l.entry_id and e.tenant_id = p_tenant and e.entry_date <= v_end
    where a.tenant_id = p_tenant and a.name ilike '%suspense%'
    group by a.id having abs(sum(l.debit - l.credit)) > 0.005) x;
  if v_n > 0 then
    v_items := v_items || jsonb_build_object('key', 'suspense', 'title', 'Money left in suspense',
      'detail', 'Suspense should be zero at month end. Move it to the right account.', 'count', v_n, 'amount', v_amt,
      'link', '/dashboard/accounting/ledger', 'severity', 'high');
  end if;

  select r.id into v_run from core.books_check_runs r order by r.ran_at desc limit 1;
  if v_run is not null then
    v_items := v_items || coalesce((
      select jsonb_agg(jsonb_build_object('key', 'check_' || f.check_key, 'title', 'Books check: ' || replace(f.check_key, '_', ' '),
        'detail', 'Found by the nightly books check.', 'count', f.count, 'amount', null, 'link', null,
        'severity', case when f.severity = 'critical' then 'high' else 'medium' end))
      from core.books_check_findings f where f.run_id = v_run and f.tenant_id = p_tenant), '[]'::jsonb);
  end if;

  return jsonb_build_object('period_start', v_start, 'period_end', v_end,
    'count', jsonb_array_length(v_items), 'items', v_items,
    'autopilot_on', coalesce((select s.enabled from accounting.self_close_settings s where s.tenant_id = p_tenant), false));
end;
$$;

revoke all on function accounting.close_exceptions(uuid, date) from public, anon;
grant execute on function accounting.close_exceptions(uuid, date) to authenticated;
