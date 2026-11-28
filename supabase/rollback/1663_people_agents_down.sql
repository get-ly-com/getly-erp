-- Undo 1663 (people agents). Leave decisions, holidays, onboarding steps and renewal to-dos already made by
-- approvals stay; they are ordinary records and are changed through their own screens.
delete from planning.agent_registry where key in ('leave_decide', 'holiday_import', 'onboarding_tasks', 'cert_expiry');
drop function if exists planning.approve_leave_decide(uuid, uuid);
drop function if exists planning.approve_holiday_import(uuid, uuid);
drop function if exists planning.approve_onboarding_tasks(uuid, uuid);
drop function if exists planning.approve_cert_expiry(uuid, uuid);
drop function if exists planning.scan_leave_decide(uuid);
drop function if exists planning.scan_holiday_import(uuid);
drop function if exists planning.scan_onboarding_tasks(uuid);
drop function if exists planning.scan_cert_expiry(uuid);
drop function if exists planning.leave_candidates(uuid);
drop function if exists planning.holiday_candidates(uuid);
drop function if exists planning.onboarding_candidates(uuid);
drop function if exists planning.cert_expiry_candidates(uuid);
drop function if exists planning.people_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1663_people_agents';
notify pgrst, 'reload schema';
