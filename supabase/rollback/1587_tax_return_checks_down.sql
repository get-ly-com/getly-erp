-- Undo 1587 (tax checks on the Tax returns page). Removes the one read-only function; no data is touched.
drop function if exists einvoice.tax_checks(uuid);
delete from supabase_migrations.schema_migrations where name = '1587_tax_return_checks';
notify pgrst, 'reload schema';
