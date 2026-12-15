select cron.unschedule('missed-recurring-invoices-daily') where exists (select 1 from cron.job where jobname = 'missed-recurring-invoices-daily');
drop function if exists analytics.rm6810_notify_all();
drop function if exists analytics.rm6810_missed_recurring(uuid);
drop function if exists analytics.rm6810_build(uuid, date);
