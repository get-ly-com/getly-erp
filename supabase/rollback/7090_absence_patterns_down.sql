select cron.unschedule('absence-patterns-daily') where exists (select 1 from cron.job where jobname = 'absence-patterns-daily');
drop function if exists hr.ap7090_notify_all();
drop function if exists hr.absence_patterns(uuid);
drop function if exists hr.ap7090_build(uuid, date);
drop function if exists hr.ap7090_expected(uuid, date, date);
drop function if exists hr.ap7090_spells(uuid, date, date);
