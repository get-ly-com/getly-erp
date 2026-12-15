select cron.unschedule('cost-drift-daily') where exists (select 1 from cron.job where jobname = 'cost-drift-daily');
drop function if exists analytics.cost_drift_notify_all();
drop function if exists analytics.cost_drift(uuid, numeric);
drop function if exists analytics.cd_build(uuid, numeric);
