select cron.unschedule('overtime-watch-weekly') where exists (select 1 from cron.job where jobname = 'overtime-watch-weekly');
drop function if exists hr.overtime_watch_notify_all();
drop function if exists hr.overtime_watch(uuid, date);
drop function if exists hr.ow_calc(uuid, date);
