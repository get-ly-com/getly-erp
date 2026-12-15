select cron.unschedule('commission-check-monthly') where exists (select 1 from cron.job where jobname = 'commission-check-monthly');
drop function if exists analytics.commission_check_notify_all();
drop function if exists analytics.commission_check(uuid);
drop function if exists analytics.cmc_build(uuid, date);
drop function if exists analytics.cc_rows(uuid, date, date);
