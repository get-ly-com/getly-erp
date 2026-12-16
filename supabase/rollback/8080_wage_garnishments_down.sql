drop function if exists hr.garnishment_record(uuid, uuid);
drop function if exists hr.garnishment_preview(uuid, uuid);
drop function if exists hr.garnishment_set_status(uuid, uuid, text);
drop function if exists hr.garnishment_save(uuid, jsonb);
drop function if exists hr.garnishments_overview(uuid);
drop function if exists hr.wg8080_compute(uuid, uuid);
drop table if exists hr.wage_garnishment_holds;
drop table if exists hr.wage_garnishments;
