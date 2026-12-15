-- 8021 Cash-in and sales forecast (competitor gap: "revenue forecasting", "collections optimisation").
--
-- Two plain forecasts, rules only, read only:
--   Cash coming in, next 13 weeks. Every unpaid invoice (accounting.coll_open_items) is expected on its due date plus
--   that customer's usual lateness (8020 avg days late over the last 12 months, 0 when unknown). Anything whose
--   expected date has already passed lands in the coming week, unless the customer scores under 40 (8020 high risk)
--   or the invoice is disputed: then it is shown as "doubtful" and left out of the weekly totals.
--   Sales, next 3 months. Monthly invoiced sales (base currency, sent/partial/paid) for the last 12 months.
--   The forecast is the average of the last 3 full months, moved by the trend: the change between the last 3 months
--   and the 3 before, capped at +/-25%. Each month's figure is shown with the numbers behind it.
-- Owners, admins and accountants only (analytics.ceo_role).

create or replace function analytics.fc8021_forecast(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_today date := current_date;
  v_week0 date := date_trunc('week', current_date)::date;
  v_m0 date := date_trunc('month', current_date)::date;
  v_last3 numeric; v_prev3 numeric; v_trend numeric; v_weeks jsonb; v_doubt jsonb; v_hist jsonb; v_fc jsonb;
begin
  perform analytics.ceo_role(p_tenant);

  with sc as (select c.customer_id, c.score, coalesce(c.avg_late, 0) late from analytics.cs8020_compute(p_tenant, v_today) c),
  it as (
    select o.*, coalesce(sc.score, 70) score, (o.due_date + round(coalesce(sc.late, 0))::int) exp_d
      from accounting.coll_open_items(p_tenant) o left join sc on sc.customer_id = o.customer_id),
  cls as (
    select it.*, (it.disputed or (it.exp_d < v_today and it.score < 40)) doubtful,
           greatest(it.exp_d, v_today) land from it),
  wk as (select g::date ws from generate_series(v_week0, v_week0 + 7 * 12, interval '7 days') g)
  select jsonb_agg(jsonb_build_object('week_start', wk.ws,
           'amount', coalesce((select round(sum(c.base_balance), 2) from cls c where not c.doubtful
                                 and c.land >= wk.ws and c.land < wk.ws + 7), 0),
           'invoices', (select count(*) from cls c where not c.doubtful and c.land >= wk.ws and c.land < wk.ws + 7))
           order by wk.ws),
         (select jsonb_build_object(
            'later', coalesce((select round(sum(c.base_balance), 2) from cls c where not c.doubtful and c.land >= v_week0 + 91), 0),
            'doubtful', coalesce((select round(sum(c.base_balance), 2) from cls c where c.doubtful), 0),
            'doubtful_count', (select count(*) from cls c where c.doubtful)))
    into v_weeks, v_doubt from wk;

  with m as (select (v_m0 - make_interval(months => g))::date ms from generate_series(1, 12) g),
  s as (
    select date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date ms,
           sum(coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))) amt
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and coalesce(i.invoice_date, i.created_at::date) >= v_m0 - interval '12 months'
       and coalesce(i.invoice_date, i.created_at::date) < v_m0
     group by 1)
  select jsonb_agg(jsonb_build_object('month', m.ms, 'amount', round(coalesce(s.amt, 0), 2)) order by m.ms),
         coalesce(sum(s.amt) filter (where m.ms >= v_m0 - interval '3 months'), 0) / 3,
         coalesce(sum(s.amt) filter (where m.ms < v_m0 - interval '3 months' and m.ms >= v_m0 - interval '6 months'), 0) / 3
    into v_hist, v_last3, v_prev3
    from m left join s on s.ms = m.ms;

  v_trend := case when v_prev3 > 0 then least(greatest((v_last3 - v_prev3) / v_prev3, -0.25), 0.25) else 0 end;
  select jsonb_agg(jsonb_build_object('month', (v_m0 + make_interval(months => g))::date,
           'amount', round(v_last3 * power(1 + v_trend / 3, g + 1), 2)) order by g)
    into v_fc from generate_series(0, 2) g;

  return jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', v_today,
    'cash_weeks', coalesce(v_weeks, '[]'::jsonb), 'cash_other', v_doubt,
    'sales_history', coalesce(v_hist, '[]'::jsonb), 'sales_forecast', coalesce(v_fc, '[]'::jsonb),
    'why', jsonb_build_object('avg_last_3', round(v_last3, 2), 'avg_prev_3', round(v_prev3, 2),
                              'trend_pct', round(100 * v_trend, 1)));
end $$;

revoke all on function analytics.fc8021_forecast(uuid) from public, anon;
grant execute on function analytics.fc8021_forecast(uuid) to authenticated;
