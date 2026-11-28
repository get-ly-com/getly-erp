-- Undo 1611 (chat bot report). Read-only function, so no data is lost; nothing else is touched.
drop function if exists chat.bot_report(uuid, integer);
delete from supabase_migrations.schema_migrations where name = '1611_chat_bot_report';
notify pgrst, 'reload schema';
