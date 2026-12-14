select cron.unschedule('expense-check-daily') where exists (select 1 from cron.job where jobname = 'expense-check-daily');
drop function if exists analytics.expense_check_notify_all();
drop function if exists analytics.expense_check_save(uuid, jsonb);
drop function if exists analytics.expense_check(uuid, int);
drop function if exists analytics.ec_role(uuid);
drop function if exists analytics.ec_scan(uuid, int);
drop function if exists analytics.ec_cfg(uuid);
drop table if exists hr.expense_check_settings;
