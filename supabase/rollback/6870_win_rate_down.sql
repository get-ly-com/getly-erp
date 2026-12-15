select cron.unschedule('win-rate-6870-daily') where exists (select 1 from cron.job where jobname = 'win-rate-6870-daily');
drop function if exists analytics.wr6870_notify_all();
drop function if exists analytics.wr6870_win_rate(uuid);
drop function if exists analytics.wr6870_build(uuid, date);
drop function if exists analytics.wr6870_bands(jsonb);
drop function if exists analytics.wr6870_rows(uuid, date);
drop function if exists analytics.wr6870_rules();
