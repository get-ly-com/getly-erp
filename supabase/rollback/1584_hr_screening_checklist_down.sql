-- Undo 1584 (job screening checklist). Removes the checklist and every tick; nothing else is touched.
drop function if exists hr.job_matches(uuid, uuid);
drop function if exists hr.set_applicant_check(uuid, uuid, uuid, boolean);
drop function if exists hr.applicant_screening(uuid, uuid);
drop function if exists hr.copy_profile_criteria(uuid, uuid);
drop function if exists hr.save_job_criteria(uuid, uuid, jsonb);
drop function if exists hr.job_criteria_list(uuid, uuid);
drop function if exists hr.screening_match(uuid, uuid);
drop table if exists hr.applicant_checks;
drop table if exists hr.job_criteria;
delete from supabase_migrations.schema_migrations where name = '1584_hr_screening_checklist';
notify pgrst, 'reload schema';
