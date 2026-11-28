-- Undo 1589 (meeting agenda, decisions and carry-over). Removes every agenda item; nothing else is touched.
drop function if exists scheduler.save_meeting_agenda(uuid, uuid, jsonb);
drop function if exists scheduler.meeting_prep(uuid, uuid);
drop table if exists scheduler.meeting_agenda_items;
delete from supabase_migrations.schema_migrations where name = '1589_meeting_agenda_carryover';
notify pgrst, 'reload schema';
