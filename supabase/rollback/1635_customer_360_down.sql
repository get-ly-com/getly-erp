-- Undo 1635 (Customer 360). Removes the read-only function; no data was ever stored by it.
drop function if exists crm.customer_360(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1635_customer_360';
notify pgrst, 'reload schema';
