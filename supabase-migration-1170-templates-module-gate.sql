-- 1170: only show templates for trade-specific modules the trade's pack actually uses.
-- Gated modules: field, school, pos, shop, ecommerce, manufacturing, subscriptions, iot, marketplace.
-- Base and trade-level rows for a gated module are left out unless the pack lists that module
-- (shop also opens ecommerce and pos). Sector and pack overrides always show: they were written for them.

create or replace function core.templates_for(p_code text, p_module text default null)
returns table (module_key text, kind text, key text, title text, body jsonb, source text)
language plpgsql stable security definer set search_path to '' as $$
declare v_chain text[]; v_pack text; v_name text; v_vocab jsonb; v_mods text[];
  gated text[] := array['field','school','pos','shop','ecommerce','manufacturing','subscriptions','iot','marketplace'];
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
  select p.pack->'vocabulary', array(select jsonb_array_elements_text(coalesce(p.pack->'modules', '[]')))
    into v_vocab, v_mods from accounting.industry_packs p where p.code = v_pack;
  if v_mods && array['shop'] then v_mods := v_mods || array['ecommerce', 'pos']; end if;
  v_chain := v_chain[1:cardinality(v_chain) - 1] || array['pack:' || coalesce(v_pack, '')]
             || v_chain[cardinality(v_chain):cardinality(v_chain)] || array[''];
  return query
  select distinct on (m.module_key, m.kind, m.key)
         m.module_key, m.kind, m.key,
         core.tpl_fill(m.title, coalesce(v_vocab, '{}'), v_name),
         core.tpl_fill_body(m.body::text, coalesce(v_vocab, '{}'), v_name)::jsonb,
         case when m.scope = '' then 'base' when m.generated or m.scope = p_code then 'pack:trade' else m.scope end
    from core.module_templates m
   where m.scope = any (v_chain) and (p_module is null or m.module_key = p_module)
     and not (m.module_key = any (gated) and (m.scope = '' or m.scope = p_code)
              and v_mods is not null and not (m.module_key = any (v_mods)))
   order by m.module_key, m.kind, m.key, array_position(v_chain, m.scope);
end $$;
