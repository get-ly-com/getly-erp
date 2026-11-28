-- Undo 1658 (finance prep agents). Payment orders, accruals and depreciation already created by approvals stay;
-- they are ordinary records and are reversed through their own screens.
delete from planning.agent_registry where key in ('payment_run_prep', 'accruals_prep', 'depreciation_run');
drop function if exists planning.approve_payment_run_prep(uuid, uuid);
drop function if exists planning.approve_accruals_prep(uuid, uuid);
drop function if exists planning.approve_depreciation_run(uuid, uuid);
drop function if exists planning.scan_payment_run_prep(uuid);
drop function if exists planning.scan_accruals_prep(uuid);
drop function if exists planning.scan_depreciation_run(uuid);
drop function if exists planning.finance_prep_proposal(uuid, uuid, text, boolean);
drop function if exists planning.payment_run_candidates(uuid, int);
drop function if exists planning.accrual_candidates(uuid, date);
drop function if exists planning.depreciation_preview(uuid, date);
delete from supabase_migrations.schema_migrations where name = '1658_finance_prep_agents';
notify pgrst, 'reload schema';
