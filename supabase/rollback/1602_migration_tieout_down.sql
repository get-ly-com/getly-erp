-- Undo 1602 (migration tie-out). Removes the read-only tie-out function; no data is touched.
drop function if exists accounting.migration_tieout(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1602_migration_tieout';
notify pgrst, 'reload schema';
