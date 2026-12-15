select cron.unschedule('ps6800-payment-shift-daily') where exists (select 1 from cron.job where jobname = 'ps6800-payment-shift-daily');
drop function if exists analytics.ps6800_notify_all();
drop function if exists analytics.ps6800_payment_shift(uuid, int);
drop function if exists analytics.ps6800_compute(uuid, date);
drop function if exists analytics.ps6800_events(uuid, date);
drop function if exists analytics.ps6800_rules();
