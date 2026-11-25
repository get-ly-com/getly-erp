-- 935: A report for every record type in every module (969 company tables)
--
-- Report key 'rec:<schema>.<table>' (only tables mapped in intelligence.department_tables): 12 months of how many
-- records and, when the table has a money column, how much; a status breakdown when it has a status column; rule-based
-- insights (trend, stuck statuses, biggest month). Department report rows carry 'open' = that key, so every line in
-- a department report opens its own report.

create or replace function intelligence.record_report(p_tenant uuid, p_ref text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  sch text := split_part(p_ref, '.', 1); tbl text := split_part(p_ref, '.', 2);
  dept text; money_col text; has_status boolean; rows jsonb; st jsonb; ins text[] := '{}'; v numeric; w numeric; title text; q text; base text := accounting.base_currency(p_tenant);
begin
  select d.name into dept from intelligence.department_tables dt join intelligence.departments d on d.module = dt.module
   where dt.schema_name = sch and dt.table_name = tbl limit 1;
  if dept is null then raise exception 'Unknown record type'; end if;
  select column_name into money_col from information_schema.columns
   where table_schema = sch and table_name = tbl and data_type in ('numeric','double precision','integer','bigint','real')
     and column_name in ('base_amount','total','amount','value','net','gross','grand_total','price','cost','fee','premium','salary')
   order by array_position(array['base_amount','total','amount','value','net','gross','grand_total','price','cost','fee','premium','salary'], column_name::text) limit 1;
  has_status := exists (select 1 from information_schema.columns where table_schema = sch and table_name = tbl and column_name = 'status');
  title := initcap(replace(regexp_replace(tbl, '^(fin|ins|ps|og|en|mn|res|sg|oo|jw|pk|cw|cc|isp|hosp|fn|aqua|fish|crop|media|air|dealer|ro|pb)_', ''), '_', ' '));

  q := format($f$
    with mon as (select generate_series((date_trunc('month', current_date) - interval '11 months')::date, date_trunc('month', current_date)::date, '1 month')::date mon),
    g as (select date_trunc('month', created_at)::date mon, count(*) n %s from %I.%I where tenant_id = $1 and created_at >= (date_trunc('month', current_date) - interval '11 months') group by 1)
    select jsonb_agg(jsonb_build_object('month', mon.mon, 'records', coalesce(g.n, 0) %s) order by mon.mon) from mon left join g on g.mon = mon.mon$f$,
    case when money_col is not null then format(', sum(%I) amt', money_col) else '' end, sch, tbl,
    case when money_col is not null then ', ''value'', round(coalesce(g.amt, 0), 2)' else '' end);
  execute q into rows using p_tenant;

  if has_status then
    execute format('select jsonb_agg(jsonb_build_object(''status'', s, ''n'', n) order by n desc) from (select coalesce(status::text, ''none'') s, count(*) n from %I.%I where tenant_id = $1 group by 1) z', sch, tbl)
      into st using p_tenant;
    if st is not null then
      ins := array_append(ins, 'By status: '||(select string_agg((e->>'status')||' '||(e->>'n'), ', ') from (select e from jsonb_array_elements(st) e limit 6) z)||'.');
      select sum((e->>'n')::int) filter (where e->>'status' ~* '^(open|pending|draft|new|submitted|in_progress|waiting|requested)$'), sum((e->>'n')::int) into v, w from jsonb_array_elements(st) e;
      if w > 0 and v / w > 0.5 and w >= 10 then ins := array_append(ins, round(v / w * 100)||'% are still open or pending. Check nothing is stuck.'); end if;
    end if;
  end if;

  select sum((e->>'records')::int) filter (where (e->>'month')::date >= date_trunc('month', current_date) - interval '2 months'),
         sum((e->>'records')::int) filter (where (e->>'month')::date < date_trunc('month', current_date) - interval '2 months' and (e->>'month')::date >= date_trunc('month', current_date) - interval '5 months')
    into v, w from jsonb_array_elements(rows) e;
  if w > 0 then ins := array_append(ins, 'Last 3 months: '||v::int||' against '||w::int||' the 3 before ('||case when v >= w then '+' else '' end||round((v - w) / w * 100)||'%).');
  elsif v > 0 then ins := array_append(ins, v::int||' in the last 3 months, none in the 3 before.'); end if;
  if money_col is not null then
    select sum((e->>'value')::numeric) into v from jsonb_array_elements(rows) e;
    ins := array_append(ins, 'Total '||replace(money_col, '_', ' ')||' over 12 months: '||intelligence.fmt(coalesce(v,0))||'.');
  end if;

  return jsonb_build_object('key', 'rec:'||p_ref, 'title', title, 'summary', dept||' · '||title||': records added each month for 12 months'||case when money_col is not null then ', with their '||replace(money_col,'_',' ') else '' end||'.',
    'columns', ('[{"key":"month","label":"Month","type":"month"},{"key":"records","label":"Records","type":"num"}' || case when money_col is not null then ',{"key":"value","label":"'||initcap(replace(money_col,'_',' '))||'","type":"money"}' else '' end || ']')::jsonb,
    'rows', coalesce(rows, '[]'::jsonb), 'insights', to_jsonb(ins[1:5]), 'base', base, 'generated_at', now());
end $$;

do $mig$
declare src text;
begin
  -- role_report hands 'rec:' keys to record_report
  src := pg_get_functiondef('intelligence.role_report(uuid,text)'::regprocedure);
  src := replace(src, $a$  else
    return null;
  end if;$a$, $a$  elsif p_key like 'rec:%' then
    return intelligence.record_report(p_tenant, substr(p_key, 5));
  else
    return null;
  end if;$a$);
  if position('record_report' in src) = 0 then raise exception 'role_report patch did not apply'; end if;
  execute src;

  -- department rows open their record report
  src := pg_get_functiondef('analytics.ceo_report_base(uuid,text,text)'::regprocedure);
  src := replace(src, $a$               'last', a->>'last_at') order by (a->>'total')::int desc, a->>'t')$a$,
                      $a$               'last', a->>'last_at', 'open', 'rec:'||(a->>'s')||'.'||(a->>'t')) order by (a->>'total')::int desc, a->>'t')$a$);
  if position($a$'open', 'rec:'$a$ in src) = 0 then raise exception 'dept patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.record_report(uuid, text), intelligence.role_report(uuid, text), analytics.ceo_report_base(uuid, text, text) from public, anon, authenticated;

-- 935b (applied): a base_amount column is labelled "value" in titles, columns and insights.

-- 936 / 936b (applied as separate migrations; see the database for intelligence.ceo_brief):
-- 'ceo_brief' report for any of the 1,350 trades: urgent alerts and serious book issues first, then money, customers,
-- book score, the trade's own measures (intelligence.trade_measures) and, for the company's own trade, the pack KPIs.
-- analytics.ceo_report_raw routes 'ceo_brief'; the catalogue lists it first under "Your trade"; role CEO, module industry.
