-- Undo 1590 (setup check). Removes the one read-only function; no table or data was added.
drop function if exists accounting.setup_check(uuid);
delete from supabase_migrations.schema_migrations where name = '1590_setup_check';
notify pgrst, 'reload schema';
