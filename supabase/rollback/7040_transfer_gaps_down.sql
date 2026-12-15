select cron.unschedule('transfer-gaps-daily') where exists (select 1 from cron.job where jobname = 'transfer-gaps-daily');
drop function if exists analytics.tg7040_notify_all();
drop function if exists analytics.transfer_gaps(uuid);
drop function if exists analytics.tg7040_build(uuid, date);
drop function if exists analytics.tg7040_lines(uuid, date);
