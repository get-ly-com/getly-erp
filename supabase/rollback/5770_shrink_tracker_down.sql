select cron.unschedule('shrink-tracker-daily') where exists (select 1 from cron.job where jobname = 'shrink-tracker-daily');
drop function if exists analytics.shrink_notify_all();
drop function if exists analytics.shrink_tracker(uuid, int);
drop function if exists analytics.sh_build(uuid, date, int);
drop function if exists analytics.sh_sales(uuid, date, date);
drop function if exists analytics.sh_rows(uuid, date, date);
drop function if exists analytics.sh_label(text);
drop function if exists analytics.sh_cause(text, text);
