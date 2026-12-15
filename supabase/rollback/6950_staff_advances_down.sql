select cron.unschedule('staff-advances-daily') where exists (select 1 from cron.job where jobname = 'staff-advances-daily');
drop function if exists hr.sa6950_notify_all();
drop function if exists hr.sa6950_staff_advances(uuid);
drop function if exists hr.sa6950_build(uuid, date);
drop function if exists hr.sa6950_recovery(uuid, date);
drop function if exists hr.sa6950_loans(uuid, date);
