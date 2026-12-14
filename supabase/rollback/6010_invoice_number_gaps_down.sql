select cron.unschedule('invoice-gaps-daily') where exists (select 1 from cron.job where jobname = 'invoice-gaps-daily');
drop function if exists analytics.invoice_gaps_notify_all();
drop function if exists analytics.invoice_gaps(uuid, int);
drop function if exists analytics.ig_build(uuid, date, int);
