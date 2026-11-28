-- Undo 1606 ("Who can do this?" report). Removes the one read-only function; nothing else is touched.
drop function if exists public.access_who_can(uuid, text);
delete from supabase_migrations.schema_migrations where name = '1606_access_who_can';
notify pgrst, 'reload schema';
