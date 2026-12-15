-- 6650 Missing monthly bills.
--
-- Some suppliers bill every month (rent, internet, a contractor). If one of those bills has not been entered by its usual day,
-- the month-end costs are understated. This lists the suppliers whose bills arrived in at least 3 of the last 4 whole months,
-- that have no bill yet this month, once today is past their usual day, with the amount to expect.
--
-- Rules (all from accounting.bills; nothing new is stored):
--   - A bill counts when its status is not draft or void. The month is the month of bill_date.
--   - A supplier is "monthly" when bills landed in at least 3 of the last 4 whole months.
--   - Usual day = the median day of the month of those bills (capped to the length of this month).
--   - Missing = no counted bill dated this month, and today is later than the usual day.
--   - Expected amount = the median monthly total of the months that had bills, in the company's base currency (base_amount).
--   - Suppliers marked inactive are left out. Suppliers not yet billed in the 4th month back still count if 3 of 4 months are met.
-- Related but different: accounting.recurring_bills (a template the user sets up on purpose, 1646 uses it for cash forecast).
-- This finds the habit from history even when nobody set up a template. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.mmb_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := date_trunc('month', p_today)::date;
  v_hist date := (v_from - interval '4 months')::date;
  v_dim int := extract(day from (v_from + interval '1 month' - interval '1 day'))::int;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb; v_total numeric; v_n int;
begin
  with m as (
    select b.vendor_id, date_trunc('month', b.bill_date)::date mon,
           sum(b.base_amount) total, min(extract(day from b.bill_date))::int first_day
      from accounting.bills b
     where b.tenant_id = p_tenant and b.status not in ('draft', 'void')
       and b.bill_date >= v_hist and b.bill_date < v_from
     group by b.vendor_id, date_trunc('month', b.bill_date)
  ), s as (
    select vendor_id, count(*)::int months,
           percentile_disc(0.5) within group (order by first_day)::int usual_day,
           percentile_cont(0.5) within group (order by total) expected,
           max(mon) last_month
      from m group by vendor_id having count(*) >= 3
  ), missing as (
    select s.*, v.name,
           (select max(b.bill_date) from accounting.bills b
             where b.tenant_id = p_tenant and b.vendor_id = s.vendor_id and b.status not in ('draft', 'void')) last_bill
      from s join accounting.vendors v on v.id = s.vendor_id and v.tenant_id = p_tenant and v.is_active
     where least(s.usual_day, v_dim) < extract(day from p_today)::int
       and s.expected > 0
       and not exists (select 1 from accounting.bills b
                        where b.tenant_id = p_tenant and b.vendor_id = s.vendor_id and b.status not in ('draft', 'void')
                          and b.bill_date >= v_from and b.bill_date < (v_from + interval '1 month'))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', vendor_id, 'vendor', name, 'months_billed', months, 'usual_day', least(usual_day, v_dim),
           'days_late', extract(day from p_today)::int - least(usual_day, v_dim),
           'expected_amount', round(expected::numeric, 2), 'last_bill_date', last_bill) order by expected desc), '[]'::jsonb),
         coalesce(sum(expected), 0), count(*)::int
    into v_rows, v_total, v_n from missing;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'month', v_from, 'count', v_n,
    'expected_total', round(v_total, 2), 'suppliers', v_rows,
    'sentence', case when v_n = 0 then 'Every supplier that bills you monthly has already billed this month.'
      else format('%s supplier%s that bill%s you most months %s not billed yet this month. About %s %s is not in this month''s costs yet.',
                  v_n, case when v_n = 1 then '' else 's' end, case when v_n = 1 then 's' else '' end,
                  case when v_n = 1 then 'has' else 'have' end, to_char(v_total, 'FM999,999,999,990'), v_cur) end);
end $$;

-- What the card calls
create or replace function analytics.missing_monthly_bills(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.mmb_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month, from day 10, when monthly suppliers are still missing.
create or replace function analytics.mmb_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  if extract(day from current_date) < 10 then return 0; end if;
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.bills b where b.tenant_id = m2.tenant_id and b.bill_date >= current_date - 130)
  loop
    begin
      g := analytics.mmb_build(t.tenant_id, current_date);
      if (g->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (g->>'count') || ' monthly bill' || case when (g->>'count')::int = 1 then '' else 's' end || ' not in yet',
               g->>'sentence', '/dashboard/accounting/bills#missing-bills', 'mmb:' || v_key, 'insights'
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

revoke all on function analytics.mmb_build(uuid, date), analytics.mmb_notify_all() from public, anon, authenticated;
revoke all on function analytics.missing_monthly_bills(uuid) from public, anon;
grant execute on function analytics.missing_monthly_bills(uuid) to authenticated;

select cron.schedule('missing-monthly-bills-daily', '45 11 * * *', 'select analytics.mmb_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'missing-monthly-bills-daily');
