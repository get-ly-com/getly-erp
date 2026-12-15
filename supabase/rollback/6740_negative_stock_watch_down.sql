select cron.unschedule('negative-stock-watch-daily') where exists (select 1 from cron.job where jobname = 'negative-stock-watch-daily');
drop function if exists analytics.nsw_notify_all();
drop function if exists analytics.negative_stock_watch(uuid, int);
drop function if exists analytics.nsw_build(uuid, int);
drop function if exists analytics.nsw_events(uuid, timestamp);
