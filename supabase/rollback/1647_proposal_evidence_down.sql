-- Undo 1647 (evidence for finance Brain proposals). Removes the two read functions; no data is touched.
drop function if exists planning.proposal_evidence(uuid, uuid);
drop function if exists planning.proposal_evidence_item(uuid, text, jsonb, boolean, text);
delete from supabase_migrations.schema_migrations where name = '1647_proposal_evidence';
notify pgrst, 'reload schema';
