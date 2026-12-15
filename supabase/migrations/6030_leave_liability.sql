-- 6030 Leave liability.
--
-- Untaken paid leave is money the company owes its staff. This turns the leave balances that already exist
-- (hr.leave_balance_rows: allowance, carry-over, adjustments, time in lieu, taken and pending, accrued to date for
-- monthly-accrual types) into money, per person and per department, against the end of last month.
--
--   days owed     paid leave types with a limit, 'left' days as of today, never below zero. Pending requests count as
--                 already used, the same as the balance on the leave page. Unpaid types are left out.
--   pay rate      one working day = yearly pay / 260. Yearly pay is the payroll profile package (basic + housing + transport
--                 + other, x12) or, when the person has no profile, the compensation record (salary, or hourly x hours a week x 52).
--                 People with days but no pay rate are counted and shown, not guessed.
--   on-cost       the employer's social contributions that come with paying that leave: employer_contributions / gross
--                 from hr.rule_calc for this month, so it follows each person's country payroll pack (GOSI, GPSSA, NI, ...).
--   threshold     staff holding more than 20 days of unused paid leave (parameter, default below)
--   carry-over    when the leave year ends within 90 days: days that will be lost because left_by_year_end is more than the
--                 type's max_carry_over, valued the same way
--   last month    the figure saved on the 1st (hr.leave_liability_snapshots); with none saved yet, it is worked out as of
--                 the end of last month with today's pay rates, and marked as an estimate
--   end of service  the latest built-up figure per person from hr.gratuity_accruals, shown as a separate line when the company has any
-- Rules only, no AI. Read only for the card; the monthly job writes one snapshot row per company. Owners and admins (and
-- accountants when payroll is open to them): hr.require_payroll, because it shows pay.

create table if not exists hr.leave_liability_snapshots (
  tenant_id uuid not null,
  as_of date not null,
  total_days numeric not null,
  total_value numeric not null,
  total_oncost numeric not null default 0,
  people int not null,
  by_department jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  primary key (tenant_id, as_of)
);
alter table hr.leave_liability_snapshots enable row level security;
revoke all on hr.leave_liability_snapshots from public, anon, authenticated;

-- Yearly pay of one person (null when nothing is on file)
create or replace function hr.ll_yearly_pay(p_tenant uuid, p_employee uuid)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(
    nullif((select (coalesce(p.basic_monthly, case when coalesce(c.pay_type, 'salary') = 'salary' then c.amount / 12 else 0 end)
                    + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowance, 0)) * 12
              from hr.payroll_profiles p left join hr.compensation c on c.employee_id = p.employee_id
             where p.employee_id = p_employee and p.tenant_id = p_tenant), 0),
    nullif((select case when c.pay_type = 'hourly' then c.amount * coalesce(nullif(c.hours_per_week, 0), 40) * 52 else c.amount end
              from hr.compensation c where c.employee_id = p_employee and c.tenant_id = p_tenant), 0))
$$;

-- Employer on-cost as a share of gross pay, from the person's country payroll pack (0 when there is no pack)
create or replace function hr.ll_oncost_pct(p_tenant uuid, p_employee uuid, p_date date)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  r := hr.rule_calc(p_tenant, p_employee, date_trunc('month', p_date)::date,
         (date_trunc('month', p_date) + interval '1 month - 1 day')::date, 'salary', 0, 0, 0, 0);
  if r is null or coalesce((r->>'gross')::numeric, 0) <= 0 then return 0; end if;
  return round(greatest((r->>'employer_contributions')::numeric, 0) / (r->>'gross')::numeric, 4);
exception when others then
  return 0;
end $$;

-- One row per person holding unused paid leave on p_as_of
create or replace function hr.ll_people(p_tenant uuid, p_as_of date, p_with_risk boolean)
returns table (employee_id uuid, full_name text, department text, days numeric, daily_rate numeric, oncost_pct numeric,
               value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date)
language plpgsql stable security definer set search_path to '' as $$
declare e record; rows jsonb; v_days numeric; v_risk numeric; v_ye date; v_rate numeric; v_pct numeric;
begin
  for e in
    select x.id, btrim(coalesce(x.first_name, '') || ' ' || coalesce(x.last_name, '')) nm, d.name dept
      from hr.employees x left join hr.departments d on d.id = x.department_id
     where x.tenant_id = p_tenant and (x.start_date is null or x.start_date <= p_as_of)
       and (x.end_date is null or x.end_date >= p_as_of)
  loop
    rows := coalesce(hr.leave_balance_rows(p_tenant, e.id, hr.leave_year_of(p_tenant, p_as_of), p_as_of)::jsonb, '[]'::jsonb);
    select coalesce(sum(greatest((b->>'left')::numeric, 0)), 0),
           coalesce(sum(case when (b->>'year_end')::date - p_as_of <= 90
                             then greatest((b->>'left_by_year_end')::numeric - coalesce(t.max_carry_over, 0), 0) else 0 end), 0),
           max((b->>'year_end')::date)
      into v_days, v_risk, v_ye
      from jsonb_array_elements(rows) b
      left join hr.leave_types t on t.id = (b->>'leave_type_id')::uuid
     where (b->>'paid')::boolean and (b->>'limited')::boolean and b->>'left' is not null;
    if not p_with_risk then v_risk := 0; end if;
    continue when v_days <= 0 and v_risk <= 0;
    v_rate := round(hr.ll_yearly_pay(p_tenant, e.id) / 260, 4);
    v_pct := case when v_rate is null then 0 else hr.ll_oncost_pct(p_tenant, e.id, p_as_of) end;
    employee_id := e.id; full_name := e.nm; department := coalesce(e.dept, 'No department');
    days := v_days; daily_rate := v_rate; oncost_pct := v_pct;
    value := case when v_rate is null then null else round(v_days * v_rate, 2) end;
    oncost := case when v_rate is null then null else round(v_days * v_rate * v_pct, 2) end;
    risk_days := v_risk; risk_value := case when v_rate is null then null else round(v_risk * v_rate, 2) end;
    year_end := v_ye;
    return next;
  end loop;
end $$;

-- Everything the card shows
create or replace function hr.ll_build(p_tenant uuid, p_today date, p_threshold numeric default 20)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_key date := (date_trunc('month', p_today) - interval '1 day')::date;
  v_snap hr.leave_liability_snapshots; v_pv numeric; v_pd numeric; v_basis text; v_prev_dept jsonb;
  v_days numeric; v_value numeric; v_onc numeric; v_n int; v_norate int; v_chg numeric; v_pct numeric;
  v_depts jsonb; v_over jsonb; v_over_n int; v_risk jsonb; v_risk_n int; v_risk_d numeric; v_risk_v numeric; v_eos numeric;
  v_sentence text; v_cur_rows jsonb;
begin
  v_cur_rows := coalesce((select jsonb_agg(to_jsonb(p)) from hr.ll_people(p_tenant, p_today, true) p), '[]'::jsonb);

  select coalesce(sum(days), 0), coalesce(sum(value), 0), coalesce(sum(oncost), 0), count(*), count(*) filter (where value is null)
    into v_days, v_value, v_onc, v_n, v_norate from jsonb_to_recordset(v_cur_rows) as c(days numeric, value numeric, oncost numeric);

  select * into v_snap from hr.leave_liability_snapshots where tenant_id = p_tenant and as_of = v_key;
  if found then
    v_pv := v_snap.total_value; v_pd := v_snap.total_days; v_basis := 'saved'; v_prev_dept := v_snap.by_department;
  else
    select coalesce(sum(dv), 0), coalesce(sum(dd), 0),
           coalesce(jsonb_agg(jsonb_build_object('name', dn, 'value', dv, 'days', dd)), '[]'::jsonb)
      into v_pv, v_pd, v_prev_dept
      from (select department dn, coalesce(sum(value), 0) dv, sum(days) dd from hr.ll_people(p_tenant, v_key, false) group by department) q;
    v_basis := 'estimate';
  end if;
  v_chg := v_value - v_pv;
  v_pct := case when v_pv > 0 then round(v_chg / v_pv * 100, 1) end;

  select coalesce(jsonb_agg(jsonb_build_object('name', c.department, 'people', c.n, 'days', c.d, 'value', c.v,
           'last_month_value', coalesce((select (p->>'value')::numeric from jsonb_array_elements(v_prev_dept) p where p->>'name' = c.department), 0))
           order by c.v desc nulls last), '[]'::jsonb)
    into v_depts
    from (select department, count(*) n, sum(days) d, coalesce(sum(value), 0) v from jsonb_to_recordset(v_cur_rows) as c0(employee_id uuid, full_name text, department text, days numeric, value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date) group by department) c;

  select coalesce(jsonb_agg(jsonb_build_object('employee_id', employee_id, 'name', full_name, 'department', department,
           'days', days, 'value', value) order by days desc), '[]'::jsonb)
    into v_over from (select * from jsonb_to_recordset(v_cur_rows) as c(employee_id uuid, full_name text, department text, days numeric, value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date) where days > p_threshold order by days desc limit 10) o;
  select count(*) into v_over_n from jsonb_to_recordset(v_cur_rows) as c(employee_id uuid, full_name text, department text, days numeric, value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date) where days > p_threshold;

  select coalesce(jsonb_agg(jsonb_build_object('employee_id', employee_id, 'name', full_name, 'department', department,
           'days', risk_days, 'value', risk_value, 'year_end', year_end) order by risk_days desc), '[]'::jsonb)
    into v_risk from (select * from jsonb_to_recordset(v_cur_rows) as c(employee_id uuid, full_name text, department text, days numeric, value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date) where risk_days > 0 order by risk_days desc limit 10) r;
  select count(*), coalesce(sum(risk_days), 0), coalesce(sum(risk_value), 0) into v_risk_n, v_risk_d, v_risk_v from jsonb_to_recordset(v_cur_rows) as c(employee_id uuid, full_name text, department text, days numeric, value numeric, oncost numeric, risk_days numeric, risk_value numeric, year_end date) where risk_days > 0;

  select coalesce(sum(owed_to_date), 0) into v_eos
    from (select distinct on (g.employee_id) g.owed_to_date from hr.gratuity_accruals g join hr.employees x on x.id = g.employee_id
           where g.tenant_id = p_tenant and (x.end_date is null or x.end_date >= p_today) order by g.employee_id, g.created_at desc) z;

  v_sentence := case when v_n = 0 then 'No one is holding unused paid leave right now.'
    else format('Unused paid leave is worth %s (%s days across %s %s)%s.', to_char(v_value, 'FM999,999,999,990'),
         trim_scale(v_days), v_n, case when v_n = 1 then 'person' else 'people' end,
         case when v_pv > 0 or v_basis = 'saved' then format(', %s %s since the end of last month',
                case when v_chg >= 0 then 'up' else 'down' end, to_char(abs(v_chg), 'FM999,999,999,990')) else '' end) end;

  return jsonb_build_object('currency', v_cur, 'as_of', p_today, 'sentence', v_sentence,
    'total_days', v_days, 'total_value', v_value, 'total_oncost', v_onc, 'total_with_oncost', v_value + v_onc, 'people', v_n,
    'no_pay_rate', v_norate,
    'last_month', jsonb_build_object('as_of', v_key, 'value', v_pv, 'days', v_pd, 'basis', v_basis),
    'change', v_chg, 'change_pct', v_pct, 'departments', v_depts,
    'threshold_days', p_threshold, 'over_threshold_count', v_over_n, 'over_threshold', v_over,
    'carry_over_at_risk', jsonb_build_object('people', v_risk_n, 'days', v_risk_d, 'value', v_risk_v, 'list', v_risk),
    'end_of_service', v_eos);
end $$;

-- What the card calls
create or replace function hr.leave_liability(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return hr.ll_build(p_tenant, current_date, 20);
end $$;

-- One company: save the end-of-last-month figure and tell owners and admins once. Returns 1 when it notified.
create or replace function hr.leave_liability_notify(p_tenant uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare g jsonb; v_end date := (date_trunc('month', current_date) - interval '1 day')::date;
        v_key text := to_char((date_trunc('month', current_date) - interval '1 day')::date, 'YYYY-MM'); v_body text;
begin
  g := hr.ll_build(p_tenant, v_end, 20);
  insert into hr.leave_liability_snapshots (tenant_id, as_of, total_days, total_value, total_oncost, people, by_department)
  select p_tenant, v_end, (g->>'total_days')::numeric, (g->>'total_value')::numeric, (g->>'total_oncost')::numeric, (g->>'people')::int,
         coalesce((select jsonb_agg(jsonb_build_object('name', d->>'name', 'value', (d->>'value')::numeric, 'days', (d->>'days')::numeric))
                     from jsonb_array_elements(g->'departments') d), '[]'::jsonb)
  on conflict (tenant_id, as_of) do update set total_days = excluded.total_days, total_value = excluded.total_value,
    total_oncost = excluded.total_oncost, people = excluded.people, by_department = excluded.by_department;
  if (g->>'total_value')::numeric > 0
     and ((g->>'over_threshold_count')::int > 0 or (g->'carry_over_at_risk'->>'people')::int > 0
          or coalesce((g->>'change_pct')::numeric, 0) >= 10) then
    v_body := g->>'sentence'
      || case when (g->>'over_threshold_count')::int > 0 then format(' %s %s more than %s days unused.', g->>'over_threshold_count',
            case when (g->>'over_threshold_count')::int = 1 then 'person holds' else 'people hold' end, trim_scale((g->>'threshold_days')::numeric)) else '' end
      || case when (g->'carry_over_at_risk'->>'people')::int > 0 then format(' %s %s about to lose leave at year end.', g->'carry_over_at_risk'->>'people',
            case when (g->'carry_over_at_risk'->>'people')::int = 1 then 'person is' else 'people are' end) else '' end;
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    select p_tenant, o.user_id, 'Unused leave is worth ' || to_char((g->>'total_value')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency'),
           v_body, '/dashboard/hr#leave-liability', 'leave_liability:' || v_key, 'insights'
      from public.tenant_members o where o.tenant_id = p_tenant and o.role in ('owner', 'admin')
    on conflict do nothing;
    return 1;
  end if;
  return 0;
end $$;

-- Monthly (1st, 08:36 UTC), every company that has paid leave set up
create or replace function hr.leave_liability_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0;
begin
  for t in select distinct lt.tenant_id from hr.leave_types lt
            where lt.paid and exists (select 1 from hr.employees e where e.tenant_id = lt.tenant_id)
  loop
    begin
      n := n + hr.leave_liability_notify(t.tenant_id);
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.ll_yearly_pay(uuid, uuid), hr.ll_oncost_pct(uuid, uuid, date), hr.ll_people(uuid, date, boolean),
  hr.ll_build(uuid, date, numeric), hr.leave_liability_notify(uuid), hr.leave_liability_notify_all() from public, anon, authenticated;
revoke all on function hr.leave_liability(uuid) from public, anon;
grant execute on function hr.leave_liability(uuid) to authenticated;

select cron.schedule('leave-liability-monthly', '36 8 1 * *', 'select hr.leave_liability_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'leave-liability-monthly');
