select cron.unschedule('backorder-ageing-daily') where exists (select 1 from cron.job where jobname = 'backorder-ageing-daily');
drop function if exists analytics.boa_notify_all();
drop function if exists analytics.backorder_ageing(uuid);
drop function if exists analytics.boa_build(uuid, date);
drop function if exists analytics.boa_bucket(int);
drop function if exists analytics.boa_lines(uuid, date);
