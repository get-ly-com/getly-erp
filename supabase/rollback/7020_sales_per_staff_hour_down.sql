select cron.unschedule('sales-per-staff-hour-daily') where exists (select 1 from cron.job where jobname = 'sales-per-staff-hour-daily');
drop function if exists hr.sph7020_notify_all();
drop function if exists hr.sph7020_sales_per_hour(uuid);
drop function if exists hr.sph7020_calc(uuid, date);
drop function if exists hr.sph7020_shift_sales(uuid, date, date, text);
