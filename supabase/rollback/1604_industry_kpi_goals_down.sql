-- Undo 1604 (targets for industry numbers). Removes the targets and both functions; nothing else is touched.
drop function if exists core.set_industry_kpi_goal(uuid, text, numeric);
drop function if exists core.industry_kpi_goals_list(uuid);
drop table if exists core.industry_kpi_goals;
delete from supabase_migrations.schema_migrations where name = '1604_industry_kpi_goals';
notify pgrst, 'reload schema';
