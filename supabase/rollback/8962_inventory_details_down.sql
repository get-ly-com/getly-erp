-- Undo 8962. Roll back 8963 and the screens first. Warehouse addresses, sub-category links, tags, and custom fields on
-- warehouses and goods in are lost. Prices already changed stay as they are.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
drop function if exists inventory.set_prices_from_cost(uuid, uuid[], text, numeric, text), inventory.price_preview(uuid, uuid[], text, numeric, text),
  inventory.check_price_rule(text, numeric, text), inventory.price_from_cost(numeric, text, numeric, text), inventory.delete_tag(uuid, uuid),
  inventory.set_item_tags(uuid, uuid, text[]), inventory.tags_overview(uuid), inventory.save_category(uuid, uuid, text, uuid), inventory.categories_overview(uuid),
  inventory.save_location_details(uuid, uuid, jsonb), inventory.location_details(uuid);
drop table if exists inventory.item_tags, inventory.tags;
alter table inventory.categories drop column if exists parent_id;
delete from core.record_field_values where entity in ('location', 'receipt');
delete from core.record_fields where entity in ('location', 'receipt');
alter table core.record_fields drop constraint if exists record_fields_entity_check;
alter table core.record_fields add constraint record_fields_entity_check check (entity in ('customer', 'vendor', 'item', 'employee'));
select pg_temp.unpatch('core.record_field_save(uuid,jsonb)'::regprocedure, $a$, 'employee', 'location', 'receipt')$a$, $b$, 'employee')$b$);
alter table inventory.locations drop column if exists address, drop column if exists city, drop column if exists postcode, drop column if exists country,
  drop column if exists phone, drop column if exists contact_name, drop column if exists notes;
