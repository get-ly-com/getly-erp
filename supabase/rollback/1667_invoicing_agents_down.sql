-- Undo 1667 (invoicing agents). Draft invoices, proformas and to-dos already created by approvals stay;
-- they are ordinary records and are handled through their own screens.
delete from planning.agent_registry where key in ('uninvoiced_delivery', 'quote_to_proforma', 'dispute_resolver');
drop function if exists planning.approve_uninvoiced_delivery(uuid, uuid);
drop function if exists planning.approve_quote_to_proforma(uuid, uuid);
drop function if exists planning.approve_dispute_resolver(uuid, uuid);
drop function if exists planning.scan_uninvoiced_delivery(uuid);
drop function if exists planning.scan_quote_to_proforma(uuid);
drop function if exists planning.scan_dispute_resolver(uuid);
drop function if exists planning.uninvoiced_candidates(uuid);
drop function if exists planning.quote_proforma_candidates(uuid);
drop function if exists planning.dispute_credit_candidates(uuid);
drop function if exists planning.invoicing_proposal(uuid, uuid, text, boolean);
delete from supabase_migrations.schema_migrations where name = '1667_invoicing_agents';
notify pgrst, 'reload schema';
