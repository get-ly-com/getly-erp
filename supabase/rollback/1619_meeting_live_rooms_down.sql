-- Undo 1619 (Getly Meetings rooms and guest links). Removes every guest link; meetings themselves are not touched.
drop function if exists public.meeting_guest_room(text);
drop function if exists scheduler.set_meeting_guest_link(uuid, uuid, text, timestamptz);
drop function if exists scheduler.meeting_room(uuid, uuid);
drop function if exists scheduler.guest_link_json(uuid);
drop function if exists scheduler.new_guest_code();
drop table if exists scheduler.meeting_guest_links;
delete from supabase_migrations.schema_migrations where name = '1619_meeting_live_rooms';
notify pgrst, 'reload schema';
