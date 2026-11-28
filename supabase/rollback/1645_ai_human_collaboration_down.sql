drop table if exists ai_workforce.ai_human_teams cascade;
drop table if exists ai_workforce.ai_human_team_members cascade;
drop table if exists ai_workforce.ai_escalation_rules cascade;
delete from public.schema_migrations where name = '1645_ai_human_collaboration';
