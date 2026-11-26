-- 1169: written (hand-checked) templates per trade, from scripts/trade-templates-written/out/<code>.json.
-- Stored as non-generated rows at the trade's scope, so the rules generator never overwrites them.
-- scripts/module-templates.py also merges these files into the public JSON, so a full reload keeps them.
create or replace function core.trade_written_input(p_code text)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('module_key', module_key, 'kind', kind, 'key', key, 'title', title, 'body', body)
                            order by module_key, kind, key), '[]')
    from core.templates_for(p_code, null)
   where kind in ('email', 'sms', 'canned')
     and module_key not in ('developer_api','integrations','security','access','team','discuss','meetings','hr','workforce',
                            'compensation','travel','spend','procurement','partners','partners_portal','marketplace')
$$;
revoke all on function core.trade_written_input(text) from public, anon, authenticated;

create or replace function core.load_written_templates(p_code text, p_rows jsonb)
returns integer language plpgsql security definer set search_path to '' as $$
declare n integer;
begin
  if not exists (select 1 from core.industry_taxonomy where code = p_code and level = 3) then raise exception 'Unknown trade %', p_code; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'Expected a list of templates'; end if;
  insert into core.module_templates(scope, module_key, kind, key, title, body, generated)
  select p_code, r->>'module_key', r->>'kind', r->>'key', r->>'title', r->'body', false from jsonb_array_elements(p_rows) r
  on conflict (scope, module_key, kind, key) do update set title = excluded.title, body = excluded.body, generated = false, updated_at = now();
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function core.load_written_templates(text, jsonb) from public, anon, authenticated;

-- 1169b: trades in an industry that have no written templates yet
create or replace function core.trade_written_todo(p_industry text)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', x.code, 'name', x.name) order by x.sort), '[]')
    from core.industry_taxonomy x
   where x.level = 3 and x.parent = p_industry
     and not exists (select 1 from core.module_templates m where m.scope = x.code and not m.generated)
$$;
revoke all on function core.trade_written_todo(text) from public, anon, authenticated;
