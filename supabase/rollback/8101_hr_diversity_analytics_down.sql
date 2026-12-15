-- Undo 8101 (diversity analytics). Removes all self-described details.
drop function if exists hr.diversity_report(uuid, text, date, date);
drop function if exists hr.save_applicant_self_id(uuid, uuid, jsonb);
drop table if exists hr.applicant_self_id;
delete from supabase_migrations.schema_migrations where name = '8101_hr_diversity_analytics';
notify pgrst, 'reload schema';
