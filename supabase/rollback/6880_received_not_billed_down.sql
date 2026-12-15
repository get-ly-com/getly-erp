-- Rollback for 6880 Received Not Billed. Read only build: nothing to restore, only functions and the job to drop.
select cron.unschedule(jobid) from cron.job where jobname = 'received-not-billed-daily';
drop function if exists analytics.received_not_billed(uuid);
drop function if exists analytics.gr6880_notify_all(date);
drop function if exists analytics.gr6880_build(uuid, date);
drop function if exists analytics.gr6880_lines(uuid, date);
drop function if exists analytics.gr6880_role(uuid);
