select cron.unschedule('early-pay-discount-daily') where exists (select 1 from cron.job where jobname = 'early-pay-discount-daily');
drop function if exists analytics.early_pay_notify_all(uuid);
drop function if exists analytics.early_pay_discounts(uuid);
drop function if exists analytics.early_pay_calc(uuid);
