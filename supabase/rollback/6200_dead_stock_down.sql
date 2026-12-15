select cron.unschedule('dead-stock-weekly') where exists (select 1 from cron.job where jobname = 'dead-stock-weekly');
drop function if exists inventory.dead_stock_notify_all();
drop function if exists inventory.dead_stock(uuid);
drop function if exists inventory.ds_build(uuid);
drop function if exists inventory.ds_items(uuid);
drop function if exists inventory.ds_is_use(text, uuid);
drop function if exists inventory.ds_cfg();
