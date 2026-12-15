select cron.unschedule('quote-expiry-daily') where exists (select 1 from cron.job where jobname = 'quote-expiry-daily');
drop function if exists analytics.qx7420_notify_all();
drop function if exists analytics.qx7420_expiring(uuid, int);
drop function if exists analytics.qx7420_build(uuid, date, int);
drop function if exists analytics.qx7420_rows(uuid, date, int);
