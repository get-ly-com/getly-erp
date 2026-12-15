drop function if exists grc.am_fieldwork_starter(uuid, uuid, text);
drop function if exists grc.am_step_delete(uuid, uuid);
drop function if exists grc.am_step_save(uuid, uuid, uuid, text, text, text, int, text, int, int, int, boolean, text);
drop function if exists grc.am_fieldwork(uuid, uuid);
drop function if exists grc.am8361_rows(uuid, uuid);
drop function if exists grc.am8361_result(boolean, int, int, int);
drop function if exists grc.am8361_sample(int, text);
drop table if exists grc.am8361_steps;
