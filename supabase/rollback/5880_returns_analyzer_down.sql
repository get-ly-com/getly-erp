select cron.unschedule('returns-analyzer-daily') where exists (select 1 from cron.job where jobname = 'returns-analyzer-daily');
drop function if exists analytics.returns_notify_all();
drop function if exists analytics.returns_analyzer(uuid, int);
drop function if exists analytics.ra_build(uuid, int, date);
drop function if exists analytics.ra_sales(uuid, date, date);
drop function if exists analytics.ra_rows(uuid, date, date);
drop function if exists analytics.ra_reason(text);
