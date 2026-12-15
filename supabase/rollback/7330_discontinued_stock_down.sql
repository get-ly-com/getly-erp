-- Undo 7330 Discontinued stock.
select cron.unschedule('discontinued-stock-daily') where exists (select 1 from cron.job where jobname = 'discontinued-stock-daily');
drop function if exists analytics.dc7330_notify_all();
drop function if exists analytics.dc7330_set(uuid, text, boolean, text);
drop function if exists analytics.discontinued_stock(uuid);
drop function if exists analytics.dc7330_build(uuid);
drop function if exists analytics.dc7330_rows(uuid);
drop table if exists inventory.discontinued_items;
