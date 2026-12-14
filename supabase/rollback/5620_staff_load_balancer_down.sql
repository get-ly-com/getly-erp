select cron.unschedule('staff-load-daily') where exists (select 1 from cron.job where jobname = 'staff-load-daily');
drop function if exists hr.staff_load_warn_all();
drop function if exists hr.staff_load(uuid, date);
drop function if exists hr.staff_load_calc(uuid, date);
