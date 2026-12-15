drop function if exists inventory.reserve_release(uuid, uuid);
drop function if exists inventory.reserve_save(uuid, uuid, uuid, numeric, text, text, date);
drop function if exists inventory.reserves_overview(uuid);
drop function if exists inventory.sr8151_role(uuid, boolean);
drop table if exists inventory.stock_reserves;
