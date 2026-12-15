select cron.unschedule('missing-monthly-bills-daily') where exists (select 1 from cron.job where jobname = 'missing-monthly-bills-daily');
drop function if exists analytics.mmb_notify_all();
drop function if exists analytics.missing_monthly_bills(uuid);
drop function if exists analytics.mmb_build(uuid, date);
