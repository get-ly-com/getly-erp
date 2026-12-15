-- 8111 Leave and payroll link.
--
-- Which approved leave in a pay period changes pay? Unpaid leave cuts pay; paid leave does not, but payroll still
-- needs to see it. For a pay period this lists every approved leave that overlaps it, with the days that fall inside
-- the period and, for unpaid leave, an estimated deduction.
--
--   days in period   request days x (calendar days inside the period / calendar days of the request).
--   daily rate       monthly pay (basic + housing + transport + other allowance from hr.payroll_profiles) / 30.
--                    30 is the common calendar-day rule; the reason is shown on each line.
--   deduction        unpaid only: days in period x daily rate. An estimate for payroll to check, never posted.
--
-- Reused, not rebuilt: hr.leave_requests, hr.leave_types.paid, hr.payroll_profiles, hr.require_payroll (owners,
-- admins and, if the company allows it, accountants). Read only. No new tables.

create or replace function hr.lv8111_period_leave(p_tenant uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_days_in_month constant numeric := 30;
  v_out jsonb;
begin
  perform hr.require_payroll(p_tenant);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then
    raise exception 'Pick a pay period of up to two months';
  end if;
  with lr as (
    select r.id, r.employee_id, r.start_date, r.end_date, r.days, t.name type_name, t.paid,
           round(r.days * ((least(r.end_date, p_to) - greatest(r.start_date, p_from) + 1)::numeric
                 / (r.end_date - r.start_date + 1)), 1) in_period
      from hr.leave_requests r join hr.leave_types t on t.id = r.leave_type_id
     where r.tenant_id = p_tenant and r.status = 'approved' and r.start_date <= p_to and r.end_date >= p_from),
  x as (
    select lr.*,
           round((coalesce(p.basic_monthly, 0) + p.housing_allowance + p.transport_allowance + p.other_allowance)
                 / c_days_in_month, 2) rate,
           p.employee_id is not null and p.basic_monthly is not null has_pay
      from lr left join hr.payroll_profiles p on p.employee_id = lr.employee_id and p.tenant_id = p_tenant)
  select jsonb_build_object('from', p_from, 'to', p_to,
    'unpaid_days', coalesce(sum(x.in_period) filter (where not x.paid), 0),
    'paid_days', coalesce(sum(x.in_period) filter (where x.paid), 0),
    'deduction_total', coalesce(sum(x.in_period * x.rate) filter (where not x.paid and x.has_pay), 0),
    'missing_pay', count(*) filter (where not x.paid and not x.has_pay),
    'rows', coalesce(jsonb_agg(jsonb_build_object(
        'id', x.id, 'employee', hr.person_name(x.employee_id), 'leave_type', x.type_name, 'paid', x.paid,
        'start', x.start_date, 'end', x.end_date, 'days_in_period', x.in_period,
        'daily_rate', case when x.has_pay then x.rate end,
        'deduction', case when not x.paid and x.has_pay then round(x.in_period * x.rate, 2) end,
        'why', case when x.paid then 'Paid leave: no change to pay, shown so payroll knows the person was off.'
                    when not x.has_pay then 'Unpaid leave, but this person has no monthly pay set in payroll, so no deduction can be worked out.'
                    else format('Unpaid leave: %s day(s) in this period x daily rate %s (monthly pay / 30).', x.in_period, x.rate) end)
      order by x.paid, hr.person_name(x.employee_id), x.start_date), '[]'::jsonb))
  into v_out from x;
  return v_out;
end $$;

revoke all on function hr.lv8111_period_leave(uuid, date, date) from public, anon;
grant execute on function hr.lv8111_period_leave(uuid, date, date) to authenticated;
