-- Undo 1669 (stock and purchasing agents). Submitted orders, requests for quotes, count sheets, draft supplier
-- returns and to-dos already created by approvals stay; they are ordinary records handled on their own screens.
delete from planning.agent_registry where key in ('po_submit', 'rfq_draft', 'cycle_count', 'expiry_action');
drop function if exists planning.approve_po_submit(uuid, uuid);
drop function if exists planning.approve_rfq_draft(uuid, uuid);
drop function if exists planning.approve_cycle_count(uuid, uuid);
drop function if exists planning.approve_expiry_action(uuid, uuid);
drop function if exists planning.scan_po_submit(uuid);
drop function if exists planning.scan_rfq_draft(uuid);
drop function if exists planning.scan_cycle_count(uuid);
drop function if exists planning.scan_expiry_action(uuid);
drop function if exists planning.po_submit_candidates(uuid);
drop function if exists planning.rfq_draft_candidates(uuid);
drop function if exists planning.cycle_count_candidates(uuid);
drop function if exists planning.expiry_candidates(uuid);
drop function if exists planning.po_owner_limit(uuid);
drop function if exists planning.stock_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1669_stock_agents';
notify pgrst, 'reload schema';
