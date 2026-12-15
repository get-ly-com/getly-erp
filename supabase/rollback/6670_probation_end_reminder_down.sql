select cron.unschedule('probation-end-reminder-daily') where exists (select 1 from cron.job where jobname = 'probation-end-reminder-daily');
drop function if exists hr.prb_notify_all();
drop function if exists hr.probation_end_reminder(uuid);
drop function if exists hr.prb_build(uuid, date);
drop function if exists hr.prb_default_months();
