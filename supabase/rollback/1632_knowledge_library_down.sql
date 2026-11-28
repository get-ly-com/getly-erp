-- Undo 1632 (SOPs and how-tos). Removes the SOP layer, its drafts and acknowledgements.
-- Published SOP text stays in the knowledge base (docs.kb_pages and docs.kb_revisions are not touched).
drop function if exists docs.sop_acknowledge(uuid, uuid);
drop function if exists docs.sop_reviewed(uuid, uuid, date);
drop function if exists docs.sop_restore(uuid, uuid, uuid);
drop function if exists docs.sop_discard(uuid, uuid);
drop function if exists docs.sop_publish(uuid, uuid);
drop function if exists docs.sop_save(uuid, uuid, jsonb);
drop function if exists docs.sop_get(uuid, uuid);
drop function if exists docs.sop_list(uuid, text);
drop function if exists docs.sop_enabled(uuid);
drop function if exists docs.sop_date(text);
drop function if exists docs.sop_load(uuid, uuid, boolean);
drop function if exists docs.sop_reader_ok(text, text[]);
drop function if exists docs.sop_person(uuid);
drop table if exists docs.kb_sop_acks;
drop table if exists docs.kb_sops;
delete from supabase_migrations.schema_migrations where name = '1632_knowledge_library';
notify pgrst, 'reload schema';
