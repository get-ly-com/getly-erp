select cron.unschedule('stock-cover-days-daily') where exists (select 1 from cron.job where jobname = 'stock-cover-days-daily');
drop function if exists analytics.scd_notify_all();
drop function if exists analytics.stock_cover_days(uuid);
drop function if exists analytics.scd_build(uuid, date);
drop function if exists analytics.scd_items(uuid, date);
drop function if exists analytics.scd_sold(uuid, date, date);
