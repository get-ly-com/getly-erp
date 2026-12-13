-- 5201 Time machine replay: "what if I had..."
-- Replays the company's own history from a past date with different choices and shows where cash
-- would be today: prices higher or lower by a percent, costs cut by a percent, and customers paying
-- on their due date instead of late. Rules only, no AI. Same access as the CEO view.

create or replace function analytics.time_machine_replay(
  p_tenant uuid,
  p_from date,
  p_price_pct numeric default 0,
  p_cost_pct numeric default 0,
  p_paid_on_time boolean default false
)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_today date := current_date;
  v_sales numeric; v_costs numeric; v_cash_now numeric; v_cash_from numeric;
  v_price_effect numeric; v_cost_effect numeric;
  v_late_count int; v_late_amount numeric; v_late_days numeric; v_late_unpaid numeric;
  v_top_costs jsonb; v_late_customers jsonb;
begin
  if p_from is null or p_from >= v_today then
    raise exception 'Pick a start date before today' using errcode = '22023';
  end if;
  if v_today - p_from > 3660 then
    raise exception 'Pick a start date within the last ten years' using errcode = '22023';
  end if;
  if coalesce(p_price_pct, 0) not between -50 and 100 or coalesce(p_cost_pct, 0) not between 0 and 90 then
    raise exception 'Prices can move between -50%% and +100%%, costs can be cut by up to 90%%' using errcode = '22023';
  end if;

  select coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit end), 0),
         coalesce(sum(case when a.type = 'expense' then l.debit - l.credit end), 0)
    into v_sales, v_costs
  from accounting.journal_lines l
  join accounting.journal_entries e on e.id = l.entry_id
  join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and e.entry_date > p_from and e.entry_date <= v_today;

  v_cash_now  := (analytics.time_machine_state(p_tenant, v_today)->>'cash')::numeric;
  v_cash_from := (analytics.time_machine_state(p_tenant, p_from)->>'cash')::numeric;

  v_price_effect := round(v_sales * coalesce(p_price_pct, 0) / 100, 2);
  v_cost_effect  := round(v_costs * coalesce(p_cost_pct, 0) / 100, 2);

  -- Late payers: invoices due in the window that were paid after the due date, or are still unpaid past it.
  -- Paid on time would not change today's cash for invoices already paid (the money arrived anyway),
  -- so the cash effect is only the money still unpaid past its due date; the days are shown as the cost of waiting.
  select count(*),
         coalesce(sum(coalesce(i.base_amount, i.amount) - coalesce(i.amount_credited, 0)), 0),
         coalesce(round(avg((coalesce(i.paid_at::date, v_today) - i.due_date))::numeric, 1), 0),
         coalesce(sum(case when i.paid_at is null then coalesce(i.base_amount, i.amount) - coalesce(i.amount_credited, 0) - coalesce(i.amount_paid, 0) end), 0)
    into v_late_count, v_late_amount, v_late_days, v_late_unpaid
  from accounting.invoices i
  where i.tenant_id = p_tenant and i.due_date > p_from and i.due_date < v_today
    and coalesce(i.status, '') not in ('void', 'cancelled', 'draft')
    and coalesce(i.paid_at::date, v_today) > i.due_date;

  select coalesce(jsonb_agg(x), '[]') into v_late_customers from (
    select jsonb_build_object('customer', coalesce(i.customer_name, 'Unnamed customer'),
             'invoices', count(*),
             'amount', sum(coalesce(i.base_amount, i.amount)),
             'avg_days_late', round(avg(coalesce(i.paid_at::date, v_today) - i.due_date)::numeric, 1)) x
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.due_date > p_from and i.due_date < v_today
      and coalesce(i.status, '') not in ('void', 'cancelled', 'draft')
      and coalesce(i.paid_at::date, v_today) > i.due_date
    group by coalesce(i.customer_name, 'Unnamed customer')
    order by sum(coalesce(i.base_amount, i.amount)) desc
    limit 5
  ) t;

  select coalesce(jsonb_agg(x), '[]') into v_top_costs from (
    select jsonb_build_object('account', a.code || ' ' || a.name,
             'spent', sum(l.debit - l.credit),
             'saving', round(sum(l.debit - l.credit) * coalesce(p_cost_pct, 0) / 100, 2)) x
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.type = 'expense' and e.entry_date > p_from and e.entry_date <= v_today
    group by a.code, a.name
    having sum(l.debit - l.credit) > 0
    order by sum(l.debit - l.credit) desc
    limit 5
  ) t;

  return jsonb_build_object(
    'role', v_role,
    'base', accounting.base_currency(p_tenant),
    'from', p_from,
    'today', v_today,
    'cash_from', v_cash_from,
    'cash_now', v_cash_now,
    'sales', v_sales,
    'costs', v_costs,
    'price_pct', coalesce(p_price_pct, 0),
    'cost_pct', coalesce(p_cost_pct, 0),
    'paid_on_time', p_paid_on_time,
    'price_effect', v_price_effect,
    'cost_effect', v_cost_effect,
    'on_time_effect', case when p_paid_on_time then v_late_unpaid else 0 end,
    'cash_what_if', v_cash_now + v_price_effect + v_cost_effect + case when p_paid_on_time then v_late_unpaid else 0 end,
    'late', jsonb_build_object('invoices', v_late_count, 'amount', v_late_amount,
                               'avg_days_late', v_late_days, 'still_unpaid', v_late_unpaid,
                               'customers', v_late_customers),
    'top_costs', v_top_costs
  );
end $$;

revoke all on function analytics.time_machine_replay(uuid, date, numeric, numeric, boolean) from public, anon;
grant execute on function analytics.time_machine_replay(uuid, date, numeric, numeric, boolean) to authenticated;
