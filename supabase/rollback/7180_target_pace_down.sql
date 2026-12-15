select cron.unschedule('target-pace-daily') where exists (select 1 from cron.job where jobname = 'target-pace-daily');
drop function if exists analytics.tp7180_notify_all();
drop function if exists analytics.target_pace(uuid);
drop function if exists analytics.tp7180_build(uuid, date);
drop function if exists analytics.tp7180_sales(uuid, date, date);
