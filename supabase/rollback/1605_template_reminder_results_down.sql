-- Undo 1605 (reminder results on the Templates page). Read-only function; no data to remove.
drop function if exists core.reminder_results(uuid, int);
delete from supabase_migrations.schema_migrations where name = '1605_template_reminder_results';
notify pgrst, 'reload schema';
