select cron.unschedule('pdc-cheques-daily') where exists (select 1 from cron.job where jobname = 'pdc-cheques-daily');
drop function if exists analytics.pdc_notify_all();
drop function if exists analytics.pdc_tracker(uuid);
drop function if exists analytics.pdc_forecast_impact(uuid, date);
drop function if exists analytics.pdc_build(uuid, date);
drop function if exists accounting.pdc_update(uuid, uuid, text, jsonb);
drop function if exists accounting.pdc_add(uuid, jsonb);
drop function if exists accounting.pdc_role(uuid);
drop table if exists accounting.pdc_cheques;
