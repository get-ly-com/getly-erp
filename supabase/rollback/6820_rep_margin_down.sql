select cron.unschedule('rpm6820-rep-margin-daily') where exists (select 1 from cron.job where jobname = 'rpm6820-rep-margin-daily');
drop function if exists analytics.rpm6820_notify_all();
drop function if exists analytics.rpm6820_report(uuid);
drop function if exists analytics.rpm6820_build(uuid, date);
drop function if exists analytics.rpm6820_lines(uuid, date, date);
