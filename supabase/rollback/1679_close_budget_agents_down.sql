-- Undo 1679 (close, budget and payment plan agents). Journals, lock dates, budgets, promises, to-dos and queued
-- emails already made by approvals stay; they are ordinary records.
delete from planning.agent_registry where key in ('prepayment_release', 'period_lock', 'budget_overrun', 'budget_draft_next_year', 'payment_plan');
drop function if exists planning.approve_prepayment_release(uuid, uuid);
drop function if exists planning.approve_period_lock(uuid, uuid);
drop function if exists planning.approve_budget_overrun(uuid, uuid);
drop function if exists planning.approve_budget_draft_next_year(uuid, uuid);
drop function if exists planning.approve_payment_plan(uuid, uuid);
drop function if exists planning.scan_prepayment_release(uuid);
drop function if exists planning.scan_period_lock(uuid);
drop function if exists planning.scan_budget_overrun(uuid);
drop function if exists planning.scan_budget_draft_next_year(uuid);
drop function if exists planning.scan_payment_plan(uuid);
drop function if exists planning.budget_overrun_candidates(uuid, date);
drop function if exists planning.budget_draft_candidates(uuid, date);
drop function if exists planning.cb_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1679_close_budget_agents';
notify pgrst, 'reload schema';
