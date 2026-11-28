-- 1602: Tie-out after moving in from another system.
-- After an opening trial balance is imported (accounting.migration_import, from 118), this compares every
-- account's balance in the old system's file with the balance Getly now shows on the cut-over date, and lists
-- what does not agree: accounts that differ, accounts with a balance that were not in the file (for example
-- Opening Balance Equity 3900 or Opening Balance Clearing 1990 left over when open invoices or bills are still
-- missing), and journal entries dated on or before the cut-over that were posted after the import.
-- This is the check an accountant does by hand at the end of a migration. Rules only, no AI, read only.
-- Rebuilt from the Nov 26 "IMPORT godmode" idea (reconcile imports); the draft made ten placeholder tables in
-- public and echo-only edge functions, none of which touched the real import.
-- Additive only: one new function. Undo: supabase/rollback/1602_migration_tieout_down.sql

create or replace function accounting.migration_tieout(p_tenant uuid, p_batch uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  b accounting.migration_batches;
  v_lines jsonb;
  v_later jsonb;
  v_later_count int;
  v_not_imported int;
begin
  perform accounting.require_member(p_tenant);
  select * into b from accounting.migration_batches where id = p_batch and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  if b.dataset <> 'trial_balance' then raise exception 'A tie-out is for an imported opening trial balance'; end if;
  if b.status <> 'imported' then raise exception 'Import this trial balance first, then tie it out'; end if;

  select count(*) into v_not_imported from accounting.migration_rows
    where batch_id = p_batch and status not in ('imported', 'skipped');

  with file as (
    -- What the old system said, per account (debit positive). Rows left out because they were zero, or
    -- because the balance comes from imported open invoices or bills, still count: Getly should agree.
    select (m.resolved->>'account_id')::uuid as account_id, sum(coalesce((m.resolved->>'amount')::numeric, 0)) as amount
    from accounting.migration_rows m
    where m.batch_id = p_batch and m.status in ('imported', 'skipped') and m.resolved->>'account_id' is not null
    group by 1
  ), ledger as (
    select l.account_id, sum(l.debit - l.credit) as amount
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= b.cutover_date
    group by 1
  ), joined as (
    select coalesce(f.account_id, g.account_id) as account_id, f.amount as file_amount, coalesce(g.amount, 0) as getly_amount,
      f.account_id is not null as in_file
    from file f full join ledger g on g.account_id = f.account_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'account_id', j.account_id, 'code', a.code, 'name', a.name, 'type', a.type,
      'file_amount', j.file_amount, 'getly_amount', j.getly_amount,
      'difference', j.getly_amount - coalesce(j.file_amount, 0),
      'status', case when not j.in_file then 'not_in_file'
                     when abs(j.getly_amount - j.file_amount) < 0.005 then 'match' else 'difference' end,
      'note', case when not j.in_file and a.code = '3900' then 'Opening Balance Equity should come to zero once the trial balance and all open invoices and bills are imported'
                   when not j.in_file and a.code = '1990' then 'Opening Balance Clearing should come to zero once all open bills are imported'
                   when not j.in_file then 'Has a balance on the cut-over date but was not in the file' end
    ) order by a.code), '[]')
  into v_lines
  from joined j
  join accounting.accounts a on a.id = j.account_id and a.tenant_id = p_tenant
  where j.in_file or abs(j.getly_amount) >= 0.005;

  -- Entries dated on or before the cut-over but posted after the import: the usual reason balances move.
  -- Entries made by the imports themselves (opening balances, opening invoices and bills) are left out.
  with later as (
    select e.entry_number, e.entry_date, e.memo, e.created_at
    from accounting.journal_entries e
    where e.tenant_id = p_tenant and e.entry_date <= b.cutover_date and e.created_at > b.imported_at
      and (e.source_id is null or (
        not exists (select 1 from accounting.migration_batches x where x.tenant_id = p_tenant and x.id = e.source_id)
        and not exists (select 1 from accounting.migration_rows x where x.tenant_id = p_tenant and x.record_id = e.source_id)))
  )
  select (select count(*) from later),
    coalesce((select jsonb_agg(jsonb_build_object('entry_number', entry_number, 'entry_date', entry_date, 'memo', memo, 'created_at', created_at)
      order by created_at desc) from (select * from later order by created_at desc limit 20) t), '[]')
  into v_later_count, v_later;

  return jsonb_build_object(
    'batch', jsonb_build_object('id', b.id, 'file_name', b.file_name, 'source_system', b.source_system,
      'cutover_date', b.cutover_date, 'imported_at', b.imported_at),
    'summary', jsonb_build_object(
      'accounts', jsonb_array_length(v_lines),
      'matched', (select count(*) from jsonb_array_elements(v_lines) x where x->>'status' = 'match'),
      'differences', (select count(*) from jsonb_array_elements(v_lines) x where x->>'status' = 'difference'),
      'not_in_file', (select count(*) from jsonb_array_elements(v_lines) x where x->>'status' = 'not_in_file'),
      'total_difference', (select coalesce(sum(abs((x->>'difference')::numeric)), 0) from jsonb_array_elements(v_lines) x where x->>'status' <> 'match'),
      'rows_not_imported', v_not_imported,
      'later_entries', v_later_count,
      'tied', not exists (select 1 from jsonb_array_elements(v_lines) x where x->>'status' <> 'match')),
    'lines', v_lines,
    'later_entries', v_later);
end;
$function$;

revoke all on function accounting.migration_tieout(uuid, uuid) from public, anon;
grant execute on function accounting.migration_tieout(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
