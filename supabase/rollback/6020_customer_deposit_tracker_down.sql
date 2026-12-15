select cron.unschedule('deposit-tracker-daily') where exists (select 1 from cron.job where jobname = 'deposit-tracker-daily');
drop function if exists analytics.deposit_tracker_notify_all();
drop function if exists analytics.deposit_tracker(uuid);
drop function if exists analytics.dt_build(uuid, int, int);
drop function if exists analytics.dt_unpack(jsonb);
drop function if exists analytics.dt_accounts(uuid);
drop function if exists analytics.dt_items(uuid, int, int);
