-- 6520 Refund Abuse Watch.
--
-- The till records every refund (commerce.refunds) with who made it, the order it came off and how the money went back.
-- Nothing put those against what the order really took, or against the shopper's own buying. This does, with rules only:
--   customers  3 or more refunds in the window AND refunds are a far larger share of what they bought than normal:
--              share >= greater of 30% and 3x the company-wide refund share (never more than 90%)
--   staff      3 or more refunds in the window AND refund share of the sales they rang up is at least 2x the middle
--              (median) of the staff, or 2x the company share when there are fewer than 3 staff with sales
--   no sale    refunds on an order that was never paid (no payment, no paid amount, no paid date), or where all refunds on the
--              order add up to more than was paid
--   method     refunds paid back a different way from how the order was paid: cash or bank or card refunds on an order paid
--              another way (online counts as card; store credit is never counted as a mismatch). Only judged when the
--              order's payment method is known: from commerce.order_payments, else card_online = card, bank_transfer = bank.
-- A flag is a reason to look, not proof. Reuses what exists and adds no tables:
--   * commerce.leak_report (5332) already compares staff refund rates in a wider leak report; this adds the customer view,
--     the no-sale and method checks and a weekly owner notice. commerce.customer_return_risk (1517) labels one shopper on one
--     order at the returns desk; this ranks every shopper across the company.
--   * same shopper identity as 1517/1508: customer record, else email, else phone.
-- Read only. Owners, admins and accountants (analytics.ceo_role). Amounts are in order currency, shown in base currency.

-- Every refund in a window with what it was taken against
create or replace function analytics.rfa_rows(p_tenant uuid, p_from timestamptz, p_to timestamptz)
returns table (refund_id uuid, order_id uuid, order_number int, created_at timestamptz, amount numeric, method text, reason text,
               created_by uuid, cust_key text, cust_name text, order_total numeric, order_paid numeric,
               paid_methods text[], no_sale boolean, over_refunded boolean, wrong_method boolean)
language sql stable security definer set search_path to '' as $$
  with base as (
    select r.id, r.order_id, o.number, r.created_at, r.amount, r.method, r.reason, r.created_by,
           coalesce(o.customer_id::text, nullif(lower(btrim(o.email)), ''), nullif(btrim(o.phone), '')) as ck,
           o.customer_name, o.total, o.payment_method,
           greatest(o.paid_amount, coalesce((select sum(p.amount) from commerce.order_payments p where p.order_id = o.id and p.tenant_id = p_tenant), 0)) as paid,
           (o.paid_at is not null) as has_paid_at,
           (select sum(x.amount) from commerce.refunds x where x.order_id = o.id and x.tenant_id = p_tenant) as all_refunds,
           (select array_agg(distinct case p.method when 'online' then 'card' when 'gift_card' then 'store_credit' else p.method end)
              from commerce.order_payments p where p.order_id = o.id and p.tenant_id = p_tenant) as pay_methods
      from commerce.refunds r
      join commerce.orders o on o.id = r.order_id and o.tenant_id = r.tenant_id
     where r.tenant_id = p_tenant and r.created_at >= p_from and r.created_at <= p_to
  ), m as (
    select b.*, coalesce(b.pay_methods,
             case b.payment_method when 'card_online' then array['card'] when 'bank_transfer' then array['bank'] end) as known_methods
      from base b
  )
  select m.id, m.order_id, m.number, m.created_at, m.amount, m.method, m.reason, m.created_by, m.ck, m.customer_name, m.total, m.paid,
         m.known_methods,
         (m.paid <= 0 and not m.has_paid_at),
         (m.paid > 0 and m.all_refunds > m.paid + 0.01),
         (m.known_methods is not null and m.method <> 'store_credit' and not (m.method = any (m.known_methods)))
    from m
$$;

-- The whole answer for one company. No role check: callers are refund_abuse_watch (checks) and the weekly job.
create or replace function analytics.rfa_build(p_tenant uuid, p_days int default 90, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_from timestamptz;
  v_sales numeric; v_ref numeric; v_ref_n int; v_rate numeric; v_cust_min numeric;
  v_out jsonb;
begin
  v_from := p_now - make_interval(days => v_days);
  select coalesce(sum(total), 0) into v_sales from commerce.orders
   where tenant_id = p_tenant and created_at >= v_from and created_at <= p_now and status <> 'cancelled';
  select coalesce(sum(amount), 0), count(*) into v_ref, v_ref_n from commerce.refunds
   where tenant_id = p_tenant and created_at >= v_from and created_at <= p_now;
  v_rate := case when v_sales > 0 then v_ref / v_sales end;
  v_cust_min := greatest(0.30, least(0.90, 3 * coalesce(v_rate, 0)));

  with r as materialized (select * from analytics.rfa_rows(p_tenant, v_from, p_now)),
  csales as (
    select coalesce(o.customer_id::text, nullif(lower(btrim(o.email)), ''), nullif(btrim(o.phone), '')) ck, sum(o.total) takings
      from commerce.orders o
     where o.tenant_id = p_tenant and o.created_at >= v_from and o.created_at <= p_now and o.status <> 'cancelled'
     group by 1),
  cust as (
    select r.cust_key ck, max(r.cust_name) name, count(*) n, sum(r.amount) amt, coalesce(max(s.takings), 0) takings,
           count(*) filter (where r.no_sale or r.over_refunded) ns, count(*) filter (where r.wrong_method) wm,
           max(r.created_at) last_refund
      from r left join csales s on s.ck = r.cust_key
     where r.cust_key is not null group by r.cust_key),
  cust_f as (
    select c.*, case when c.takings > 0 then c.amt / c.takings else 1 end share
      from cust c),
  cust_x as (select * from cust_f where n >= 3 and share >= v_cust_min order by amt desc limit 10),
  ssales as (
    select created_by uid, sum(total) takings from commerce.orders
     where tenant_id = p_tenant and created_at >= v_from and created_at <= p_now and status <> 'cancelled' and created_by is not null
     group by 1),
  sref as (
    select created_by uid, count(*) n, sum(amount) amt, count(*) filter (where no_sale or over_refunded) ns,
           count(*) filter (where wrong_method) wm
      from r where created_by is not null group by 1),
  staff as (
    select u.uid, coalesce(s.takings, 0) takings, coalesce(f.n, 0) n, coalesce(f.amt, 0) amt,
           coalesce(f.ns, 0) ns, coalesce(f.wm, 0) wm,
           case when coalesce(s.takings, 0) > 0 then coalesce(f.amt, 0) / s.takings end share
      from (select uid from ssales union select uid from sref) u
      left join ssales s on s.uid = u.uid left join sref f on f.uid = u.uid),
  sbase as (
    select case when count(*) filter (where takings > 0) >= 3
                then (percentile_cont(0.5) within group (order by share) filter (where takings > 0))::numeric
                else v_rate end mid
      from staff),
  staff_x as (
    select st.*, b.mid from staff st cross join sbase b
     where st.n >= 3 and coalesce(st.share, 1) >= 2 * greatest(coalesce(b.mid, 0), 0.01)
     order by st.amt desc limit 10),
  ns_rows as (select * from r where no_sale or over_refunded),
  wm_rows as (select * from r where wrong_method)
  select jsonb_build_object(
    'days', v_days, 'from', v_from, 'to', p_now,
    'refunds', v_ref_n, 'refund_amount', round(v_ref, 2), 'sales', round(v_sales, 2),
    'company_share_pct', round(100 * v_rate, 1), 'customer_threshold_pct', round(100 * v_cust_min, 1),
    'staff_middle_pct', (select round(100 * mid, 1) from sbase),
    'customers', (select coalesce(jsonb_agg(jsonb_build_object(
        'key', c.ck, 'name', coalesce(c.name, 'Unknown'), 'refunds', c.n, 'refund_amount', round(c.amt, 2),
        'bought', round(c.takings, 2), 'share_pct', round(100 * c.share, 1), 'no_sale', c.ns, 'wrong_method', c.wm,
        'last_refund', c.last_refund) order by c.amt desc), '[]') from cust_x c),
    'staff', (select coalesce(jsonb_agg(jsonb_build_object(
        'user_id', x.uid,
        'name', coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
                         nullif(au.raw_user_meta_data->>'full_name', ''), au.email, 'Unknown'),
        'refunds', x.n, 'refund_amount', round(x.amt, 2), 'sold', round(x.takings, 2),
        'share_pct', round(100 * x.share, 1), 'middle_pct', round(100 * x.mid, 1), 'no_sale', x.ns, 'wrong_method', x.wm)
        order by x.amt desc), '[]')
        from staff_x x left join hr.employees e on e.tenant_id = p_tenant and e.user_id = x.uid
        left join auth.users au on au.id = x.uid),
    'no_sale', jsonb_build_object(
      'count', (select count(*) from ns_rows), 'amount', (select round(coalesce(sum(amount), 0), 2) from ns_rows),
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('order', n.order_number, 'amount', n.amount, 'method', n.method,
          'order_total', n.order_total, 'paid', n.order_paid, 'kind', case when n.no_sale then 'unpaid' else 'over' end,
          'who', n.cust_name, 'when', n.created_at, 'reason', n.reason) order by n.amount desc), '[]')
          from (select * from ns_rows order by amount desc limit 10) n)),
    'wrong_method', jsonb_build_object(
      'count', (select count(*) from wm_rows), 'amount', (select round(coalesce(sum(amount), 0), 2) from wm_rows),
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('order', n.order_number, 'amount', n.amount, 'method', n.method,
          'paid_with', to_jsonb(n.paid_methods), 'who', n.cust_name, 'when', n.created_at, 'reason', n.reason)
          order by n.amount desc), '[]')
          from (select * from wm_rows order by amount desc limit 10) n))
  ) into v_out;

  v_out := v_out || jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'flagged', jsonb_array_length(v_out->'customers') + jsonb_array_length(v_out->'staff'),
    'sentence', case
      when v_ref_n = 0 then format('No refunds in the last %s days.', v_days)
      else format('%s refunds in the last %s days. %s customer(s) and %s staff stand out, %s refund(s) have no matching payment and %s went back a different way from how they were paid.',
             v_ref_n, v_days, jsonb_array_length(v_out->'customers'), jsonb_array_length(v_out->'staff'),
             v_out#>>'{no_sale,count}', v_out#>>'{wrong_method,count}') end);
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.refund_abuse_watch(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rfa_build(p_tenant, p_days, now());
end $$;

-- Weekly notice (job runs daily; one notice per owner per ISO week): only when something stands out in the last 30 days.
create or replace function analytics.rfa_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from commerce.refunds r where r.tenant_id = m.tenant_id and r.created_at >= now() - interval '30 days')
  loop
    begin
      g := analytics.rfa_build(t.tenant_id, 30, now());
      if (g->>'flagged')::int > 0 or (g#>>'{no_sale,count}')::int >= 3 or (g#>>'{wrong_method,count}')::int >= 3 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Refunds worth a look', g->>'sentence',
               '/dashboard/shop/returns#refund-abuse', 'refund-abuse:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      raise warning 'rfa_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.rfa_rows(uuid, timestamptz, timestamptz), analytics.rfa_build(uuid, int, timestamptz),
  analytics.rfa_notify_all() from public, anon, authenticated;
revoke all on function analytics.refund_abuse_watch(uuid, int) from public, anon;
grant execute on function analytics.refund_abuse_watch(uuid, int) to authenticated;

select cron.schedule('refund-abuse-watch-daily', '6 11 * * *', 'select analytics.rfa_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'refund-abuse-watch-daily');
