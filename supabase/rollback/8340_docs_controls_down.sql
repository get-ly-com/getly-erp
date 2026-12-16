-- Undo 8340 (document controls). Removes check-outs, expiry dates, approvals and retention rules.
-- Documents themselves are not touched (files moved to the trash by a retention rule stay restorable there).
drop function if exists docs.retention_apply(uuid, uuid);
drop function if exists docs.retention_due(uuid, uuid);
drop function if exists docs.retention_delete(uuid, uuid);
drop function if exists docs.retention_save(uuid, uuid, jsonb);
drop function if exists docs.doc_approval_cancel(uuid, uuid);
drop function if exists docs.doc_approval_decide(uuid, uuid, boolean, text);
drop function if exists docs.doc_approval_request(uuid, uuid, uuid, text);
drop function if exists docs.doc_expiry_clear(uuid, uuid);
drop function if exists docs.doc_expiry_set(uuid, uuid, date, integer, text);
drop function if exists docs.doc_checkin(uuid, uuid);
drop function if exists docs.doc_checkout(uuid, uuid, text, date);
drop function if exists docs.controls_overview(uuid);
drop function if exists docs.ctl_retention_match(docs.doc_retention_rules, docs.documents);
drop function if exists docs.ctl_person(uuid);
drop function if exists docs.ctl_doc(uuid, uuid);
drop function if exists docs.ctl_editor(uuid);
drop function if exists docs.ctl_role(uuid);
drop table if exists docs.doc_retention_rules;
drop table if exists docs.doc_approvals;
drop table if exists docs.doc_expiry;
drop table if exists docs.doc_checkouts;
delete from supabase_migrations.schema_migrations where name = '8340_docs_controls';
notify pgrst, 'reload schema';
