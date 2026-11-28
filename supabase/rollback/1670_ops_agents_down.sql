-- Undo 1670 (operations agents). Draft purchase orders, moved order dates, scheduled jobs and to-dos already created
-- by approvals stay; they are ordinary records handled through their own screens.
delete from planning.agent_registry where key in ('mfg_material_shortage', 'mfg_reschedule', 'job_schedule');
drop function if exists planning.approve_mfg_material_shortage(uuid, uuid);
drop function if exists planning.approve_mfg_reschedule(uuid, uuid);
drop function if exists planning.approve_job_schedule(uuid, uuid);
drop function if exists planning.scan_mfg_material_shortage(uuid);
drop function if exists planning.scan_mfg_reschedule(uuid);
drop function if exists planning.scan_job_schedule(uuid);
drop function if exists planning.mfg_shortage_candidates(uuid);
drop function if exists planning.mfg_reschedule_candidates(uuid);
drop function if exists planning.job_schedule_candidates(uuid);
drop function if exists planning.ops_proposal(uuid, uuid, text);
delete from supabase_migrations.schema_migrations where name = '1670_ops_agents';
notify pgrst, 'reload schema';
