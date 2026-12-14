select cron.unschedule('mrr-health-monthly') where exists (select 1 from cron.job where jobname = 'mrr-health-monthly');
drop function if exists analytics.mrr_notify_all();
drop function if exists analytics.mrr_health(uuid);
drop function if exists analytics.mrr_build(uuid, date);
