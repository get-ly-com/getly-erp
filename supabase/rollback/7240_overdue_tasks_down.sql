select cron.unschedule('overdue-tasks-daily') where exists (select 1 from cron.job where jobname = 'overdue-tasks-daily');
drop function if exists analytics.ot7240_notify_all(uuid);
drop function if exists analytics.ot7240_overdue_tasks(uuid);
drop function if exists analytics.ot7240_items(uuid, date);
