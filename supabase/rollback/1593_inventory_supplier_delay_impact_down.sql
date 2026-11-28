-- Undo 1593 (supplier delay what-if). Removes the one read-only function; no data is touched.
drop function if exists inventory.supplier_delay_impact(uuid, uuid, integer);
delete from supabase_migrations.schema_migrations where name = '1593_inventory_supplier_delay_impact';
notify pgrst, 'reload schema';
