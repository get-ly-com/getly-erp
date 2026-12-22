-- 8965 One item from an import file: the item, its opening stock in every warehouse, its tags and its photos.
--
-- All of it is saved or none of it is, so a row that fails can be fixed and imported again without half an item being left behind.
-- Opening stock on a new item is never held for approval (as in 8960), in any warehouse, and is always written down.
-- Needs 8960, 8962 and 8964. Rollback: supabase/rollback/8965_item_import_down.sql

set local lock_timeout = '5s';

create or replace function inventory.import_item(p_tenant uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare
  v_sku text := btrim(coalesce(p_data->>'sku', '')); v_name text := btrim(coalesce(p_data->>'name', ''));
  v_barcode text := nullif(btrim(p_data->>'barcode'), ''); v_unit text := coalesce(nullif(btrim(p_data->>'unit'), ''), 'units');
  v_price numeric := (p_data->>'price')::numeric;
  v_level int := coalesce((p_data->>'reorder_level')::int, 0); v_to int := coalesce((p_data->>'reorder_to')::int, 0);
  v_item uuid; v_place uuid; v_qty int; v_cost numeric; r jsonb;
begin
  perform accounting.require_member(p_tenant);
  if v_sku = '' or v_name = '' then raise exception 'SKU and name are required'; end if;
  if length(v_sku) > 100 then raise exception 'Keep the SKU under 100 characters'; end if;
  if length(v_name) > 200 then raise exception 'Keep the name under 200 characters'; end if;
  if length(v_barcode) > 64 then raise exception 'Keep the barcode under 64 characters'; end if;
  if length(v_unit) > 20 then raise exception 'Keep the unit under 20 characters'; end if;
  if v_price < 0 or v_price >= 1e10 then raise exception 'Enter a valid price'; end if;
  if v_level < 0 or v_to < 0 then raise exception 'Reorder levels must be zero or more'; end if;
  if exists (select 1 from inventory.items where tenant_id = p_tenant and lower(sku) = lower(v_sku)) then raise exception 'That SKU already exists'; end if;
  if exists (select 1 from inventory.items where tenant_id = p_tenant and barcode = v_barcode) then raise exception 'Another item already has that barcode'; end if;

  insert into inventory.items (tenant_id, sku, name, price, barcode, unit, category_id, vendor_id, reorder_level, reorder_to)
    values (p_tenant, v_sku, v_name, v_price, v_barcode, v_unit, nullif(p_data->>'category_id', '')::uuid, nullif(p_data->>'vendor_id', '')::uuid, v_level, v_to)
    returning id into v_item;

  for r in select * from jsonb_array_elements(coalesce(p_data->'stock', '[]'::jsonb)) loop
    v_qty := (r->>'quantity')::int;
    v_cost := (r->>'unit_cost')::numeric;
    if v_qty is null or v_qty <= 0 or v_qty > 999999999 then raise exception 'Opening stock must be a whole number'; end if;
    -- Someone limited to certain warehouses can only add stock there. adjust_stock leaves this check, and the record, to its caller.
    v_place := inventory.staff_place(p_tenant, nullif(r->>'location_id', '')::uuid);
    perform inventory.adjust_stock(p_tenant, v_item, v_qty, 'Opening stock', v_cost, true, v_place);
    perform inventory.record_stock_change(p_tenant, v_item, v_place, null, v_qty, v_cost, round(v_qty * coalesce(v_cost, 0), 2), 'Opening stock', 'applied');
  end loop;

  if jsonb_array_length(coalesce(p_data->'tags', '[]'::jsonb)) > 0 then
    perform inventory.set_item_tags(p_tenant, v_item, array(select jsonb_array_elements_text(p_data->'tags')));
  end if;
  if jsonb_array_length(coalesce(p_data->'photos', '[]'::jsonb)) > 0 then
    perform inventory.set_item_photos(p_tenant, v_item, array(select jsonb_array_elements_text(p_data->'photos')));
  end if;
  return v_item;
end $$;

revoke all on function inventory.import_item(uuid, jsonb) from public, anon;
grant execute on function inventory.import_item(uuid, jsonb) to authenticated;

-- The import screen is free, but adding items belongs to Inventory: the free plan's locks (9180) cover these too
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    insert into sysadmin.module_calls (schema_name, name, kind, modules)
      select 'inventory', n, 'f', array['inventory'] from unnest(array['import_item', 'item_photos', 'item_photo_list', 'set_item_photos']) n
      on conflict (schema_name, name, kind) do update set modules = excluded.modules;
  end if;
end $$;

notify pgrst, 'reload schema';
