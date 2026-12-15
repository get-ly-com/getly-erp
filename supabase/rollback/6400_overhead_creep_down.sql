select cron.unschedule('overhead-creep-monthly') where exists (select 1 from cron.job where jobname = 'overhead-creep-monthly');
drop function if exists analytics.overhead_creep_notify_all();
drop function if exists analytics.overhead_creep(uuid);
drop function if exists analytics.oc_build(uuid, date);
