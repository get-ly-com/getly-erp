select cron.unschedule('pow-price-override-watch-daily') where exists (select 1 from cron.job where jobname = 'pow-price-override-watch-daily');
drop function if exists analytics.pow_notify_all();
drop function if exists analytics.price_override_watch(uuid);
drop function if exists analytics.pow_build(uuid, date);
drop function if exists analytics.pow_lines(uuid, date, date);
