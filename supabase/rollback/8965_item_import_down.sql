-- Undo 8965. Items already imported stay.
set local lock_timeout = '5s';
drop function if exists inventory.import_item(uuid, jsonb);
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    delete from sysadmin.module_calls where schema_name = 'inventory' and name in ('import_item', 'item_photos', 'item_photo_list', 'set_item_photos');
  end if;
end $$;
notify pgrst, 'reload schema';
