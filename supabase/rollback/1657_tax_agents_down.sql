-- Undo 1657 (Brain tax agents). Proposals already made by these agents stay as history; drafts, to-dos and key dates
-- created on approval are ordinary records and are not removed.
delete from planning.agent_registry where key in ('vat_return_prep', 'tax_loose_ends', 'tax_calendar_sync');
drop function if exists planning.approve_tax_calendar_sync(uuid, uuid);
drop function if exists planning.scan_tax_calendar_sync(uuid);
drop function if exists planning.tax_calendar_expected(uuid);
drop function if exists planning.approve_tax_loose_ends(uuid, uuid);
drop function if exists planning.scan_tax_loose_ends(uuid);
drop function if exists planning.approve_vat_return_prep(uuid, uuid);
drop function if exists planning.scan_vat_return_prep(uuid);
drop function if exists planning.tax_agent_proposal(uuid, uuid, text);
drop function if exists planning.tax_agent_country(uuid);
delete from supabase_migrations.schema_migrations where name = '1657_tax_agents';
notify pgrst, 'reload schema';
