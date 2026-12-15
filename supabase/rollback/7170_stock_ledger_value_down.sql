select cron.unschedule('stock-ledger-daily') where exists (select 1 from cron.job where jobname = 'stock-ledger-daily');
drop function if exists analytics.svl7170_notify_all();
drop function if exists analytics.stock_ledger_value(uuid);
drop function if exists analytics.svl7170_build(uuid, date);
drop function if exists analytics.svl7170_balance(uuid, uuid, date, date);
