select cron.unschedule('ot6840-overtime-spike-daily') where exists (select 1 from cron.job where jobname = 'ot6840-overtime-spike-daily');
drop function if exists hr.ot6840_notify_all();
drop function if exists hr.ot6840_overtime_spike(uuid);
drop function if exists hr.ot6840_calc(uuid, date);
