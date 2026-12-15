select cron.unschedule('policy-breaches-daily') where exists (select 1 from cron.job where jobname = 'policy-breaches-daily');
drop function if exists analytics.pb7380_notify_all();
drop function if exists analytics.pb7380_report(uuid, int);
drop function if exists analytics.pb7380_rows(uuid, int);
