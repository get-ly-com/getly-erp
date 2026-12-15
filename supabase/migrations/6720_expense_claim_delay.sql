-- 6720 Expense claim delay.
--
-- Staff who pay for something themselves and then wait weeks to hear back or to get their money are the ones who stop
-- claiming, or stop trusting the process. hr.expense_claims already holds every claim and its status. This reads it and
-- answers: which claims have been waiting too long, who is holding them up, and how much does the company owe its staff.
--
-- Two waits, each with a fixed limit (rules only, no AI):
--   approval   status 'submitted' and filed more than 3 days ago          (age counted from created_at)
--   repayment  status 'approved'  and approved more than 7 days ago       (age counted from decided_at, or created_at
--                                                                          when no decision date was kept)
-- A wait over twice the limit (6 and 14 days) is marked "very late". Paid, rejected, cancelled and void claims never count.
-- Approver of a waiting claim = the employee's manager; when the person has no manager (or the manager has no name on
-- record) it is "Owner or admin", the people hr.decides_for lets decide anyway. For a repayment wait the approver column
-- shows who approved it (decided_by), so you can see whose approvals are not being paid.
-- Owed to staff = every approved claim not yet paid (that is what sits in account 2510 Expenses to Reimburse), late or not.
-- Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the other CEO cards.

create or replace function analytics.ecd_limit_approval() returns int language sql immutable set search_path to '' as $$ select 3 $$;
create or replace function analytics.ecd_limit_repayment() returns int language sql immutable set search_path to '' as $$ select 7 $$;

-- Every claim still waiting, with its stage, age and who is expected to act. Base currency amounts as booked.
create or replace function analytics.ecd_waiting(p_tenant uuid, p_today date)
returns table (claim_id uuid, claim_number int, employee_id uuid, employee text, approver text, stage text,
               amount numeric, waiting_days int, limit_days int, level text)
language sql stable security definer set search_path to '' as $$
  select c.id, c.claim_number, c.employee_id,
         btrim(e.first_name || ' ' || e.last_name),
         case when c.status = 'submitted'
              then coalesce(nullif(btrim(m.first_name || ' ' || m.last_name), ''), 'Owner or admin')
              else coalesce(nullif(btrim(d.first_name || ' ' || d.last_name), ''), 'Owner or admin') end,
         case when c.status = 'submitted' then 'approval' else 'repayment' end,
         c.amount,
         x.days,
         x.lim,
         case when x.days > 2 * x.lim then 'very_late' when x.days > x.lim then 'late' else 'ok' end
    from hr.expense_claims c
    join hr.employees e on e.id = c.employee_id and e.tenant_id = p_tenant
    left join hr.employees m on m.id = e.manager_id and m.tenant_id = p_tenant
    left join hr.employees d on d.user_id = c.decided_by and d.tenant_id = p_tenant,
    lateral (select greatest(p_today - (case when c.status = 'submitted' then c.created_at else coalesce(c.decided_at, c.created_at) end)::date, 0) days,
                    case when c.status = 'submitted' then analytics.ecd_limit_approval() else analytics.ecd_limit_repayment() end lim) x
   where c.tenant_id = p_tenant and c.status in ('submitted', 'approved')
$$;

-- The whole answer for one company. No role check: callers are expense_claim_delay (checks) and the daily job.
create or replace function analytics.ecd_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_stage jsonb; v_appr jsonb; v_emp jsonb; v_worst jsonb; v_owed numeric; v_owed_late numeric;
  v_late_n int; v_late_amt numeric; v_sentence text;
begin
  select coalesce(jsonb_object_agg(s.stage, s.j), '{}'::jsonb) into v_stage
    from (select stage, jsonb_build_object(
            'count', count(*), 'amount', round(sum(amount), 2),
            'late_count', count(*) filter (where level <> 'ok'), 'late_amount', round(coalesce(sum(amount) filter (where level <> 'ok'), 0), 2),
            'very_late_count', count(*) filter (where level = 'very_late'),
            'oldest_days', max(waiting_days), 'limit_days', max(limit_days)) j
            from analytics.ecd_waiting(p_tenant, p_today) group by stage) s;

  select coalesce(sum(amount), 0), coalesce(sum(amount) filter (where level <> 'ok'), 0) into v_owed, v_owed_late
    from analytics.ecd_waiting(p_tenant, p_today) where stage = 'repayment';

  select count(*), coalesce(sum(amount), 0) into v_late_n, v_late_amt
    from analytics.ecd_waiting(p_tenant, p_today) where level <> 'ok';

  select coalesce(jsonb_agg(r order by (r->>'amount')::numeric desc), '[]'::jsonb) into v_appr
    from (select jsonb_build_object('approver', approver, 'stage', stage, 'count', count(*), 'amount', round(sum(amount), 2),
                                    'oldest_days', max(waiting_days), 'avg_days', round(avg(waiting_days), 1),
                                    'very_late', count(*) filter (where level = 'very_late')) r
            from analytics.ecd_waiting(p_tenant, p_today) where level <> 'ok'
           group by approver, stage order by sum(amount) desc limit 10) t;

  select coalesce(jsonb_agg(r order by (r->>'amount')::numeric desc), '[]'::jsonb) into v_emp
    from (select jsonb_build_object('employee', employee, 'count', count(*), 'amount', round(sum(amount), 2),
                                    'oldest_days', max(waiting_days)) r
            from analytics.ecd_waiting(p_tenant, p_today) where level <> 'ok'
           group by employee_id, employee order by sum(amount) desc limit 10) t;

  select coalesce(jsonb_agg(r order by (r->>'waiting_days')::int desc), '[]'::jsonb) into v_worst
    from (select jsonb_build_object('claim_number', claim_number, 'employee', employee, 'approver', approver, 'stage', stage,
                                    'amount', round(amount, 2), 'waiting_days', waiting_days, 'level', level) r
            from analytics.ecd_waiting(p_tenant, p_today) where level <> 'ok'
           order by waiting_days desc, amount desc limit 8) t;

  v_sentence := case
    when v_late_n = 0 and v_owed = 0 and not (v_stage ? 'approval') then 'No staff expense claims are waiting.'
    when v_late_n = 0 then 'No expense claim is waiting longer than its limit.'
    else format('%s staff expense claim%s (%s) %s waiting too long.', v_late_n, case when v_late_n = 1 then '' else 's' end,
                to_char(v_late_amt, 'FM999,999,999,990'), case when v_late_n = 1 then 'is' else 'are' end)
         || case when v_owed > 0 then format(' You owe staff %s in approved claims.', to_char(v_owed, 'FM999,999,999,990')) else '' end
  end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today,
    'limits', jsonb_build_object('approval_days', analytics.ecd_limit_approval(), 'repayment_days', analytics.ecd_limit_repayment()),
    'approval', coalesce(v_stage->'approval', '{}'::jsonb), 'repayment', coalesce(v_stage->'repayment', '{}'::jsonb),
    'owed_to_staff', round(v_owed, 2), 'owed_late', round(v_owed_late, 2),
    'late_count', v_late_n, 'late_amount', round(v_late_amt, 2),
    'by_approver', v_appr, 'by_employee', v_emp, 'worst', v_worst, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.expense_claim_delay(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ecd_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a week while any claim is over its limit.
create or replace function analytics.ecd_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct c.tenant_id from hr.expense_claims c where c.status in ('submitted', 'approved')
  loop
    begin
      g := analytics.ecd_build(t.tenant_id, current_date);
      if (g->>'late_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Staff expense claims are waiting too long', g->>'sentence',
               '/dashboard/hr/expenses#claim-delay', 'ecd:late:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ecd_limit_approval(), analytics.ecd_limit_repayment(),
  analytics.ecd_waiting(uuid, date), analytics.ecd_build(uuid, date), analytics.ecd_notify_all() from public, anon, authenticated;
revoke all on function analytics.expense_claim_delay(uuid) from public, anon;
grant execute on function analytics.expense_claim_delay(uuid) to authenticated;

select cron.schedule('expense-claim-delay-daily', '6 12 * * *', 'select analytics.ecd_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'expense-claim-delay-daily');
