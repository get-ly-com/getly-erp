-- 6660 Supplier payment timing.
--
-- When do we really pay each supplier, compared with the day the bill was due? Two kinds of money leave the wrong
-- day: bills paid well BEFORE they were due (cash given away early: the company could have kept it, earning interest
-- or covering other bills, for those days) and bills paid AFTER they were due (late risk: lost goodwill, late fees,
-- supply held back). This reads the real payments of the last 180 days and shows both, supplier by supplier.
--
-- Reused, not rebuilt:
--   accounting.payments (bill_id, payment_date, base_amount) and accounting.bills (due_date, bill_date, status);
--   accounting.ap_vendor_terms (early-payment discount, 1658 / early-pay discounts page): a payment inside the discount
--     window is a deliberate early payment, not money given away, so it is left out of the early figures;
--   analytics.ceo_role for access (owner, admin, accountant); crm.notifications for the daily nudge;
--   the customer side of the same idea is analytics.customer_payment_habit (6240); this is the supplier mirror and
--     changes nothing there. The early-pay discounts page looks forward at open bills; this looks back at paid ones.
-- No new tables, rules only, no AI. Nothing is written except a notification (once per company per month).
--
-- Rules (thresholds live in analytics.spt_rules so they change in one place):
--   history      payments against bills (not draft or void), not voided, not write-offs, in the last 180 days, on bills
--                that have a due date. Money counts in the company currency (base amount, else amount x rate).
--   days vs due  payment date minus due date: negative = early, positive = late.
--   early        paid 7 or more days before the due date, unless the supplier gives a discount and the payment was made
--                within the discount days of the bill date (then it is "discounted", counted separately).
--   cash early   amount x days early, added up ("amount-days"); divided by 180 it is the average sum that sat with
--                the supplier ahead of time during the period.
--   late         paid after the due date (1 or more days).
--   on time      everything else (up to 6 days early, or on the due date).
--   flags        "early payer": 2+ early payments and at least half of the money paid early.
--                "late payer": 2+ late payments and at least a quarter of the money paid late.

create or replace function analytics.spt_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"window_days":180,"early_days":7,"min_events":2,"early_share":50,"late_share":25}'::jsonb
$$;

-- Payment-level rows. No role check (the callers do it).
create or replace function analytics.spt_events(p_tenant uuid, p_today date default current_date)
returns table (vendor_id uuid, bill_id uuid, bill_number text, paid_d date, due_d date, w numeric, vs_due int, band text)
language sql stable security definer set search_path to '' as $$
  select e.vendor_id, e.bill_id, e.bill_number, e.paid_d, e.due_d, e.w, e.vs_due,
         case when e.vs_due > 0 then 'late'
              when e.vs_due <= -(analytics.spt_rules()->>'early_days')::int then
                case when e.disc_pct > 0 and e.paid_d <= e.bill_d + e.disc_days then 'discount' else 'early' end
              else 'on_time' end
    from (
      select b.vendor_id, b.id bill_id, b.bill_number, p.payment_date paid_d, b.due_date due_d, b.bill_date bill_d,
             coalesce(nullif(p.base_amount, 0), p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) w,
             (p.payment_date - b.due_date)::int vs_due,
             coalesce(t.discount_pct, 0) disc_pct, coalesce(t.discount_days, 0) disc_days
        from accounting.payments p
        join accounting.bills b on b.id = p.bill_id and b.tenant_id = p_tenant
        left join accounting.ap_vendor_terms t on t.vendor_id = b.vendor_id and t.tenant_id = p_tenant
       where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
         and b.status in ('open', 'partial', 'paid') and b.due_date is not null
         and p.payment_date > p_today - (analytics.spt_rules()->>'window_days')::int
         and p.payment_date <= p_today) e
   where e.w > 0
$$;

-- One row per supplier that was paid in the window. No role check.
create or replace function analytics.spt_by_supplier(p_tenant uuid, p_today date default current_date)
returns table (vendor_id uuid, name text, pay_n int, paid numeric, avg_vs_due numeric,
               early_n int, early_amount numeric, avg_days_early numeric, early_amount_days numeric,
               late_n int, late_amount numeric, avg_days_late numeric,
               on_time_n int, discount_n int, early_pct numeric, late_pct numeric, flag text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.spt_rules() j),
  s as (
    select e.vendor_id,
           count(*)::int n, sum(e.w) paid, sum(e.vs_due * e.w) / sum(e.w) avg_vs_due,
           count(*) filter (where e.band = 'early')::int en,
           coalesce(sum(e.w) filter (where e.band = 'early'), 0) ea,
           sum(-e.vs_due * e.w) filter (where e.band = 'early') / nullif(sum(e.w) filter (where e.band = 'early'), 0) ead,
           coalesce(sum(-e.vs_due * e.w) filter (where e.band = 'early'), 0) eamd,
           count(*) filter (where e.band = 'late')::int ln,
           coalesce(sum(e.w) filter (where e.band = 'late'), 0) la,
           sum(e.vs_due * e.w) filter (where e.band = 'late') / nullif(sum(e.w) filter (where e.band = 'late'), 0) lad,
           count(*) filter (where e.band = 'on_time')::int onn,
           count(*) filter (where e.band = 'discount')::int dn
      from analytics.spt_events(p_tenant, p_today) e group by e.vendor_id)
  select v.id, v.name, s.n, round(s.paid, 2), round(s.avg_vs_due, 1),
         s.en, round(s.ea, 2), round(s.ead, 1), round(s.eamd, 0),
         s.ln, round(s.la, 2), round(s.lad, 1), s.onn, s.dn,
         round(100 * s.ea / s.paid, 0), round(100 * s.la / s.paid, 0),
         case when s.en >= (r.j->>'min_events')::int and 100 * s.ea / s.paid >= (r.j->>'early_share')::numeric
                   and s.ln >= (r.j->>'min_events')::int and 100 * s.la / s.paid >= (r.j->>'late_share')::numeric then 'both'
              when s.en >= (r.j->>'min_events')::int and 100 * s.ea / s.paid >= (r.j->>'early_share')::numeric then 'early'
              when s.ln >= (r.j->>'min_events')::int and 100 * s.la / s.paid >= (r.j->>'late_share')::numeric then 'late'
         end
    from s join accounting.vendors v on v.id = s.vendor_id and v.tenant_id = p_tenant
    cross join r
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view).
create or replace function analytics.supplier_payment_timing(p_tenant uuid, p_limit int default 100)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_win int := (analytics.spt_rules()->>'window_days')::int;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 100), 1), 300);
  with c as (select * from analytics.spt_by_supplier(p_tenant, current_date)),
  ordered as (select c.*, row_number() over (order by c.early_amount_days desc, c.late_amount desc, c.vendor_id) rn from c)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date, 'window_days', v_win,
    'early_days', (analytics.spt_rules()->>'early_days')::int,
    'totals', jsonb_build_object(
        'suppliers', (select count(*) from c), 'payments', coalesce((select sum(pay_n) from c), 0),
        'paid', coalesce((select sum(paid) from c), 0),
        'early_payments', coalesce((select sum(early_n) from c), 0),
        'early_amount', coalesce((select sum(early_amount) from c), 0),
        'early_amount_days', coalesce((select sum(early_amount_days) from c), 0),
        'avg_cash_early', round(coalesce((select sum(early_amount_days) from c), 0) / v_win, 0),
        'late_payments', coalesce((select sum(late_n) from c), 0),
        'late_amount', coalesce((select sum(late_amount) from c), 0),
        'early_suppliers', (select count(*) from c where flag in ('early', 'both')),
        'late_suppliers', (select count(*) from c where flag in ('late', 'both'))),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object(
        'id', o.vendor_id, 'name', o.name, 'payments', o.pay_n, 'paid', o.paid, 'avg_days_vs_due', o.avg_vs_due,
        'early_payments', o.early_n, 'early_amount', o.early_amount, 'avg_days_early', o.avg_days_early,
        'early_amount_days', o.early_amount_days, 'early_pct', o.early_pct,
        'late_payments', o.late_n, 'late_amount', o.late_amount, 'avg_days_late', o.avg_days_late, 'late_pct', o.late_pct,
        'on_time_payments', o.on_time_n, 'discount_payments', o.discount_n, 'flag', o.flag) order by o.rn)
        from ordered o where o.rn <= p_limit and (o.early_n > 0 or o.late_n > 0)), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Daily: tell owners once a month about suppliers with a clear early or late pattern, up to three per kind.
create or replace function analytics.spt_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in select distinct p.tenant_id from accounting.payments p
            where p.bill_id is not null and p.payment_date > current_date - (analytics.spt_rules()->>'window_days')::int loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t.tenant_id), 'USD');
      for c in
        (select v.vendor_id, v.name, v.early_n, v.avg_days_early, v.early_amount, null::int late_n, null::numeric avg_days_late,
                null::numeric late_amount, 'early' kind
           from analytics.spt_by_supplier(t.tenant_id, current_date) v where v.flag in ('early', 'both')
          order by v.early_amount_days desc limit 3)
        union all
        (select v.vendor_id, v.name, null, null, null, v.late_n, v.avg_days_late, v.late_amount, 'late'
           from analytics.spt_by_supplier(t.tenant_id, current_date) v where v.flag in ('late', 'both')
          order by v.late_amount desc limit 3)
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case when c.kind = 'early' then 'Paying early: ' else 'Paying late: ' end || left(c.name, 150),
               left(case when c.kind = 'early'
                    then 'Over the last 180 days ' || c.name || ' was paid ' || c.early_n || ' times about ' || round(c.avg_days_early)
                         || ' days before the due date (' || round(c.early_amount) || ' ' || v_base || '). Paying on the due date keeps that cash with you longer.'
                    else 'Over the last 180 days ' || c.name || ' was paid late ' || c.late_n || ' times, on average ' || round(c.avg_days_late)
                         || ' days after the due date (' || round(c.late_amount) || ' ' || v_base || '). Late payment can cost goodwill, fees or supply.'
                    end, 2000),
               '/dashboard/accounting/vendors#pay-timing',
               'spt:' || c.kind || ':' || c.vendor_id || ':' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'spt_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'spt_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.spt_rules(), analytics.spt_events(uuid, date), analytics.spt_by_supplier(uuid, date),
  analytics.spt_notify_all() from public, anon, authenticated;
revoke all on function analytics.supplier_payment_timing(uuid, int) from public, anon;
grant execute on function analytics.supplier_payment_timing(uuid, int) to authenticated;

select cron.schedule('supplier-payment-timing-daily', '48 11 * * *', 'select analytics.spt_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-payment-timing-daily');
