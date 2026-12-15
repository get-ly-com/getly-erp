select cron.unschedule('depreciation-gaps-daily') where exists (select 1 from cron.job where jobname = 'depreciation-gaps-daily');
drop function if exists analytics.dg7290_notify_all();
drop function if exists analytics.depreciation_gaps(uuid);
drop function if exists analytics.dg7290_build(uuid, date);
drop function if exists analytics.dg7290_gaps(uuid, date);
