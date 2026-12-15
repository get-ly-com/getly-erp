select cron.unschedule('quote-lab-weekly') where exists (select 1 from cron.job where jobname = 'quote-lab-weekly');
drop function if exists analytics.quote_lab_notify_all();
drop function if exists analytics.quote_lab(uuid, int);
drop function if exists analytics.ql_build(uuid, date, int, boolean);
drop function if exists analytics.ql_bands(jsonb);
drop function if exists analytics.ql_w(jsonb);
drop function if exists analytics.ql_rows(uuid, date, date, boolean);
