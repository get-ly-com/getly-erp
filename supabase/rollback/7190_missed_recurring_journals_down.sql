select cron.unschedule('missed-recurring-journals-daily') where exists (select 1 from cron.job where jobname = 'missed-recurring-journals-daily');
drop function if exists analytics.rj7190_notify_all();
drop function if exists analytics.missed_recurring_journals(uuid);
drop function if exists analytics.rj7190_scan(uuid, date);
