-- 8000 Cost center subledger.
--
-- The "By cost center" report already gives one profit line per cost center. This adds the ledger under it: for a date
-- range, every cost center (department or branch) with its revenue, expenses and net, plus the lines nobody tagged,
-- and for one chosen cost center the account-by-account totals and the journal lines behind them.
--
--   revenue   credit minus debit on revenue accounts tagged to the cost center
--   expenses  debit minus credit on expense accounts tagged to the cost center
--   other     balance sheet lines (assets, liabilities, equity) tagged to it, counted but not in net
--   untagged  revenue and expense lines with no cost center, so the owner sees how much of profit is not split yet
--
-- Reused: accounting.journal_lines.cost_center_id (009), accounting.cost_centers, accounting.accounts,
-- accounting.journal_entries, analytics.ceo_role for access (owners, admins, accountants). Read only, no new tables.

create or replace function analytics.gl8000_subledger(p_tenant uuid, p_from date, p_to date,
                                                      p_cost_center uuid default null, p_untagged boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_detail boolean := p_cost_center is not null or coalesce(p_untagged, false);
begin
  perform analytics.ceo_role(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Pick a start date on or before the end date';
  end if;
  if p_to - p_from > 1100 then
    raise exception 'Pick a range of three years or less';
  end if;
  if p_cost_center is not null and not exists (
      select 1 from accounting.cost_centers where id = p_cost_center and tenant_id = p_tenant) then
    raise exception 'Cost center not found';
  end if;

  with l as (
    select jl.id, jl.cost_center_id cc, jl.debit, jl.credit, a.id acc, a.code, a.name acc_name, a.type,
           e.entry_number, e.entry_date, e.memo
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
       and e.entry_date between p_from and p_to
  ), per as (
    select cc,
           sum(case when type = 'revenue' then credit - debit else 0 end) rev,
           sum(case when type = 'expense' then debit - credit else 0 end) exp,
           count(*) filter (where type not in ('revenue', 'expense')) other_lines,
           count(*) lines
      from l group by cc
  ), centers as (
    select c.id, c.code, c.name, c.is_active, coalesce(p.rev, 0) rev, coalesce(p.exp, 0) exp,
           coalesce(p.other_lines, 0) other_lines, coalesce(p.lines, 0) lines
      from accounting.cost_centers c left join per p on p.cc = c.id
     where c.tenant_id = p_tenant
  ), sel as (
    select * from l
     where v_detail and ((p_cost_center is not null and cc = p_cost_center) or (p_cost_center is null and cc is null
           and type in ('revenue', 'expense')))
  )
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'from', p_from, 'to', p_to,
    'centers', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'active', is_active,
        'revenue', round(rev, 2), 'expenses', round(exp, 2), 'net', round(rev - exp, 2), 'other_lines', other_lines,
        'lines', lines) order by code) from centers), '[]'::jsonb),
    'untagged', (select jsonb_build_object('revenue', round(coalesce(rev, 0), 2), 'expenses', round(coalesce(exp, 0), 2),
        'net', round(coalesce(rev - exp, 0), 2), 'lines', coalesce(lines - other_lines, 0)) from per where cc is null),
    'tagged_share', (select case when sum(abs(rev) + abs(exp)) = 0 then null
        else round(100 * sum(abs(rev) + abs(exp)) filter (where cc is not null) / sum(abs(rev) + abs(exp)), 1) end from per),
    'accounts', case when v_detail then coalesce((select jsonb_agg(jsonb_build_object('code', code, 'name', acc_name, 'type', type,
        'debit', round(d, 2), 'credit', round(c, 2), 'net', round(d - c, 2)) order by code) from (
          select code, acc_name, type, sum(debit) d, sum(credit) c from sel group by code, acc_name, type) x), '[]'::jsonb) end,
    'lines', case when v_detail then coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', entry_number,
        'date', entry_date, 'memo', memo, 'account', code || ' ' || acc_name, 'debit', debit, 'credit', credit)
        order by entry_date desc, entry_number desc) from (
          select * from sel order by entry_date desc, entry_number desc limit 300) y), '[]'::jsonb) end,
    'line_count', case when v_detail then (select count(*) from sel) end)
  into v_out;
  return v_out;
end $$;

revoke all on function analytics.gl8000_subledger(uuid, date, date, uuid, boolean) from public, anon;
grant execute on function analytics.gl8000_subledger(uuid, date, date, uuid, boolean) to authenticated;
