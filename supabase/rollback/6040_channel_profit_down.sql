select cron.unschedule('channel-profit-monthly') where exists (select 1 from cron.job where jobname = 'channel-profit-monthly');
drop function if exists analytics.channel_profit_notify_all();
drop function if exists analytics.channel_profit(uuid);
drop function if exists analytics.cp_build(uuid, date);
drop function if exists analytics.cp_rows(uuid, date, date);
