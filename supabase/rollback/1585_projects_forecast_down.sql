-- Undo 1585 (project forecast). Removes the one read-only function; no data is touched.
drop function if exists projects.forecast(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1585_projects_forecast';
notify pgrst, 'reload schema';
