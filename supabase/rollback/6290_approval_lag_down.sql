select cron.unschedule('approval-lag-daily') where exists (select 1 from cron.job where jobname = 'approval-lag-daily');
drop function if exists analytics.approval_lag_notify_all();
drop function if exists analytics.approval_lag(uuid, int);
drop function if exists analytics.al_build(uuid, int);
drop function if exists analytics.al_span(numeric);
drop function if exists analytics.al_events(uuid, timestamptz);
drop function if exists analytics.al_engine_events(uuid, timestamptz);
drop function if exists analytics.al_name(uuid, uuid);
