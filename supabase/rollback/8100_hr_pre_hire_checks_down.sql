-- Undo 8100 (background and reference checks).
drop function if exists hr.delete_pre_hire_check(uuid, uuid);
drop function if exists hr.save_pre_hire_check(uuid, uuid, uuid, jsonb);
drop function if exists hr.pre_hire_board(uuid);
drop function if exists hr.pre_hire_readiness(uuid);
drop table if exists hr.pre_hire_checks;
delete from supabase_migrations.schema_migrations where name = '8100_hr_pre_hire_checks';
notify pgrst, 'reload schema';
