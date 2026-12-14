select cron.unschedule('project-profit-guard-daily') where exists (select 1 from cron.job where jobname = 'project-profit-guard-daily');
drop function if exists projects.profit_guard_notify_all();
drop function if exists projects.profit_guard(uuid);
drop function if exists projects.pg_build(uuid);
drop function if exists projects.pg_project(uuid, uuid);
