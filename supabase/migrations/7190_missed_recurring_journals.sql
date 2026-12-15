-- 7190 Missed recurring journals.
--
-- Every month the same journals should land: recurring journal plans, monthly accrual templates, prepayment releases and
-- depreciation. The runners already exist (accounting.run_recurring_journals, run_accrual_templates, release_prepayments,
-- run_depreciation) and Self-closing books (5470) can call them all on one day, but it is off by default and nobody is told
-- when a month was skipped. This lists, read only, what should have been posted by today and was not, plus what is still
-- due before this month ends:
--   recurring    active plan whose next run date (accounting.recurring_date on runs_done, the runner's own rule) is on or
--                before month end and not past the plan's end date. Missed when that date has passed. Amount = plan debits.
--   accrual      active template with no accounting.accruals row for a month end since it started (last 12 months)
--   prepayment   prepayment_periods with no entry, period_end in the last 12 months or this month, prepayment active
--   depreciation active asset started by that month, not fully depreciated, with no depreciation_lines row for the month
--                (estimate = (cost - salvage) / life months). Depreciation Gaps (7290) looks at closed periods; this only
--                adds the missed-this-month view alongside the other recurring journals.
-- Reuses: the four runners' own rules and tables (no new tables, no new columns), the Self-close screen to post them,
-- analytics.ceo_role for access, crm.notifications dedupe like 6630. Report only: nothing is posted or changed.
-- Rules only, no AI.

-- The whole answer for one company. No role check: callers are missed_recurring_journals and the daily job.
create or replace function analytics.rj7190_scan(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_mstart date := date_trunc('month', p_today)::date;
  v_mend date := (date_trunc('month', p_today) + interval '1 month - 1 day')::date;
  v_from date := (date_trunc('month', p_today) - interval '12 months')::date;
  v_items jsonb; v_missed int; v_due int; v_missed_amt numeric; v_due_amt numeric; v_counts jsonb; v_sentence text;
begin
  with items as materialized (
    -- recurring journal plans: next date on or before month end
    select 'recurring'::text kind, j.name, x.d due_date,
           coalesce((select sum(coalesce(nullif(l->>'debit', '')::numeric, 0)) from jsonb_array_elements(j.lines) l), 0) amount,
           (select count(*)::int from generate_series(0, 11) g
             where accounting.recurring_date(j.start_date, j.frequency, j.runs_done + g) <= p_today
               and (j.end_date is null or accounting.recurring_date(j.start_date, j.frequency, j.runs_done + g) <= j.end_date)) periods,
           j.last_problem problem, '/dashboard/accounting/recurring-journals' link
      from accounting.recurring_journals j
      cross join lateral (select accounting.recurring_date(j.start_date, j.frequency, j.runs_done) d) x
     where j.tenant_id = p_tenant and j.is_active
       and x.d <= v_mend and (j.end_date is null or x.d <= j.end_date)
    union all
    -- accrual templates: month ends with no accrual
    select 'accrual', t.name, min(me), t.amount * count(*), count(*)::int, null, '/dashboard/accounting/period-end'
      from accounting.accrual_templates t
      cross join lateral (
        select (m + interval '1 month - 1 day')::date me
          from generate_series(greatest(date_trunc('month', t.start_month)::date, v_from), v_mstart, interval '1 month') m) s
     where t.tenant_id = p_tenant and t.active
       and not exists (select 1 from accounting.accruals a where a.template_id = t.id and a.accrual_date = s.me)
     group by t.id, t.name, t.amount
    union all
    -- prepayment releases not posted
    select 'prepayment', pr.name, min(pp.period_end), sum(pp.amount), count(*)::int, null, '/dashboard/accounting/prepayments'
      from accounting.prepayment_periods pp
      join accounting.prepayments pr on pr.id = pp.prepayment_id
     where pp.tenant_id = p_tenant and pr.status = 'active' and pp.entry_id is null
       and pp.period_end between v_from and v_mend
     group by pr.id, pr.name
    union all
    -- depreciation months not booked on assets that still have value to depreciate
    select 'depreciation', fa.name, min((m + interval '1 month - 1 day')::date),
           round((fa.cost - coalesce(fa.salvage, 0)) / nullif(fa.life_months, 0), 2) * count(*), count(*)::int, null,
           '/dashboard/accounting/assets'
      from accounting.fixed_assets fa
      cross join lateral generate_series(greatest(date_trunc('month', fa.start_date)::date, v_from), v_mstart, interval '1 month') m
     where fa.tenant_id = p_tenant and fa.status = 'active' and coalesce(fa.life_months, 0) > 0
       and fa.cost - coalesce(fa.salvage, 0) > 0
       and (select coalesce(sum(d.amount), 0) from accounting.depreciation_lines d where d.asset_id = fa.id)
           < fa.cost - coalesce(fa.salvage, 0)
       and (select count(*) from accounting.depreciation_lines d where d.asset_id = fa.id) < fa.life_months
       and not exists (select 1 from accounting.depreciation_lines d where d.asset_id = fa.id and d.period = m::date)
     group by fa.id, fa.name, fa.cost, fa.salvage, fa.life_months
  ), r as materialized (
    select i.*, case when i.due_date <= p_today then 'missed' else 'due' end status, greatest(p_today - i.due_date, 0) days_late
      from items i
  )
  select (select count(*) from r where status = 'missed'), (select count(*) from r where status = 'due'),
         (select coalesce(sum(amount), 0) from r where status = 'missed'),
         (select coalesce(sum(amount), 0) from r where status = 'due'),
         (select coalesce(jsonb_agg(jsonb_build_object(
            'kind', q.kind, 'name', q.name, 'due_date', q.due_date, 'status', q.status, 'days_late', q.days_late,
            'periods', q.periods, 'amount', round(q.amount, 2), 'problem', q.problem, 'link', q.link)
            order by q.status desc, q.days_late desc, q.amount desc), '[]'::jsonb)
            from (select * from r order by status desc, days_late desc, amount desc limit 25) q),
         (select jsonb_build_object(
            'recurring', count(*) filter (where kind = 'recurring' and status = 'missed'),
            'accrual', count(*) filter (where kind = 'accrual' and status = 'missed'),
            'prepayment', count(*) filter (where kind = 'prepayment' and status = 'missed'),
            'depreciation', count(*) filter (where kind = 'depreciation' and status = 'missed')) from r)
    into v_missed, v_due, v_missed_amt, v_due_amt, v_items, v_counts;

  v_sentence := case
    when v_missed = 0 and v_due = 0 then 'Every recurring journal, accrual, prepayment release and depreciation is posted up to date.'
    when v_missed = 0 then format('Nothing missed. %s recurring journal%s still due before %s.', v_due,
      case when v_due = 1 then ' is' else 's are' end, to_char(v_mend, 'FMDD Mon'))
    else format('%s recurring journal%s should have been posted and %s not%s.', v_missed,
      case when v_missed = 1 then '' else 's' end, case when v_missed = 1 then 'was' else 'were' end,
      case when v_due > 0 then format('; %s more due before %s', v_due, to_char(v_mend, 'FMDD Mon')) else '' end) end;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'today', p_today, 'month_end', v_mend,
    'missed_count', v_missed, 'due_count', v_due, 'missed_amount', round(v_missed_amt, 2), 'due_amount', round(v_due_amt, 2),
    'missed_by_kind', v_counts, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.missed_recurring_journals(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rj7190_scan(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month per company when something was missed.
create or replace function analytics.rj7190_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct o.tenant_id from public.tenant_members o
     where o.role = 'owner'
       and (exists (select 1 from accounting.recurring_journals j where j.tenant_id = o.tenant_id and j.is_active)
         or exists (select 1 from accounting.accrual_templates a where a.tenant_id = o.tenant_id and a.active)
         or exists (select 1 from accounting.prepayments p where p.tenant_id = o.tenant_id and p.status = 'active')
         or exists (select 1 from accounting.fixed_assets f where f.tenant_id = o.tenant_id and f.status = 'active'))
  loop
    begin
      g := analytics.rj7190_scan(t.tenant_id, current_date);
      if (g->>'missed_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s recurring journal%s not posted', g->>'missed_count', case when g->>'missed_count' = '1' then '' else 's' end),
               g->>'sentence', '/dashboard/accounting/close#missed-recurring', 'rj7190:missed:' || v_key, 'accounting'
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

revoke all on function analytics.rj7190_scan(uuid, date), analytics.rj7190_notify_all() from public, anon, authenticated;
revoke all on function analytics.missed_recurring_journals(uuid) from public, anon;
grant execute on function analytics.missed_recurring_journals(uuid) to authenticated;

select cron.schedule('missed-recurring-journals-daily', '27 14 * * *', 'select analytics.rj7190_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'missed-recurring-journals-daily');
