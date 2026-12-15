select cron.unschedule('missing-receipts-daily') where exists (select 1 from cron.job where jobname = 'missing-receipts-daily');
drop function if exists analytics.mr7130_notify_all();
drop function if exists analytics.missing_receipts(uuid);
drop function if exists analytics.mr7130_build(uuid, date);
drop function if exists analytics.mr7130_items(uuid, date);
