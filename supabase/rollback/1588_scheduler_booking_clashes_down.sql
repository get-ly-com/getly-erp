-- Undo 1588 (bookings that need moving). Removes the read-only function; no data is touched.
drop function if exists scheduler.booking_clashes(uuid, integer);
delete from supabase_migrations.schema_migrations where name = '1588_scheduler_booking_clashes';
notify pgrst, 'reload schema';
