select cron.unschedule('after-hours-watch-daily') where exists (select 1 from cron.job where jobname = 'after-hours-watch-daily');
drop function if exists analytics.aha_notify_all();
drop function if exists analytics.after_hours_watch(uuid, int);
drop function if exists analytics.aha_build(uuid, int, timestamptz);
drop function if exists analytics.aha_events(uuid, timestamptz, timestamptz);
drop function if exists analytics.aha_windows(uuid);
drop function if exists analytics.aha_tz(uuid);
