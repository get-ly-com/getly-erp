-- Undo 1634 (record origin labels). Read-only functions only; no data is touched.
drop function if exists core.record_origin(uuid, jsonb);
drop function if exists core.sample_data_summary(uuid);
delete from supabase_migrations.schema_migrations where name = '1634_record_origin';
notify pgrst, 'reload schema';
