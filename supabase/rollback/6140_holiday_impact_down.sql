select cron.unschedule('holiday-impact-daily') where exists (select 1 from cron.job where jobname = 'holiday-impact-daily');
drop function if exists hr.holiday_impact_notify_all();
drop function if exists hr.holiday_impact(uuid);
drop function if exists hr.hi_calc(uuid, date, int);
drop function if exists hr.hi_rate(text, numeric, numeric);
drop function if exists hr.hi_sales_day(uuid, date, date);
drop function if exists hr.hi_holidays(uuid, date, date);
