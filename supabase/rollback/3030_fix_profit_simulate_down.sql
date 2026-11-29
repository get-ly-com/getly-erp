-- Undo 3030_fix_profit_simulate. Brain ideas already created from Fix profit (source = 'fix_profit') and their
-- outcomes are left in brain.proposals / brain.outcomes as ordinary ideas.
select cron.unschedule(jobid) from cron.job where jobname = 'fix-profit-checks';
drop function if exists analytics.fix_track(uuid);
drop function if exists analytics.fix_check_all();
drop function if exists analytics.fix_check(uuid);
drop function if exists analytics.fix_check_core(uuid);
drop function if exists analytics.fix_plan_create(uuid, jsonb);
drop function if exists analytics.fix_owners(uuid);
drop function if exists analytics.fix_verdict(text, numeric, numeric, numeric);
drop function if exists analytics.fix_measure(uuid, text, uuid, date, date);
drop function if exists analytics.fix_diagnose(uuid);
drop function if exists analytics.fix_diagnose_core(uuid);
drop function if exists analytics.fix_scenario_delete(uuid, uuid);
drop function if exists analytics.fix_scenario_compare(uuid, uuid[]);
drop function if exists analytics.fix_scenarios(uuid);
drop function if exists analytics.fix_scenario_save(uuid, text, jsonb);
drop function if exists analytics.fix_simulate(uuid, jsonb);
drop function if exists analytics.fix_project(jsonb, jsonb);
drop function if exists analytics.fix_base(uuid);
drop function if exists analytics.fix_metric_label(text);
drop function if exists analytics.fix_num(jsonb, text, numeric, numeric, numeric);
drop table if exists analytics.fix_plan_items;
drop table if exists analytics.fix_scenarios;
delete from supabase_migrations.schema_migrations where name = '3030_fix_profit_simulate';
notify pgrst, 'reload schema';
