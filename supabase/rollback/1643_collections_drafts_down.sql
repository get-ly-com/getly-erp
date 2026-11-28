-- Undo 1643 (collections agent: one ready-to-send reminder per customer).
-- Reminders already queued stay in accounting.reminder_log and follow-ups stay in accounting.followup_notes;
-- only the draft log table and the new functions are removed.
drop function if exists planning.collections_send(uuid, uuid, jsonb, uuid[], text);
drop function if exists planning.collections_drafts(uuid, uuid);
drop function if exists planning.coll_build_drafts(uuid, uuid);
drop table if exists planning.collections_draft_log;
delete from supabase_migrations.schema_migrations where name = '1643_collections_drafts';
notify pgrst, 'reload schema';
