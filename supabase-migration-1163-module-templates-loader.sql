-- 1163: load module templates from the public JSON (frontend/public/data/module-templates.json,
-- written by scripts/module-templates.py). After a deploy:
--   select net.http_get('https://api.get-ly.com/data/module-templates.json');
--   select core.load_module_templates(content::jsonb) from net._http_response order by id desc limit 1;
-- Replaces every ready-made template; companies' own saved versions are untouched.
-- Also: empty trade words in a pack fall back to the default word.

create or replace function core.load_module_templates(p_rows jsonb)
returns integer language plpgsql security definer set search_path to '' as $$
declare n integer;
begin
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) < 100 then
    raise exception 'Expected the full template list';
  end if;
  delete from core.module_templates;
  insert into core.module_templates(scope, module_key, kind, key, title, body)
  select r->>0, r->>1, r->>2, r->>3, r->>4, r->5 from jsonb_array_elements(p_rows) r;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function core.load_module_templates(jsonb) from public, anon, authenticated;

create or replace function core.tpl_fill(p_text text, p_vocab jsonb, p_trade text)
returns text language sql immutable set search_path to '' as $$
  select replace(replace(replace(replace(replace(replace(replace(replace(p_text,
    '{customers}', coalesce(nullif(p_vocab->>'customers', ''), 'Customers')),
    '{customer}',  coalesce(nullif(p_vocab->>'customer', ''),  'Customer')),
    '{items}',     coalesce(nullif(p_vocab->>'items', ''),     'Items')),
    '{item}',      coalesce(nullif(p_vocab->>'item', ''),      'Item')),
    '{orders}',    coalesce(nullif(p_vocab->>'order', ''), 'Order') || 's'),
    '{order}',     coalesce(nullif(p_vocab->>'order', ''),     'Order')),
    '{project}',   coalesce(nullif(p_vocab->>'project', ''),   'Project')),
    '{trade}',     coalesce(p_trade, 'your trade'))
$$;

create or replace function core.tpl_fill_body(p_text text, p_vocab jsonb, p_trade text)
returns text language plpgsql immutable set search_path to '' as $$
declare r text := p_text; k text; v text;
  keys text[] := array['customers','customer','items','item','orders','order','project'];
  defs jsonb := '{"customers":"Customers","customer":"Customer","items":"Items","item":"Item","order":"Order","project":"Project"}';
begin
  foreach k in array keys loop
    if k = 'orders' then v := coalesce(nullif(p_vocab->>'order', ''), 'Order') || 's';
    else v := coalesce(nullif(p_vocab->>k, ''), defs->>k); end if;
    r := replace(r, '"{' || k || '}', '"' || upper(left(v, 1)) || substr(v, 2));
    r := replace(r, '{' || k || '}', lower(v));
  end loop;
  return replace(r, '{trade}', lower(coalesce(p_trade, 'your trade')));
end $$;
