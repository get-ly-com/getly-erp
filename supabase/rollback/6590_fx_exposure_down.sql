select cron.unschedule('fx-exposure-daily') where exists (select 1 from cron.job where jobname = 'fx-exposure-daily');
drop function if exists analytics.fxe_notify_all();
drop function if exists analytics.fx_exposure(uuid, numeric);
drop function if exists analytics.fxe_build(uuid, date, numeric);
drop function if exists analytics.fxe_positions(uuid, date);
