drop function if exists comp.sc8141_delete(uuid, uuid);
drop function if exists comp.sc8141_save(uuid, uuid, text, numeric, jsonb, boolean, boolean, text);
drop function if exists comp.sc8141_preview(uuid, numeric, jsonb, boolean, boolean);
drop function if exists comp.sc8141_list(uuid);
drop function if exists comp.sc8141_compute(uuid, numeric, jsonb, boolean, boolean);
drop table if exists comp.scenarios;
