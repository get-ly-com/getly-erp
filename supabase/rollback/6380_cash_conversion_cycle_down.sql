select cron.unschedule('cash-conversion-cycle-monthly') where exists (select 1 from cron.job where jobname = 'cash-conversion-cycle-monthly');
drop function if exists analytics.ccc_notify_all();
drop function if exists analytics.cash_conversion_cycle(uuid);
drop function if exists analytics.ccc_build(uuid, date);
drop function if exists analytics.ccc_days(numeric, numeric, int);
drop function if exists analytics.ccc_points(uuid, date);
