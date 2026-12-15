select cron.unschedule('serve-cost-monthly') where exists (select 1 from cron.job where jobname = 'serve-cost-monthly');
drop function if exists analytics.serve_cost_tick();
drop function if exists analytics.serve_cost_set(uuid, numeric, numeric);
drop function if exists analytics.serve_cost(uuid, int);
drop function if exists intelligence.serve_cost_core(uuid, date);
drop table if exists analytics.serve_cost_settings;
notify pgrst, 'reload schema';
