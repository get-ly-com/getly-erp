-- Rollback for 7350 Sales Mix Shift. Read only feature: no tables to drop.
select cron.unschedule('sales-mix-shift-daily') where exists (select 1 from cron.job where jobname = 'sales-mix-shift-daily');
drop function if exists analytics.smx7350_notify_all();
drop function if exists analytics.smx7350_sales_mix(uuid);
drop function if exists analytics.smx7350_build(uuid, date);
drop function if exists analytics.smx7350_lines(uuid, date);
