select cron.unschedule('refund-abuse-watch-daily') where exists (select 1 from cron.job where jobname = 'refund-abuse-watch-daily');
drop function if exists analytics.rfa_notify_all();
drop function if exists analytics.refund_abuse_watch(uuid, int);
drop function if exists analytics.rfa_build(uuid, int, timestamptz);
drop function if exists analytics.rfa_rows(uuid, timestamptz, timestamptz);
