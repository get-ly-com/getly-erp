select cron.unschedule('missed-early-pay-daily') where exists (select 1 from cron.job where jobname = 'missed-early-pay-daily');
drop function if exists analytics.ep7000_notify_all();
drop function if exists analytics.missed_early_pay(uuid);
drop function if exists analytics.ep7000_build(uuid, date);
drop function if exists analytics.ep7000_bills(uuid, date);
