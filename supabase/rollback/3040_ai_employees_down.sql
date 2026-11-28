-- Undo 3040 (AI employees + workforce view). Removes the employee records and hand-offs only.
-- Agent switches changed through these screens (core.ai_agent_settings, brain.agent_policies,
-- planning.agent_settings) stay as they are; change them on the AI team or Brain -> Agents pages.
drop function if exists core.ai_handoff_finish(uuid, uuid, text, text);
drop function if exists core.ai_employee_handoff(uuid, uuid, text, uuid, uuid, text);
drop function if exists core.ai_employee_set_status(uuid, uuid, text);
drop function if exists core.ai_employee_save(uuid, uuid, jsonb);
drop function if exists core.ai_employee_profile(uuid, uuid, integer);
drop function if exists core.ai_workforce_people(uuid);
drop function if exists core.ai_person_open(uuid, uuid, uuid);
drop function if exists core.ai_employee_items(uuid, text, text);
drop function if exists core.ai_agent_state(uuid, text, text);
drop function if exists core.ai_agent_exists(text, text);
drop function if exists core.ai_agent_label(text, text);
drop table if exists core.ai_handoffs;
drop table if exists core.ai_employees;
delete from supabase_migrations.schema_migrations where name = '3040_ai_employees';
notify pgrst, 'reload schema';
