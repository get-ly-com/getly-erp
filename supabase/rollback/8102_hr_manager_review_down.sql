-- Undo 8102 (hiring manager review queue). Removes recorded manager decisions.
drop function if exists hr.record_manager_decision(uuid, uuid, text, text);
drop function if exists hr.manager_queue(uuid);
drop function if exists hr.is_job_hiring_manager(uuid);
drop table if exists hr.manager_decisions;
delete from supabase_migrations.schema_migrations where name = '8102_hr_manager_review';
notify pgrst, 'reload schema';
