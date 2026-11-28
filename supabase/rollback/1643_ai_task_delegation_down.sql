drop table if exists ai_workforce.ai_delegated_tasks cascade;
drop table if exists ai_workforce.ai_task_dependencies cascade;
drop table if exists ai_workforce.ai_task_acceptance_criteria cascade;
drop table if exists ai_workforce.ai_task_evidence cascade;
delete from public.schema_migrations where name = '1643_ai_task_delegation';
