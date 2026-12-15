select cron.unschedule('complaint-trends-weekly') where exists (select 1 from cron.job where jobname = 'complaint-trends-weekly');
drop function if exists analytics.complaint_trends_notify_all();
drop function if exists analytics.complaint_trends(uuid, int);
drop function if exists analytics.ct_build(uuid, int, date);
drop function if exists analytics.ct_sales(uuid, date, date);
drop function if exists analytics.ct_rows(uuid, date, date);
drop function if exists analytics.ct_is_complaint_text(text);
drop function if exists analytics.ct_reason(text, text);
