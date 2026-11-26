-- 1161: body text uses lower-case trade words mid-sentence, capitalised at the start of a string.
-- Applied to production 2026-11-22 (see core.tpl_fill_body and core.templates_for in the live DB;
-- templates_for here is 1159's version with tpl_fill_body for the body).
create or replace function core.tpl_fill_body(p_text text, p_vocab jsonb, p_trade text)
returns text language plpgsql immutable set search_path to '' as $$
declare r text := p_text; k text; v text;
  keys text[] := array['customers','customer','items','item','orders','order','project'];
  defs jsonb := '{"customers":"Customers","customer":"Customer","items":"Items","item":"Item","order":"Order","project":"Project"}';
begin
  foreach k in array keys loop
    if k = 'orders' then v := coalesce(p_vocab->>'order', 'Order') || 's';
    else v := coalesce(p_vocab->>k, defs->>k); end if;
    r := replace(r, '"{' || k || '}', '"' || upper(left(v, 1)) || substr(v, 2));
    r := replace(r, '{' || k || '}', lower(v));
  end loop;
  return replace(r, '{trade}', lower(coalesce(p_trade, 'your trade')));
end $$;
revoke all on function core.tpl_fill_body(text, jsonb, text) from public;
create or replace function core.templates_for(p_code text, p_module text default null)
returns table (module_key text, kind text, key text, title text, body jsonb, source text)
language plpgsql stable security definer set search_path to '' as $$
declare v_chain text[]; v_pack text; v_name text; v_vocab jsonb;
begin
  with recursive up as (
    select t.code, t.parent, t.pack, t.name, 0 as depth from core.industry_taxonomy t where t.code = p_code
    union all
    select t.code, t.parent, t.pack, t.name, up.depth + 1 from core.industry_taxonomy t join up on t.code = up.parent
  )
  select array_agg(code order by depth), (array_agg(pack order by depth) filter (where pack is not null))[1],
         (array_agg(name order by depth))[1]
    into v_chain, v_pack, v_name from up;
  if v_chain is null then return; end if;
  select p.pack->'vocabulary' into v_vocab from accounting.industry_packs p where p.code = v_pack;
  -- trade, industry ... then pack, then sector, then universal base
  v_chain := v_chain[1:cardinality(v_chain) - 1] || array['pack:' || coalesce(v_pack, '')]
             || v_chain[cardinality(v_chain):cardinality(v_chain)] || array[''];

  return query
  select distinct on (m.module_key, m.kind, m.key)
         m.module_key, m.kind, m.key,
         core.tpl_fill(m.title, coalesce(v_vocab, '{}'), v_name),
         core.tpl_fill_body(m.body::text, coalesce(v_vocab, '{}'), v_name)::jsonb,
         case when m.scope = '' then 'base' else m.scope end
    from core.module_templates m
   where m.scope = any (v_chain) and (p_module is null or m.module_key = p_module)
   order by m.module_key, m.kind, m.key, array_position(v_chain, m.scope);
end $$;
