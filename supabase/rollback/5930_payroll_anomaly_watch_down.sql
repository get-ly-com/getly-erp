select cron.unschedule('payroll-watch-daily') where exists (select 1 from cron.job where jobname = 'payroll-watch-daily');
drop function if exists analytics.payroll_watch_notify_all();
drop function if exists analytics.payroll_watch(uuid, uuid, numeric);
drop function if exists analytics.pw_build(uuid, uuid, numeric);
drop function if exists analytics.pw_findings(uuid, uuid, uuid, numeric, boolean);
