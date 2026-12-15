-- 6480 Tips and service charge check.
--
-- Tips are kept in commerce.tips (restaurant tabs, migration 171), never on the invoice, so they are not revenue. Staff are
-- paid their share through payroll as an earning. This puts the two side by side for each month:
--   collected   commerce.tips for the month (cash and card), left out when the order was cancelled
--   paid out    earning lines on pay runs that are not void, and one-off or running pay items (comp.pay_items), whose name or code
--               says tip, tips, tronc or service charge, counted for the month of the pay run. Where the same person has both
--               (a pay item that was pulled into a run) the larger of the two is used, so nothing is counted twice.
--               "Gratuity" is not matched: in payroll that word means end-of-service pay.
--   split       among the people who were paid a tip, each person's share of the money against their share of the hours
--               worked (hr.attendance) that month. Shown only when a payout exists and hours are recorded.
-- There is no table for a service charge on POS orders (orders carry shipping, discount and tax only), so only tips are
-- collected here; the card says so. If no payout line exists for a month it shows what was collected and says that nothing
-- was recorded as paid out. A month still in progress shows "pending", never a shortfall.
-- Rules only, no AI. Read only, no new tables. Owners and admins only.

create or replace function analytics.tc_is_tip(p_code text, p_label text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_code, '') || ' ' || coalesce(p_label, '') ~* '(\mtips?\M|\mtronc\M|service charge)'
$$;

-- Tip pay per person for a month (see the rules above)
create or replace function analytics.tc_paid(p_tenant uuid, p_month date)
returns table (employee_id uuid, amt numeric) language sql stable security definer set search_path to '' as $$
  select u.employee_id, max(u.amt) from (
    select li.employee_id, sum(li.amount) amt
      from hr.pay_line_items li join hr.pay_runs r on r.id = li.run_id
     where li.tenant_id = p_tenant and r.tenant_id = p_tenant and r.status <> 'void'
       and date_trunc('month', r.period_start)::date = p_month
       and li.kind = 'earning' and analytics.tc_is_tip(li.code, li.label)
     group by li.employee_id
    union all
    select pi.employee_id, sum(pi.amount)
      from comp.pay_items pi
     where pi.tenant_id = p_tenant and pi.kind = 'earning' and analytics.tc_is_tip(null, pi.name)
       and ((pi.one_off and pi.start_month = p_month)
            or (not pi.one_off and pi.start_month <= p_month and (pi.end_month is null or pi.end_month >= p_month)))
     group by pi.employee_id
  ) u where u.amt > 0 group by u.employee_id
$$;

-- One month: collected, paid out, shortfall and the split by hours
create or replace function analytics.tc_month(p_tenant uuid, p_month date, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from timestamptz := p_month::timestamptz;
  v_to timestamptz := (p_month + interval '1 month')::timestamptz;
  v_cash numeric; v_card numeric; v_count int; v_coll numeric; v_paid numeric; v_short numeric;
  v_hours_total numeric; v_people jsonb; v_uneven boolean; v_status text; v_cur text; v_current boolean;
  c_tolerance constant numeric := 0.02;   -- paid within 2% of collected counts as fully paid
  c_uneven_pct constant numeric := 0.25;  -- a share more than 25% off the hours-based share is flagged...
  c_uneven_min constant numeric := 5;     -- ...if it is also off by at least this much money
begin
  v_current := p_month = date_trunc('month', p_today)::date;
  select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0), coalesce(sum(t.amount) filter (where t.method = 'card'), 0),
         count(*)::int, max(t.currency)
    into v_cash, v_card, v_count, v_cur
    from commerce.tips t left join commerce.orders o on o.id = t.order_id
   where t.tenant_id = p_tenant and t.created_at >= v_from and t.created_at < v_to
     and coalesce(o.status, '') <> 'cancelled';
  v_coll := v_cash + v_card;
  select coalesce(sum(amt), 0) into v_paid from analytics.tc_paid(p_tenant, p_month);

  with r as (
    select p.employee_id, e.first_name || coalesce(nullif(' ' || e.last_name, ' '), '') as name, p.amt,
           coalesce(h.h, 0) h, sum(coalesce(h.h, 0)) over () tot_h
      from analytics.tc_paid(p_tenant, p_month) p
      left join hr.employees e on e.id = p.employee_id and e.tenant_id = p_tenant
      left join (select a.employee_id, sum(a.hours) h from hr.attendance a
                  where a.tenant_id = p_tenant and a.work_date >= p_month and a.work_date < (p_month + interval '1 month')::date
                    and a.hours is not null group by a.employee_id) h on h.employee_id = p.employee_id
  ), f as (
    select r.*, case when tot_h > 0 then round(v_paid * h / tot_h, 2) end fair from r
  ), g as (
    select f.*, case
        when h = 0 and tot_h > 0 then 'no_hours'
        when fair is null then null
        when amt - fair > greatest(c_uneven_pct * fair, c_uneven_min) then 'over'
        when fair - amt > greatest(c_uneven_pct * fair, c_uneven_min) then 'under' end flag
      from f
  )
  select coalesce(max(tot_h), 0), coalesce(bool_or(flag is not null), false),
         coalesce(jsonb_agg(jsonb_build_object('employee_id', employee_id, 'name', name, 'hours', round(h, 1),
           'paid', round(amt, 2), 'fair_share', fair, 'difference', case when fair is not null then round(amt - fair, 2) end,
           'flag', flag) order by abs(amt - coalesce(fair, amt)) desc, name) filter (where rn <= 12), '[]'::jsonb)
    into v_hours_total, v_uneven, v_people
    from (select g.*, row_number() over (order by abs(amt - coalesce(fair, amt)) desc, name) rn from g) g;
  v_short := greatest(v_coll - v_paid, 0);

  v_status := case
    when v_coll = 0 and v_paid = 0 then 'no_tips'
    when v_coll = 0 then 'paid_only'
    when v_paid = 0 then case when v_current then 'pending' else 'no_payout' end
    when v_paid < v_coll * (1 - c_tolerance) then case when v_current then 'pending' else 'short' end
    when v_paid > v_coll * (1 + c_tolerance) then 'over'
    else 'ok' end;

  return jsonb_build_object(
    'month', p_month, 'status', v_status, 'currency', v_cur, 'tip_count', v_count,
    'collected', round(v_coll, 2), 'cash', round(v_cash, 2), 'card', round(v_card, 2),
    'paid_out', round(v_paid, 2), 'payout_recorded', v_paid > 0,
    'shortfall', case when v_status in ('short', 'no_payout') then round(v_short, 2) else 0 end,
    'hours_total', round(coalesce(v_hours_total, 0), 1), 'uneven', v_uneven and not v_current,
    'people', case when v_paid > 0 then v_people else '[]'::jsonb end);
end $$;

-- This month and the three before, with a plain sentence for the latest closed month with tips
create or replace function analytics.tc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := date_trunc('month', p_today)::date;
  v_months jsonb := '[]'::jsonb; v_m jsonb; i int; v_cur text; v_focus jsonb; v_sentence text; v_any boolean := false;
begin
  for i in 0..3 loop
    v_m := analytics.tc_month(p_tenant, (v_from - make_interval(months => i))::date, p_today);
    v_months := v_months || jsonb_build_array(v_m);
    if (v_m->>'status') <> 'no_tips' then v_any := true; end if;
    if v_focus is null and (v_m->>'status') <> 'no_tips' and (v_m->>'status') <> 'pending' then v_focus := v_m; end if;
  end loop;
  v_cur := coalesce((select x->>'currency' from jsonb_array_elements(v_months) x where x->>'currency' is not null limit 1),
                    accounting.base_currency(p_tenant), 'USD');

  v_sentence := case
    when not v_any then 'No tips have been recorded in the last 4 months.'
    when v_focus is null then format('Tips collected this month so far: %s. Payroll for the month has not paid them out yet.',
        to_char((v_months->0->>'collected')::numeric, 'FM999,999,999,990.00'))
    else case v_focus->>'status'
      when 'short' then format('In %s you collected %s in tips and paid %s through payroll. %s has not reached staff.',
          to_char((v_focus->>'month')::date, 'FMMonth'), to_char((v_focus->>'collected')::numeric, 'FM999,999,999,990.00'),
          to_char((v_focus->>'paid_out')::numeric, 'FM999,999,999,990.00'), to_char((v_focus->>'shortfall')::numeric, 'FM999,999,999,990.00'))
      when 'no_payout' then format('In %s you collected %s in tips, but no tip payout is recorded on payroll for that month.',
          to_char((v_focus->>'month')::date, 'FMMonth'), to_char((v_focus->>'collected')::numeric, 'FM999,999,999,990.00'))
      when 'over' then format('In %s you paid %s through payroll against %s collected in tips.',
          to_char((v_focus->>'month')::date, 'FMMonth'), to_char((v_focus->>'paid_out')::numeric, 'FM999,999,999,990.00'),
          to_char((v_focus->>'collected')::numeric, 'FM999,999,999,990.00'))
      when 'paid_only' then format('In %s tips were paid through payroll (%s) but none were recorded as collected.',
          to_char((v_focus->>'month')::date, 'FMMonth'), to_char((v_focus->>'paid_out')::numeric, 'FM999,999,999,990.00'))
      else format('In %s the %s collected in tips was paid out through payroll.',
          to_char((v_focus->>'month')::date, 'FMMonth'), to_char((v_focus->>'collected')::numeric, 'FM999,999,999,990.00')) end
      || case when (v_focus->>'uneven')::boolean then ' The split between staff does not follow hours worked.' else '' end
    end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'months', v_months, 'has_tips', v_any, 'sentence', v_sentence,
    'service_charge_recorded', false,
    'service_charge_note', 'Service charges are not recorded on POS orders, so only tips are checked.');
end $$;

-- What the card calls: owners and admins only
create or replace function analytics.tips_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := access.base_role(p_tenant, (select auth.uid()));
begin
  if v_role is null or v_role not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can see the tips check' using errcode = '42501';
  end if;
  return analytics.tc_build(p_tenant, current_date);
end $$;

-- Monthly: on the 1st, tell owners and admins if last month's tips were not all paid out or were split unevenly
create or replace function analytics.tips_check_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; m jsonb; n int := 0;
  v_last date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_key text := to_char((date_trunc('month', current_date) - interval '1 month'), 'YYYY-MM');
begin
  for t in
    select distinct tp.tenant_id from commerce.tips tp
     where tp.created_at >= v_last::timestamptz and tp.created_at < date_trunc('month', current_date)
  loop
    begin
      m := analytics.tc_month(t.tenant_id, v_last, current_date);
      if m->>'status' in ('short', 'no_payout') or (m->>'uneven')::boolean then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when m->>'status' in ('short', 'no_payout') then 'Tips not fully paid out for ' || to_char(v_last, 'FMMonth')
                    else 'Tips split does not follow hours for ' || to_char(v_last, 'FMMonth') end,
               analytics.tc_build(t.tenant_id, current_date)->>'sentence',
               '/dashboard/hr/payroll#tips-check', 'tipscheck:' || v_key, 'insights'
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

revoke all on function analytics.tc_is_tip(text, text), analytics.tc_paid(uuid, date), analytics.tc_month(uuid, date, date), analytics.tc_build(uuid, date),
  analytics.tips_check_notify_all() from public, anon, authenticated;
revoke all on function analytics.tips_check(uuid) from public, anon;
grant execute on function analytics.tips_check(uuid) to authenticated;

select cron.schedule('tips-check-monthly', '46 10 1 * *', 'select analytics.tips_check_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'tips-check-monthly');
