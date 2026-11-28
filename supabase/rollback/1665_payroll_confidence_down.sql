-- Undo 1665_payroll_confidence
drop trigger if exists payrun_prep_confidence_note on planning.agent_proposals;
drop function if exists hr.payrun_prep_add_note();
drop function if exists hr.payroll_confidence_note(text);
drop function if exists hr.payroll_confidence(uuid);
drop table if exists hr.payroll_country_status;
delete from supabase_migrations.schema_migrations where name = 'payroll_confidence' or version = '1665';
