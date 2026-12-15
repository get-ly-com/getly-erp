select cron.unschedule('dead-item-cleanup-daily') where exists (select 1 from cron.job where jobname = 'dead-item-cleanup-daily');
drop function if exists inventory.di6940_notify_all();
drop function if exists inventory.di6940_dead_items(uuid);
drop function if exists inventory.di6940_build(uuid, date);
drop function if exists inventory.di6940_items(uuid, date);
drop function if exists inventory.di6940_cfg();
