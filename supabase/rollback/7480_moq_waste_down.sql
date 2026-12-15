select cron.unschedule('moq-waste-daily') where exists (select 1 from cron.job where jobname = 'moq-waste-daily');
drop function if exists procure.mw7480_notify_all();
drop function if exists procure.moq_waste(uuid);
drop function if exists procure.mw7480_build(uuid);
drop function if exists procure.mw7480_items(uuid);
drop function if exists procure.mw7480_role(uuid);
