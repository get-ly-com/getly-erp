-- Undo 1597 (device health check). Removes the one read-only function; nothing else is touched.
drop function if exists iot.device_health(uuid, uuid);
delete from supabase_migrations.schema_migrations where name = '1597_iot_device_health';
notify pgrst, 'reload schema';
