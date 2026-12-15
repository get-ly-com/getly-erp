select cron.unschedule('idle-asset-finder-daily') where exists (select 1 from cron.job where jobname = 'idle-asset-finder-daily');
drop function if exists analytics.iaf_notify_all();
drop function if exists analytics.idle_asset_finder(uuid);
drop function if exists analytics.iaf_build(uuid, date);
drop function if exists analytics.iaf_items(uuid, date);
drop function if exists analytics.iaf_has_token(text, text, int);
drop function if exists analytics.iaf_limits();
