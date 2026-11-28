-- Undo 1644 (month-end close checklist). The close agent goes back to its built-in list; nothing else is touched.
delete from planning.agent_registry where key = 'close';
drop function if exists planning.scan_close(uuid);
drop function if exists accounting.close_checklist(uuid, date);
delete from supabase_migrations.schema_migrations where name = '1644_close_checklist';
notify pgrst, 'reload schema';
