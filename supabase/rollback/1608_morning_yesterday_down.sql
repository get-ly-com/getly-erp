-- Undo 1608 (morning summary: yesterday and coming up). Removes the two functions; nothing else is touched.
drop function if exists planning.morning_srv_yesterday(text, uuid, uuid);
drop function if exists planning.morning_yesterday(uuid);
delete from supabase_migrations.schema_migrations where name = '1608_morning_yesterday';
notify pgrst, 'reload schema';
