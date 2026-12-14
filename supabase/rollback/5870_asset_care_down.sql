select cron.unschedule('asset-care-daily') where exists (select 1 from cron.job where jobname = 'asset-care-daily');
drop function if exists analytics.asset_care_notify_all();
drop function if exists analytics.asset_care(uuid);
drop function if exists analytics.ac_build(uuid, date);
drop function if exists analytics.ac_repairs(uuid, date);
drop function if exists analytics.ac_due(uuid, date);
drop function if exists analytics.ac_limits();
