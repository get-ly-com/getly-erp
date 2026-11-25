-- 1159: layered module templates for every trade.
-- One base per module ('' scope), overridden by pack, sector, industry or trade.
-- core.templates_for(code) resolves the most specific version and fills trade words.

create table if not exists core.module_templates (
  scope      text not null default '',          -- '' | 'pack:<pack>' | taxonomy code (any level)
  module_key text not null,                     -- explain.modules.key
  kind       text not null check (kind in ('email','sms','document','checklist','workflow','report','dashboard','post','canned','plan','agreement','page','policy','job_ad','interview','course','template','model','scenario','mapping','review','brief','rule','prompt','agenda')),
  key        text not null,
  title      text not null,
  body       jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (scope, module_key, kind, key)
);
alter table core.module_templates enable row level security;
revoke all on core.module_templates from public, anon, authenticated;

-- Fill {customer} {customers} {item} {items} {order} {orders} {project} {trade}
create or replace function core.tpl_fill(p_text text, p_vocab jsonb, p_trade text)
returns text language sql immutable set search_path to '' as $$
  select replace(replace(replace(replace(replace(replace(replace(replace(p_text,
    '{customers}', coalesce(p_vocab->>'customers', 'Customers')),
    '{customer}',  coalesce(p_vocab->>'customer',  'Customer')),
    '{items}',     coalesce(p_vocab->>'items',     'Items')),
    '{item}',      coalesce(p_vocab->>'item',      'Item')),
    '{orders}',    coalesce(p_vocab->>'order', 'Order') || 's'),
    '{order}',     coalesce(p_vocab->>'order',     'Order')),
    '{project}',   coalesce(p_vocab->>'project',   'Project')),
    '{trade}',     coalesce(p_trade, 'your trade'))
$$;

-- Resolve every template for one taxonomy code (any level). Most specific wins.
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
         core.tpl_fill(m.body::text, coalesce(v_vocab, '{}'), v_name)::jsonb,
         case when m.scope = '' then 'base' else m.scope end
    from core.module_templates m
   where m.scope = any (v_chain) and (p_module is null or m.module_key = p_module)
   order by m.module_key, m.kind, m.key, array_position(v_chain, m.scope);
end $$;

-- For the signed-in company: uses its classified trade, falls back to its pack's base.
create or replace function core.my_templates(p_tenant uuid, p_module text default null)
returns table (module_key text, kind text, key text, title text, body jsonb, source text)
language plpgsql stable security definer set search_path to '' as $$
declare v_code text;
begin
  perform accounting.require_member(p_tenant);
  select c.primary_code into v_code from core.tenant_classification c where c.tenant_id = p_tenant;
  if v_code is null then
    select x.code into v_code from core.tenant_industry ti
      join core.industry_taxonomy x on x.pack = ti.code where ti.tenant_id = p_tenant order by x.level, x.sort limit 1;
  end if;
  if v_code is null then
    return query select m.module_key, m.kind, m.key, core.tpl_fill(m.title, '{}', null),
      core.tpl_fill(m.body::text, '{}', null)::jsonb, 'base'::text
      from core.module_templates m where m.scope = '' and (p_module is null or m.module_key = p_module);
    return;
  end if;
  return query select * from core.templates_for(v_code, p_module);
end $$;

-- Counts per trade for onboarding ("1,8xx templates ready for Bakeries").
create or replace function core.template_count(p_code text)
returns integer language sql stable security definer set search_path to '' as $$
  select count(*)::int from core.templates_for(p_code, null)
$$;

revoke all on function core.templates_for(text, text), core.my_templates(uuid, text), core.template_count(text), core.tpl_fill(text, jsonb, text) from public;
grant execute on function core.templates_for(text, text), core.my_templates(uuid, text), core.template_count(text) to authenticated;
