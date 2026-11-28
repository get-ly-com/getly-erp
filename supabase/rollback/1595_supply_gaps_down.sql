-- Undo 1595 (supply gaps). Removes the read-only function; no data is stored by it.
drop function if exists inventory.supply_gaps(uuid);
delete from supabase_migrations.schema_migrations where name = '1595_supply_gaps';
notify pgrst, 'reload schema';
