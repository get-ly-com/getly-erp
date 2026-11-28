-- Undo 1662 (payroll and withholding agents). Draft pay runs, journals, certificates and to-dos already created by
-- approvals stay; they are ordinary records and are changed through their own screens.
delete from planning.agent_registry where key in ('payrun_prep', 'payroll_journal', 'payroll_variance', 'withholding_prep');
drop function if exists planning.approve_payrun_prep(uuid, uuid);
drop function if exists planning.approve_payroll_journal(uuid, uuid);
drop function if exists planning.approve_payroll_variance(uuid, uuid);
drop function if exists planning.approve_withholding_prep(uuid, uuid);
drop function if exists planning.scan_payrun_prep(uuid);
drop function if exists planning.scan_payroll_journal(uuid);
drop function if exists planning.scan_payroll_variance(uuid);
drop function if exists planning.scan_withholding_prep(uuid);
drop function if exists planning.payroll_journal_lines(uuid, uuid);
drop function if exists planning.payroll_run_posted(uuid, uuid);
drop function if exists planning.payroll_next_pay(uuid);
drop function if exists planning.payroll_agent_proposal(uuid, uuid, text);
drop function if exists planning.payroll_agent_country(uuid);
delete from supabase_migrations.schema_migrations where name = '1662_payroll_agents';
notify pgrst, 'reload schema';
