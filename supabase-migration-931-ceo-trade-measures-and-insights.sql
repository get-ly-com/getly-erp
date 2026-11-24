-- 931: Industry measures for every trade, and "What stands out" on every report (rules, no AI)
--
-- 1. Trade measures (all 1,350 trades). Every trade screen in core.industry_screens declares what its records add up
--    (balance.out / balance.label, or a count). intelligence.trade_measures(p_tenant, p_trade) turns each into a
--    measure for that company: last 30 days, the 30 days before, change. The industry report shows them after the
--    pack KPIs, marked "Your trade records".
-- 2. Insights. analytics.ceo_report (3-arg) now returns 'insights': up to 5 plain sentences per report, written by
--    rules from the report's own rows: what is rising or falling, what stopped, what is concentrated, what is piling up.
--    The previous body is kept as analytics.ceo_report_base.

create or replace function intelligence.trade_measures(p_tenant uuid, p_trade text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_screens jsonb := (select screens from core.industry_screens where code = p_trade);
begin
  if v_screens is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'label', regexp_replace(coalesce(s->'balance'->>'label', s->>'name'), '\s*(to date|logged)$', '', 'i') || ' (30 days)',
             'screen', s->>'name',
             'value', st.now30, 'before', st.prev30,
             'change', case when st.prev30 > 0 then round((st.now30 - st.prev30) / st.prev30 * 100, 0) end,
             'unit', case when (s->'balance'->>'count')::boolean or s->'balance'->>'out' is null then 'count' else '' end)
           order by st.now30 desc nulls last, s->>'name')
    from jsonb_array_elements(v_screens) s
    cross join lateral (
      select
        case when (s->'balance'->>'count')::boolean or s->'balance'->>'out' is null
             then count(*) filter (where r.created_at > now() - interval '30 days')::numeric
             else round(sum(case when r.created_at > now() - interval '30 days' and (r.data->>(s->'balance'->>'out')) ~ '^-?[0-9]+(\.[0-9]+)?$'
                                 then (r.data->>(s->'balance'->>'out'))::numeric end), 2) end now30,
        case when (s->'balance'->>'count')::boolean or s->'balance'->>'out' is null
             then count(*) filter (where r.created_at <= now() - interval '30 days' and r.created_at > now() - interval '60 days')::numeric
             else round(sum(case when r.created_at <= now() - interval '30 days' and r.created_at > now() - interval '60 days'
                                      and (r.data->>(s->'balance'->>'out')) ~ '^-?[0-9]+(\.[0-9]+)?$'
                                 then (r.data->>(s->'balance'->>'out'))::numeric end), 2) end prev30
      from commerce.ir_records r where r.tenant_id = p_tenant and r.type_code = s->>'code' and r.created_at > now() - interval '60 days') st
    where s ? 'balance'), '[]'::jsonb);
end $$;

-- Industry report: pack KPIs plus the company's own trade measures
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_report(uuid,text)'::regprocedure);
  src := replace(src, $a$    k := intelligence.industry_kpis_full(p_tenant);$a$,
$a$    k := intelligence.industry_kpis_full(p_tenant)
      || coalesce((select jsonb_agg(jsonb_build_object('label', m->>'label', 'value', m->'value', 'unit', m->>'unit', 'period', 'last 30 days',
                     'description', m->>'screen'||' records'||case when (m->>'change') is not null then ', '||(m->>'change')||'% against the 30 days before' else '' end,
                     'source', 'trade', 'tracked', true))
                   from jsonb_array_elements(intelligence.trade_measures(p_tenant, (select template from core.tenant_industry where tenant_id = p_tenant))) m), '[]'::jsonb);$a$);
  src := replace(src, $a$'tracked', case x->>'source' when 'pack' then 'Your industry' when 'sector' then 'Similar industries' else 'Every business' end))$a$,
                      $a$'tracked', case x->>'source' when 'pack' then 'Your industry' when 'sector' then 'Similar industries' when 'trade' then 'Your trade records' else 'Every business' end))$a$);
  if position('trade_measures' in src) = 0 or position('Your trade records' in src) = 0 then raise exception 'industry report patch did not apply'; end if;
  execute src;
end $mig$;

-- Keep the current 3-arg body as ceo_report_base; the new ceo_report adds insights
alter function analytics.ceo_report(uuid, text, text) rename to ceo_report_base;

create or replace function analytics.ceo_insights(p_key text, r jsonb)
returns jsonb language plpgsql stable set search_path = '' as $$
declare rows jsonb := coalesce(r->'rows', '[]'::jsonb); ins text[] := '{}'; x jsonb; v numeric; w numeric; n int; t text;
begin
  if p_key like 'dept:%' then
    for x in select e from jsonb_array_elements(rows) e where (e->>'change')::numeric >= 50 and (e->>'d90')::int >= 5 order by (e->>'change')::numeric desc limit 2 loop
      ins := array_append(ins, (x->>'record')||' is up '||(x->>'change')||'% on the 90 days before ('||(x->>'d90')||' in the last 90 days).');
    end loop;
    for x in select e from jsonb_array_elements(rows) e where (e->>'change')::numeric <= -50 order by (e->>'change')::numeric limit 2 loop
      ins := array_append(ins, (x->>'record')||' is down '||abs((x->>'change')::numeric)||'% on the 90 days before.');
    end loop;
    select count(*), string_agg(e->>'record', ', ' order by (e->>'total')::int desc) filter (where true) into n, t
      from (select e from jsonb_array_elements(rows) e where (e->>'d90')::int = 0 and (e->>'total')::int > 0 order by (e->>'total')::int desc limit 3) q(e);
    if n > 0 then ins := array_append(ins, 'Nothing new in 90 days for: '||t||'. Still in use?'); end if;
    select e into x from jsonb_array_elements(rows) e order by (e->>'d30')::int desc limit 1;
    if (x->>'d30')::int > 0 then ins := array_append(ins, 'Busiest in the last 30 days: '||(x->>'record')||' ('||(x->>'d30')||').'); end if;

  elsif p_key = 'trade' then
    for x in select e from jsonb_array_elements(rows) e where (e->>'open')::int >= 10 and (e->>'done')::int = 0 order by (e->>'open')::int desc limit 2 loop
      ins := array_append(ins, (x->>'open')||' '||(x->>'screen')||' records are open and none are marked done. Close them or check they are being followed up.');
    end loop;
    select count(*) into n from jsonb_array_elements(rows) e where (e->>'total')::int = 0;
    if n > 0 then ins := array_append(ins, n||' of this trade''s record types have never been used. They may cover checks your trade is expected to keep.'); end if;
    for x in select e from jsonb_array_elements(rows) e where (e->>'total')::int > 0 and (e->>'d30')::int = 0 order by (e->>'total')::int desc limit 2 loop
      ins := array_append(ins, (x->>'screen')||': nothing recorded in 30 days (last on '||coalesce(x->>'last','?')||').');
    end loop;

  elsif p_key = 'pnl_monthly' then
    select count(*) filter (where (e->>'profit')::numeric < 0), count(*) filter (where (e->>'revenue')::numeric <> 0 or (e->>'costs')::numeric <> 0) into n, v from jsonb_array_elements(rows) e;
    if v > 0 then ins := array_append(ins, n||' of the last '||v::int||' active months made a loss.'); end if;
    select e into x from jsonb_array_elements(rows) e where (e->>'revenue')::numeric <> 0 order by (e->>'profit')::numeric limit 1;
    if x is not null then ins := array_append(ins, 'Worst month: '||to_char((x->>'month')::date, 'Mon YYYY')||', profit '||intelligence.fmt((x->>'profit')::numeric)||'.'); end if;
    select e into x from jsonb_array_elements(rows) e where (e->>'revenue')::numeric <> 0 order by (e->>'profit')::numeric desc limit 1;
    if x is not null then ins := array_append(ins, 'Best month: '||to_char((x->>'month')::date, 'Mon YYYY')||', profit '||intelligence.fmt((x->>'profit')::numeric)||'.'); end if;

  elsif p_key = 'gross_margin' then
    select avg((e->>'margin')::numeric) into v from (select e from jsonb_array_elements(rows) e where e->>'margin' is not null order by e->>'month' desc limit 3) q(e);
    select avg((e->>'margin')::numeric) into w from (select e from jsonb_array_elements(rows) e where e->>'margin' is not null order by e->>'month' desc offset 3 limit 3) q(e);
    if v is not null and w is not null then
      ins := array_append(ins, 'Gross margin averaged '||round(v,1)||'% over the last 3 months against '||round(w,1)||'% the 3 before'||case when v < w - 5 then ': falling, check purchase prices and discounts.' when v > w + 5 then ': improving.' else '.' end);
    end if;
    select count(*) into n from jsonb_array_elements(rows) e where (e->>'revenue')::numeric > 0 and (e->>'cogs')::numeric = 0;
    if n > 0 then ins := array_append(ins, n||' months have sales but no cost of goods booked. If you sell goods, the margin is overstated.'); end if;

  elsif p_key = 'cash_monthly' then
    select count(*) filter (where (e->>'net')::numeric < 0) into n from (select e from jsonb_array_elements(rows) e order by e->>'month' desc limit 6) q(e);
    ins := array_append(ins, 'More cash went out than came in during '||n||' of the last 6 months.');
    select e into x from jsonb_array_elements(rows) e order by (e->>'closing')::numeric limit 1;
    if x is not null then ins := array_append(ins, 'Lowest month-end cash: '||intelligence.fmt((x->>'closing')::numeric)||' in '||to_char((x->>'month')::date, 'Mon YYYY')||'.'); end if;

  elsif p_key = 'expense_trend' then
    for x in select e from jsonb_array_elements(rows) e limit 15 loop
      select (x->>k.key)::numeric into v from jsonb_each(x) k where k.key ~ '^m[0-9]{6}$' order by k.key desc limit 1;
      select avg(k.value::text::numeric) into w from (select * from jsonb_each(x) k where k.key ~ '^m[0-9]{6}$' order by k.key desc offset 1) k;
      if w > 0 and v > w * 1.5 and v - w > 500 then
        ins := array_append(ins, (x->>'account')||': '||intelligence.fmt(v)||' this month against about '||intelligence.fmt(w)||' a month before.');
      end if;
      exit when array_length(ins, 1) >= 3;
    end loop;

  elsif p_key = 'ar_aging' then
    select sum((e->>'total')::numeric), sum((e->>'d60')::numeric + (e->>'d90')::numeric + (e->>'d90p')::numeric) into v, w from jsonb_array_elements(rows) e;
    if v > 0 then ins := array_append(ins, round(w / v * 100)||'% of what customers owe is more than 30 days late.'); end if;
    select e into x from jsonb_array_elements(rows) e order by (e->>'total')::numeric desc limit 1;
    if v > 0 and x is not null then ins := array_append(ins, (x->>'customer')||' owes '||round((x->>'total')::numeric / v * 100)||'% of the total ('||intelligence.fmt((x->>'total')::numeric)||').'); end if;

  elsif p_key = 'top_customers' then
    select (e->>'cumulative')::numeric into w from jsonb_array_elements(rows) with ordinality q(e, i) where i <= 3 order by i desc limit 1;
    if w is not null then ins := array_append(ins, 'Your top 3 customers bring in '||round(w)||'% of sales'||case when w > 50 then ': losing one would hurt. Grow the rest.' else '.' end); end if;
    select count(*) into n from jsonb_array_elements(rows) e where (e->>'last')::date < current_date - 90;
    if n > 0 then ins := array_append(ins, n||' of these customers have not been invoiced in 90 days.'); end if;

  elsif p_key = 'new_customers' then
    select count(*) filter (where (e->>'new_n')::int = 0) into n from (select e from jsonb_array_elements(rows) e order by e->>'month' desc limit 6) q(e);
    ins := array_append(ins, case when n = 0 then 'You won new customers in each of the last 6 months.' else 'No new customers in '||n||' of the last 6 months.' end);

  elsif p_key = 'quiet_customers' then
    select e into x from jsonb_array_elements(rows) e order by (e->>'sales')::numeric desc limit 1;
    if x is not null then ins := array_append(ins, 'Call '||(x->>'customer')||' first: '||intelligence.fmt((x->>'sales')::numeric)||' last year, quiet for '||(x->>'days')||' days.'); end if;

  elsif p_key = 'pipeline' then
    select e into x from jsonb_array_elements(rows) e order by (e->>'value')::numeric desc limit 1;
    if x is not null then ins := array_append(ins, 'Most of the pipeline sits in '||(x->>'stage')||' ('||intelligence.fmt((x->>'value')::numeric)||').'); end if;

  elsif p_key = 'ap_aging' then
    select sum((e->>'total')::numeric), sum((e->>'d60p')::numeric) into v, w from jsonb_array_elements(rows) e;
    if w > 0 then ins := array_append(ins, intelligence.fmt(w)||' to suppliers is more than 60 days late. Expect stop-supply or late fees.'); end if;

  elsif p_key = 'top_suppliers' then
    select e into x from jsonb_array_elements(rows) e order by (e->>'share')::numeric desc limit 1;
    if (x->>'share')::numeric > 40 then ins := array_append(ins, (x->>'supplier')||' takes '||(x->>'share')||'% of your supplier spend. Have a second source ready.'); end if;

  elsif p_key = 'headcount' then
    select e into x from jsonb_array_elements(rows) e where (e->>'turnover')::numeric > 0 order by (e->>'turnover')::numeric desc limit 1;
    if x is not null then ins := array_append(ins, (x->>'department')||' has the highest turnover: '||(x->>'turnover')||'% in 12 months.'); end if;

  elsif p_key = 'payroll_share' then
    select (e->>'share')::numeric into v from jsonb_array_elements(rows) e where e->>'share' is not null order by e->>'month' desc limit 1;
    select avg((e->>'share')::numeric) into w from jsonb_array_elements(rows) e where e->>'share' is not null;
    if v is not null then ins := array_append(ins, 'Latest month: payroll took '||round(v,1)||'% of sales against '||round(w,1)||'% on average'||case when v > 50 then '. Above half of sales is hard to sustain.' else '.' end); end if;

  elsif p_key = 'stock_value' then
    select sum((e->>'share')::numeric) into v from (select e from jsonb_array_elements(rows) e order by (e->>'value')::numeric desc limit 3) q(e);
    if v is not null then ins := array_append(ins, 'Three items hold '||round(v)||'% of your stock value.'); end if;

  elsif p_key in ('reorder','slow_stock') then
    select e into x from jsonb_array_elements(rows) e limit 1;
    if x is not null then ins := array_append(ins, case when p_key = 'reorder' then 'Most urgent: '||(x->>'item')||' ('||coalesce(x->>'qty','0')||' left, reorder at '||(x->>'level')||').'
                                                  else 'Biggest still item: '||(x->>'item')||', worth '||intelligence.fmt((x->>'value')::numeric)||'. Discount, return or write it off.' end); end if;

  elsif p_key = 'industry_kpis' or p_key like 'module:%' then
    select count(*) filter (where e->>'value' is null), count(*) into n, v from jsonb_array_elements(rows) e;
    if n > 0 then ins := array_append(ins, n||' of '||v::int||' measures have no data yet. Recording that activity in Get-ly fills them in.'); end if;
    for x in select e from jsonb_array_elements(rows) e where e->>'tracked' = 'Your trade records' and (e->>'about') ~ '-[0-9]+% against' limit 2 loop
      ins := array_append(ins, (x->>'measure')||' fell: '||(x->>'about')||'.');
    end loop;

  elsif p_key = 'country' then
    for x in select e from jsonb_array_elements(rows) e where (e->>'note') ~* 'registration is required|prepare to register|convert before' loop
      ins := array_append(ins, (x->>'item')||': '||(x->>'note')||'.');
    end loop;
    if exists (select 1 from jsonb_array_elements(rows) e where e->>'status' like 'Starter%') then
      ins := array_append(ins, 'Some rules for this country are still a starter draft. Check them with your accountant before relying on them.');
    end if;
  end if;

  return to_jsonb(ins[1:5]);
end $$;

create or replace function analytics.ceo_report(p_tenant uuid, p_key text, p_param text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := analytics.ceo_report_base(p_tenant, p_key, p_param);
begin
  return r || jsonb_build_object('insights', analytics.ceo_insights(p_key, r));
end $$;

revoke all on function intelligence.trade_measures(uuid, text), analytics.ceo_insights(text, jsonb), analytics.ceo_report_base(uuid, text, text) from public, anon, authenticated;
revoke all on function analytics.ceo_report(uuid, text, text), analytics.ceo_report(uuid, text) from public, anon;
grant execute on function analytics.ceo_report(uuid, text, text), analytics.ceo_report(uuid, text) to authenticated;

-- Applied in parts: 931a_trade_measures (trade_measures + industry report patch), 931b_ceo_report_insights
-- (rename to ceo_report_base, ceo_insights, wrapper), 931c_insights_grammar (singular/plural in four sentences:
-- "1 month has", "1 of these customers has", "1 of N measures has", "1 of this trade's record types has").
