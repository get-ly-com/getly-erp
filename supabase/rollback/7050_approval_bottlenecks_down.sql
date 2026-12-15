select cron.unschedule('approval-bottlenecks-daily') where exists (select 1 from cron.job where jobname = 'approval-bottlenecks-daily');
drop function if exists analytics.aw7050_notify_all();
drop function if exists analytics.aw7050_approval_wait(uuid);
drop function if exists analytics.aw7050_build(uuid, timestamptz);
drop function if exists analytics.aw7050_waiting(uuid, timestamptz);
drop function if exists analytics.aw7050_name(uuid, uuid);
