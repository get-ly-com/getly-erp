-- 6750 Sales seasonality index.
--
-- For every item category: how each calendar month usually sells against that category's own monthly average
-- (index 100 = average), and what the coming month usually looks like.
--
-- This is not the Season Prep Planner (5740, whole business by week, stock/staff/cash to prepare) and not Smart Reorder
-- (5341, item by item buy quantities). It is a plain table per category per calendar month, the thing both of them
-- are built on top of in a manager's head.
--
--   Sales     invoice line items (accounting.invoices.line_items) that carry an item_id, on invoices that are sent, partly
--             paid or paid, quantity x unit price (before tax) in the company's base currency (x the invoice exchange rate).
--             The category is inventory.items.category_id -> inventory.categories; items without a category are one group
--             "No category". Lines typed without an item are left out, because they have no category.
--   Window    the 24 complete calendar months before the current month. The current month is never counted.
--   Average   category sales in the window / months from its first sale to the last complete month (zero months count).
--   Index     for each calendar month, the average of that month's sales across the years in the window / the average above x 100.
--   Needs     12 or more months from its first sale to the last complete month AND sales in at least 6 of those months.
--             Categories with less are listed as "still learning" with how many months they have.
--   Next      the index of next calendar month. 130+ much busier, 115+ busier, 85 or less quieter, 70 or less much quieter.
-- Rules only, no AI. Read only: no new tables. Owners, admins and accountants (analytics.ceo_role).

-- Sales per category per calendar month, base currency
create or replace function analytics.ssi_monthly(p_tenant uuid, p_today date default current_date)
returns table (category text, m date, sales numeric)
language sql stable security definer set search_path to '' as $$
  select coalesce(c.name, 'No category'), date_trunc('month', i.invoice_date)::date,
         sum(round(q.qty * q.price * coalesce(nullif(i.exchange_rate, 0), 1), 2))
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
    cross join lateral (select case when (l->>'quantity') ~ '^-?[0-9]+(\.[0-9]+)?$' then (l->>'quantity')::numeric else 0 end qty,
                               case when (l->>'unit_price') ~ '^-?[0-9]+(\.[0-9]+)?$' then (l->>'unit_price')::numeric else 0 end price) q
    join inventory.items it on it.tenant_id = p_tenant and (l->>'item_id') ~ '^[0-9a-fA-F-]{36}$' and it.id = (l->>'item_id')::uuid
    left join inventory.categories c on c.id = it.category_id and c.tenant_id = p_tenant
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and i.invoice_date >= (date_trunc('month', p_today) - interval '24 months')::date
     and i.invoice_date < date_trunc('month', p_today)::date
   group by 1, 2
$$;

-- The whole answer for one company. No role check: callers are sales_seasonality_index (checks) and the monthly job.
create or replace function analytics.ssi_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_last date := (date_trunc('month', p_today) - interval '1 month')::date;
  v_next int := extract(month from date_trunc('month', p_today) + interval '1 month')::int;
  v_next_name text := to_char(date_trunc('month', p_today) + interval '1 month', 'FMMonth');
  v_mon jsonb; v_cats jsonb; v_learning jsonb; v_hot jsonb; v_sentence text; v_n int;
begin
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_mon from analytics.ssi_monthly(p_tenant, p_today) x;

  with ssi_m as materialized (
    select * from jsonb_to_recordset(v_mon) as t(category text, m date, sales numeric)
  ), cat as (
    select category, min(m) filter (where sales > 0) first_m, sum(sales) total, count(*) filter (where sales > 0) sell_m
      from ssi_m group by 1 having sum(sales) > 0
  ), el as (
    select c.*, ((extract(year from v_last)::int - extract(year from first_m)::int) * 12
                 + extract(month from v_last)::int - extract(month from first_m)::int + 1) span
      from cat c
  ), ok as (
    select * from el where span >= 12 and sell_m >= 6 order by total desc limit 12
  ), cal as (
    select o.category, extract(month from g.m)::int cm, coalesce(x.sales, 0) s
      from ok o cross join lateral generate_series(o.first_m, v_last, interval '1 month') g(m)
      left join ssi_m x on x.category = o.category and x.m = g.m::date
  ), idx as (
    select o.category, a.cm, round(100 * a.avg_s / (o.total / o.span))::int ix
      from ok o join (select category, cm, avg(s) avg_s from cal group by 1, 2) a on a.category = o.category
  ), shaped as (
    select o.category, o.span, o.total, round(o.total / o.span, 2) avg_m,
           (select jsonb_agg(coalesce(i.ix, 0) order by g.n) from generate_series(1, 12) g(n)
              left join idx i on i.category = o.category and i.cm = g.n) arr,
           (select ix from idx i where i.category = o.category and i.cm = v_next) next_ix,
           (select cm from idx i where i.category = o.category order by ix desc, cm limit 1) peak_cm,
           (select max(ix) from idx i where i.category = o.category) peak_ix,
           (select cm from idx i where i.category = o.category order by ix, cm limit 1) low_cm,
           (select min(ix) from idx i where i.category = o.category) low_ix
      from ok o
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'category', category, 'months_of_data', span, 'avg_monthly', avg_m, 'index', arr,
           'next_index', next_ix,
           'next_label', case when next_ix >= 130 then 'much_busier' when next_ix >= 115 then 'busier'
                              when next_ix <= 70 then 'much_quieter' when next_ix <= 85 then 'quieter' else 'normal' end,
           'next_expected', round(avg_m * next_ix / 100, 2),
           'peak_month', peak_cm, 'peak_index', peak_ix, 'low_month', low_cm, 'low_index', low_ix) order by total desc), '[]'::jsonb)
    into v_cats from shaped;

  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'months_of_data', span, 'selling_months', sell_m) order by total desc), '[]'::jsonb)
    into v_learning
    from (select category, sum(sales) total, count(*) filter (where sales > 0) sell_m,
                 ((extract(year from v_last)::int - extract(year from min(m) filter (where sales > 0))::int) * 12
                  + extract(month from v_last)::int - extract(month from min(m) filter (where sales > 0))::int + 1) span
            from jsonb_to_recordset(v_mon) as r(category text, m date, sales numeric) group by 1 having sum(sales) > 0) t
   where not (span >= 12 and sell_m >= 6)
     and category not in (select x->>'category' from jsonb_array_elements(v_cats) x);

  select coalesce(jsonb_agg(x order by abs((x->>'next_index')::int - 100) desc), '[]'::jsonb) into v_hot
    from jsonb_array_elements(v_cats) x where x->>'next_label' <> 'normal';

  v_n := jsonb_array_length(v_cats);
  v_sentence := case
    when v_n = 0 then 'Not enough sales history yet: a category needs 12 months and sales in at least 6 of them.'
    when jsonb_array_length(v_hot) = 0 then format('%s usually sells close to normal in every category.', v_next_name)
    else format('%s usually sells %s.', v_next_name,
      (select string_agg(format('%s in %s (%s)', case when h->>'next_label' in ('much_busier', 'busier') then 'more' else 'less' end,
                                h->>'category', h->>'next_index'), ', ')
         from (select h from jsonb_array_elements(v_hot) h limit 3) q(h))) end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'next_month', v_next, 'next_month_name', v_next_name,
    'status', case when v_n = 0 then 'not_enough' else 'ok' end,
    'categories', v_cats, 'highlights', v_hot, 'learning', v_learning, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.sales_seasonality_index(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ssi_build(p_tenant, current_date);
end $$;

-- Monthly (day 1): tell the owners once which categories usually get much busier next month.
create or replace function analytics.ssi_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; v_list text; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.invoice_date >= current_date - 400)
  loop
    begin
      g := analytics.ssi_build(t.tenant_id, current_date);
      select string_agg(format('%s (index %s)', h->>'category', h->>'next_index'), ', ') into v_list
        from (select h from jsonb_array_elements(g->'highlights') h where h->>'next_label' = 'much_busier' limit 3) q(h);
      if v_list is not null then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (g->>'next_month_name') || ' is usually a busy month',
               'Categories that usually sell much more than their average in ' || (g->>'next_month_name') || ': ' || v_list || '.',
               '/dashboard/analytics/forecast#seasonality', 'ssi:' || v_key, 'insights'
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

revoke all on function analytics.ssi_monthly(uuid, date), analytics.ssi_build(uuid, date),
  analytics.ssi_notify_all() from public, anon, authenticated;
revoke all on function analytics.sales_seasonality_index(uuid) from public, anon;
grant execute on function analytics.sales_seasonality_index(uuid) to authenticated;

select cron.schedule('sales-seasonality-index-monthly', '15 12 1 * *', 'select analytics.ssi_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'sales-seasonality-index-monthly');
