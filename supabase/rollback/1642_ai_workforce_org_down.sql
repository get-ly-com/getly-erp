-- Rollback 1642: Drop AI org schema
drop schema if exists ai_workforce cascade;
delete from public.schema_migrations where name = '1642_ai_workforce_org';
