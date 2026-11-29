-- Undo 1674 (e-invoicing and tax agents). Proposals already made stay as history; buyer fixes, to-dos and draft
-- zakat calculations created on approval are ordinary records and are not removed.
delete from planning.agent_registry where key in ('einv_fix_resubmit', 'einv_mandate_check', 'filing_calendar_watch', 'zakat_prep');
drop function if exists planning.approve_zakat_prep(uuid, uuid);
drop function if exists planning.scan_zakat_prep(uuid);
drop function if exists planning.zakat_prep_year(uuid);
drop function if exists planning.approve_filing_calendar_watch(uuid, uuid);
drop function if exists planning.scan_filing_calendar_watch(uuid);
drop function if exists planning.approve_einv_mandate_check(uuid, uuid);
drop function if exists planning.scan_einv_mandate_check(uuid);
drop function if exists planning.einv_setup(uuid, text);
drop function if exists planning.approve_einv_fix_resubmit(uuid, uuid);
drop function if exists planning.scan_einv_fix_resubmit(uuid);
drop function if exists planning.einv_fix_targets(uuid);
drop function if exists planning.einv_diagnose(uuid, uuid);
drop function if exists planning.einv_agent_proposal(uuid, uuid, text, boolean);
drop function if exists planning.einv_home_country(uuid);
delete from supabase_migrations.schema_migrations where name = '1674_einvoice_tax_agents';
notify pgrst, 'reload schema';
