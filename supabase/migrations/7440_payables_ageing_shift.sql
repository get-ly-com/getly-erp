-- 7440 Payables ageing shift.
--
-- The AP ageing page (accounting.get_ap_aging_by_supplier) shows what is overdue to each supplier today. It cannot say
-- whether that is getting better or worse, or which suppliers are close to holding back supply. This rebuilds the
-- overdue balance per supplier as it stood today, 30, 60 and 90 days ago (from the bills and the dated payments), shows
-- the shift, and scores each active supplier for the risk that they stop supplying.
--
-- Reused, not rebuilt:
--   accounting.bills (bill_date, due_date, amount, base_amount, exchange_rate, status), accounting.payments (bill_id,
--     payment_date, base_amount, voided_at, is_write_off), accounting.vendors: the same tables and the same overdue rule
--     (due date passed, balance left) as the AP ageing page, which is left unchanged;
--   money in the company currency the same way as supplier payment timing (6660, build/pay-timing): base amount, else
--     amount x rate. 6660 looks back at PAID bills (early or late); this looks at what is still UNPAID and how it moves,
--     so the two do not overlap. The cash conversion cycle (6380) tracks days-to-pay as one company number and cash
--     weather (5430) forecasts cash; neither looks at overdue by supplier, and both are left unchanged;
--   accounting.base_currency, analytics.ceo_role for access (owner, admin, accountant), crm.notifications for the nudge.
-- No new tables, rules only, no AI. Report only: nothing is written except a notification (once per supplier per month).
--
-- Rules (thresholds live in analytics.apa7440_rules so they change in one place):
--   balance at D   per bill (not draft or void) with bill_date <= D: company-currency value minus payments dated <= D
--                  (not voided; write-offs count as settled). A bill marked paid with no payment rows at all cannot be
--                  dated, so it is left out.
--   overdue at D   that balance on bills whose due date is before D.
--   shift          overdue today against 30 and 90 days ago.
--   risk points    oldest overdue bill 90+ days: 3, 60+: 2, 30+: 1;
--                  overdue rose 25%+ in 30 days (and by at least the floor): +1;
--                  nothing paid to the supplier in 45 days: +1;
--                  half or more of what we owe them is overdue: +1.
--   status         at_risk / old_debt (below), worse or better than 30 days ago, steady; under the floor it is
--                  'better' if it was over the floor 30 days ago, else 'small' or 'clear' (not shown on the card).
--   at risk        3+ points, overdue at least 100 (company currency) and the supplier is still active (a bill in the
--                  last 120 days). Overdue to a supplier we no longer buy from is shown as "old debt", not at risk.

create or replace function analytics.apa7440_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"steps":[0,30,60,90],"rise_pct":25,"floor":100,"quiet_days":45,"overdue_share":50,
           "active_days":120,"risk_points":3}'::jsonb
$$;

-- Balance per supplier at each look-back date. No role check (the callers do it).
create or replace function analytics.apa7440_balances(p_tenant uuid, p_today date default current_date)
returns table (vendor_id uuid, step int, open_amt numeric, overdue_amt numeric, oldest_days int)
language sql stable security definer set search_path to '' as $$
  with d as (select s::int step, p_today - s::int at_d
               from jsonb_array_elements_text(analytics.apa7440_rules()->'steps') s),
  b as (
    select bl.id, bl.vendor_id, bl.bill_date, bl.due_date,
           coalesce(nullif(bl.base_amount, 0), bl.amount * coalesce(nullif(bl.exchange_rate, 0), 1)) val
      from accounting.bills bl
     where bl.tenant_id = p_tenant and bl.vendor_id is not null and bl.amount > 0
       and bl.status in ('open', 'partial', 'paid') and bl.bill_date <= p_today
       and (bl.status <> 'paid' or exists (select 1 from accounting.payments p
                                            where p.bill_id = bl.id and p.tenant_id = p_tenant and p.voided_at is null))),
  pay as (
    select p.bill_id, p.payment_date,
           coalesce(nullif(p.base_amount, 0), p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) w
      from accounting.payments p
     where p.tenant_id = p_tenant and p.voided_at is null and p.bill_id is not null),
  bal as (
    select b.vendor_id, d.step, d.at_d, b.due_date,
           b.val - coalesce((select sum(pay.w) from pay where pay.bill_id = b.id and pay.payment_date <= d.at_d), 0) left_amt
      from b join d on b.bill_date <= d.at_d)
  select bal.vendor_id, bal.step,
         round(sum(bal.left_amt), 2),
         round(coalesce(sum(bal.left_amt) filter (where bal.due_date < bal.at_d), 0), 2),
         max(bal.at_d - bal.due_date) filter (where bal.due_date < bal.at_d)
    from bal where bal.left_amt > 0.01
   group by bal.vendor_id, bal.step
$$;

-- One row per supplier with something owed now or 90 days ago. No role check.
create or replace function analytics.apa7440_by_supplier(p_tenant uuid, p_today date default current_date)
returns table (vendor_id uuid, name text, open_now numeric, overdue_now numeric, overdue_30 numeric, overdue_60 numeric,
               overdue_90 numeric, oldest_days int, last_paid date, last_bill date, active boolean,
               points int, reasons text[], status text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.apa7440_rules() j),
  x as (
    select a.vendor_id,
           coalesce(max(a.open_amt) filter (where a.step = 0), 0) open_now,
           coalesce(max(a.overdue_amt) filter (where a.step = 0), 0) od0,
           coalesce(max(a.overdue_amt) filter (where a.step = 30), 0) od30,
           coalesce(max(a.overdue_amt) filter (where a.step = 60), 0) od60,
           coalesce(max(a.overdue_amt) filter (where a.step = 90), 0) od90,
           max(a.oldest_days) filter (where a.step = 0) oldest
      from analytics.apa7440_balances(p_tenant, p_today) a group by a.vendor_id),
  y as (
    select x.*, v.name,
           (select max(p.payment_date) from accounting.payments p join accounting.bills b on b.id = p.bill_id
             where p.tenant_id = p_tenant and b.tenant_id = p_tenant and b.vendor_id = x.vendor_id
               and p.voided_at is null and p.payment_date <= p_today) lp,
           (select max(b.bill_date) from accounting.bills b
             where b.tenant_id = p_tenant and b.vendor_id = x.vendor_id and b.status not in ('draft', 'void')
               and b.bill_date <= p_today) lb
      from x join accounting.vendors v on v.id = x.vendor_id and v.tenant_id = p_tenant),
  z as (
    select y.*, r.j,
           case when y.oldest >= 90 then 3 when y.oldest >= 60 then 2 when y.oldest >= 30 then 1 else 0 end age_pts,
           (y.od0 > 0 and y.od0 >= y.od30 * (1 + (r.j->>'rise_pct')::numeric / 100)
              and y.od0 - y.od30 >= (r.j->>'floor')::numeric) rising,
           (y.od0 > 0 and (y.lp is null or y.lp < p_today - (r.j->>'quiet_days')::int)) quiet,
           (y.od0 > 0 and y.open_now > 0 and 100 * y.od0 / y.open_now >= (r.j->>'overdue_share')::numeric) mostly_overdue,
           (y.lb is not null and y.lb > p_today - (r.j->>'active_days')::int) act
      from y cross join r)
  select z.vendor_id, z.name, z.open_now, z.od0, z.od30, z.od60, z.od90, z.oldest, z.lp, z.lb, z.act,
         z.age_pts + z.rising::int + z.quiet::int + z.mostly_overdue::int,
         array_remove(array[
           case when z.age_pts > 0 then 'oldest overdue bill ' || z.oldest || ' days' end,
           case when z.rising then 'overdue up ' || case when z.od30 > 0 then round(100 * (z.od0 - z.od30) / z.od30) || '%' else 'from nothing' end || ' in 30 days' end,
           case when z.quiet then case when z.lp is null then 'never paid' else 'nothing paid for ' || (p_today - z.lp) || ' days' end end,
           case when z.mostly_overdue then round(100 * z.od0 / z.open_now) || '% of what we owe is overdue' end], null),
         case when z.od0 < (z.j->>'floor')::numeric then
                case when z.od30 >= (z.j->>'floor')::numeric then 'better' when z.od0 > 0 then 'small' else 'clear' end
              when z.age_pts + z.rising::int + z.quiet::int + z.mostly_overdue::int >= (z.j->>'risk_points')::int
                then case when z.act then 'at_risk' else 'old_debt' end
              when z.od0 > z.od30 then 'worse'
              when z.od0 < z.od30 then 'better'
              else 'steady' end
    from z
   where z.od0 > 0 or z.od30 > 0 or z.od90 > 0
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view).
create or replace function analytics.payables_ageing_shift(p_tenant uuid, p_limit int default 100)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 100), 1), 300);
  with c as (select * from analytics.apa7440_by_supplier(p_tenant, current_date)),
  o as (select c.*, row_number() over (
          order by case c.status when 'at_risk' then 0 when 'worse' then 1 when 'old_debt' then 2 else 3 end,
                   c.points desc, c.overdue_now desc, c.vendor_id) rn from c)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'trend', jsonb_build_array(
        jsonb_build_object('days_ago', 90, 'overdue', coalesce((select sum(overdue_90) from c), 0)),
        jsonb_build_object('days_ago', 60, 'overdue', coalesce((select sum(overdue_60) from c), 0)),
        jsonb_build_object('days_ago', 30, 'overdue', coalesce((select sum(overdue_30) from c), 0)),
        jsonb_build_object('days_ago', 0, 'overdue', coalesce((select sum(overdue_now) from c), 0))),
    'totals', jsonb_build_object(
        'open', coalesce((select sum(open_now) from c), 0),
        'overdue', coalesce((select sum(overdue_now) from c), 0),
        'overdue_30', coalesce((select sum(overdue_30) from c), 0),
        'suppliers_overdue', (select count(*) from c where overdue_now > 0),
        'at_risk', (select count(*) from c where status = 'at_risk'),
        'at_risk_overdue', coalesce((select sum(overdue_now) from c where status = 'at_risk'), 0),
        'worse', (select count(*) from c where status = 'worse'),
        'better', (select count(*) from c where status = 'better')),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object(
        'id', o.vendor_id, 'name', o.name, 'open', o.open_now, 'overdue', o.overdue_now,
        'overdue_30', o.overdue_30, 'overdue_60', o.overdue_60, 'overdue_90', o.overdue_90,
        'oldest_days', o.oldest_days, 'last_paid', o.last_paid, 'last_bill', o.last_bill, 'active', o.active,
        'points', o.points, 'reasons', to_jsonb(o.reasons), 'status', o.status) order by o.rn)
        from o where o.rn <= p_limit and o.status not in ('clear', 'small')), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Daily: tell owners once a month about up to three active suppliers at risk of stopping supply.
create or replace function analytics.apa7440_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in select distinct b.tenant_id from accounting.bills b
            where b.status in ('open', 'partial') and b.due_date < current_date and b.amount > coalesce(b.amount_paid, 0) loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t.tenant_id), 'USD');
      for c in select s.* from analytics.apa7440_by_supplier(t.tenant_id, current_date) s
                where s.status = 'at_risk' order by s.points desc, s.overdue_now desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Supplier may stop supply: ' || left(c.name, 150),
               left('We owe ' || c.name || ' ' || round(c.overdue_now) || ' ' || v_base || ' overdue (30 days ago: '
                    || round(c.overdue_30) || '). ' || array_to_string(c.reasons, '; ')
                    || '. Agree a payment plan before they hold back deliveries.', 2000),
               '/dashboard/accounting/ap-aging#ap-shift',
               'apa7440:' || c.vendor_id || ':' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'apa7440_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'apa7440_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.apa7440_rules(), analytics.apa7440_balances(uuid, date),
  analytics.apa7440_by_supplier(uuid, date), analytics.apa7440_notify_all() from public, anon, authenticated;
revoke all on function analytics.payables_ageing_shift(uuid, int) from public, anon;
grant execute on function analytics.payables_ageing_shift(uuid, int) to authenticated;

select cron.schedule('payables-ageing-shift-daily', '42 15 * * *', 'select analytics.apa7440_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'payables-ageing-shift-daily');
