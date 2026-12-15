select cron.unschedule('write-off-watch-daily') where exists (select 1 from cron.job where jobname = 'write-off-watch-daily');
drop function if exists analytics.wo6920_notify_all();
drop function if exists analytics.write_off_watch(uuid);
drop function if exists analytics.wo6920_build(uuid, date, int);
drop function if exists analytics.wo6920_events(uuid, date, date);
