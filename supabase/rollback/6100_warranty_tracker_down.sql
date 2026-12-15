select cron.unschedule('warranty-tracker-daily') where exists (select 1 from cron.job where jobname = 'warranty-tracker-daily');
drop function if exists analytics.warranty_notify_all();
drop function if exists analytics.warranty_tracker(uuid, int);
drop function if exists analytics.wt_build(uuid, date, int);
drop function if exists analytics.wt_claims(uuid, date, date);
drop index if exists inventory.serials_warranty_ending;
