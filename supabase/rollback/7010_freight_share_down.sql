select cron.unschedule('freight-share-daily') where exists (select 1 from cron.job where jobname = 'freight-share-daily');
drop function if exists analytics.fs7010_notify_all();
drop function if exists analytics.freight_share(uuid, int);
drop function if exists analytics.fs7010_build(uuid, int, date);
drop function if exists analytics.fs7010_orders(uuid, date, date);
drop function if exists analytics.fs7010_heavy_pct();
