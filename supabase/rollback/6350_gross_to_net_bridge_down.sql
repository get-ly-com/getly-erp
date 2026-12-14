select cron.unschedule('gross-to-net-monthly') where exists (select 1 from cron.job where jobname = 'gross-to-net-monthly');
drop function if exists analytics.gross_to_net_notify_all();
drop function if exists analytics.gross_to_net(uuid);
drop function if exists analytics.gn_build(uuid, date);
drop function if exists analytics.gn_rows(uuid, date, date);
