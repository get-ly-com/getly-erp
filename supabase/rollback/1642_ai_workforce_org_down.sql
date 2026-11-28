-- Undo 1642 (AI workforce org: reporting lines and delegated tasks). Agents, profiles (1639), proposals
-- and outputs are not touched; only the lines and tasks added here are removed.
drop function if exists brain.agent_tasks_list(uuid, text);
drop function if exists brain.decide_agent_task(uuid, uuid, boolean, text);
drop function if exists brain.attach_task_evidence(uuid, uuid, text, uuid, text);
drop function if exists brain.create_agent_task(uuid, text, text, text, jsonb, timestamptz, uuid[], jsonb, text, uuid);
drop function if exists brain.in_agent_run();
drop function if exists brain.set_agent_reports_to(uuid, text, text, boolean);
drop function if exists brain.workforce_org(uuid);
drop function if exists brain.agent_is_below(uuid, text, text);
drop function if exists brain.agent_lead(uuid, text);
drop function if exists brain.agent_default_lead(text);
drop table if exists brain.agent_tasks;
drop table if exists brain.agent_reporting;
delete from supabase_migrations.schema_migrations where name = '1642_ai_workforce_org';
notify pgrst, 'reload schema';
