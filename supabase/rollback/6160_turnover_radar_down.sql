select cron.unschedule('turnover-radar-monthly') where exists (select 1 from cron.job where jobname = 'turnover-radar-monthly');
drop function if exists hr.turnover_notify_all();
drop function if exists hr.turnover_radar(uuid, date);
drop function if exists hr.turnover_calc(uuid, date);
drop function if exists hr.turnover_band(int);
