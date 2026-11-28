-- Undo 1601 (Developer API key checks). Removes the one read-only function; nothing else is touched.
drop function if exists integrations.api_key_health(uuid);
delete from supabase_migrations.schema_migrations where name = '1601_api_key_checks';
notify pgrst, 'reload schema';
