-- Undo 1609 (team roster). Removes the one read-only function; no data is touched.
drop function if exists public.team_roster(uuid);
delete from supabase_migrations.schema_migrations where name = '1609_team_roster';
notify pgrst, 'reload schema';
