-- Undo 1645 (bill three-way match). Removes the one read-only function; no data is touched.
drop function if exists procure.bill_match(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1645_bill_three_way_match';
notify pgrst, 'reload schema';
