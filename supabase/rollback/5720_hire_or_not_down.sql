select cron.unschedule('hire-or-not-daily') where exists (select 1 from cron.job where jobname = 'hire-or-not-daily');
drop function if exists hr.hire_or_not_notify_all();
drop function if exists hr.hire_or_not(uuid, date);
drop function if exists hr.hire_or_not_calc(uuid, date);
