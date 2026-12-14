-- 5520 Price fit per customer: how safely each regular customer could take a price rise.
-- Rules only, read-only. Built on drift watch (analytics.drift_rows: orders, gap, steady/smaller/quiet/lost)
-- plus how fast they pay and how much of your sales they are.
--
-- Score 0-100:
--   buying pattern  steady 40, smaller 10, quiet 0 (lost customers are left out)
--   payment speed   on time or early 25, up to 15 days late 15, up to 45 days late 5, later 0 (paid invoices, last 2 years)
--   loyalty         12+ orders 20, 6+ orders 12, otherwise 5
--   growing         recent orders at least as big as usual 15
--   big customer    more than 20% of last year's sales: minus 15 (losing them would hurt more than the rise helps)
-- Advice: 70+ raise 5%, 45-69 raise 2%, under 45 hold. Extra = last year's sales from them x the rise.

create or replace function analytics.price_fit(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_total numeric; v_rows jsonb;
begin
  select coalesce(sum(year_value), 0) into v_total from analytics.drift_rows(p_tenant) where kind <> 'lost';

  with d as (select * from analytics.drift_rows(p_tenant) where kind <> 'lost'),
  pay as (
    select i.customer_id, round(avg(greatest(i.paid_at::date - i.due_date, -30)))::int late, count(*)::int n
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.paid_at is not null and i.due_date is not null
       and i.paid_at > now() - interval '730 days'
     group by 1),
  s as (
    select d.*, p.late, coalesce(p.n, 0) paid_n,
           case when v_total > 0 then round(100 * d.year_value / v_total, 1) else 0 end share,
           (case d.kind when 'steady' then 40 when 'smaller' then 10 else 0 end)
         + (case when p.late is null then 10 when p.late <= 0 then 25 when p.late <= 15 then 15 when p.late <= 45 then 5 else 0 end)
         + (case when d.orders >= 12 then 20 when d.orders >= 6 then 12 else 5 end)
         + (case when d.usual_avg > 0 and d.recent_avg >= d.usual_avg then 15 else 0 end)
         - (case when v_total > 0 and d.year_value > 0.2 * v_total then 15 else 0 end) score
      from d left join pay p on p.customer_id = d.customer_id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'customer_id', customer_id, 'name', name, 'orders', orders, 'kind', kind, 'last_day', last_day,
           'year_value', year_value, 'share', share, 'late', late, 'paid_n', paid_n,
           'score', greatest(score, 0),
           'advice', case when score >= 70 then 'raise' when score >= 45 then 'small' else 'hold' end,
           'pct', case when score >= 70 then 5 when score >= 45 then 2 else 0 end,
           'extra', round(year_value * case when score >= 70 then 0.05 when score >= 45 then 0.02 else 0 end, 2),
           'why', array_remove(array[
             case kind when 'steady' then 'buys on a steady rhythm' when 'smaller' then 'recent orders are smaller' when 'quiet' then 'has gone quiet' end,
             case when late is null then 'no paid invoices to judge' when late <= 0 then 'pays on time' when late <= 15 then 'pays a little late'
                  else 'pays ' || late || ' days late on average' end,
             orders || ' orders',
             case when usual_avg > 0 and recent_avg >= usual_avg then 'orders are growing' end,
             case when v_total > 0 and year_value > 0.2 * v_total then share || '% of your sales, so a loss would hurt' end], null))
         order by score desc, year_value desc), '[]'::jsonb)
    into v_rows from (select * from s order by score desc, year_value desc limit 500) z;

  return jsonb_build_object(
    'role', v_role, 'currency', accounting.base_currency(p_tenant), 'customers', v_rows,
    'summary', jsonb_build_object(
      'raise', (select count(*) from jsonb_array_elements(v_rows) r where r->>'advice' = 'raise'),
      'small', (select count(*) from jsonb_array_elements(v_rows) r where r->>'advice' = 'small'),
      'hold', (select count(*) from jsonb_array_elements(v_rows) r where r->>'advice' = 'hold'),
      'extra', (select coalesce(sum((r->>'extra')::numeric), 0) from jsonb_array_elements(v_rows) r)));
end $$;

revoke all on function analytics.price_fit(uuid) from public, anon;
grant execute on function analytics.price_fit(uuid) to authenticated;
