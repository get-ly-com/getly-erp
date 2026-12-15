select cron.unschedule('revenue-per-employee-monthly') where exists (select 1 from cron.job where jobname = 'revenue-per-employee-monthly');
drop function if exists analytics.rpe_notify_all();
drop function if exists analytics.revenue_per_employee(uuid);
drop function if exists analytics.rpe_calc(uuid, date);
