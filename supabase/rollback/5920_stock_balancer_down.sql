select cron.unschedule('stock-balance-daily') where exists (select 1 from cron.job where jobname = 'stock-balance-daily');
drop function if exists inventory.stock_balance_notify_all();
drop function if exists inventory.stock_balance(uuid);
drop function if exists inventory.sb_build(uuid, boolean);
drop function if exists inventory.sb_moves(uuid);
drop function if exists inventory.sb_positions(uuid);
drop function if exists inventory.sb_cfg();
