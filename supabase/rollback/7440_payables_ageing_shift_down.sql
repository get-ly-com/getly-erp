select cron.unschedule('payables-ageing-shift-daily') where exists (select 1 from cron.job where jobname = 'payables-ageing-shift-daily');
drop function if exists analytics.apa7440_notify_all();
drop function if exists analytics.payables_ageing_shift(uuid, int);
drop function if exists analytics.apa7440_by_supplier(uuid, date);
drop function if exists analytics.apa7440_balances(uuid, date);
drop function if exists analytics.apa7440_rules();
