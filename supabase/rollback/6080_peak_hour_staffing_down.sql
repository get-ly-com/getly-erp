select cron.unschedule('peak-staff-weekly') where exists (select 1 from cron.job where jobname = 'peak-staff-weekly');
drop function if exists hr.peak_staff_notify_all();
drop function if exists hr.peak_staff(uuid);
drop function if exists hr.peak_staff_calc(uuid, date);
drop function if exists hr.peak_staff_grid(uuid, date, date, text, int);
