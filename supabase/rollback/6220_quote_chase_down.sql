select cron.unschedule('quote-chase-daily') where exists (select 1 from cron.job where jobname = 'quote-chase-daily');
drop function if exists analytics.quote_chase_notify_all();
drop function if exists analytics.quote_chase(uuid, int);
drop function if exists analytics.qc_build(uuid, date, int, int);
drop function if exists analytics.qc_w(jsonb);
drop function if exists analytics.qc_rows(uuid, date, date);
