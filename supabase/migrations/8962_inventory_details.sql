-- 8962 Warehouse details, sub-categories, tags, prices worked out from cost, and custom fields on warehouses and goods in.
--
-- Sub-categories are one level deep: a category can sit under another, and items can be in either.
-- Price from cost: price = cost + rate (markup) or cost / (1 - rate) (margin), then rounded up to the chosen step.
--   Nothing changes on its own: someone previews the new prices and applies them. Items with no cost are skipped.
-- Needs 8960. Rollback: supabase/rollback/8962_inventory_details_down.sql

-- Give up rather than hold up everyone's stock changes behind a long wait; run it again if it does
set local lock_timeout = '5s';

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(p_find, 80); end if;
  execute replace(d, p_find, p_new);
end $$;

-- Warehouse details -------------------------------------------------------------------------------------------------------

alter table inventory.locations
  add column if not exists address text check (length(address) <= 300),
  add column if not exists city text check (length(city) <= 80),
  add column if not exists postcode text check (length(postcode) <= 20),
  add column if not exists country text check (length(country) <= 80),
  add column if not exists phone text check (length(phone) <= 40),
  add column if not exists contact_name text check (length(contact_name) <= 120),
  add column if not exists notes text check (length(notes) <= 500);

create or replace function inventory.location_details(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return coalesce((select jsonb_object_agg(l.id, jsonb_build_object('address', l.address, 'city', l.city, 'postcode', l.postcode, 'country', l.country,
    'phone', l.phone, 'contact_name', l.contact_name, 'notes', l.notes)) from inventory.locations l where l.tenant_id = p_tenant and l.kind <> 'transit'), '{}'::jsonb);
end $$;

create or replace function inventory.save_location_details(p_tenant uuid, p_location uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare k text; v_max int;
begin
  perform accounting.require_manager(p_tenant);
  for k, v_max in select * from (values ('address', 300), ('city', 80), ('postcode', 20), ('country', 80), ('phone', 40), ('contact_name', 120), ('notes', 500)) x loop
    if length(p_data->>k) > v_max then raise exception 'Keep the % under % characters', replace(k, '_', ' '), v_max; end if;
  end loop;
  update inventory.locations set address = nullif(btrim(p_data->>'address'), ''), city = nullif(btrim(p_data->>'city'), ''), postcode = nullif(btrim(p_data->>'postcode'), ''),
      country = nullif(btrim(p_data->>'country'), ''), phone = nullif(btrim(p_data->>'phone'), ''), contact_name = nullif(btrim(p_data->>'contact_name'), ''),
      notes = nullif(btrim(p_data->>'notes'), '')
    where id = p_location and tenant_id = p_tenant and kind <> 'transit';
  if not found then raise exception 'Location not found'; end if;
end $$;

-- Custom fields on warehouses and goods in --------------------------------------------------------------------------------

alter table core.record_fields drop constraint if exists record_fields_entity_check;
alter table core.record_fields add constraint record_fields_entity_check check (entity in ('customer', 'vendor', 'item', 'employee', 'location', 'receipt'));
select pg_temp.patch('core.record_field_save(uuid,jsonb)'::regprocedure,
  $a$v_entity NOT IN ('customer', 'vendor', 'item', 'employee')$a$, $b$v_entity NOT IN ('customer', 'vendor', 'item', 'employee', 'location', 'receipt')$b$);

-- Sub-categories ----------------------------------------------------------------------------------------------------------

alter table inventory.categories add column if not exists parent_id uuid references inventory.categories(id) on delete set null;
create index if not exists idx_categories_parent on inventory.categories (parent_id) where parent_id is not null;

create or replace function inventory.categories_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'parent_id', c.parent_id,
      'path', coalesce(p.name || ' / ', '') || c.name, 'items', (select count(*) from inventory.items i where i.category_id = c.id))
    order by lower(coalesce(p.name, c.name)), c.parent_id is not null, lower(c.name))
    from inventory.categories c left join inventory.categories p on p.id = c.parent_id where c.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function inventory.save_category(p_tenant uuid, p_id uuid, p_name text, p_parent uuid) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(p_name, '')); saved uuid;
begin
  perform accounting.require_member(p_tenant);
  if v_name = '' then raise exception 'Enter a name'; end if;
  if length(v_name) > 80 then raise exception 'Keep the name under 80 characters'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8963));
  if p_parent is not null then
    if p_parent = p_id then raise exception 'A category can''t sit under itself'; end if;
    if not exists (select 1 from inventory.categories where id = p_parent and tenant_id = p_tenant) then raise exception 'Category not found'; end if;
    if exists (select 1 from inventory.categories where id = p_parent and parent_id is not null) then raise exception 'Choose a main category. Sub-categories go one level deep'; end if;
    if exists (select 1 from inventory.categories where parent_id = p_id) then raise exception 'This category has sub-categories of its own, so it can''t become one'; end if;
  end if;
  if p_id is null then
    insert into inventory.categories (tenant_id, name, parent_id) values (p_tenant, v_name, p_parent) returning id into saved;
  else
    update inventory.categories set name = v_name, parent_id = p_parent where id = p_id and tenant_id = p_tenant returning id into saved;
    if saved is null then raise exception 'Category not found'; end if;
  end if;
  return saved;
end $$;

-- Tags --------------------------------------------------------------------------------------------------------------------

create table if not exists inventory.tags (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (btrim(name) <> '' and length(name) <= 40),
  created_at timestamptz not null default now()
);
create unique index if not exists idx_inventory_tags_name on inventory.tags (tenant_id, lower(name));
create table if not exists inventory.item_tags (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_id uuid not null references inventory.items(id) on delete cascade,
  tag_id uuid not null references inventory.tags(id) on delete cascade,
  primary key (item_id, tag_id)
);
create index if not exists idx_item_tags_tag on inventory.item_tags (tag_id);
create index if not exists idx_item_tags_tenant on inventory.item_tags (tenant_id);
alter table inventory.tags enable row level security;
alter table inventory.item_tags enable row level security;
revoke all on inventory.tags, inventory.item_tags from public, anon, authenticated;

create or replace function inventory.tags_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return jsonb_build_object(
    'tags', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'items', (select count(*) from inventory.item_tags x where x.tag_id = t.id)) order by lower(t.name))
      from inventory.tags t where t.tenant_id = p_tenant), '[]'::jsonb),
    'items', coalesce((select jsonb_object_agg(q.item_id, q.names) from (select x.item_id, jsonb_agg(t.name order by lower(t.name)) as names
      from inventory.item_tags x join inventory.tags t on t.id = x.tag_id where x.tenant_id = p_tenant group by x.item_id) q), '{}'::jsonb));
end $$;

create or replace function inventory.set_item_tags(p_tenant uuid, p_item uuid, p_names text[]) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_names text[];
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then raise exception 'Item not found'; end if;
  select coalesce(array_agg(n), '{}') into v_names from (select distinct on (lower(btrim(x))) btrim(x) as n from unnest(p_names) x where btrim(coalesce(x, '')) <> '' order by lower(btrim(x))) q;
  if cardinality(v_names) > 20 then raise exception 'Use 20 tags or fewer on an item'; end if;
  if exists (select 1 from unnest(v_names) n where length(n) > 40) then raise exception 'Keep each tag under 40 characters'; end if;
  insert into inventory.tags (tenant_id, name) select p_tenant, n from unnest(v_names) n on conflict do nothing;
  delete from inventory.item_tags where item_id = p_item;
  insert into inventory.item_tags (tenant_id, item_id, tag_id)
    select p_tenant, p_item, t.id from inventory.tags t where t.tenant_id = p_tenant and lower(t.name) in (select lower(n) from unnest(v_names) n);
  return to_jsonb(v_names);
end $$;

create or replace function inventory.delete_tag(p_tenant uuid, p_tag uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  delete from inventory.tags where id = p_tag and tenant_id = p_tenant;
  if not found then raise exception 'Tag not found'; end if;
end $$;

-- Prices from cost --------------------------------------------------------------------------------------------------------

create or replace function inventory.price_from_cost(p_cost numeric, p_basis text, p_rate numeric, p_round text) returns numeric
language sql immutable set search_path to '' as $$
  select case p_round
      when '0.05' then ceil(round(x, 4) / 0.05) * 0.05
      when '1' then ceil(round(x, 4))
      when '0.99' then ceil(round(x, 4) + 0.01) - 0.01
      else round(x, 2) end
  from (select case p_basis when 'margin' then p_cost / (1 - p_rate / 100) else p_cost * (1 + p_rate / 100) end as x) q
$$;

create or replace function inventory.check_price_rule(p_basis text, p_rate numeric, p_round text) returns void
language plpgsql immutable set search_path to '' as $$
begin
  if p_basis is null or p_basis not in ('markup', 'margin') or p_round is null or p_round not in ('none', '0.05', '1', '0.99') then raise exception 'Choose from the list'; end if;
  if p_rate is null or p_rate < 0 or p_rate > 10000 then raise exception 'Enter a rate between 0 and 10,000%%'; end if;
  if p_basis = 'margin' and p_rate >= 100 then raise exception 'A margin has to be under 100%%'; end if;
end $$;

create or replace function inventory.price_preview(p_tenant uuid, p_items uuid[], p_basis text, p_rate numeric, p_round text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  perform inventory.check_price_rule(p_basis, p_rate, p_round);
  if cardinality(coalesce(p_items, '{}')) = 0 then raise exception 'Choose at least one item'; end if;
  if cardinality(p_items) > 2000 then raise exception 'Price up to 2,000 items at a time'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'cost', i.avg_cost, 'price', i.price,
      'new_price', case when i.avg_cost > 0 then inventory.price_from_cost(i.avg_cost, p_basis, p_rate, p_round) end) order by i.name)
    from inventory.items i where i.tenant_id = p_tenant and i.id = any (p_items)), '[]'::jsonb);
end $$;

create or replace function inventory.set_prices_from_cost(p_tenant uuid, p_items uuid[], p_basis text, p_rate numeric, p_round text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare n int;
begin
  perform accounting.require_member(p_tenant);
  perform inventory.check_price_rule(p_basis, p_rate, p_round);
  if cardinality(coalesce(p_items, '{}')) = 0 then raise exception 'Choose at least one item'; end if;
  if cardinality(p_items) > 2000 then raise exception 'Price up to 2,000 items at a time'; end if;
  update inventory.items i set price = inventory.price_from_cost(i.avg_cost, p_basis, p_rate, p_round), updated_at = now()
    where i.tenant_id = p_tenant and i.id = any (p_items) and i.avg_cost > 0
      and i.price is distinct from inventory.price_from_cost(i.avg_cost, p_basis, p_rate, p_round);
  get diagnostics n = row_count;
  return jsonb_build_object('changed', n, 'no_cost', (select count(*) from inventory.items i where i.tenant_id = p_tenant and i.id = any (p_items) and coalesce(i.avg_cost, 0) <= 0));
end $$;

revoke all on function inventory.price_from_cost(numeric, text, numeric, text), inventory.check_price_rule(text, numeric, text) from public, anon, authenticated;
revoke all on function inventory.location_details(uuid), inventory.save_location_details(uuid, uuid, jsonb), inventory.categories_overview(uuid), inventory.save_category(uuid, uuid, text, uuid),
  inventory.tags_overview(uuid), inventory.set_item_tags(uuid, uuid, text[]), inventory.delete_tag(uuid, uuid), inventory.price_preview(uuid, uuid[], text, numeric, text),
  inventory.set_prices_from_cost(uuid, uuid[], text, numeric, text) from public, anon;
grant execute on function inventory.location_details(uuid), inventory.save_location_details(uuid, uuid, jsonb), inventory.categories_overview(uuid), inventory.save_category(uuid, uuid, text, uuid),
  inventory.tags_overview(uuid), inventory.set_item_tags(uuid, uuid, text[]), inventory.delete_tag(uuid, uuid), inventory.price_preview(uuid, uuid[], text, numeric, text),
  inventory.set_prices_from_cost(uuid, uuid[], text, numeric, text) to authenticated;
