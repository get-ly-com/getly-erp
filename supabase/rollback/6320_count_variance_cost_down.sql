select cron.unschedule('count-variance-monthly') where exists (select 1 from cron.job where jobname = 'count-variance-monthly');
drop function if exists inventory.cv_notify_all();
drop function if exists inventory.count_variance(uuid);
drop function if exists inventory.cv_build(uuid, date, int);
drop function if exists inventory.cv_data(uuid, date, int);
drop function if exists inventory.cv_lines(uuid, date, date);
