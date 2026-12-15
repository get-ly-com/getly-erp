select cron.unschedule('supplier-lead-time-drift-daily') where exists (select 1 from cron.job where jobname = 'supplier-lead-time-drift-daily');
drop function if exists analytics.ltd_notify_all();
drop function if exists analytics.supplier_lead_time_drift(uuid);
drop function if exists analytics.ltd_build(uuid, date);
drop function if exists analytics.ltd_deliveries(uuid, date);
