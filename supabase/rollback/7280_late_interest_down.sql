select cron.unschedule('late-interest-daily') where exists (select 1 from cron.job where jobname = 'late-interest-daily');
drop function if exists analytics.li7280_notify_all();
drop function if exists analytics.late_interest_gaps(uuid);
drop function if exists analytics.li7280_report(uuid, date);
drop function if exists analytics.li7280_rows(uuid, date);
