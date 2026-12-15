-- 7150 Contractor spend.
--
-- Freelancers, consultants, subcontractors and agency or casual staff are paid through supplier bills and expenses,
-- not through payroll, so the people cost a company sees in HR is short of what it really spends on people. This
-- reads what is already booked and shows contractor spend for the last 12 months: month by month, by department
-- (the cost centre on the bill line or expense), the top payees, and how it compares with payroll in the ledger.
--
-- A bill line counts as contractor spend when (rules only, no AI):
--   * it is posted to an expense account named like contractors, freelancers, subcontract, consulting fees,
--     outsourced, agency or casual staff (the same words analytics.be_class (5690) already treats as variable labour), or
--   * the supplier's withholding profile (accounting.wht_vendor_profiles) says it is an individual or a 1099 payee
--     and the line is not posted to a stock or asset account, or
--   * the supplier's name says it is a freelancer, consultant or contractor.
-- An expense counts when its account, category or description uses the same words.
-- Draft and void bills are left out. Amounts are in base currency (each line scaled by the bill base amount over its amount, as 5640 spend audit does).
-- A payee whose name matches someone on the staff list (hr.employees) is marked "also on staff": a person paid both ways.
-- Reused: the bill and expense sources and base-amount rule from 5640 (spend audit), analytics.ceo_role for access,
-- accounting.base_currency, accounting.cost_centers for departments, crm.notifications dedupe from 5690.
-- Read only: no new tables, changes no supplier, staff or ledger record. Owners, admins and accountants.

-- Is this account / text a contractor cost?
create or replace function analytics.cs7150_words(p_text text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_text, '') ~* '(freelanc|\mcontractors?\M|sub-?contract|consultant|consulting fee|consultancy|outsourc|agency (staff|labou?r|workers)|casual (staff|labou?r|workers)|temp(orary)? (staff|labou?r|workers)|contract (labou?r|staff|workers))'
$$;

-- Every contractor payment line in a date range (base currency)
create or replace function analytics.cs7150_lines(p_tenant uuid, p_from date, p_to date)
returns table (d date, payee text, payee_key text, src text, how text, cost_center uuid, amount numeric)
language sql stable security definer set search_path to '' as $$
  with bl as (
    select b.bill_date d, v.name payee, 'bill:' || v.id::text payee_key, b.vendor_id,
           case when b.amount > 0 and b.base_amount > 0 then b.base_amount / b.amount else coalesce(nullif(b.exchange_rate, 0), 1) end rate, li,
           case when li->>'account_id' ~* '^[0-9a-f-]{36}$' then (li->>'account_id')::uuid end acc,
           case when li->>'cost_center_id' ~* '^[0-9a-f-]{36}$' then (li->>'cost_center_id')::uuid end cc,
           case when li->>'amount' ~ '^-?[0-9]+(\.[0-9]+)?$' then (li->>'amount')::numeric end amt
      from accounting.bills b
      join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = b.tenant_id
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) li
     where b.tenant_id = p_tenant and b.status not in ('void', 'draft') and b.bill_date between p_from and p_to
  )
  select bl.d, bl.payee, bl.payee_key, 'bill',
         case when a.type = 'expense' and analytics.cs7150_words(a.name) then 'account'
              when w.vendor_id is not null then 'individual supplier'
              else 'supplier name' end,
         bl.cc, bl.amt * bl.rate
    from bl
    left join accounting.accounts a on a.id = bl.acc and a.tenant_id = p_tenant
    left join accounting.wht_vendor_profiles w on w.vendor_id = bl.vendor_id and w.tenant_id = p_tenant
         and (w.vendor_type = 'individual' or w.is_1099)
   where bl.amt > 0
     and coalesce(a.type, 'expense') = 'expense'
     and ((a.type = 'expense' and analytics.cs7150_words(a.name))
          or w.vendor_id is not null
          or analytics.cs7150_words(bl.payee))
  union all
  select e.expense_date, coalesce(nullif(btrim(e.description), ''), e.category, 'Expense'),
         'exp:' || lower(coalesce(nullif(btrim(e.description), ''), e.category, '')), 'expense',
         case when analytics.cs7150_words(a.name) then 'account' else 'description' end,
         e.cost_center_id, e.amount
    from accounting.expenses e
    left join accounting.accounts a on a.id = e.account_id and a.tenant_id = p_tenant
   where e.tenant_id = p_tenant and e.expense_date between p_from and p_to and e.amount > 0
     and (analytics.cs7150_words(a.name) or analytics.cs7150_words(e.category) or analytics.cs7150_words(e.description))
$$;

-- Payroll in the ledger for the same period, for the share figure
create or replace function analytics.cs7150_payroll(p_tenant uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(jl.debit - jl.credit), 0)
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and a.type = 'expense'
     and e.entry_date between p_from and p_to and e.source_type <> 'closing'
     and a.name ~* '(salar|wage|payroll|staff cost|employee benefit|end of service|gratuity|pension)'
     and not analytics.cs7150_words(a.name)
$$;

-- The whole answer for one company. No role check: contractor_spend (checks) and the daily job call it.
create or replace function analytics.cs7150_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_this date := date_trunc('month', p_today)::date;
  v_from date := (v_this - interval '11 months')::date;
  v_months jsonb; v_depts jsonb; v_payees jsonb;
  v_total numeric; v_tm numeric; v_lm numeric; v_avg3 numeric; v_pay numeric; v_change numeric; v_staff int;
begin
  create temp table if not exists cs7150_t (d date, payee text, payee_key text, src text, how text, cost_center uuid, amount numeric) on commit drop;
  truncate cs7150_t;
  insert into cs7150_t select * from analytics.cs7150_lines(p_tenant, v_from, p_today);

  select coalesce(jsonb_agg(jsonb_build_object('month', m.m::date, 'amount', round(coalesce(s.amt, 0), 2)) order by m.m), '[]'::jsonb)
    into v_months
    from generate_series(v_from, v_this, interval '1 month') m(m)
    left join (select date_trunc('month', d)::date mm, sum(amount) amt from cs7150_t group by 1) s on s.mm = m.m::date;

  select coalesce(sum(amount), 0),
         coalesce(sum(amount) filter (where d >= v_this), 0),
         coalesce(sum(amount) filter (where d >= (v_this - interval '1 month')::date and d < v_this), 0),
         coalesce(sum(amount) filter (where d >= (v_this - interval '3 months')::date and d < v_this), 0) / 3
    into v_total, v_tm, v_lm, v_avg3 from cs7150_t;
  -- last full month against the three months before it
  select case when x.prev > 0 then round((v_lm / x.prev - 1) * 100, 1) end into v_change
    from (select coalesce(sum(amount) filter (where d >= (v_this - interval '4 months')::date and d < (v_this - interval '1 month')::date), 0) / 3 prev from cs7150_t) x;

  select coalesce(jsonb_agg(jsonb_build_object('department', t.dept, 'amount', round(t.amt, 2), 'last_3_months', round(t.a3, 2),
           'share_pct', case when v_total > 0 then round(100 * t.amt / v_total, 1) end) order by t.amt desc), '[]'::jsonb)
    into v_depts
    from (select coalesce(cc.name, 'No department') dept, sum(l.amount) amt,
                 sum(l.amount) filter (where l.d >= (v_this - interval '3 months')::date) a3
            from cs7150_t l left join accounting.cost_centers cc on cc.id = l.cost_center and cc.tenant_id = p_tenant
           group by 1) t;

  select coalesce(jsonb_agg(p order by (p->>'amount')::numeric desc), '[]'::jsonb), coalesce(sum((p->>'also_staff')::boolean::int), 0)
    into v_payees, v_staff
    from (select jsonb_build_object('payee', max(l.payee), 'source', max(l.src), 'how', max(l.how),
                   'amount', round(sum(l.amount), 2), 'months_paid', count(distinct date_trunc('month', l.d)),
                   'first_paid', min(l.d), 'last_paid', max(l.d),
                   'also_staff', exists (select 1 from hr.employees he where he.tenant_id = p_tenant
                                   and lower(btrim(he.first_name || ' ' || coalesce(he.last_name, ''))) = lower(btrim(max(l.payee))))) p
            from cs7150_t l group by l.payee_key
           order by sum(l.amount) desc limit 15) q;

  v_pay := analytics.cs7150_payroll(p_tenant, v_from, p_today);

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'from', v_from, 'to', p_today,
    'total_12m', round(v_total, 2), 'this_month', round(v_tm, 2), 'last_month', round(v_lm, 2),
    'avg_3m', round(v_avg3, 2), 'last_month_change_pct', v_change,
    'payroll_12m', round(v_pay, 2),
    'share_of_people_cost_pct', case when v_total + v_pay > 0 then round(100 * v_total / (v_total + v_pay), 1) end,
    'payee_count', (select count(distinct payee_key) from cs7150_t), 'also_staff_count', v_staff,
    'months', v_months, 'departments', v_depts, 'payees', v_payees);
end $$;

-- What the card calls
create or replace function analytics.contractor_spend(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cs7150_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month when last month's contractor spend was 25% or more above the 3 months before it,
-- and once when someone on the staff list is also being paid as a contractor.
create or replace function analytics.cs7150_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.bill_date >= current_date - 62)
            or exists (select 1 from accounting.expenses e where e.tenant_id = m.tenant_id and e.expense_date >= current_date - 62))
  loop
    begin
      g := analytics.cs7150_build(t.tenant_id, current_date);
      if (g->>'last_month_change_pct')::numeric >= 25 and (g->>'last_month')::numeric > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Contractor spend up ' || (g->>'last_month_change_pct') || '% last month',
               format('Freelancers and contractors cost %s %s last month, against an average of %s before.', g->>'currency',
                      to_char((g->>'last_month')::numeric, 'FM999,999,999,990'),
                      to_char(((g->>'last_month')::numeric / (1 + (g->>'last_month_change_pct')::numeric / 100)), 'FM999,999,999,990')),
               '/dashboard/analytics/ceo#contractor-spend', 'contractor-spend:up:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
      if (g->>'also_staff_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Staff also paid as contractors',
               (g->>'also_staff_count') || ' contractor payee(s) share a name with someone on the staff list. Check they are not paid twice.',
               '/dashboard/analytics/ceo#contractor-spend', 'contractor-spend:staff:' || v_key, 'insights'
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

revoke all on function analytics.cs7150_words(text), analytics.cs7150_lines(uuid, date, date),
  analytics.cs7150_payroll(uuid, date, date), analytics.cs7150_build(uuid, date),
  analytics.cs7150_notify_all() from public, anon, authenticated;
revoke all on function analytics.contractor_spend(uuid) from public, anon;
grant execute on function analytics.contractor_spend(uuid) to authenticated;

select cron.schedule('contractor-spend-daily', '15 14 * * *', 'select analytics.cs7150_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'contractor-spend-daily');
