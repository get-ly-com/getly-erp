select cron.unschedule('pv7220-ppv-daily') where exists (select 1 from cron.job where jobname = 'pv7220-ppv-daily');
drop function if exists analytics.pv7220_notify_all();
drop function if exists analytics.pv7220_variance(uuid, int, numeric);
drop function if exists analytics.pv7220_build(uuid, int, numeric);
drop function if exists analytics.pv7220_lines(uuid, int);
