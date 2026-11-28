drop table if exists ai_workforce.ai_role_performance cascade;
drop table if exists ai_workforce.ai_decision_history cascade;
delete from public.schema_migrations where name = '1644_ai_performance_metrics';
