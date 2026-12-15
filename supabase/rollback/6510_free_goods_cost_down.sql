select cron.unschedule('free-goods-daily') where exists (select 1 from cron.job where jobname = 'free-goods-daily');
drop function if exists analytics.fgs_notify_all();
drop function if exists analytics.free_goods_cost(uuid, int);
drop function if exists analytics.fgs_build(uuid, int, timestamptz);
drop function if exists analytics.fgs_lines(uuid, timestamptz, timestamptz);
