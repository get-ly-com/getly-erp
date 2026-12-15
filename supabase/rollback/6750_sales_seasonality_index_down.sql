select cron.unschedule('sales-seasonality-index-monthly') where exists (select 1 from cron.job where jobname = 'sales-seasonality-index-monthly');
drop function if exists analytics.ssi_notify_all();
drop function if exists analytics.sales_seasonality_index(uuid);
drop function if exists analytics.ssi_build(uuid, date);
drop function if exists analytics.ssi_monthly(uuid, date);
