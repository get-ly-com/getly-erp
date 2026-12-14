select cron.unschedule('productivity-pulse-monthly') where exists (select 1 from cron.job where jobname = 'productivity-pulse-monthly');
drop function if exists hr.productivity_notify_all();
drop function if exists hr.productivity_pulse(uuid);
drop function if exists hr.pp_calc(uuid, date);
