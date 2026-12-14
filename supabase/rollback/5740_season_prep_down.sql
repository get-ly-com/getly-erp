select cron.unschedule('season-prep-daily') where exists (select 1 from cron.job where jobname = 'season-prep-daily');
drop function if exists analytics.season_prep_notify_all();
drop function if exists analytics.season_prep(uuid);
drop function if exists analytics.sp_build(uuid, date, boolean);
drop function if exists analytics.sp_windows(uuid, date);
