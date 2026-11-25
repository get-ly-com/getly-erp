-- 977q (applied): spec reports carry the company's base currency so money columns show it, like the built-in reports
create or replace function intelligence.run_report_spec(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s intelligence.report_specs; rows jsonb; summ text;
begin
  select * into s from intelligence.report_specs where key = p_key;
  if s.key is null then raise exception 'Unknown report' using errcode = 'P0002'; end if;
  execute format('select coalesce(jsonb_agg(to_jsonb(q)), ''[]''::jsonb) from (%s) q', s.sql) into rows using p_tenant;
  if s.summary_sql is not null then execute s.summary_sql into summ using p_tenant; end if;
  return jsonb_build_object('key', s.key, 'title', s.title, 'question', s.question, 'columns', s.columns, 'rows', rows,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'summary', coalesce(summ, jsonb_array_length(rows) || ' row' || case when jsonb_array_length(rows) = 1 then '' else 's' end || '.'));
end $$;
revoke all on function intelligence.run_report_spec(uuid,text) from public, anon, authenticated;
