-- 6950 Staff advances.
--
-- HR > Loans (hr.staff_loans and its instalments) already records salary advances and staff loans, builds the schedule and
-- lets payroll take each instalment from pay. Its header shows what is outstanding and overdue. This answers the question
-- behind it: "is payroll actually getting the money back, and which loans need someone to act?"
--
-- Every number comes from the existing tables and from hr.loan_state (the same per-loan maths the Loans screen uses), so
-- the totals here always match that screen. No new tables. Rules only, no AI. Each active loan gets these flags:
--   not_recovered  an instalment for a month that has already passed was neither taken in a pay run nor repaid
--   leaver         the employee has left (end date on or before today) and money is still owed
--   no_schedule    the loan was paid out but has no open instalments and no recovery recorded
--   heavy          the next instalment is more than half of the employee's monthly pay (hr.loan_monthly_pay)
--   stacked        the employee has two or more active advances or loans at once
--   skipped        instalments were pushed back two or more times
-- Recovery rate = what was due in the last 3 closed months vs what was taken in approved or paid pay runs or repaid.
-- Travel and expense advances (spend.advances) are settled by expense claims, not payroll, so they are left out here.
-- HR managers only (hr.loan_role = 'hr'), like the Loans screen.

-- One row per active loan with its state and the rules
create or replace function hr.sa6950_loans(p_tenant uuid, p_today date default current_date)
returns table (loan_id uuid, loan_number int, kind text, employee_id uuid, employee text, amount numeric, issue_date date,
               outstanding numeric, overdue numeric, overdue_count int, in_draft_run numeric, recovered numeric,
               next_instalment numeric, monthly_pay numeric, left_on date, recover_from_final_pay boolean,
               skipped int, flags text[])
language sql stable security definer set search_path to '' as $$
  with l as (
    select l.*, hr.loan_state(l.id, p_today) st,
           trim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) emp, e.end_date,
           count(*) over (partition by l.employee_id) n_active
      from hr.staff_loans l
      left join hr.employees e on e.id = l.employee_id and e.tenant_id = p_tenant
     where l.tenant_id = p_tenant and l.status = 'active'),
  i as (
    select i.loan_id, coalesce(sum(i.skipped), 0)::int sk,
           (array_agg(i.amount - i.paid_amount order by i.due_month) filter (where i.status = 'due'))[1] nxt
      from hr.staff_loan_instalments i
     where i.tenant_id = p_tenant and i.loan_id in (select id from l)
     group by i.loan_id),
  x as (
    select l.*, coalesce(i.sk, 0) sk, i.nxt, hr.loan_monthly_pay(l.employee_id) pay,
           coalesce((l.st->>'outstanding')::numeric, 0) os, coalesce((l.st->>'overdue')::numeric, 0) od,
           coalesce((l.st->>'overdue_count')::int, 0) odc, coalesce((l.st->>'recovered')::numeric, 0) rec
      from l left join i on i.loan_id = l.id)
  select x.id, x.loan_number, x.kind, x.employee_id, nullif(x.emp, ''), x.amount, x.issue_date,
         x.os, x.od, x.odc, coalesce((x.st->>'in_draft_run')::numeric, 0), x.rec, x.nxt, x.pay, x.end_date,
         coalesce(x.recover_from_final_pay, false), x.sk,
         array_remove(array[
           case when x.odc > 0 then 'not_recovered' end,
           case when x.end_date is not null and x.end_date <= p_today and x.os > 0 then 'leaver' end,
           case when x.os <= 0 and x.rec <= 0 then 'no_schedule' end,
           case when x.nxt is not null and x.pay > 0 and x.nxt > x.pay / 2 then 'heavy' end,
           case when x.n_active >= 2 then 'stacked' end,
           case when x.sk >= 2 then 'skipped' end], null)
    from x
$$;

-- Due vs recovered over the last 3 closed months
create or replace function hr.sa6950_recovery(p_tenant uuid, p_today date default current_date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with m as (select date_trunc('month', p_today)::date cur),
  i as (
    select i.amount,
           i.paid_amount + case when i.status = 'deducted' and p.status in ('approved', 'paid') then i.deducted_amount else 0 end got
      from hr.staff_loan_instalments i
      join hr.staff_loans l on l.id = i.loan_id and l.tenant_id = p_tenant
      left join hr.pay_runs p on p.id = i.pay_run_id
      cross join m
     where i.tenant_id = p_tenant and i.status not in ('cancelled', 'written_off')
       and l.status in ('active', 'settled')
       and i.due_month >= (m.cur - interval '3 months')::date and i.due_month < m.cur)
  select jsonb_build_object(
    'due', round(coalesce(sum(amount), 0), 2),
    'recovered', round(coalesce(sum(least(got, amount)), 0), 2),
    'rate_pct', case when sum(amount) > 0 then round(100 * sum(least(got, amount)) / sum(amount), 1) end)
  from i
$$;

-- The whole answer for one company. No role check: callers are sa6950_staff_advances (checks) and the daily job.
create or replace function hr.sa6950_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_tot jsonb; v_rec jsonb; v_cur text; v_sentence text;
  v_os numeric; v_nr int; v_nr_amt numeric; v_lv int; v_lv_amt numeric;
begin
  select coalesce(jsonb_agg(to_jsonb(t) order by cardinality(t.flags) desc, t.overdue desc, t.outstanding desc), '[]'::jsonb),
         jsonb_build_object(
           'active', count(*),
           'outstanding', round(coalesce(sum(t.outstanding), 0), 2),
           'advances_outstanding', round(coalesce(sum(t.outstanding) filter (where t.kind = 'salary_advance'), 0), 2),
           'loans_outstanding', round(coalesce(sum(t.outstanding) filter (where t.kind <> 'salary_advance'), 0), 2),
           'people', count(distinct t.employee_id),
           'not_recovered', count(*) filter (where 'not_recovered' = any(t.flags)),
           'not_recovered_amount', round(coalesce(sum(t.overdue) filter (where 'not_recovered' = any(t.flags)), 0), 2),
           'leavers', count(*) filter (where 'leaver' = any(t.flags)),
           'leavers_amount', round(coalesce(sum(t.outstanding) filter (where 'leaver' = any(t.flags)), 0), 2),
           'no_schedule', count(*) filter (where 'no_schedule' = any(t.flags)),
           'heavy', count(*) filter (where 'heavy' = any(t.flags)),
           'stacked_people', count(distinct t.employee_id) filter (where 'stacked' = any(t.flags)),
           'skipped', count(*) filter (where 'skipped' = any(t.flags)))
    into v_rows, v_tot
    from hr.sa6950_loans(p_tenant, p_today) t;

  v_rec := hr.sa6950_recovery(p_tenant, p_today);
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_os := (v_tot->>'outstanding')::numeric;
  v_nr := (v_tot->>'not_recovered')::int; v_nr_amt := (v_tot->>'not_recovered_amount')::numeric;
  v_lv := (v_tot->>'leavers')::int; v_lv_amt := (v_tot->>'leavers_amount')::numeric;

  v_sentence := case when (v_tot->>'active')::int = 0 then 'No salary advances or staff loans are being repaid.'
    else format('%s is owed by %s %s on %s active %s.', to_char(v_os, 'FM999,999,999,990'), v_tot->>'people',
           case when (v_tot->>'people')::int = 1 then 'person' else 'people' end, v_tot->>'active',
           case when (v_tot->>'active')::int = 1 then 'advance or loan' else 'advances and loans' end)
      || case when v_nr > 0 then format(' Payroll missed %s on %s %s.', to_char(v_nr_amt, 'FM999,999,999,990'), v_nr,
                                        case when v_nr = 1 then 'loan' else 'loans' end)
              else ' Payroll is taking every instalment on time.' end
      || case when v_lv > 0 then format(' %s still owed by %s %s who left.', to_char(v_lv_amt, 'FM999,999,999,990'), v_lv,
                                        case when v_lv = 1 then 'person' else 'people' end) else '' end
    end
    || case when (v_rec->>'rate_pct') is not null
         then format(' Over the last 3 months %s%% of what was due came back.', v_rec->>'rate_pct') else '' end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'totals', v_tot, 'recovery', v_rec,
                            'loans', v_rows, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function hr.sa6950_staff_advances(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if hr.loan_role(p_tenant) <> 'hr' then
    raise exception 'Only HR managers can see staff advances' using errcode = '42501';
  end if;
  return hr.sa6950_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when payroll missed instalments or a leaver still owes money.
create or replace function hr.sa6950_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct l.tenant_id from hr.staff_loans l where l.status = 'active'
  loop
    begin
      g := hr.sa6950_build(t.tenant_id, current_date);
      if (g->'totals'->>'not_recovered')::int > 0 or (g->'totals'->>'leavers')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Staff advances not being recovered', g->>'sentence',
               '/dashboard/hr/loans#advances', 'advances:stuck:' || v_key, 'insights'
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

revoke all on function hr.sa6950_loans(uuid, date), hr.sa6950_recovery(uuid, date), hr.sa6950_build(uuid, date),
  hr.sa6950_notify_all() from public, anon, authenticated;
revoke all on function hr.sa6950_staff_advances(uuid) from public, anon;
grant execute on function hr.sa6950_staff_advances(uuid) to authenticated;

select cron.schedule('staff-advances-daily', '15 13 * * *', 'select hr.sa6950_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'staff-advances-daily');
