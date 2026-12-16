drop function if exists hr.mobility_overview(uuid, int);
drop function if exists hr.mobility_delete(uuid, uuid);
drop function if exists hr.mobility_record(uuid, jsonb);
drop function if exists hr.mob_insert(uuid, uuid, text, text, uuid, date, date, text, text, boolean);
drop table if exists hr.mobility_moves;
