-- Undo 1631 (business simulator). Removes saved scenarios and the simulator functions; nothing else is touched.
drop function if exists planning.sim_delete(uuid, uuid);
drop function if exists planning.sim_save(uuid, uuid, text, jsonb, integer, integer);
drop function if exists planning.sim_list(uuid);
drop function if exists planning.sim_run(uuid, jsonb, integer, integer);
drop function if exists planning.sim_totals(jsonb, numeric);
drop function if exists planning.sim_core(jsonb, jsonb, integer, numeric);
drop function if exists planning.sim_levers(jsonb, jsonb, integer);
drop function if exists planning.sim_baseline(uuid, integer);
drop function if exists planning.sim_fmt(numeric, text);
drop table if exists planning.sim_scenarios;
delete from supabase_migrations.schema_migrations where name = '1631_business_simulator';
notify pgrst, 'reload schema';
