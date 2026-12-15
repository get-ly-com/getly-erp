select cron.unschedule('statement-gaps-daily') where exists (select 1 from cron.job where jobname = 'statement-gaps-daily');
drop function if exists accounting.sg7200_notify_all();
drop function if exists accounting.statement_gaps(uuid);
drop function if exists accounting.sg7200_build(uuid, date);
drop function if exists accounting.sg7200_rows(uuid, date);
drop function if exists accounting.sg7200_contacts(uuid);
