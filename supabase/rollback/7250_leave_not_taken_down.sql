select cron.unschedule('leave-not-taken-daily') where exists (select 1 from cron.job where jobname = 'leave-not-taken-daily');
drop function if exists hr.lnt7250_warn_all();
drop function if exists hr.lnt7250_leave_not_taken(uuid);
drop function if exists hr.lnt7250_calc(uuid, date);
