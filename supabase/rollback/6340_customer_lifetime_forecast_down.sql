select cron.unschedule('ltv-forecast-monthly') where exists (select 1 from cron.job where jobname = 'ltv-forecast-monthly');
drop function if exists analytics.ltv_forecast_tick();
drop function if exists analytics.ltv_forecast(uuid, int);
drop function if exists analytics.ltv_plans(uuid, date);
drop function if exists analytics.ltv_compute(uuid, date);
drop function if exists analytics.ltv_rules();
drop table if exists analytics.ltv_forecast_snapshots;
