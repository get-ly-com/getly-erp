-- 1614: Register sales report for the shop (POS).
-- One read-only report over the register's own sales: totals against the previous period, sales by
-- hour of day and by weekday (in the viewer's time zone), by the staff member who rang them up, by
-- payment method (with refunds), and the best-selling items. Plain sums over commerce.orders,
-- order_payments, order_lines and refunds. Rules only, no AI, no other companies' data.
-- Rebuilt from the Nov 26 "godmode POS" drafts (1605-1609), which made a second transactions ledger
-- next to commerce.orders, hard-coded a 15% tax, compared margins against "peers", and used RLS that
-- called a function that does not exist. None of that is kept.
-- Additive only: one new function, no tables. Undo: supabase/rollback/1614_pos_sales_report_down.sql

create or replace function commerce.pos_sales_report(p_tenant uuid, p_days integer default 30, p_tz text default 'UTC')
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 1), 366);
  v_tz text := 'UTC';
  v_from timestamptz;
  v_prev timestamptz;
  v_out jsonb;
begin
  perform commerce.require_reader(p_tenant);
  if p_tz is not null and length(p_tz) <= 64 and exists (select 1 from pg_catalog.pg_timezone_names where name = p_tz) then
    v_tz := p_tz;
  end if;
  -- Periods start at local midnight: today plus the days before it.
  v_from := (date_trunc('day', now() at time zone v_tz) - make_interval(days => v_days - 1)) at time zone v_tz;
  v_prev := v_from - make_interval(days => v_days);

  with ord as (
    select o.id, o.created_by, o.created_at, coalesce(o.total, 0) as total, coalesce(o.tax, 0) as tax,
      coalesce(o.discount, 0) as discount, (o.created_at at time zone v_tz) as local_at
    from commerce.orders o
    where o.tenant_id = p_tenant and o.channel = 'pos' and o.status <> 'cancelled' and o.created_at >= v_prev
  ), cur as (
    select * from ord where created_at >= v_from
  ), refs as (
    select r.method, r.amount, r.created_at
    from commerce.refunds r join commerce.orders o on o.id = r.order_id
    where r.tenant_id = p_tenant and o.tenant_id = p_tenant and o.channel = 'pos' and r.created_at >= v_prev
  ), pays as (
    select p.method, p.amount
    from commerce.order_payments p join commerce.orders o on o.id = p.order_id
    where p.tenant_id = p_tenant and o.tenant_id = p_tenant and o.channel = 'pos' and o.status <> 'cancelled'
      and p.created_at >= v_from
  )
  select jsonb_build_object(
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'days', v_days,
    'tz', v_tz,
    'from', (v_from at time zone v_tz)::date,
    'to', (now() at time zone v_tz)::date,
    'totals', (select jsonb_build_object(
        'sales', count(*),
        'gross', coalesce(sum(total), 0),
        'tax', coalesce(sum(tax), 0),
        'discounts', coalesce(sum(discount), 0),
        'refunds', (select coalesce(sum(amount), 0) from refs where created_at >= v_from),
        'net', coalesce(sum(total), 0) - (select coalesce(sum(amount), 0) from refs where created_at >= v_from),
        'average', case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end,
        'items', (select coalesce(sum(l.quantity - l.returned), 0) from commerce.order_lines l join cur on cur.id = l.order_id where l.tenant_id = p_tenant))
      from cur),
    'previous', (select jsonb_build_object(
        'sales', count(*),
        'gross', coalesce(sum(total), 0),
        'net', coalesce(sum(total), 0) - (select coalesce(sum(amount), 0) from refs where created_at < v_from))
      from ord where created_at < v_from),
    'by_hour', (select jsonb_agg(jsonb_build_object('hour', h, 'sales', coalesce(x.sales, 0), 'total', coalesce(x.total, 0)) order by h)
      from generate_series(0, 23) h
      left join (select extract(hour from local_at)::int as hour, count(*) as sales, sum(total) as total from cur group by 1) x on x.hour = h),
    'by_weekday', (select jsonb_agg(jsonb_build_object('day', d, 'sales', coalesce(x.sales, 0), 'total', coalesce(x.total, 0)) order by d)
      from generate_series(1, 7) d
      left join (select extract(isodow from local_at)::int as day, count(*) as sales, sum(total) as total from cur group by 1) x on x.day = d),
    'by_staff', coalesce((select jsonb_agg(jsonb_build_object(
          'name', coalesce((select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = x.created_by), 'Unknown'),
          'sales', x.sales, 'total', x.total, 'average', round(x.total / x.sales, 2)) order by x.total desc)
      from (select created_by, count(*) as sales, sum(total) as total from cur group by 1) x), '[]'::jsonb),
    'by_method', coalesce((select jsonb_agg(jsonb_build_object('method', m.method, 'payments', m.payments, 'taken', m.taken, 'refunded', m.refunded) order by m.taken desc)
      from (
        select coalesce(p.method, r.method) as method, coalesce(p.payments, 0) as payments, coalesce(p.taken, 0) as taken, coalesce(r.refunded, 0) as refunded
        from (select method, count(*) as payments, sum(amount) as taken from pays group by 1) p
        full join (select method, sum(amount) as refunded from refs where created_at >= v_from group by 1) r on r.method = p.method
      ) m), '[]'::jsonb),
    'top_items', coalesce((select jsonb_agg(t) from (
        select l.name, sum(l.quantity - l.returned) as quantity,
          sum(l.net) - sum(case when l.quantity > 0 then round(l.net * l.returned / l.quantity, 2) else 0 end) as revenue
        from commerce.order_lines l join cur on cur.id = l.order_id
        where l.tenant_id = p_tenant
        group by l.name
        having sum(l.quantity - l.returned) > 0
        order by 3 desc, 2 desc
        limit 10) t), '[]'::jsonb)
  ) into v_out;
  return v_out;
end;
$$;

revoke all on function commerce.pos_sales_report(uuid, integer, text) from public, anon;
grant execute on function commerce.pos_sales_report(uuid, integer, text) to authenticated;

notify pgrst, 'reload schema';
