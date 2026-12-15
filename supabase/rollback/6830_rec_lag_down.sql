select cron.unschedule('rec-lag-daily') where exists (select 1 from cron.job where jobname = 'rec-lag-daily');
drop function if exists accounting.rl6830_notify_all();
drop function if exists accounting.rl6830_rec_lag(uuid);
drop function if exists accounting.rl6830_build(uuid, date);
drop function if exists accounting.rl6830_lines(uuid, date);
