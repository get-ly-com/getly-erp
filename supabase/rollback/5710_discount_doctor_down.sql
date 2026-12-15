select cron.unschedule('discount-doctor-monthly') where exists (select 1 from cron.job where jobname = 'discount-doctor-monthly');
drop function if exists analytics.discount_doctor_notify_all();
drop function if exists analytics.discount_doctor(uuid, int);
drop function if exists analytics.dd_build(uuid, date, int);
drop function if exists analytics.dd_lines(uuid, date, date);
drop function if exists analytics.dd_num(text);
