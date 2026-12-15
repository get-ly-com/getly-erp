-- Rollback 6930 Tax rate mismatch
select cron.unschedule(jobid) from cron.job where jobname = 'tax-rate-check-daily';
drop function if exists analytics.tax_rate_check(uuid, int);
drop function if exists analytics.tr6930_notify_all();
drop function if exists analytics.tr6930_build(uuid, date, int);
drop function if exists analytics.tr6930_lines(uuid, date, date);
drop function if exists analytics.tr6930_country(uuid);
drop function if exists analytics.tr6930_uuid(text);
