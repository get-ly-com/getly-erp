select cron.unschedule('unbilled-work-daily') where exists (select 1 from cron.job where jobname = 'unbilled-work-daily');
drop function if exists analytics.unbilled_notify_all();
drop function if exists analytics.unbilled_work(uuid, int);
drop function if exists analytics.ub_build(uuid, date, int);
drop function if exists analytics.ub_items(uuid, date, int);
