select cron.unschedule('pa6890-paid-vs-attended-daily') where exists (select 1 from cron.job where jobname = 'pa6890-paid-vs-attended-daily');
drop function if exists hr.pa6890_notify_all();
drop function if exists hr.pa6890_paid_vs_attended(uuid, uuid);
drop function if exists hr.pa6890_build(uuid, uuid, date);
drop function if exists hr.pa6890_lines(uuid, uuid, date);
