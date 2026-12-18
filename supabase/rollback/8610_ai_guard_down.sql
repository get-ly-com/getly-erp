-- Rollback for 8610 AI guard. The app keeps working without it (guard runs on its safe defaults, unlogged).
do $$
begin
  if to_regclass('brain.agent_tasks') is not null then execute 'drop trigger if exists ai_guard_log_agent_task on brain.agent_tasks'; end if;
  if to_regclass('planning.ai_staff_runs') is not null then execute 'drop trigger if exists ai_guard_log_staff_run on planning.ai_staff_runs'; end if;
end $$;

drop function if exists security.ai_log_agent_task();
drop function if exists security.ai_log_staff_run();
drop function if exists public.ai_guard_srv_settings(uuid);
drop function if exists public.ai_guard_srv_record(uuid, text, text, jsonb, int);
drop function if exists public.ai_guard_overview(uuid, int, boolean);
drop function if exists public.ai_guard_settings_save(uuid, boolean, boolean, boolean, boolean);
drop function if exists public.ai_agent_action_log(uuid, text, text, text, text, boolean, text);
drop function if exists public.ai_guard_record(uuid, text, text, jsonb, int);
drop function if exists public.ai_guard_settings_get(uuid);
drop function if exists security.ai_agent_action_insert(uuid, text, text, text, text, text, boolean, text, text, uuid);
drop function if exists security.ai_guard_injection_reason(text);
drop function if exists security.ai_guard_insert_event(uuid, text, text, jsonb, int, uuid);
drop function if exists security.ai_guard_clean_reasons(jsonb);
drop function if exists security.ai_guard_settings_of(uuid);
drop table if exists security.ai_agent_actions;
drop table if exists security.ai_guard_events;
drop table if exists security.ai_guard_settings;
drop function if exists security.ai_guard_append_only();
