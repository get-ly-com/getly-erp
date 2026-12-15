-- 6310 Customer credit limit advisor.
--
-- What is a sensible credit limit for each customer, and who is over theirs right now? The limit is sized from three
-- real things: how much the customer buys per month, how long they REALLY take to pay (not the terms on paper), and
-- how well they have paid so far. The named formula, "habit cover":
--
--   per day        base-currency sales (sent, part-paid, paid invoices) of the last 365 days / days covered
--                  (customers newer than a year: since their first invoice, but never fewer than 90 days)
--   cover          per day x real days to pay          = what is normally owed to you by this customer at any time
--   safety         x 1.5 when 80%+ of their money arrived on time, x 1.25 when 50-79%, x 1.0 below 50%,
--                  and x 0.75 when an invoice is more than 60 days overdue (no extra room for someone this late)
--   suggested      cover x safety, but never below 1.2 x their biggest invoice of the year (one normal order must fit),
--                  rounded up to 2 significant figures
--   history        at least 3 payments in the last 12 months, else no suggestion (the customer shows as "new")
--
-- "Over limit now" counts what the customer owes on open invoices PLUS open orders not yet invoiced in the company
-- currency (the same two things the credit check on a new order counts). A limit is judged against the suggestion:
-- over (owes more than the limit), unset (no limit but they owe or trade), tight (limit under 80% of the suggestion),
-- loose (limit over 2x the suggestion), otherwise ok.
--
-- Reused, not rebuilt:
--   accounting.customers.credit_limit and accounting.coll_open_items (credit control, 20261123000001) for the limit
--     and what is owed; open orders as in accounting.coll_credit_check;
--   the real days to pay and on-time share come from analytics.ph_compute (6240 customer payment habit) when that
--     migration is applied, otherwise from the same payment-weighted rule computed here (12 months, 3 payments);
--   the 5730 credit terms advisor also suggests a limit as part of its terms rules (cover = terms + days late). This
--     one is the limit alone, sized from the real habit and monthly volume, and adds open orders to the exposure.
--     Both write the same column, so they never conflict: the last tap wins and a note is left on the customer.
--   analytics.ceo_role / accounting.ar_manager for access; crm.notifications for the weekly nudge.
-- No new tables, rules only, no AI. The only writes are the one-tap limit change and a weekly notification.

create or replace function analytics.cl_round_up(x numeric) returns numeric language sql immutable set search_path to '' as $$
  select case when x is null or x <= 0 then 0
              else ceil(x / power(10, floor(log(x)) - 1)) * power(10, floor(log(x)) - 1) end
$$;

-- Real days to pay and on-time share per customer (12 months, payment-weighted). Uses 6240 when it is there.
create or replace function analytics.cl_habit(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, avg_days numeric, on_time_pct numeric, pay_n int)
language plpgsql stable security definer set search_path to '' as $$
begin
  if to_regprocedure('analytics.ph_compute(uuid,date)') is not null then
    return query execute 'select v.customer_id, v.avg_days, v.on_time_pct, v.pay_n from analytics.ph_compute($1, $2) v
                           where v.avg_days is not null' using p_tenant, p_today;
  else
    return query
    select e.customer_id, sum(e.dtp * e.w) / sum(e.w), 100.0 * coalesce(sum(e.w) filter (where e.late <= 0), 0) / sum(e.w), count(*)::int
      from (
        select i.customer_id, (p.payment_date - coalesce(i.invoice_date, i.created_at::date)) dtp,
               (p.payment_date - coalesce(i.due_date, i.invoice_date, i.created_at::date)) late,
               coalesce(nullif(p.base_amount, 0), p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) w
          from accounting.payments p
          join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
         where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
           and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
           and p.payment_date > p_today - 360 and p.payment_date <= p_today
           and p.payment_date >= coalesce(i.invoice_date, i.created_at::date)) e
     where e.w > 0
     group by e.customer_id having count(*) >= 3;
  end if;
end $$;

-- One row per customer that trades or owes. No role check (the callers do it).
create or replace function analytics.cl_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, cur_limit numeric, invoices_owed numeric, orders_open numeric, exposure numeric,
               oldest_overdue int, sales_12m numeric, monthly_volume numeric, biggest numeric, days_to_pay numeric,
               on_time_pct numeric, pay_n int, cover numeric, safety numeric, sugg_limit numeric, status text, change boolean)
language sql stable security definer set search_path to '' as $$
  with base as (select accounting.base_currency(p_tenant) cur),
  oi as (
    select o.customer_id, sum(o.base_balance) owed, greatest(max(o.days), 0) oldest
      from accounting.coll_open_items(p_tenant) o group by o.customer_id),
  ord as (
    select o.customer_id, sum(o.total) tot
      from revenue.orders o, base b
     where o.tenant_id = p_tenant and o.status = 'open' and o.invoice_id is null and o.currency = b.cur
     group by o.customer_id),
  sales as (
    select i.customer_id,
           sum(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) tot,
           max(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) biggest,
           min(coalesce(i.invoice_date, i.created_at::date)) first_d
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > p_today - 365 and coalesce(i.invoice_date, i.created_at::date) <= p_today
     group by i.customer_id),
  hb as (select * from analytics.cl_habit(p_tenant, p_today)),
  x as (
    select c.id cid, c.name, c.credit_limit lim, coalesce(oi.owed, 0) owed, coalesce(ord.tot, 0) orders, coalesce(oi.oldest, 0) oldest,
           coalesce(s.tot, 0) tot, coalesce(s.biggest, 0) biggest,
           coalesce(s.tot, 0) / greatest(least(365, p_today - coalesce(s.first_d, p_today)), 90) per_day,
           hb.avg_days, hb.on_time_pct, hb.pay_n
      from accounting.customers c
      left join oi on oi.customer_id = c.id
      left join ord on ord.customer_id = c.id
      left join sales s on s.customer_id = c.id
      left join hb on hb.customer_id = c.id
     where c.tenant_id = p_tenant and (oi.customer_id is not null or ord.customer_id is not null or s.customer_id is not null)),
  y as (
    select x.*, (x.avg_days is not null and x.tot > 0) has_sugg,
           case when x.oldest > 60 then 0.75 when x.on_time_pct >= 80 then 1.5 when x.on_time_pct >= 50 then 1.25 else 1.0 end sf
      from x),
  z as (
    select y.*, case when y.has_sugg then y.per_day * greatest(y.avg_days, 0) end cov,
           case when y.has_sugg then analytics.cl_round_up(greatest(y.per_day * greatest(y.avg_days, 0) * y.sf, y.biggest * 1.2)) end sl
      from y)
  select z.cid, z.name, z.lim, round(z.owed, 2), round(z.orders, 2), round(z.owed + z.orders, 2), z.oldest, round(z.tot, 2),
         round(z.per_day * 30.4, 2), round(z.biggest, 2), round(z.avg_days, 1), round(z.on_time_pct, 0), z.pay_n,
         round(z.cov, 2), case when z.has_sugg then z.sf end, round(z.sl, 2),
         case when z.lim > 0 and z.owed + z.orders > z.lim then 'over'
              when not z.has_sugg then case when coalesce(z.lim, 0) = 0 then 'new' else 'ok' end
              when coalesce(z.lim, 0) = 0 then 'unset'
              when z.lim < 0.8 * z.sl then 'tight'
              when z.lim > 2 * z.sl then 'loose'
              else 'ok' end,
         z.has_sugg and z.sl > 0 and (coalesce(z.lim, 0) <= 0 or abs(z.sl - z.lim) / z.lim > 0.2)
    from z
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view and the other analytics cards).
create or replace function analytics.credit_limit_advisor(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  with c as (
    select v.*, row_number() over (order by (v.status = 'over') desc, (v.status in ('unset', 'tight', 'loose')) desc,
                                   v.exposure desc, v.customer_id) rn
      from analytics.cl_compute(p_tenant, current_date) v
     where v.exposure > 0 or v.status <> 'new')
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object('customers', count(*),
        'over_limit', count(*) filter (where status = 'over'),
        'over_by', coalesce(sum(exposure - cur_limit) filter (where status = 'over'), 0),
        'unset', count(*) filter (where status = 'unset'),
        'tight', count(*) filter (where status = 'tight'),
        'loose', count(*) filter (where status = 'loose'),
        'new', count(*) filter (where status = 'new')),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
        'id', customer_id, 'name', name, 'current_limit', cur_limit, 'invoices_owed', invoices_owed, 'orders_open', orders_open,
        'exposure', exposure, 'over_by', case when status = 'over' then round(exposure - cur_limit, 2) end,
        'oldest_overdue_days', oldest_overdue, 'sales_12m', sales_12m, 'monthly_volume', monthly_volume, 'biggest_invoice', biggest,
        'days_to_pay', days_to_pay, 'on_time_pct', on_time_pct, 'payments', pay_n, 'cover', cover, 'safety', safety,
        'suggested_limit', sugg_limit, 'status', status, 'change', change) order by rn) filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from c;
  return v_out;
end $$;

-- One tap: write the suggested limit into customers.credit_limit. The number is recomputed here, never taken from the
-- screen. Only that column changes; terms, discounts and holds are left alone. A note is left on the customer's
-- follow-up history so the change can be seen and undone by hand.
create or replace function analytics.credit_limit_apply(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r record; v_old numeric;
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can change a credit limit' using errcode = '42501';
  end if;
  perform 1 from accounting.customers where id = p_customer and tenant_id = p_tenant for update;
  if not found then raise exception 'Customer not found'; end if;
  select * into r from analytics.cl_compute(p_tenant, current_date) v where v.customer_id = p_customer;
  if not found or r.sugg_limit is null then raise exception 'Not enough payment history for a suggestion'; end if;
  if not r.change then return jsonb_build_object('applied', false, 'reason', 'no change needed'); end if;
  v_old := r.cur_limit;
  update accounting.customers set credit_limit = r.sugg_limit where id = p_customer and tenant_id = p_tenant;
  insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by, created_by_email)
  values (p_tenant, p_customer, 'Credit limit advisor',
          left('Credit limit changed from ' || coalesce(round(v_old)::text, 'none') || ' to ' || round(r.sugg_limit)
               || ' (monthly sales ' || round(r.monthly_volume) || ', pays in ' || round(r.days_to_pay) || ' days, '
               || coalesce(r.on_time_pct::text, '?') || '% on time).', 2000),
          'note', auth.uid(), (select email from auth.users where id = auth.uid()));
  return jsonb_build_object('applied', true, 'from', v_old, 'to', r.sugg_limit);
end $$;

-- Weekly: tell owners which customers are over their credit limit now, once a month per customer, largest first, up to
-- five per company.
create or replace function analytics.credit_limit_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text;
begin
  for t in select distinct o.tenant_id from accounting.invoices o where o.status in ('sent', 'partial') and o.amount > 0 loop
    begin
      v_base := accounting.base_currency(t.tenant_id);
      for c in
        select v.customer_id, v.name, v.exposure, v.cur_limit, v.sugg_limit
          from analytics.cl_compute(t.tenant_id, current_date) v
         where v.status = 'over' order by v.exposure - v.cur_limit desc limit 5
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Over credit limit: ' || left(c.name, 150),
               left(c.name || ' owes ' || round(c.exposure) || ' ' || v_base || ' including open orders, over their limit of '
                    || round(c.cur_limit) || '.' || case when c.sugg_limit is not null
                    then ' The suggested limit from their sales and payment habit is ' || round(c.sugg_limit) || '.' else '' end, 2000),
               '/dashboard/accounting/collections#credit-limit',
               'credlimit:' || c.customer_id || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'credit_limit_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'credit_limit_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.cl_round_up(numeric), analytics.cl_habit(uuid, date), analytics.cl_compute(uuid, date),
  analytics.credit_limit_tick() from public, anon, authenticated;
revoke all on function analytics.credit_limit_advisor(uuid, int), analytics.credit_limit_apply(uuid, uuid) from public, anon;
grant execute on function analytics.credit_limit_advisor(uuid, int), analytics.credit_limit_apply(uuid, uuid) to authenticated;

select cron.schedule('credit-limit-weekly', '2 10 * * 1', 'select analytics.credit_limit_tick()')
 where not exists (select 1 from cron.job where jobname = 'credit-limit-weekly');
