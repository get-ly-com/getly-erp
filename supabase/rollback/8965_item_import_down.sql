-- Undo 8965. Items already imported stay.
set local lock_timeout = '5s';
drop function if exists inventory.import_item(uuid, jsonb);
notify pgrst, 'reload schema';
