select cron.unschedule('item-gaps-daily') where exists (select 1 from cron.job where jobname = 'item-gaps-daily');
drop function if exists inventory.ig7230_notify_all();
drop function if exists inventory.ig7230_item_gaps(uuid);
drop function if exists inventory.ig7230_build(uuid);
drop function if exists inventory.ig7230_scan(uuid);
