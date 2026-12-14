-- 5930 Payroll Anomaly Watch.
--
-- One-tap payroll (5360) already lists whose net pay moved more than a fixed 10% when it makes a run, but only at that moment, only
-- net pay, and it cannot be asked again later or for another run. This is the owner's check on any pay run, draft or already paid,
-- against the one before it, so it can be read right before approving:
--   pay_change     take-home or gross pay of a person moved by more than a named % (default 20, the caller can change it) against the
--                  previous approved or paid run. The reason words (overtime, unpaid days, loan repayment, base pay, additions) are the
--                  same ones one-tap payroll uses.
--   no_attendance  paid, but no attendance and no rota shift all month, and not on approved leave for the whole month ("ghost staff").
--                  Only checked when the company tracks time at all that month (someone has attendance or rota shifts). High when the
--                  person did have time or shifts in the 90 days before; otherwise medium (some salaried staff are never clocked).
--   terminated     paid in a run for a month that starts after their end date.
--   shared_bank    two or more paid people with the same bank account. The bank column holds the account number, or on live the
--                  encrypted value (payroll_ready reads both the same way), so the check works on either; the last four digits are
--                  only shown when the account is stored in the clear.
--   new_joiner     first pay for someone who has never been in another approved or paid run, with the amount; high if they started
--                  after the end of the month, or are paid a full month's salary for a month they joined a week or more into.
--                  Needs a previous run to compare with (otherwise everyone would be new).
-- Rules only, no AI. Read only, no new tables. Owner only (not admins or accountants): it shows everyone's pay and bank accounts.
-- The daily job tells the owners once per run when something is found in a draft run or one approved in the last 2 days.

-- The findings for one run against the previous one. Internal: no role check.
create or replace function analytics.pw_findings(p_tenant uuid, p_run uuid, p_prev uuid, p_thr numeric, p_tracked boolean)
returns table (kind text, severity text, employee_id uuid, name text, amount numeric, detail text)
language sql stable security definer set search_path to '' as $$
  with r as (select * from hr.pay_runs where id = p_run and tenant_id = p_tenant),
  tgt as (
    select l.*, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) as nm, e.start_date, e.end_date,
           c.amount as comp_amount, c.pay_type as comp_type,
           nullif(btrim(coalesce(to_jsonb(p)->>'iban', to_jsonb(p)->>'iban_enc', '')), '') as bank,
           (to_jsonb(p)->>'iban') is not null as bank_plain
      from hr.pay_lines l
      join hr.employees e on e.id = l.employee_id
      left join hr.payroll_profiles p on p.employee_id = l.employee_id
      left join hr.compensation c on c.employee_id = l.employee_id
     where l.run_id = p_run and l.tenant_id = p_tenant
  )
  -- 1. pay moved more than the named %
  select 'pay_change'::text,
         case when greatest(abs(coalesce(x.pn, 0)), abs(coalesce(x.pg, 0))) >= 2 * p_thr then 'high' else 'medium' end,
         t.employee_id, t.nm, t.net - o.net,
         format('Take-home %s, was %s (%s%%). Gross %s, was %s (%s%%).%s',
                to_char(t.net, 'FM999,999,999,990.00'), to_char(o.net, 'FM999,999,999,990.00'), coalesce(to_char(round(x.pn), 'FMS999990'), 'n/a'),
                to_char(t.gross, 'FM999,999,999,990.00'), to_char(o.gross, 'FM999,999,999,990.00'), coalesce(to_char(round(x.pg), 'FMS999990'), 'n/a'),
                coalesce(' Because of: ' || nullif(concat_ws(', ',
                  case when t.overtime_amount <> o.overtime_amount then 'overtime' end,
                  case when t.unpaid_deduction <> o.unpaid_deduction then 'unpaid days' end,
                  case when t.loan_deduction <> o.loan_deduction then 'loan repayment' end,
                  case when t.base_pay <> o.base_pay then 'base pay' end,
                  case when t.additions <> o.additions then 'additions' end), '') || '.', ''))
    from tgt t
    join hr.pay_lines o on o.run_id = p_prev and o.employee_id = t.employee_id,
    lateral (select case when o.net > 0 then 100 * (t.net - o.net) / o.net end as pn,
                    case when o.gross > 0 then 100 * (t.gross - o.gross) / o.gross end as pg) x
   where p_prev is not null and (abs(coalesce(x.pn, 0)) > p_thr or abs(coalesce(x.pg, 0)) > p_thr)
  union all
  -- 2. paid, but no attendance and no rota shift all month
  select 'no_attendance',
         case when exists (select 1 from hr.attendance a where a.employee_id = t.employee_id and a.work_date >= r.period_start - 90 and a.work_date < r.period_start)
                or exists (select 1 from hr.rota_shifts s where s.employee_id = t.employee_id and s.shift_date >= r.period_start - 90 and s.shift_date < r.period_start)
              then 'high' else 'medium' end,
         t.employee_id, t.nm, t.net,
         format('Paid %s, but no attendance and no rota shift between %s and %s.', to_char(t.net, 'FM999,999,999,990.00'),
                to_char(r.period_start, 'FMDD Mon'), to_char(r.period_end, 'FMDD Mon YYYY'))
    from tgt t, r
   where p_tracked and t.net > 0 and not (t.end_date is not null and t.end_date < r.period_start)
     and not exists (select 1 from hr.attendance a where a.employee_id = t.employee_id and a.work_date between r.period_start and r.period_end)
     and not exists (select 1 from hr.rota_shifts s where s.employee_id = t.employee_id and s.shift_date between r.period_start and r.period_end)
     and not exists (select 1 from hr.leave_requests lv where lv.employee_id = t.employee_id and lv.status = 'approved'
                        and lv.start_date <= r.period_start and lv.end_date >= r.period_end)
  union all
  -- 3. paid for a month that starts after they left
  select 'terminated', 'high', t.employee_id, t.nm, t.net,
         format('Left on %s, but paid %s for %s.', to_char(t.end_date, 'FMDD Mon YYYY'), to_char(t.net, 'FM999,999,999,990.00'),
                to_char(r.period_start, 'FMMonth YYYY'))
    from tgt t, r
   where t.end_date is not null and t.end_date < r.period_start and (t.net > 0 or t.gross > 0)
  union all
  -- 4. one bank account, several people
  select 'shared_bank', 'high', null::uuid, string_agg(g.nm, ' and ' order by g.nm), sum(g.net),
         format('%s people are paid into the same bank account%s: %s.', count(*),
                case when bool_and(g.bank_plain) then ' (ending ' || right(max(g.bank), 4) || ')' else '' end,
                string_agg(g.nm || ' ' || to_char(g.net, 'FM999,999,999,990.00'), ', ' order by g.nm))
    from (select t.nm, t.net, t.bank_plain, upper(regexp_replace(t.bank, '\s', '', 'g')) as bank,
                 count(*) over (partition by upper(regexp_replace(t.bank, '\s', '', 'g'))) as n
            from tgt t where t.bank is not null and t.net > 0) g
   where g.n > 1
   group by g.bank
  union all
  -- 5. first pay
  select 'new_joiner',
         case when t.start_date > r.period_end
                or (t.comp_type = 'salary' and t.start_date > r.period_start + 6 and t.start_date <= r.period_end
                    and coalesce(t.comp_amount, 0) > 0 and t.base_pay >= round(t.comp_amount / 12, 2))
              then 'high' else 'medium' end,
         t.employee_id, t.nm, t.net,
         format('First pay, %s. Started %s.%s', to_char(t.net, 'FM999,999,999,990.00'), to_char(t.start_date, 'FMDD Mon YYYY'),
                case when t.start_date > r.period_end then ' That is after the end of this pay period.'
                     when t.comp_type = 'salary' and t.start_date > r.period_start + 6 and coalesce(t.comp_amount, 0) > 0
                          and t.base_pay >= round(t.comp_amount / 12, 2) then ' A full month of salary is being paid for a part month.'
                     else '' end)
    from tgt t, r
   where p_prev is not null and t.net > 0
     and not exists (select 1 from hr.pay_lines pl join hr.pay_runs pr on pr.id = pl.run_id
                      where pl.employee_id = t.employee_id and pr.id <> p_run and pr.status in ('approved', 'paid'))
$$;

-- The whole answer for one company. No role check: callers are payroll_watch (checks) and the daily job.
create or replace function analytics.pw_build(p_tenant uuid, p_run uuid default null, p_threshold numeric default 20)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_thr numeric := least(greatest(coalesce(p_threshold, 20), 1), 500);
  r hr.pay_runs; v hr.pay_runs;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_tracked boolean; v_found jsonb; v_counts jsonb; v_total int; v_high int; v_sentence text; v_what text;
begin
  if p_run is not null then
    select * into r from hr.pay_runs where id = p_run and tenant_id = p_tenant and status <> 'void';
    if not found then raise exception 'Pay run not found'; end if;
  else
    select * into r from hr.pay_runs where tenant_id = p_tenant and status = 'draft' order by period_start desc limit 1;
    if not found then
      select * into r from hr.pay_runs where tenant_id = p_tenant and status <> 'void' order by period_start desc limit 1;
    end if;
  end if;
  if r.id is null then
    return jsonb_build_object('currency', v_cur, 'run', null, 'previous', null, 'threshold_pct', v_thr, 'findings', '[]'::jsonb,
      'counts', '{}'::jsonb, 'total', 0, 'high', 0, 'time_tracked', false, 'sentence', 'There is no pay run to check yet.');
  end if;

  select * into v from hr.pay_runs
   where tenant_id = p_tenant and status in ('approved', 'paid') and period_start < r.period_start and id <> r.id
   order by period_start desc limit 1;

  v_tracked := exists (select 1 from hr.attendance a where a.tenant_id = p_tenant and a.work_date between r.period_start and r.period_end)
            or exists (select 1 from hr.rota_shifts s where s.tenant_id = p_tenant and s.shift_date between r.period_start and r.period_end);

  with fs as materialized (select * from analytics.pw_findings(p_tenant, r.id, v.id, v_thr, v_tracked))
  select coalesce((select jsonb_agg(jsonb_build_object('kind', f.kind, 'severity', f.severity, 'employee_id', f.employee_id, 'name', f.name,
                                                       'amount', round(f.amount, 2), 'detail', f.detail)
                                    order by (f.severity = 'high') desc, abs(f.amount) desc) from fs f), '[]'::jsonb),
         coalesce((select jsonb_object_agg(k.kind, k.n) from (select kind, count(*)::int n from fs group by kind) k), '{}'::jsonb),
         (select count(*)::int from fs), (select count(*)::int from fs where severity = 'high')
    into v_found, v_counts, v_total, v_high;

  v_what := format('run %s (%s)', r.run_number, to_char(r.period_start, 'FMMonth YYYY'));
  v_sentence := case
    when v_total = 0 and v.id is null then format('Nothing unusual in %s. There is no earlier approved run to compare it with.', v_what)
    when v_total = 0 then format('Nothing unusual in %s compared with run %s.', v_what, v.run_number)
    else format('%s thing%s to check in %s%s.', v_total, case when v_total = 1 then '' else 's' end, v_what,
                case when r.status = 'draft' then ' before you approve it' else '' end) ||
         case when v_high > 0 then format(' %s of them %s serious.', v_high, case when v_high = 1 then 'is' else 'are' end) else '' end
    end;

  return jsonb_build_object(
    'currency', v_cur, 'threshold_pct', v_thr, 'time_tracked', v_tracked,
    'run', jsonb_build_object('id', r.id, 'run_number', r.run_number, 'status', r.status, 'period_start', r.period_start,
                              'period_end', r.period_end, 'net', r.net, 'people', (select count(*) from hr.pay_lines where run_id = r.id)),
    'previous', case when v.id is not null then jsonb_build_object('id', v.id, 'run_number', v.run_number, 'period_start', v.period_start, 'net', v.net) end,
    'findings', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_found) x limit 60) s),
    'counts', v_counts, 'total', v_total, 'high', v_high, 'sentence', v_sentence);
end $$;

-- What the card calls: the owner only
create or replace function analytics.payroll_watch(p_tenant uuid, p_run uuid default null, p_threshold numeric default 20)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if access.base_role(p_tenant, (select auth.uid())) is distinct from 'owner' then
    raise exception 'Only the owner can see the payroll watch' using errcode = '42501';
  end if;
  return analytics.pw_build(p_tenant, p_run, p_threshold);
end $$;

-- Daily: tell the owners once per run when a draft run (or one approved in the last 2 days) has something to check.
create or replace function analytics.payroll_watch_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0;
begin
  for t in
    select distinct pr.tenant_id, pr.id as run_id
      from hr.pay_runs pr
     where (pr.status = 'draft' or (pr.status = 'approved' and pr.approved_at >= now() - interval '2 days'))
       and exists (select 1 from public.tenant_members m where m.tenant_id = pr.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.pw_build(t.tenant_id, t.run_id, 20);
      if (g->>'total')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when (g->>'high')::int > 0 then 'Payroll needs a look before it is paid' else 'Payroll has changes worth checking' end,
               g->>'sentence', '/dashboard/hr/payroll/' || t.run_id, 'payrollwatch:' || t.run_id, 'insights'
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

revoke all on function analytics.pw_findings(uuid, uuid, uuid, numeric, boolean), analytics.pw_build(uuid, uuid, numeric),
  analytics.payroll_watch_notify_all() from public, anon, authenticated;
revoke all on function analytics.payroll_watch(uuid, uuid, numeric) from public, anon;
grant execute on function analytics.payroll_watch(uuid, uuid, numeric) to authenticated;

select cron.schedule('payroll-watch-daily', '6 8 * * *', 'select analytics.payroll_watch_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'payroll-watch-daily');
