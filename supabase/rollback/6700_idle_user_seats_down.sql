select cron.unschedule('iul-idle-user-seats-daily') where exists (select 1 from cron.job where jobname = 'iul-idle-user-seats-daily');
drop function if exists analytics.iul_notify_all();
drop function if exists analytics.idle_user_seats(uuid, int);
drop function if exists analytics.iul_build(uuid, int, text, uuid);
