-- 8082 Payroll outlook: analytics of past pay runs and a forecast of the months ahead.
--
-- Past: the last 12 approved or paid runs with gross, take-home, employer costs, total cost, headcount, average pay,
-- overtime share and the change against the run before. Plain notes (rules, no AI) point at what stands out:
--   * total cost up or down 10% or more against the run before
--   * overtime above 10% of gross
--   * employer costs moved by 3 points or more as a share of gross
-- Forecast: for each of the next 1-12 months, everyone employed that month (start and end dates respected) at their pay
-- rate (salary / 12, or hourly x hours a week x 52 / 12), plus overtime at the average share of the last 3 runs, plus
-- employer costs at the average share of the last 3 runs. Each month carries a "Why?" line showing how it was built.
-- Read only. Only people who can run payroll.

create or replace function hr.payroll_outlook(p_tenant uuid, p_months int default 6)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_months int := least(greatest(coalesce(p_months, 6), 1), 12);
        v_ot numeric; v_er numeric; v_hist jsonb; v_fc jsonb; v_notes jsonb := '[]'::jsonb; r record; p_cost numeric := 0; p_gross numeric := 0; p_er numeric := 0; p_head bigint := 0; v_first boolean := true;
begin
  perform hr.require_payroll(p_tenant);

  -- Past runs, oldest first so each can compare with the one before
  v_hist := '[]'::jsonb;
  for r in
    select x.* from (
      select p.id, p.run_number, p.period_start, p.gross, p.net, p.employer_costs, p.gross + p.employer_costs as total_cost,
             (select count(*) from hr.pay_lines l where l.run_id = p.id) as headcount,
             (select coalesce(sum(l.overtime_amount), 0) from hr.pay_lines l where l.run_id = p.id) as overtime
        from hr.pay_runs p where p.tenant_id = p_tenant and p.status in ('approved', 'paid')
       order by p.period_start desc limit 12) x
    order by x.period_start
  loop
    v_hist := v_hist || jsonb_build_object(
      'run_id', r.id, 'run_number', r.run_number, 'month', r.period_start, 'gross', r.gross, 'net', r.net,
      'employer_costs', r.employer_costs, 'total_cost', r.total_cost, 'headcount', r.headcount,
      'average_gross', case when r.headcount > 0 then round(r.gross / r.headcount, 2) end,
      'overtime', r.overtime, 'overtime_share', case when r.gross > 0 then round(100 * r.overtime / r.gross, 1) end,
      'change', case when not v_first and p_cost > 0 then round(100 * (r.total_cost - p_cost) / p_cost, 1) end);
    if not v_first and p_cost > 0 and abs(r.total_cost - p_cost) >= 0.10 * p_cost then
      v_notes := v_notes || jsonb_build_object('month', r.period_start, 'level', 'watch',
        'text', format('Total cost %s by %s%% against the run before (%s people, was %s).',
                       case when r.total_cost > p_cost then 'rose' else 'fell' end,
                       round(abs(100 * (r.total_cost - p_cost) / p_cost), 1), r.headcount, p_head));
    end if;
    if r.gross > 0 and r.overtime > 0.10 * r.gross then
      v_notes := v_notes || jsonb_build_object('month', r.period_start, 'level', 'watch',
        'text', format('Overtime was %s%% of gross pay. Above 10%% usually means a team is short-staffed.', round(100 * r.overtime / r.gross, 1)));
    end if;
    if not v_first and r.gross > 0 and p_gross > 0
       and abs(100 * r.employer_costs / r.gross - 100 * p_er / p_gross) >= 3 then
      v_notes := v_notes || jsonb_build_object('month', r.period_start, 'level', 'info',
        'text', format('Employer costs moved from %s%% to %s%% of gross. Check for a rate or threshold change.',
                       round(100 * p_er / p_gross, 1), round(100 * r.employer_costs / r.gross, 1)));
    end if;
    p_cost := r.total_cost; p_gross := r.gross; p_er := r.employer_costs; p_head := r.headcount; v_first := false;
  end loop;

  -- Shares from the last 3 runs
  select coalesce(sum(o.ot) / nullif(sum(o.gross), 0), 0), coalesce(sum(o.employer_costs) / nullif(sum(o.gross), 0), 0)
    into v_ot, v_er
    from (select p.gross, p.employer_costs, (select coalesce(sum(l.overtime_amount), 0) from hr.pay_lines l where l.run_id = p.id) as ot
            from hr.pay_runs p where p.tenant_id = p_tenant and p.status in ('approved', 'paid')
           order by p.period_start desc limit 3) o;

  select coalesce(jsonb_agg(jsonb_build_object(
      'month', m.month, 'headcount', m.headcount, 'base', m.base,
      'overtime', round(m.base * v_ot, 2), 'employer_costs', round(m.base * (1 + v_ot) * v_er, 2),
      'total_cost', round(m.base * (1 + v_ot) * (1 + v_er), 2),
      'missing_rate', m.missing,
      'why', format('%s people on pay rates come to %s. Plus overtime at %s%% and employer costs at %s%% (average of the last 3 runs).%s%s',
                    m.headcount, to_char(m.base, 'FM999,999,999,990.00'), round(v_ot * 100, 1), round(v_er * 100, 1),
                    case when m.joiners > 0 then format(' %s joining this month.', m.joiners) else '' end,
                    case when m.leavers > 0 then format(' %s leaving before the month ends.', m.leavers) else '' end)
    ) order by m.month), '[]'::jsonb)
    into v_fc
    from (
      select mo.month,
             count(e.id) as headcount,
             count(e.id) filter (where c.employee_id is null or c.amount = 0) as missing,
             count(e.id) filter (where e.start_date >= mo.month) as joiners,
             count(e.id) filter (where e.end_date is not null and e.end_date < (mo.month + interval '1 month' - interval '1 day')::date) as leavers,
             coalesce(sum(case when c.amount > 0 and c.pay_type = 'salary' then c.amount / 12
                               when c.amount > 0 then c.amount * c.hours_per_week * 52 / 12 else 0 end), 0)::numeric(14,2) as base
        from (select (date_trunc('month', current_date) + make_interval(months => g))::date as month
                from generate_series(1, v_months) g) mo
        left join hr.employees e on e.tenant_id = p_tenant and e.start_date < (mo.month + interval '1 month')::date
                                 and (e.end_date is null or e.end_date >= mo.month)
        left join hr.compensation c on c.employee_id = e.id
       group by mo.month) m;

  return jsonb_build_object('history', v_hist, 'forecast', v_fc, 'notes', v_notes,
                            'overtime_share', round(v_ot * 100, 1), 'employer_share', round(v_er * 100, 1));
end $$;

revoke all on function hr.payroll_outlook(uuid, int) from public, anon;
grant execute on function hr.payroll_outlook(uuid, int) to authenticated;
