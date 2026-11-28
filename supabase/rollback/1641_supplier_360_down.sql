-- Undo 1641 (Supplier 360). Removes the one read-only function; no data was stored, nothing else is touched.
drop function if exists procure.supplier_360(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1641_supplier_360';
notify pgrst, 'reload schema';
