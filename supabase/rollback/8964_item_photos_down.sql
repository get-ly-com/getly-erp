-- Undo 8964. Photos already saved stay on the items, where the shop keeps using them.
set local lock_timeout = '5s';
drop function if exists inventory.set_item_photos(uuid, uuid, text[]);
drop function if exists inventory.item_photo_list(uuid, uuid);
drop function if exists inventory.item_photos(uuid);
notify pgrst, 'reload schema';
