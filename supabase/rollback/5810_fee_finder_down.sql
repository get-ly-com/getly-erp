select cron.unschedule('fee-finder-daily') where exists (select 1 from cron.job where jobname = 'fee-finder-daily');
drop function if exists analytics.fee_finder_notify_all();
drop function if exists analytics.fee_finder(uuid);
drop function if exists analytics.ff_build(uuid, date);
drop function if exists analytics.ff_rows(uuid, date, date);
drop function if exists analytics.ff_class(text);
