-- Undo 1594 (price history for purchase requests). Removes the one read-only function; nothing else is touched.
drop function if exists procure.price_history(uuid, jsonb);
delete from supabase_migrations.schema_migrations where name = '1594_procure_price_history';
notify pgrst, 'reload schema';
