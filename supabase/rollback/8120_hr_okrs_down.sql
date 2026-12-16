drop function if exists hr.okr_key_result_delete(uuid, uuid);
drop function if exists hr.okr_key_result_save(uuid, jsonb);
drop function if exists hr.okr_objective_delete(uuid, uuid);
drop function if exists hr.okr_objective_save(uuid, jsonb);
drop function if exists hr.okr_overview(uuid, date);
drop function if exists hr.okr8120_progress(numeric, numeric, numeric);
drop function if exists hr.okr8120_can_edit(uuid, uuid);
drop table if exists hr.okr_key_results;
drop table if exists hr.okr_objectives;
