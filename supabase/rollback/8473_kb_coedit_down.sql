-- Undo 8473_kb_coedit.sql
drop policy if exists kb_live_read on realtime.messages;
drop policy if exists kb_live_write on realtime.messages;
drop function if exists docs.kb_save_live(uuid, uuid, jsonb, integer, uuid[], boolean);
drop function if exists docs.kb_live_topic_ok(text);
notify pgrst, 'reload schema';
