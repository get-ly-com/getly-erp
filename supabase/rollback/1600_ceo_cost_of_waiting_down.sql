-- Undo 1600 (cost of waiting on the CEO view). Removes the one read-only function; nothing else is touched.
drop function if exists analytics.ceo_waiting(uuid, integer);
delete from supabase_migrations.schema_migrations where name = '1600_ceo_cost_of_waiting';
notify pgrst, 'reload schema';
