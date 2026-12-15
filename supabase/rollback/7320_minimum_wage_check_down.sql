select cron.unschedule('minimum-wage-check-daily') where exists (select 1 from cron.job where jobname = 'minimum-wage-check-daily');
drop function if exists analytics.mw7320_notify_all();
drop function if exists analytics.mw7320_check(uuid);
drop function if exists analytics.mw7320_build(uuid);
drop function if exists analytics.mw7320_floor(text);
