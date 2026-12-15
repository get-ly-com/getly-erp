select cron.unschedule('ptp-breaks-daily') where exists (select 1 from cron.job where jobname = 'ptp-breaks-daily');
drop function if exists analytics.pb7100_notify_all();
drop function if exists analytics.pb7100_breaks(uuid);
drop function if exists analytics.pb7100_build(uuid, date);
