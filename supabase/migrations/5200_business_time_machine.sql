-- 5200 Business Time Machine
-- Rebuilds the company as it stood on any past date from its own records (ledger, invoices, bills, staff),
-- compares it with another date, and says in plain words what moved and why. Rules only, no AI.
-- Same access as the CEO view (owner, admin, accountant) via analytics.ceo_role.

create or replace function analytics.time_machine_state(p_tenant uuid, p_date date)
returns jsonb
language sql
stable security definer
set search_path to ''
as $$
  with bal as (
    select a.type, a.is_cash, coalesce(sum(l.debit - l.credit), 0) amt
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= p_date
    group by a.type, a.is_cash
  ), month as (
    select a.type, coalesce(sum(l.debit - l.credit), 0) amt
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and e.entry_date > p_date - 30 and e.entry_date <= p_date
      and a.type in ('revenue', 'expense')
    group by a.type
  ), inv as (
    select i.*, coalesce(i.invoice_date, i.created_at::date) d
    from accounting.invoices i where i.tenant_id = p_tenant
  ), open_inv as (
    select * from inv
    where d <= p_date and coalesce(status, '') not in ('void', 'cancelled', 'draft')
      and (paid_at is null or paid_at::date > p_date)
  ), open_bills as (
    select * from accounting.bills b
    where b.tenant_id = p_tenant and b.bill_date <= p_date
      and coalesce(b.status, '') not in ('void', 'cancelled', 'draft', 'paid')
  )
  select jsonb_build_object(
    'date', p_date,
    'cash', (select coalesce(sum(amt), 0) from bal where is_cash),
    'assets', (select coalesce(sum(amt), 0) from bal where type = 'asset'),
    'liabilities', (select -coalesce(sum(amt), 0) from bal where type = 'liability'),
    'revenue_30d', (select -coalesce(sum(amt), 0) from month where type = 'revenue'),
    'expenses_30d', (select coalesce(sum(amt), 0) from month where type = 'expense'),
    'owed_to_us', (select coalesce(sum(coalesce(base_amount, amount) - coalesce(amount_credited, 0)), 0) from open_inv),
    'owed_to_us_count', (select count(*) from open_inv),
    'overdue_to_us', (select coalesce(sum(coalesce(base_amount, amount) - coalesce(amount_credited, 0)), 0) from open_inv where due_date < p_date),
    'we_owe', (select coalesce(sum(coalesce(base_amount, amount)), 0) from open_bills),
    'we_owe_count', (select count(*) from open_bills),
    'staff', (select count(*) from hr.employees h
              where h.tenant_id = p_tenant and coalesce(h.start_date, h.created_at::date) <= p_date
                and (h.end_date is null or h.end_date > p_date))
  )
$$;

create or replace function analytics.time_machine(p_tenant uuid, p_then date, p_now date default current_date)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_a date := least(p_then, p_now);
  v_b date := greatest(p_then, p_now);
  v_then jsonb; v_now jsonb; v_why jsonb; v_events jsonb;
begin
  if p_then is null or p_then > current_date or p_now > current_date then
    raise exception 'Pick dates up to today' using errcode = '22023';
  end if;
  if v_b - v_a > 3660 then
    raise exception 'Pick dates no more than ten years apart' using errcode = '22023';
  end if;

  v_then := analytics.time_machine_state(p_tenant, v_a);
  v_now  := analytics.time_machine_state(p_tenant, v_b);

  -- Why: the accounts that moved most between the two dates
  select coalesce(jsonb_agg(x order by abs((x->>'change')::numeric) desc), '[]') into v_why
  from (
    select jsonb_build_object('account', a.code || ' ' || a.name, 'type', a.type,
             'change', case when a.type in ('asset', 'expense') then s.amt else -s.amt end,
             'entries', s.n) x
    from (
      select l.account_id, sum(l.debit - l.credit) amt, count(distinct l.entry_id) n
      from accounting.journal_lines l
      join accounting.journal_entries e on e.id = l.entry_id
      where l.tenant_id = p_tenant and e.entry_date > v_a and e.entry_date <= v_b
      group by l.account_id
    ) s
    join accounting.accounts a on a.id = s.account_id
    where s.amt <> 0
    order by abs(s.amt) desc
    limit 8
  ) t;

  -- What happened in between, counted
  v_events := jsonb_build_object(
    'invoices_issued', (select count(*) from accounting.invoices where tenant_id = p_tenant
                          and coalesce(invoice_date, created_at::date) > v_a and coalesce(invoice_date, created_at::date) <= v_b),
    'invoices_paid', (select count(*) from accounting.invoices where tenant_id = p_tenant
                          and paid_at::date > v_a and paid_at::date <= v_b),
    'bills_received', (select count(*) from accounting.bills where tenant_id = p_tenant
                          and bill_date > v_a and bill_date <= v_b),
    'people_joined', (select count(*) from hr.employees where tenant_id = p_tenant
                          and start_date > v_a and start_date <= v_b),
    'people_left', (select count(*) from hr.employees where tenant_id = p_tenant
                          and end_date > v_a and end_date <= v_b),
    'entries', (select count(*) from accounting.journal_entries where tenant_id = p_tenant
                          and entry_date > v_a and entry_date <= v_b)
  );

  return jsonb_build_object(
    'role', v_role,
    'base', accounting.base_currency(p_tenant),
    'then', v_then,
    'now', v_now,
    'why', v_why,
    'events', v_events
  );
end $$;

revoke all on function analytics.time_machine_state(uuid, date) from public, anon, authenticated;
revoke all on function analytics.time_machine(uuid, date, date) from public, anon;
grant execute on function analytics.time_machine(uuid, date, date) to authenticated;
